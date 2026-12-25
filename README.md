# Roblox MeshOptimizer

Converts `Part`-based Roblox models into optimized `MeshPart`s while preserving visual appearance (colors, `Plastic` + `Studs` / `Universal` / `Inlet` / `Weld` / `Glue`, `SmoothPlastic`, `Neon`, custom `MaterialVariant`s, transparency, reflectance, shadows, collisions, attributes, tags, and non-geometry children such as lights/particles/attachments/scripts).

Built for converting large libraries of block decorations (100+ models) into cloud-published `MeshPart` assets with `RenderFidelity = Precise` and per-part top-left UV alignment.

## Key Results (Tested on Production Map)
- **935 map instances** (91 unique templates across 10 biomes + archways)
- **27,863 Parts -> 2,362 MeshParts (-91.5%)**
- **33,060 -> 28,754 triangles** on unique templates (-13.0%)
- **0.00065 studs** max bounding-box drift across all 935 swapped models

---

## Features
- **Single MeshPart per material group:** merges arbitrary colors via `EditableMesh` vertex colors (no color palette or atlas baking required).
- **Exact per-part top-left UV origin:** matches native Roblox `SurfaceType` stud placement on all 6 faces (`+U` right, `+V` down). Unlike `MaterialVariant`, studs do not shift or clip at the mesh center.
- **Calibrated real Roblox Plastic surface maps (`v6`):** RNM-blended `plastic/normal.dds` + `plastic/normaldetail.dds` (`2x2` studs/tile, `bevel_atten = 0.50`, `base_blur = 0.80`, `detail_blur = 0.50`, `detail_strength = 0.55`) + dark-only `plastic/diffuse.dds` AO overlay (`AlphaMode = Overlay`, preserves 100% of vertex colors) + `Roughness = 156/255 (0.61)`.
- **Non-regressive occlusion culling:** removes fully occluded internal faces without splitting partially occluded quads into extra triangles.
- **UV-phase-aware greedy merging:** merges adjacent coplanar faces only when color and UV phase match (`mod 2`).
- **Template deduplication:** hashes geometry/colors/materials normalized by `Model:GetScale()`, publishes each unique template once, and instances clones via `ScaleTo()` + `PivotTo()`.
- **Instant surface swapping:** `Studs`, `Universal`, `Inlet`, `Weld`, `Glue` all share `studsPerTile = 2`, so `SwapSurface` switches surfaces without rebuilding geometry.
- **Safe defaults:** `CloneOnly = true` writes to `workspace.OptimizedDecorations`; when `CloneOnly = false` with deduplication enabled, originals move to `ServerStorage.AssetBackups.PreMeshDecor`. All mutations are wrapped in `ChangeHistoryService` (`Ctrl+Z`).
- **Preserves extras:** visible `PrimaryPart` is neutralized (`Transparency = 1`, collisions off) to prevent Z-fighting while keeping the exact pivot; `PointLight`, `ParticleEmitter`, `Attachment`, `Sound`, GUIs, prompts, and scripts move into `_FXAnchor`. `Decal`/`Texture`/`SpecialMesh`/`SurfaceAppearance` parts are kept untouched when `PreserveTexturedParts = true`.

---

## Installation

### Option A: Local Plugin (`.rbxmx`)
1. Download `MeshOptimizer.rbxmx` from **Releases**.
2. Drop it into `%LOCALAPPDATA%\Roblox\Plugins\` (Windows) or `~/Documents/Roblox/Plugins/` (macOS).
3. Restart Roblox Studio. The **MeshOptimizer** button appears in the **Plugins** tab.

### Option B: Module Only
Copy [`src/MeshOptimizer.luau`](src/MeshOptimizer.luau) into `ServerStorage` as a `ModuleScript` named `MeshOptimizer`.

### Option C: Creator Store
Install from Roblox Creator Store (Asset ID `90085652296582`): https://create.roblox.com/store/asset/90085652296582  
*(Note: enable "Distribute on Creator Store" on Creator Hub to make it publicly discoverable.)*

---

## Quick Start (Plugin UI)
1. **Publish the place to Roblox** if you want permanent `rbxassetid://` meshes.
2. Enable **File -> Studio Settings -> Advanced -> Allow Local Plugins To Create Assets** (for local `.rbxmx`) or grant the Creator Store plugin asset-creation permission when prompted.
3. Select one or more `Model`s (or select a `Folder` and enable **Use children of selected Folder**).
4. Review options:
   - **CloneOnly (keep originals):** `true` for a safe preview in `workspace.OptimizedDecorations`.
   - **PublishAssets:** `true` to upload permanent cloud meshes via `AssetService:CreatePlatformContentAsync`. If `false`, temporary `EditableMesh` objects are created in memory and **disappear when Studio closes**.
   - **RenderFidelity = Precise:** sets `Enum.RenderFidelity.Precise` on every generated `MeshPart`.
   - **Dedupe identical templates (ScaleTo):** converts each unique scaled template once and clones it across identical instances.
5. Click **Convert Selected**.
6. Optional: pick a surface preset (`Studs`, `Universal`, `Inlet`, `Weld`, `Glue`) and click **Swap Surface on Selection**, or click **Set RenderFidelity = Precise** to update existing `MeshPart`s.

---

## Programmatic API
```lua
local MeshOptimizer = require(game:GetService("ServerStorage").MeshOptimizer)

local mesh, stats = MeshOptimizer.OptimizeModel(workspace.MyModel, {
	CloneOnly = true,
	PublishAssets = true, -- requires published place + asset-create permission
	RenderFidelity = Enum.RenderFidelity.Precise,
	PreserveCollision = true,
	PreserveSurfaceTypes = true,
	PreserveTexturedParts = true,
	SurfaceOverride = nil, -- or "Studs" / "Universal" / "Inlet" / "Weld" / "Glue"
	ChunkTriangleLimit = 18000,
})
mesh.Parent = workspace
print(stats)

-- Swap patterned surface without rebuilding the mesh:
MeshOptimizer.SwapSurface(mesh, "Universal")
```

Batch helper:
```lua
local models, allStats = MeshOptimizer.OptimizeBatch(workspace.Decorations:GetChildren(), {
	CloneOnly = true,
	PublishAssets = true,
	MaxBatchYieldSeconds = 0.02,
})
```

---

## Limitations & Notes
- **Calibrated base material:** built-in `v6` maps match **`Plastic` + `Studs`/`Universal`/`Inlet`/`Weld`/`Glue`**. Using those `SurfaceType`s on another `BaseMaterial` (e.g. `Wood`, `Metal`) requires generating matching normal/roughness maps with [`tools/build_roblox_surface_maps.py`](tools/build_roblox_surface_maps.py) — see [`docs/MATERIALS_GUIDE.md`](docs/MATERIALS_GUIDE.md).
- **Custom `MaterialVariant`s:** copied directly onto `MeshPart.MaterialVariant` (Roblox tiles `MaterialVariant` from the mesh bounding-box center, not per sub-part corner).
- **Non-block primitives:** `Wedge`, `CornerWedge`, `Cylinder`, and `Ball` convert cleanly with exact colors and materials, but do not use 6-face stud UV alignment.
- **Texture asset ownership:** the default IDs inside `SURFACE_PRESETS` point to the calibrated `v6` PNGs uploaded by the author. If you fork the repo or need self-owned asset IDs, run `tools/build_roblox_surface_maps.py`, upload the PNGs to your own account/group, and replace the IDs in `SURFACE_PRESETS`.
- **Rojo:** includes `default.project.json` for building with Rojo.

---

## Repository Structure
- `src/MeshOptimizer.luau` — core optimizer `ModuleScript`
- `src/PluginMain.server.luau` — Studio plugin UI and batch/deduplication pipeline
- `dist/MeshOptimizer.rbxmx` — ready-to-install Studio plugin file
- `tools/build_roblox_surface_maps.py` — DDS decoder (`DXT1` / `DXT5nm`) and RNM/AO/roughness map builder
- `docs/MATERIALS_GUIDE.md` — technical breakdown & calibration guide (EN)
- `docs/MATERIALS_GUIDE.ru.md` — technical breakdown & calibration guide (RU)
- `README.ru.md` — Russian README
- `LICENSE` — MIT

---

## License
MIT — see [`LICENSE`](LICENSE).
