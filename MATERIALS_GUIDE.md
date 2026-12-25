# Material & Surface Calibration Guide

## What works out of the box vs. what needs calibration

| Original `Part` appearance | Calibration needed? | How `MeshOptimizer` handles it |
| --- | --- | --- |
| Standard `Material` (`SmoothPlastic`, `Neon`, `Glass`, `Wood`, `Metal`, etc.) | No | Applied directly via `MeshPart.Material`. |
| Custom `MaterialVariant` | No | Copied directly to `MeshPart.MaterialVariant` (note: Roblox tiles `MaterialVariant` from bounding-box center on `MeshPart`). |
| `Decal` / `Texture` / `SurfaceAppearance` / `SpecialMesh` | No | Kept untouched when `PreserveTexturedParts = true`. |
| `Plastic` + `Studs` / `Universal` / `Inlet` / `Weld` / `Glue` | Done (`v6`) | Uses calibrated real Roblox maps via `SurfaceAppearance` + exact per-part top-left UVs. |
| Other `BaseMaterial` + `SurfaceType` (e.g. `Metal` + `Studs`) | Yes | `SurfaceAppearance` overrides the base material, so custom normal/roughness maps are required. |

---

## How `Plastic` + `Studs` (`v6`) was calibrated

### 1. Real Roblox client DDS sources (read-only)
Located under `%LOCALAPPDATA%\Roblox\Versions\<version>\PlatformContent\pc\textures\plastic\`:
- `diffuse.dds` (`128x2048`, DXT1 — 16 tiles of `128x128`, each tile = `2x2` studs)
- `normal.dds` (`128x2048`, DXT5nm — tiles `0..3` Studs, `4..7` Weld, `8..11` Inlet, `12..15` Universal)
- `normaldetail.dds` (`512x512`, DXT5nm — native Plastic shagreen)

DXT5nm channel layout: `A (index 3) = nx`, `G (index 1) = ny`, `nz = sqrt(max(0, 1 - nx^2 - ny^2))`, standard OpenGL orientation (`+X` right, `+Y` up, `+Z` out).

### 2. Why `SurfaceAppearance` instead of `MaterialVariant`
- `MaterialVariant` disables Roblox's built-in `Plastic` `normaldetail.dds` shader and ignores `EditableMesh` UVs (tiles from mesh bounding-box center, cutting studs at block seams).
- `SurfaceAppearance` honors `EditableMesh` UVs strictly.
- `SurfaceAppearance` cannot mix `AssetId` and in-memory `EditableImage` (all maps must be uploaded `rbxassetid://` assets).

### 3. Per-part top-left UV origin (all 6 faces)
Empirically measured on a non-integer `2.3 x 1.3 x 1.7` block with corner markers. In Roblox `EditableMesh`, `(0, 0)` is top-left (`+U` right, `+V` down):

| Face | Normal | Start corner `(0, 0)` | `+U` | `+V` |
| --- | --- | --- | --- | --- |
| `Right` | `(+1, 0, 0)` | `(+hx, +hy, +hz)` | `-Z` | `-Y` |
| `Left` | `(-1, 0, 0)` | `(-hx, +hy, -hz)` | `+Z` | `-Y` |
| `Top` | `(0, +1, 0)` | `(+hx, +hy, +hz)` | `-Z` | `-X` |
| `Bottom` | `(0, -1, 0)` | `(+hx, -hy, -hz)` | `+Z` | `-X` |
| `Back` | `(0, 0, +1)` | `(-hx, +hy, +hz)` | `+X` | `-Y` |
| `Front` | `(0, 0, -1)` | `(+hx, +hy, -hz)` | `-X` | `-Y` |

Coplanar merging buckets by `modN(uvOffset, tile)` where `tile = 2` for all 4 presets, so adjacent blocks with different origins never merge and `SwapSurface("Studs" -> "Universal")` preserves checkerboard phase.

### 4. `normaldetail.dds` frequency (`2x2` studs, not `1x1`)
- Raw `normaldetail.dds` peaks at ~45–52 cycles/tile.
- Native `Plastic` flat-face grain measures ~21 cycles/stud — i.e., **1 tile of `normaldetail.dds` spans `2x2` studs** (matching `plastic/normal.dds`).
- Blended via RNM (Reoriented Normal Mapping) with tile-safe `3x3` Gaussian blur (`base_blur = 0.80`, `detail_blur = 0.50`, `detail_strength = 0.55`).

### 5. Preserving vertex colors + shadow AO (`AlphaMode = Overlay`)
- Default `ColorMap` replaces `EditableMesh` vertex colors.
- **`AlphaMode = Enum.AlphaMode.Overlay` preserves 100% of vertex colors.**
- Putting bright (`> 128`) pixels into `Overlay` adds a milky white haze on dark/black parts. Encoding only the dark moat (`g < 128 -> RGB = 0, alpha = clamp((128 - g) / 128 * 1.25, 0, 1)`) keeps dark colors pure while keeping studs legible in full shadow.

### 6. Roughness sphere sweep & bevel attenuation (`v6`)
Measured side-by-side against a native `Enum.Material.Plastic` sphere:
- Native `Plastic`: `p90 = 53.7`, `p98 = 71.6`, `max = 80.7`, `p50 (shadow) = 14.0`
- `Roughness = 150/255 (0.59)`: `p90 = 54.0`, `p98 = 71.8`, `max = 83.7`, `p50 = 20.8`
- `Roughness = 240/255 (0.94)`: `max = 57.3`, `p50 = 34.7` (looks flat/cardboard due to PBR shadow lift)

Final `v6` parameters:
- `base_strength = 1.00`, `base_blur = 0.80`
- `detail_strength = 0.55`, `detail_blur = 0.50`
- `bevel_atten = 0.50` (attenuates micro-grain sparkle only on steep bevels without flattening 3D relief)
- `Roughness = 156/255 (0.61)`

---

## Rebuilding or calibrating maps for another material
```bash
pip install pillow numpy
python tools/build_roblox_surface_maps.py \
  --out ./out_maps \
  --base-strength 1.00 \
  --base-blur 0.80 \
  --detail-strength 0.55 \
  --detail-blur 0.50 \
  --bevel-atten 0.50 \
  --ao-gain 1.25 \
  --roughness 156
```

Upload the resulting PNGs to Roblox, add an entry to `SURFACE_PRESETS` in `src/MeshOptimizer.luau`, and verify side-by-side against a native `Part` from sunlit (`+Z`), shadowed (`-Z`), and elevated angles on both light grey (`190,195,200`) and dark (`44,54,48`) colors.
