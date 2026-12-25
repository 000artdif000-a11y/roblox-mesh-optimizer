# Changelog

## v1.0.0 — 2026-12-25
- Initial release of `MeshOptimizer` Studio plugin (`MeshOptimizer.rbxmx`) and standalone Luau module (`src/MeshOptimizer.luau`).
- Per-material `EditableMesh` vertex color merging (one `MeshPart` per material/surface/collision/transparency group).
- Empirically aligned top-left UV basis on all 6 block faces matching native Roblox `SurfaceType`.
- Calibrated `v6` real Roblox `Plastic` + `Studs` / `Universal` / `Inlet` / `Weld` / `Glue` maps (`2x2` studs/tile, RNM blend, `bevel_atten = 0.50`, `Roughness = 156/255`, dark-only `diffuse.dds` AO via `AlphaMode = Overlay`).
- Instant `SwapSurface` across all 5 patterned presets without rebuilding geometry.
- Non-regressive hidden-face occlusion culling, coplanar Z-fighting elimination, and UV-phase-aware greedy merging.
- Template deduplication normalized by `Model:GetScale()` with `ScaleTo()` / `PivotTo()` instancing and safe backup to `ServerStorage.AssetBackups.PreMeshDecor`.
- Cloud mesh publishing via `AssetService:CreatePlatformContentAsync(em, Enum.AssetType.Mesh, { Name = ... })`.
- `RenderFidelity = Precise` toggle + 1-click batch setter for selected `MeshPart`s.
- Automatic neutralization of converted visible `PrimaryPart`s (prevents Z-fighting while keeping pivots intact).
- Includes `tools/build_roblox_surface_maps.py` and full technical calibration notes (`docs/MATERIALS_GUIDE.md`).
