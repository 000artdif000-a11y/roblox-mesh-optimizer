"""
build_roblox_surface_maps.py
Воспроизводимый генератор калиброванных карт (Normal, dark-only DiffAO Overlay, Roughness)
из оригинальных DDS-текстур клиента Roblox Studio (версия v6 — ~95% совпадения с Plastic/Studs).

Требования: Python 3.10+, pillow, numpy
Запуск:
    python build_roblox_surface_maps.py --roblox-textures "<путь_к_PlatformContent/pc/textures>" --out "./out_maps"

Если --roblox-textures не указан, скрипт сам ищет последнюю установленную версию Roblox в %LOCALAPPDATA%\\Roblox\\Versions.
"""

from __future__ import annotations

import argparse
import os
import struct
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter


# ---------------------------------------------------------------------------
# Минимальный декодер DXT1 / DXT5 (в т.ч. DXT5nm, где A = nx, G = ny)
# ---------------------------------------------------------------------------
def _rgb565(c: np.ndarray) -> np.ndarray:
    r = ((c >> 11) & 0x1F) * 255 // 31
    g = ((c >> 5) & 0x3F) * 255 // 63
    b = (c & 0x1F) * 255 // 31
    return np.stack([r, g, b], axis=-1).astype(np.uint8)


def decode_dds_top_level(path: Path) -> Image.Image:
    raw = path.read_bytes()
    magic, _, _, h, w, _, _, _ = struct.unpack("<4sIIIIIII", raw[:32])
    if magic != b"DDS ":
        raise ValueError(f"{path} is not a DDS file")
    fourcc = raw[84:88]
    data = raw[128:]
    bw, bh = (w + 3) // 4, (h + 3) // 4

    if fourcc == b"DXT1":
        blk = np.frombuffer(data[: bw * bh * 8], dtype=np.uint8).reshape(bh, bw, 8)
        c0 = blk[:, :, 0].astype(np.uint16) | (blk[:, :, 1].astype(np.uint16) << 8)
        c1 = blk[:, :, 2].astype(np.uint16) | (blk[:, :, 3].astype(np.uint16) << 8)
        lut = blk[:, :, 4:8]
        p0, p1 = _rgb565(c0).astype(np.int32), _rgb565(c1).astype(np.int32)
        gt = (c0 > c1)[..., None]
        p2 = np.where(gt, (2 * p0 + p1) // 3, (p0 + p1) // 2)
        p3 = np.where(gt, (p0 + 2 * p1) // 3, 0)
        pal = np.stack([p0, p1, p2, p3], axis=2).astype(np.uint8)  # (bh, bw, 4, 3)

        idx = np.unpackbits(lut, axis=-1, bitorder="little").reshape(bh, bw, 16, 2)
        codes = idx[:, :, :, 0] | (idx[:, :, :, 1] << 1)
        out = np.take_along_axis(pal, codes[:, :, :, None], axis=2)  # (bh, bw, 16, 3)
        img = out.reshape(bh, bw, 4, 4, 3).transpose(0, 2, 1, 3, 4).reshape(bh * 4, bw * 4, 3)
        return Image.fromarray(img[:h, :w], mode="RGB")

    if fourcc == b"DXT5":
        blk = np.frombuffer(data[: bw * bh * 16], dtype=np.uint8).reshape(bh, bw, 16)
        a0 = blk[:, :, 0].astype(np.int32)
        a1 = blk[:, :, 1].astype(np.int32)
        abits = np.zeros((bh, bw), dtype=np.uint64)
        for k in range(6):
            abits |= blk[:, :, 2 + k].astype(np.uint64) << np.uint64(8 * k)
        agt = a0 > a1
        apal = np.zeros((bh, bw, 8), dtype=np.uint8)
        apal[:, :, 0] = a0
        apal[:, :, 1] = a1
        for i in range(1, 7):
            if i <= 5:
                v_gt = ((7 - i) * a0 + i * a1) // 7
            else:
                v_gt = ((7 - i) * a0 + i * a1) // 7
            if i <= 4:
                v_le = ((5 - i) * a0 + i * a1) // 5
            elif i == 5:
                v_le = np.zeros_like(a0)
            else:
                v_le = np.full_like(a0, 255)
            apal[:, :, i + 1] = np.where(agt, v_gt, v_le).astype(np.uint8)
        acodes = np.stack([(abits >> np.uint64(3 * i)) & np.uint64(7) for i in range(16)], axis=-1).astype(np.int64)
        alpha = np.take_along_axis(apal, acodes, axis=2)  # (bh, bw, 16)

        c0 = blk[:, :, 8].astype(np.uint16) | (blk[:, :, 9].astype(np.uint16) << 8)
        c1 = blk[:, :, 10].astype(np.uint16) | (blk[:, :, 11].astype(np.uint16) << 8)
        p0, p1 = _rgb565(c0).astype(np.int32), _rgb565(c1).astype(np.int32)
        pal = np.stack([p0, p1, (2 * p0 + p1) // 3, (p0 + 2 * p1) // 3], axis=2).astype(np.uint8)
        lut = blk[:, :, 12:16]
        idx = np.unpackbits(lut, axis=-1, bitorder="little").reshape(bh, bw, 16, 2)
        codes = idx[:, :, :, 0] | (idx[:, :, :, 1] << 1)
        rgb = np.take_along_axis(pal, codes[:, :, :, None], axis=2)
        rgba = np.concatenate([rgb, alpha[:, :, :, None]], axis=-1)
        img = rgba.reshape(bh, bw, 4, 4, 4).transpose(0, 2, 1, 3, 4).reshape(bh * 4, bw * 4, 4)
        return Image.fromarray(img[:h, :w], mode="RGBA")

    raise ValueError(f"Unsupported DDS fourcc: {fourcc!r} in {path}")


# ---------------------------------------------------------------------------
# RNM (Reoriented Normal Mapping) + tile-safe Gaussian blur
# ---------------------------------------------------------------------------
def decode_dxt5nm(arr: np.ndarray) -> np.ndarray:
    nx = (arr[:, :, 3].astype(np.float32) / 255.0) * 2.0 - 1.0
    ny = (arr[:, :, 1].astype(np.float32) / 255.0) * 2.0 - 1.0
    nz = np.sqrt(np.clip(1.0 - nx * nx - ny * ny, 0.0, 1.0))
    return np.stack([nx, ny, nz], axis=-1)


def rnm_blend(base_n: np.ndarray, det_n: np.ndarray, det_strength: float, base_strength: float) -> np.ndarray:
    b = base_n.copy()
    b[:, :, 0:2] *= base_strength
    b /= np.maximum(np.linalg.norm(b, axis=-1, keepdims=True), 1e-6)
    d = det_n.copy()
    d[:, :, 0:2] *= det_strength
    d /= np.maximum(np.linalg.norm(d, axis=-1, keepdims=True), 1e-6)
    t = b.copy()
    t[:, :, 2] += 1.0
    u = d.copy()
    u[:, :, 0:2] = -u[:, :, 0:2]
    dot_tu = np.sum(t * u, axis=-1, keepdims=True)
    r = t * (dot_tu / np.maximum(t[:, :, 2:3], 1e-6)) - u
    r /= np.maximum(np.linalg.norm(r, axis=-1, keepdims=True), 1e-6)
    return r


def tile_blur_decode_dxt5nm(img: Image.Image, size: int, blur_r: float) -> np.ndarray:
    arr = np.array(img.convert("RGBA"))
    big = Image.fromarray(np.tile(arr, (3, 3, 1)), mode="RGBA").resize((size * 3, size * 3), Image.Resampling.BILINEAR)
    if blur_r > 0:
        big = big.filter(ImageFilter.GaussianBlur(blur_r))
    return decode_dxt5nm(np.array(big.crop((size, size, 2 * size, 2 * size))))


def tile_upscale_gray(img: Image.Image, size: int) -> np.ndarray:
    arr = np.array(img.convert("RGB"), dtype=np.float32).mean(axis=2)
    big = Image.fromarray(np.clip(np.tile(arr, (3, 3)), 0, 255).astype(np.uint8), mode="L")
    big = big.resize((size * 3, size * 3), Image.Resampling.BICUBIC)
    return np.array(big.crop((size, size, 2 * size, 2 * size)), dtype=np.float32)


def find_latest_roblox_textures() -> Path:
    local = Path(os.environ.get("LOCALAPPDATA", "")) / "Roblox" / "Versions"
    candidates = sorted(
        (p / "PlatformContent" / "pc" / "textures" for p in local.glob("version-*") if (p / "PlatformContent" / "pc" / "textures" / "plastic" / "normal.dds").exists()),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    if not candidates:
        raise FileNotFoundError(f"Could not find PlatformContent/pc/textures/plastic/normal.dds under {local}")
    return candidates[0]


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--roblox-textures", type=Path, default=None)
    ap.add_argument("--out", type=Path, default=Path("out_maps"))
    ap.add_argument("--size", type=int, default=512)
    ap.add_argument("--base-strength", type=float, default=1.00)
    ap.add_argument("--base-blur", type=float, default=0.80)
    ap.add_argument("--detail-strength", type=float, default=0.55)
    ap.add_argument("--detail-blur", type=float, default=0.50)
    ap.add_argument("--bevel-atten", type=float, default=0.50)
    ap.add_argument("--ao-gain", type=float, default=1.25)
    ap.add_argument("--roughness", type=int, default=156)
    args = ap.parse_args()

    tex_dir = args.roblox_textures or find_latest_roblox_textures()
    args.out.mkdir(parents=True, exist_ok=True)
    print(f"Source: {tex_dir / 'plastic'}")

    diff_atlas = decode_dds_top_level(tex_dir / "plastic" / "diffuse.dds")
    norm_atlas = decode_dds_top_level(tex_dir / "plastic" / "normal.dds")
    det_img = decode_dds_top_level(tex_dir / "plastic" / "normaldetail.dds")

    dn = tile_blur_decode_dxt5nm(det_img, args.size, args.detail_blur)

    # 128x128 tile index inside 128x2048 atlas (each tile = 2x2 studs):
    # 0..3 = Studs, 4..7 = Weld, 8..11 = Inlet, 12..15 = Universal
    for name, tile_idx in [("Studs", 0), ("Weld", 4), ("Inlet", 8), ("Universal", 12)]:
        y0 = tile_idx * 128
        bn = tile_blur_decode_dxt5nm(norm_atlas.crop((0, y0, 128, y0 + 128)), args.size, args.base_blur)
        slope = np.clip(np.sqrt(bn[:, :, 0] ** 2 + bn[:, :, 1] ** 2), 0.0, 1.0)
        mask = np.clip(1.0 - slope * args.bevel_atten, 0.15, 1.0)[..., None]
        dm = dn.copy()
        dm[:, :, 0:2] *= mask
        r = rnm_blend(bn, dm, det_strength=args.detail_strength, base_strength=args.base_strength)
        rgb = np.clip((r * 0.5 + 0.5) * 255.0, 0, 255).astype(np.uint8)
        Image.fromarray(rgb, mode="RGB").save(args.out / f"{name}_Normal_v6.png")

        g = tile_upscale_gray(diff_atlas.crop((0, y0, 128, y0 + 128)), args.size)
        ao_a = np.clip((128.0 - g) / 128.0 * args.ao_gain, 0.0, 1.0)
        rgba = np.zeros((args.size, args.size, 4), dtype=np.uint8)
        rgba[:, :, 3] = (ao_a * 255.0).astype(np.uint8)
        Image.fromarray(rgba, mode="RGBA").save(args.out / f"{name}_DiffAO_v4.png")
        print(f"  wrote {name}_Normal_v6.png & {name}_DiffAO_v4.png")

    Image.new("L", (64, 64), args.roughness).save(args.out / f"Plastic_Roughness_{args.roughness}.png")
    print(f"  wrote Plastic_Roughness_{args.roughness}.png")


if __name__ == "__main__":
    main()
