--!strict
--[[
	MeshOptimizer
	Universal Roblox Part-to-Optimized-Mesh converter (1:1 visual fidelity).

	Uses the PRO SurfaceAppearance + exact per-part UV workflow for native
	Roblox SurfaceTypes (Studs, Inlet, Weld, Universal) — eliminating the
	MaterialVariant center-tiling cutoff bug — while keeping custom
	MaterialVariants (wood, brick, bark, etc.) directly on mp.MaterialVariant!

	Real RNM-blended Roblox Studio textures (v6 calibrated: bs=1.00, ba=0.50, bb=0.8, ds=0.55, db=0.5, diffuse.dds AO Overlay, all 2x2 studs/tile):
	  - Studs     (2 stud/tile): Normal rbxassetid://118795129050650, AO rbxassetid://128149643277478
	  - Universal (2 stud/tile): Normal rbxassetid://100901472812529, AO rbxassetid://89059955457927
	  - Inlet     (2 stud/tile): Normal rbxassetid://131479409461161, AO rbxassetid://104484143621049
	  - Weld/Glue (2 stud/tile): Normal rbxassetid://120693201912040, AO rbxassetid://127335647689571
	  - Plastic RoughnessMap:    rbxassetid://117599326476867 (calibrated 156/255 = 0.61)

	Features:
	  - Exact per-face colors via EditableMesh vertex colors + dark-only AO Overlay
	  - Exact per-part corner-aligned UVs [0..uLen, 0..vLen] (zero cut-off studs!)
	  - Non-regressive hidden-face occlusion culling (deletes fully occluded faces
	    without ever splitting a quad into extra triangles!)
	  - UV-phase-aware greedy coplanar rectangle merging
	  - Preserves custom MaterialVariants, Materials, Transparency, Reflectance,
	    CastShadow, CanCollide/CanTouch/CanQuery/CollisionGroup
	  - Preserves Textures, Decals, SurfaceAppearances, SpecialMeshes, existing
	    MeshParts / UnionOperations, and non-geometry children (Lights, Particles,
	    Attachments, Sounds, GUIs, Prompts, Scripts)
	  - Instant SwapSurface(model, "Universal" | "Studs" | "Inlet" | "Weld")
	  - Batch mode (OptimizeBatch) + PublishAssets via CreatePlatformContentAsync
]]

local AssetService = game:GetService("AssetService")
local MaterialService = game:GetService("MaterialService")

local MeshOptimizer = {}

-- Exact RNM-blended official Roblox normal maps (plastic/normal.dds + normaldetail.dds)
local SURFACE_PRESETS: { [string]: { normalMap: string, colorMap: string, roughnessMap: string, studsPerTile: number } } = {
	Studs = {
		normalMap = "rbxassetid://118795129050650",
		colorMap = "rbxassetid://128149643277478",
		roughnessMap = "rbxassetid://117599326476867",
		studsPerTile = 2,
	},
	Universal = {
		normalMap = "rbxassetid://100901472812529",
		colorMap = "rbxassetid://89059955457927",
		roughnessMap = "rbxassetid://117599326476867",
		studsPerTile = 2,
	},
	Inlet = {
		normalMap = "rbxassetid://131479409461161",
		colorMap = "rbxassetid://104484143621049",
		roughnessMap = "rbxassetid://117599326476867",
		studsPerTile = 2,
	},
	Weld = {
		normalMap = "rbxassetid://120693201912040",
		colorMap = "rbxassetid://127335647689571",
		roughnessMap = "rbxassetid://117599326476867",
		studsPerTile = 2,
	},
	Glue = {
		normalMap = "rbxassetid://120693201912040",
		colorMap = "rbxassetid://127335647689571",
		roughnessMap = "rbxassetid://117599326476867",
		studsPerTile = 2,
	},
}
MeshOptimizer.SurfacePresets = SURFACE_PRESETS

export type Options = {
	CloneOnly: boolean?,
	PreserveCollision: boolean?,
	PreserveSurfaceTypes: boolean?,
	PreserveTexturedParts: boolean?,
	SurfaceOverride: string?, -- e.g. "Universal" to force all patterned surfaces to Universal
	UseMaterialVariantForSurfaces: boolean?, -- false (default) = exact per-part UV SurfaceAppearance
	PublishAssets: boolean?,
	AssetNamePrefix: string?,
	ChunkTriangleLimit: number?,
	MaxBatchYieldSeconds: number?,
	RenderFidelity: Enum.RenderFidelity?,
}

export type Stats = {
	OriginalParts: number,
	ConvertedParts: number,
	PreservedParts: number,
	SkippedInvisibleParts: number,
	OriginalTriangles: number,
	RawFaces: number,
	FacesAfterCulling: number,
	MergedQuads: number,
	FinalMeshParts: number,
	FinalTriangles: number,
	TriangleReductionPct: number,
	PartReductionPct: number,
	ElapsedSeconds: number,
}

local DEFAULT_OPTIONS: Options = {
	CloneOnly = false,
	PreserveCollision = true,
	PreserveSurfaceTypes = true,
	PreserveTexturedParts = true,
	SurfaceOverride = nil,
	UseMaterialVariantForSurfaces = false,
	PublishAssets = false,
	AssetNamePrefix = "OptMesh_",
	ChunkTriangleLimit = 18000,
	MaxBatchYieldSeconds = 0.02,
}

local EPS = 1e-4

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function roundKey(n: number, scale: number?): number
	local s = scale or 1000
	return math.floor(n * s + 0.5)
end

local function colorKey(c: Color3): string
	return string.format(
		"%d_%d_%d",
		math.floor(c.R * 255 + 0.5),
		math.floor(c.G * 255 + 0.5),
		math.floor(c.B * 255 + 0.5)
	)
end

local function modN(x: number, n: number): number
	return x - math.floor(x / n) * n
end

local function isSurfacePatterned(st: Enum.SurfaceType): boolean
	return SURFACE_PRESETS[st.Name] ~= nil
end

local function isRotationAligned(cf: CFrame): boolean
	local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
	return math.abs(r00 - 1) < EPS and math.abs(r01) < EPS and math.abs(r02) < EPS
		and math.abs(r10) < EPS and math.abs(r11 - 1) < EPS and math.abs(r12) < EPS
		and math.abs(r20) < EPS and math.abs(r21) < EPS and math.abs(r22 - 1) < EPS
end

local function isRotationOrthogonal90(cf: CFrame): boolean
	local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
	local function okRow(a: number, b: number, c: number): boolean
		local sa, sb, sc = math.abs(a), math.abs(b), math.abs(c)
		local ones = (if math.abs(sa - 1) < EPS then 1 else 0)
			+ (if math.abs(sb - 1) < EPS then 1 else 0)
			+ (if math.abs(sc - 1) < EPS then 1 else 0)
		local zeros = (if sa < EPS then 1 else 0)
			+ (if sb < EPS then 1 else 0)
			+ (if sc < EPS then 1 else 0)
		return ones == 1 and zeros == 2
	end
	return okRow(r00, r01, r02) and okRow(r10, r11, r12) and okRow(r20, r21, r22)
end

local function isPartSimplePrimitive(p: BasePart): boolean
	if p.ClassName == "Part" then
		local shape = (p :: Part).Shape
		return shape == Enum.PartType.Block
			or shape == Enum.PartType.Wedge
			or shape == Enum.PartType.CornerWedge
			or shape == Enum.PartType.Cylinder
			or shape == Enum.PartType.Ball
	end
	return p.ClassName == "TrussPart"
		or p.ClassName == "Seat"
		or p.ClassName == "VehicleSeat"
		or p.ClassName == "SpawnLocation"
end

local function isPartBlock(p: BasePart): boolean
	if p.ClassName == "Part" then
		return (p :: Part).Shape == Enum.PartType.Block
	end
	return p.ClassName == "Seat" or p.ClassName == "VehicleSeat" or p.ClassName == "SpawnLocation"
end

local function hasUnsupportedVisualChildren(p: BasePart, preserveTextured: boolean): boolean
	for _, c in ipairs(p:GetChildren()) do
		if c:IsA("SpecialMesh") or c:IsA("SurfaceAppearance") or c:IsA("CharacterMesh") then
			return true
		end
		if preserveTextured and (c:IsA("Decal") or c:IsA("Texture")) then
			return true
		end
	end
	return false
end

local NON_GEOM_CLASSES = {
	PointLight = true,
	SpotLight = true,
	SurfaceLight = true,
	ParticleEmitter = true,
	Fire = true,
	Smoke = true,
	Sparkles = true,
	Attachment = true,
	Sound = true,
	BillboardGui = true,
	SurfaceGui = true,
	ProximityPrompt = true,
	ClickDetector = true,
	DragDetector = true,
	Script = true,
	LocalScript = true,
}

local function hasNonGeomChildren(p: BasePart): boolean
	for _, c in ipairs(p:GetChildren()) do
		if NON_GEOM_CLASSES[c.ClassName] then
			return true
		end
	end
	return false
end

-- Unit box faces with right-handed tangent basis (uAxis × vAxis = normal)
-- Exact empirically verified native Roblox SurfaceType top-left UV basis on all 6 faces
-- u=0, v=0 starts at each part face's top-left corner independently (+U right, +V down)
local FACE_DEFS = {
	{ normalId = Enum.NormalId.Right,  prop = "RightSurface",  normal = Vector3.new(1, 0, 0),  uAxis = Vector3.new(0, 0, -1), vAxis = Vector3.new(0, -1, 0), planeAxis = "X", sign = 1,  uComp = "Z", uSign = -1, vComp = "Y", vSign = -1 },
	{ normalId = Enum.NormalId.Left,   prop = "LeftSurface",   normal = Vector3.new(-1, 0, 0), uAxis = Vector3.new(0, 0, 1),  vAxis = Vector3.new(0, -1, 0), planeAxis = "X", sign = -1, uComp = "Z", uSign = 1,  vComp = "Y", vSign = -1 },
	{ normalId = Enum.NormalId.Top,    prop = "TopSurface",    normal = Vector3.new(0, 1, 0),  uAxis = Vector3.new(0, 0, -1), vAxis = Vector3.new(-1, 0, 0), planeAxis = "Y", sign = 1,  uComp = "Z", uSign = -1, vComp = "X", vSign = -1 },
	{ normalId = Enum.NormalId.Bottom, prop = "BottomSurface", normal = Vector3.new(0, -1, 0), uAxis = Vector3.new(0, 0, 1),  vAxis = Vector3.new(-1, 0, 0), planeAxis = "Y", sign = -1, uComp = "Z", uSign = 1,  vComp = "X", vSign = -1 },
	{ normalId = Enum.NormalId.Back,   prop = "BackSurface",   normal = Vector3.new(0, 0, 1),  uAxis = Vector3.new(1, 0, 0),  vAxis = Vector3.new(0, -1, 0), planeAxis = "Z", sign = 1,  uComp = "X", uSign = 1,  vComp = "Y", vSign = -1 },
	{ normalId = Enum.NormalId.Front,  prop = "FrontSurface",  normal = Vector3.new(0, 0, -1), uAxis = Vector3.new(-1, 0, 0), vAxis = Vector3.new(0, -1, 0), planeAxis = "Z", sign = -1, uComp = "X", uSign = -1, vComp = "Y", vSign = -1 },
}

local function makeVecFromPlaneUV(
	planeAxis: string, planeVal: number,
	uComp: string, uSign: number, uVal: number,
	vComp: string, vSign: number, vVal: number
): Vector3
	local x, y, z = 0, 0, 0
	if planeAxis == "X" then x = planeVal elseif planeAxis == "Y" then y = planeVal else z = planeVal end
	if uComp == "X" then x = uVal * uSign elseif uComp == "Y" then y = uVal * uSign else z = uVal * uSign end
	if vComp == "X" then x = vVal * vSign elseif vComp == "Y" then y = vVal * vSign else z = vVal * vSign end
	return Vector3.new(x, y, z)
end

-- Resolves (material, materialVariantName, surfacePresetName)
local function resolveAppearance(
	part: BasePart,
	rawSurface: Enum.SurfaceType,
	opts: Options
): (Enum.Material, string, string)
	-- Explicit custom MaterialVariant on the original Part always stays intact!
	if part.MaterialVariant and part.MaterialVariant ~= "" then
		return part.Material, part.MaterialVariant, ""
	end

	-- Patterned native SurfaceType (Studs, Universal, Inlet, Weld, Glue)
	if opts.PreserveSurfaceTypes ~= false and isSurfacePatterned(rawSurface) then
		local presetName = opts.SurfaceOverride or rawSurface.Name
		if opts.UseMaterialVariantForSurfaces then
			local mv = MaterialService:FindFirstChild(presetName)
			if mv and mv:IsA("MaterialVariant") then
				return mv.BaseMaterial, mv.Name, ""
			end
		end
		if SURFACE_PRESETS[presetName] then
			return part.Material, "", presetName
		end
	end

	return part.Material, "", ""
end

--------------------------------------------------------------------------------
-- 2D Rectangle Subtraction & UV-Phase-Aware Greedy Merging
--------------------------------------------------------------------------------

type Rect2D = {
	u0: number, u1: number,
	v0: number, v1: number,
	color: Color3, cKey: string,
	uvOffU: number, uvOffV: number,
	tile: number,
	pKey: string,
}

local function subtractRect(r: Rect2D, bu0: number, bu1: number, bv0: number, bv1: number, out: { Rect2D })
	local iu0 = math.max(r.u0, bu0)
	local iu1 = math.min(r.u1, bu1)
	local iv0 = math.max(r.v0, bv0)
	local iv1 = math.min(r.v1, bv1)
	if iu1 - iu0 <= EPS or iv1 - iv0 <= EPS then
		table.insert(out, r)
		return
	end
	if iu0 - r.u0 > EPS then
		table.insert(out, { u0 = r.u0, u1 = iu0, v0 = r.v0, v1 = r.v1, color = r.color, cKey = r.cKey, uvOffU = r.uvOffU, uvOffV = r.uvOffV, tile = r.tile, pKey = r.pKey })
	end
	if r.u1 - iu1 > EPS then
		table.insert(out, { u0 = iu1, u1 = r.u1, v0 = r.v0, v1 = r.v1, color = r.color, cKey = r.cKey, uvOffU = r.uvOffU, uvOffV = r.uvOffV, tile = r.tile, pKey = r.pKey })
	end
	if iv0 - r.v0 > EPS then
		table.insert(out, { u0 = iu0, u1 = iu1, v0 = r.v0, v1 = iv0, color = r.color, cKey = r.cKey, uvOffU = r.uvOffU, uvOffV = r.uvOffV, tile = r.tile, pKey = r.pKey })
	end
	if r.v1 - iv1 > EPS then
		table.insert(out, { u0 = iu0, u1 = iu1, v0 = iv1, v1 = r.v1, color = r.color, cKey = r.cKey, uvOffU = r.uvOffU, uvOffV = r.uvOffV, tile = r.tile, pKey = r.pKey })
	end
end

local function subtractList(rects: { Rect2D }, bu0: number, bu1: number, bv0: number, bv1: number): { Rect2D }
	local out: { Rect2D } = {}
	for _, r in ipairs(rects) do
		subtractRect(r, bu0, bu1, bv0, bv1, out)
	end
	return out
end

local function mergeCoplanarRects(rects: { Rect2D }): { Rect2D }
	if #rects <= 1 then return rects end
	local buckets: { [string]: { Rect2D } } = {}
	for _, r in ipairs(rects) do
		local bk = r.cKey .. "|" .. r.pKey
		local b = buckets[bk]
		if not b then b = {}; buckets[bk] = b end
		table.insert(b, r)
	end

	local mergedAll: { Rect2D } = {}
	for _, list in pairs(buckets) do
		local changed = true
		while changed do
			changed = false
			local i = 1
			while i <= #list do
				local a = list[i]
				local j = i + 1
				while j <= #list do
					local b = list[j]
					local merged = false
					if math.abs(a.v0 - b.v0) <= EPS and math.abs(a.v1 - b.v1) <= EPS then
						if math.abs(a.u1 - b.u0) <= EPS then a.u1 = b.u1; merged = true
						elseif math.abs(b.u1 - a.u0) <= EPS then a.u0 = b.u0; merged = true end
					elseif math.abs(a.u0 - b.u0) <= EPS and math.abs(a.u1 - b.u1) <= EPS then
						if math.abs(a.v1 - b.v0) <= EPS then a.v1 = b.v1; merged = true
						elseif math.abs(b.v1 - a.v0) <= EPS then a.v0 = b.v0; merged = true end
					end
					if merged then table.remove(list, j); changed = true else j += 1 end
				end
				i += 1
			end
		end
		for _, r in ipairs(list) do table.insert(mergedAll, r) end
	end
	return mergedAll
end

--------------------------------------------------------------------------------
-- Mesh Builder
--------------------------------------------------------------------------------

type QuadEmit = { p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, normal: Vector3, color: Color3, uv0: Vector2, uv1: Vector2, uv2: Vector2, uv3: Vector2 }
type TriEmit = { p0: Vector3, p1: Vector3, p2: Vector3, normal: Vector3, color: Color3, uv0: Vector2, uv1: Vector2, uv2: Vector2 }

local function appendQuad(tris: { TriEmit }, q: QuadEmit)
	table.insert(tris, { p0 = q.p0, p1 = q.p1, p2 = q.p2, normal = q.normal, color = q.color, uv0 = q.uv0, uv1 = q.uv1, uv2 = q.uv2 })
	table.insert(tris, { p0 = q.p0, p1 = q.p2, p2 = q.p3, normal = q.normal, color = q.color, uv0 = q.uv0, uv1 = q.uv2, uv2 = q.uv3 })
end

local function buildMeshPartsFromTriangles(
	tris: { TriEmit },
	pivotCF: CFrame,
	groupMeta: any,
	opts: Options,
	baseName: string
): { MeshPart }
	if #tris == 0 then return {} end

	local limit = opts.ChunkTriangleLimit or 18000
	local parts: { MeshPart } = {}
	local totalChunks = math.ceil(#tris / limit)

	for chunkIdx = 1, totalChunks do
		local startI = (chunkIdx - 1) * limit + 1
		local endI = math.min(chunkIdx * limit, #tris)

		local minP = Vector3.new(math.huge, math.huge, math.huge)
		local maxP = Vector3.new(-math.huge, -math.huge, -math.huge)
		for i = startI, endI do
			local t = tris[i]
			for _, p in ipairs({ t.p0, t.p1, t.p2 }) do
				minP = Vector3.new(math.min(minP.X, p.X), math.min(minP.Y, p.Y), math.min(minP.Z, p.Z))
				maxP = Vector3.new(math.max(maxP.X, p.X), math.max(maxP.Y, p.Y), math.max(maxP.Z, p.Z))
			end
		end
		local center = (minP + maxP) * 0.5

		local em = AssetService:CreateEditableMesh()
		local vertCache: { [string]: number } = {}
		local normCache: { [string]: number } = {}
		local colorCache: { [string]: number } = {}
		local uvCache: { [string]: number } = {}

		local function getVert(p: Vector3): number
			local lp = p - center
			local k = string.format("%d_%d_%d", roundKey(lp.X, 10000), roundKey(lp.Y, 10000), roundKey(lp.Z, 10000))
			local id = vertCache[k]
			if not id then id = em:AddVertex(lp); vertCache[k] = id end
			return id
		end
		local function getNorm(n: Vector3): number
			local k = string.format("%d_%d_%d", roundKey(n.X, 1000), roundKey(n.Y, 1000), roundKey(n.Z, 1000))
			local id = normCache[k]
			if not id then id = em:AddNormal(n); normCache[k] = id end
			return id
		end
		local function getColor(c: Color3): number
			local k = colorKey(c)
			local id = colorCache[k]
			if not id then id = em:AddColor(c, 1); colorCache[k] = id end
			return id
		end
		local function getUV(uv: Vector2): number
			local k = string.format("%d_%d", roundKey(uv.X, 10000), roundKey(uv.Y, 10000))
			local id = uvCache[k]
			if not id then id = em:AddUV(uv); uvCache[k] = id end
			return id
		end

		for i = startI, endI do
			local t = tris[i]
			local p0, p1, p2 = t.p0, t.p1, t.p2
			local uv0, uv1, uv2 = t.uv0, t.uv1, t.uv2
			local n = t.normal.Unit
			if (p1 - p0):Cross(p2 - p0):Dot(n) < 0 then
				p1, p2 = p2, p1
				uv1, uv2 = uv2, uv1
			end
			local v0, v1, v2 = getVert(p0), getVert(p1), getVert(p2)
			if v0 ~= v1 and v1 ~= v2 and v2 ~= v0 then
				local fid = em:AddTriangle(v0, v1, v2)
				local nid = getNorm(n)
				local cid = getColor(t.color)
				em:SetFaceNormals(fid, { nid, nid, nid })
				em:SetFaceColors(fid, { cid, cid, cid })
				em:SetFaceUVs(fid, { getUV(uv0), getUV(uv1), getUV(uv2) })
			end
		end

		local meshContent: Content = Content.fromObject(em)
		if opts.PublishAssets then
			local prefix = opts.AssetNamePrefix or "OptMesh_"
			local assetName = string.sub(prefix .. baseName .. (if totalChunks > 1 then ("_" .. chunkIdx) else ""), 1, 50)
			local okPub, pubContent = pcall(function()
				return AssetService:CreatePlatformContentAsync(em, Enum.AssetType.Mesh, {
					Name = assetName,
				})
			end)
			if okPub and pubContent then
				meshContent = pubContent
			else
				warn("[MeshOptimizer] PublishAssets failed for " .. baseName .. ": " .. tostring(pubContent))
			end
		end

		local mp = AssetService:CreateMeshPartAsync(meshContent, {
			CollisionFidelity = if groupMeta.canCollide
				then Enum.CollisionFidelity.PreciseConvexDecomposition
				else Enum.CollisionFidelity.Box,
		})
		mp.Name = baseName .. (if totalChunks > 1 then ("_" .. chunkIdx) else "")
		mp.Anchored = true
		mp.RenderFidelity = opts.RenderFidelity or Enum.RenderFidelity.Precise
		mp.Color = Color3.new(1, 1, 1)
		mp.Material = groupMeta.material
		mp.MaterialVariant = groupMeta.materialVariant or ""
		mp.Transparency = groupMeta.transparency
		mp.Reflectance = groupMeta.reflectance
		mp.CastShadow = groupMeta.castShadow
		mp.CanCollide = groupMeta.canCollide
		mp.CanTouch = groupMeta.canTouch
		mp.CanQuery = groupMeta.canQuery
		if groupMeta.collisionGroup and groupMeta.collisionGroup ~= "" then
			pcall(function() mp.CollisionGroup = groupMeta.collisionGroup end)
		end
		mp.CFrame = pivotCF * CFrame.new(center)

		-- Attach SurfaceAppearance with real RNM-blended normal + calibrated Plastic roughness
		-- ColorMap uses dark-only diffuse.dds AO with AlphaMode.Overlay so EditableMesh vertex colors stay 100% pure!
		if groupMeta.surfacePreset and groupMeta.surfacePreset ~= "" then
			local preset = SURFACE_PRESETS[groupMeta.surfacePreset]
			if preset then
				local sa = Instance.new("SurfaceAppearance")
				sa.Name = "Surface_" .. groupMeta.surfacePreset
				sa.NormalMap = preset.normalMap
				sa.RoughnessMap = preset.roughnessMap
				if preset.colorMap and preset.colorMap ~= "" then
					sa.ColorMap = preset.colorMap
					sa.AlphaMode = Enum.AlphaMode.Overlay
				end
				sa.Parent = mp
				mp:SetAttribute("SurfacePreset", groupMeta.surfacePreset)
			end
		end

		table.insert(parts, mp)
	end

	return parts
end

--------------------------------------------------------------------------------
-- Primitive Triangulators
--------------------------------------------------------------------------------

local function emitOrientedBlockTris(tris: { TriEmit }, localCF: CFrame, size: Vector3, part: BasePart, fd: any, tile: number)
	local half = size * 0.5
	local nLocal, uLocal, vLocal = fd.normal, fd.uAxis, fd.vAxis
	local uHalf, vHalf, nDist = math.abs(uLocal:Dot(half)), math.abs(vLocal:Dot(half)), math.abs(nLocal:Dot(half))
	local fc = nLocal * nDist
	local p0 = localCF:PointToWorldSpace(fc - uLocal * uHalf - vLocal * vHalf)
	local p1 = localCF:PointToWorldSpace(fc + uLocal * uHalf - vLocal * vHalf)
	local p2 = localCF:PointToWorldSpace(fc + uLocal * uHalf + vLocal * vHalf)
	local p3 = localCF:PointToWorldSpace(fc - uLocal * uHalf + vLocal * vHalf)
	local nW = localCF:VectorToWorldSpace(nLocal).Unit
	local uLen, vLen = (uHalf * 2) / tile, (vHalf * 2) / tile
	appendQuad(tris, {
		p0 = p0, p1 = p1, p2 = p2, p3 = p3, normal = nW, color = part.Color,
		uv0 = Vector2.new(0, 0), uv1 = Vector2.new(uLen, 0), uv2 = Vector2.new(uLen, vLen), uv3 = Vector2.new(0, vLen),
	})
end

local function emitWedgeTris(tris: { TriEmit }, localCF: CFrame, size: Vector3, color: Color3)
	local hx, hy, hz = size.X * 0.5, size.Y * 0.5, size.Z * 0.5
	local function wp(x: number, y: number, z: number): Vector3 return localCF:PointToWorldSpace(Vector3.new(x, y, z)) end
	local function addTri(a: Vector3, b: Vector3, c: Vector3)
		local n = (b - a):Cross(c - a)
		if n.Magnitude < 1e-6 then return end
		table.insert(tris, { p0 = a, p1 = b, p2 = c, normal = n.Unit, color = color, uv0 = Vector2.zero, uv1 = Vector2.xAxis, uv2 = Vector2.yAxis })
	end
	local bfl, bfr, bbl, bbr, tbl, tbr = wp(-hx,-hy,-hz), wp(hx,-hy,-hz), wp(-hx,-hy,hz), wp(hx,-hy,hz), wp(-hx,hy,hz), wp(hx,hy,hz)
	addTri(bfl, bbl, bbr); addTri(bfl, bbr, bfr); addTri(bbl, tbl, tbr); addTri(bbl, tbr, bbr)
	addTri(bfl, bfr, tbr); addTri(bfl, tbr, tbl); addTri(bfl, tbl, bbl); addTri(bfr, bbr, tbr)
end

local function emitCornerWedgeTris(tris: { TriEmit }, localCF: CFrame, size: Vector3, color: Color3)
	local hx, hy, hz = size.X * 0.5, size.Y * 0.5, size.Z * 0.5
	local function wp(x: number, y: number, z: number): Vector3 return localCF:PointToWorldSpace(Vector3.new(x, y, z)) end
	local function addTri(a: Vector3, b: Vector3, c: Vector3)
		local n = (b - a):Cross(c - a)
		if n.Magnitude < 1e-6 then return end
		table.insert(tris, { p0 = a, p1 = b, p2 = c, normal = n.Unit, color = color, uv0 = Vector2.zero, uv1 = Vector2.xAxis, uv2 = Vector2.yAxis })
	end
	local bfl, bfr, bbl, bbr, top = wp(-hx,-hy,-hz), wp(hx,-hy,-hz), wp(-hx,-hy,hz), wp(hx,-hy,hz), wp(hx,hy,-hz)
	addTri(bfl, bbl, bbr); addTri(bfl, bbr, bfr); addTri(bfr, bbr, top); addTri(bfl, top, bfr); addTri(bfl, bbl, top); addTri(bbl, bbr, top)
end

local function emitCylinderTris(tris: { TriEmit }, localCF: CFrame, size: Vector3, color: Color3, segments: number?)
	local segs = segments or 16
	local hx, r = size.X * 0.5, math.min(size.Y, size.Z) * 0.5
	for i = 0, segs - 1 do
		local a0, a1 = (i / segs) * math.pi * 2, ((i + 1) / segs) * math.pi * 2
		local y0, z0, y1, z1 = math.cos(a0) * r, math.sin(a0) * r, math.cos(a1) * r, math.sin(a1) * r
		local p0, p1 = localCF:PointToWorldSpace(Vector3.new(-hx, y0, z0)), localCF:PointToWorldSpace(Vector3.new(hx, y0, z0))
		local p2, p3 = localCF:PointToWorldSpace(Vector3.new(hx, y1, z1)), localCF:PointToWorldSpace(Vector3.new(-hx, y1, z1))
		local cL, cR = localCF:PointToWorldSpace(Vector3.new(-hx, 0, 0)), localCF:PointToWorldSpace(Vector3.new(hx, 0, 0))
		local nSide = localCF:VectorToWorldSpace(Vector3.new(0, (y0 + y1) * 0.5, (z0 + z1) * 0.5)).Unit
		local nL, nR = localCF:VectorToWorldSpace(Vector3.new(-1, 0, 0)).Unit, localCF:VectorToWorldSpace(Vector3.new(1, 0, 0)).Unit
		appendQuad(tris, { p0 = p0, p1 = p1, p2 = p2, p3 = p3, normal = nSide, color = color, uv0 = Vector2.new(0, i/segs), uv1 = Vector2.new(size.X, i/segs), uv2 = Vector2.new(size.X, (i+1)/segs), uv3 = Vector2.new(0, (i+1)/segs) })
		table.insert(tris, { p0 = cL, p1 = p3, p2 = p0, normal = nL, color = color, uv0 = Vector2.new(0.5, 0.5), uv1 = Vector2.zero, uv2 = Vector2.xAxis })
		table.insert(tris, { p0 = cR, p1 = p1, p2 = p2, normal = nR, color = color, uv0 = Vector2.new(0.5, 0.5), uv1 = Vector2.zero, uv2 = Vector2.xAxis })
	end
end

local function emitBallTris(tris: { TriEmit }, localCF: CFrame, size: Vector3, color: Color3, latSegs: number?, lonSegs: number?)
	local lats, lons = latSegs or 10, lonSegs or 14
	local rx, ry, rz = size.X * 0.5, size.Y * 0.5, size.Z * 0.5
	local function sp(theta: number, phi: number): (Vector3, Vector3)
		local st = math.sin(theta)
		local p = Vector3.new(rx * st * math.cos(phi), ry * math.cos(theta), rz * st * math.sin(phi))
		local n = Vector3.new(st * math.cos(phi) / rx, math.cos(theta) / ry, st * math.sin(phi) / rz).Unit
		return localCF:PointToWorldSpace(p), localCF:VectorToWorldSpace(n).Unit
	end
	for i = 0, lats - 1 do
		local t0, t1 = (i / lats) * math.pi, ((i + 1) / lats) * math.pi
		for j = 0, lons - 1 do
			local f0, f1 = (j / lons) * math.pi * 2, ((j + 1) / lons) * math.pi * 2
			local p00, n00 = sp(t0, f0)
			local p01, p10, p11 = sp(t0, f1), sp(t1, f0), sp(t1, f1)
			if i > 0 then table.insert(tris, { p0 = p00, p1 = p10, p2 = p11, normal = n00, color = color, uv0 = Vector2.zero, uv1 = Vector2.xAxis, uv2 = Vector2.one }) end
			if i < lats - 1 then table.insert(tris, { p0 = p00, p1 = p11, p2 = p01, normal = n00, color = color, uv0 = Vector2.zero, uv1 = Vector2.one, uv2 = Vector2.yAxis }) end
		end
	end
end

--------------------------------------------------------------------------------
-- Main Optimizer
--------------------------------------------------------------------------------

local function buildGroupKey(part: BasePart, mat: Enum.Material, mvName: string, presetName: string, opts: Options): (string, any)
	local tr = math.floor(part.Transparency * 1000 + 0.5) / 1000
	local rf = math.floor(part.Reflectance * 1000 + 0.5) / 1000
	local cs = part.CastShadow
	local cc, ct, cq, cg = false, false, false, ""
	if opts.PreserveCollision ~= false then
		cc, ct, cq, cg = part.CanCollide, part.CanTouch, part.CanQuery, part.CollisionGroup or ""
	end
	local key = string.format("%s|%s|%s|%.3f|%.3f|%s|%s|%s|%s|%s", mat.Name, mvName, presetName, tr, rf, tostring(cs), tostring(cc), tostring(ct), tostring(cq), cg)
	local meta = {
		material = mat, materialVariant = mvName, surfacePreset = presetName,
		transparency = tr, reflectance = rf, castShadow = cs,
		canCollide = cc, canTouch = ct, canQuery = cq, collisionGroup = cg,
	}
	return key, meta
end

function MeshOptimizer.OptimizeModel(sourceModel: Instance, userOptions: Options?): (Model, Stats)
	local t0 = os.clock()
	local opts: Options = table.clone(DEFAULT_OPTIONS)
	if userOptions then
		for k, v in pairs(userOptions) do (opts :: any)[k] = v end
	end

	local preserveTex = opts.PreserveTexturedParts ~= false
	local targetModel: Model = if opts.CloneOnly then (sourceModel:Clone() :: Model) else (sourceModel :: Model)
	local pivotCF: CFrame = if sourceModel:IsA("Model") then sourceModel:GetPivot() elseif sourceModel:IsA("BasePart") then sourceModel.CFrame else CFrame.new()

	local allParts: { BasePart } = {}
	for _, d in ipairs(targetModel:GetDescendants()) do
		if d:IsA("BasePart") then table.insert(allParts, d) end
	end

	local stats: Stats = {
		OriginalParts = #allParts, ConvertedParts = 0, PreservedParts = 0, SkippedInvisibleParts = 0,
		OriginalTriangles = 0, RawFaces = 0, FacesAfterCulling = 0, MergedQuads = 0,
		FinalMeshParts = 0, FinalTriangles = 0, TriangleReductionPct = 0, PartReductionPct = 0, ElapsedSeconds = 0,
	}

	type AlignedBlock = { part: BasePart, minX: number, maxX: number, minY: number, maxY: number, minZ: number, maxZ: number, opaque: boolean }
	local alignedBlocks: { AlignedBlock } = {}
	local opaqueOccluders: { AlignedBlock } = {}
	local extraPrimitives: { { part: BasePart, localCF: CFrame } } = {}
	local partsToDestroy: { BasePart } = {}
	local nonGeomContainers: { Instance } = {}

	for _, p in ipairs(allParts) do
		local isPrimary = targetModel:IsA("Model") and targetModel.PrimaryPart == p
		if p.Transparency >= 0.999 then stats.SkippedInvisibleParts += 1; continue end
		if not isPartSimplePrimitive(p) or hasUnsupportedVisualChildren(p, preserveTex) then stats.PreservedParts += 1; continue end

		local localCF = pivotCF:ToObjectSpace(p.CFrame)
		if isPartBlock(p) and (isRotationAligned(localCF) or isRotationOrthogonal90(localCF)) then
			local pos = localCF.Position
			local hx, hy, hz = p.Size.X * 0.5, p.Size.Y * 0.5, p.Size.Z * 0.5
			local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = localCF:GetComponents()
			local ex = math.abs(r00) * hx + math.abs(r01) * hy + math.abs(r02) * hz
			local ey = math.abs(r10) * hx + math.abs(r11) * hy + math.abs(r12) * hz
			local ez = math.abs(r20) * hx + math.abs(r21) * hy + math.abs(r22) * hz
			local ab: AlignedBlock = {
				part = p, minX = pos.X - ex, maxX = pos.X + ex,
				minY = pos.Y - ey, maxY = pos.Y + ey, minZ = pos.Z - ez, maxZ = pos.Z + ez,
				opaque = (p.Transparency <= 0.001),
			}
			table.insert(alignedBlocks, ab)
			if ab.opaque then table.insert(opaqueOccluders, ab) end
		else
			table.insert(extraPrimitives, { part = p, localCF = localCF })
		end

		stats.ConvertedParts += 1
		stats.OriginalTriangles += if isPartBlock(p) then 12 else 24

		if hasNonGeomChildren(p) then
			local anchor = Instance.new("Part")
			anchor.Name = p.Name .. "_FXAnchor"; anchor.Size = Vector3.new(0.05, 0.05, 0.05)
			anchor.Transparency = 1; anchor.Anchored = true; anchor.CanCollide = false
			anchor.CanTouch = false; anchor.CanQuery = false; anchor.CastShadow = false
			anchor.CFrame = p.CFrame
			for _, c in ipairs(p:GetChildren()) do
				if NON_GEOM_CLASSES[c.ClassName] then c.Parent = anchor end
			end
			table.insert(nonGeomContainers, anchor)
		end

		if not isPrimary then table.insert(partsToDestroy, p) end
	end

	local groupTris: { [string]: { TriEmit } } = {}
	local groupMetas: { [string]: any } = {}
	local function ensureGroup(part: BasePart, mat: Enum.Material, mvName: string, presetName: string): { TriEmit }
		local gk, meta = buildGroupKey(part, mat, mvName, presetName, opts)
		local list = groupTris[gk]
		if not list then list = {}; groupTris[gk] = list; groupMetas[gk] = meta end
		return list
	end

	local function getWorldFaceSurface(ab: AlignedBlock, localNormal: Vector3): Enum.SurfaceType
		local localCF = pivotCF:ToObjectSpace(ab.part.CFrame)
		local objN = localCF:VectorToObjectSpace(localNormal)
		local ax, ay, az = math.abs(objN.X), math.abs(objN.Y), math.abs(objN.Z)
		local p: any = ab.part
		if ax >= ay and ax >= az then return if objN.X > 0 then p.RightSurface else p.LeftSurface
		elseif ay >= ax and ay >= az then return if objN.Y > 0 then p.TopSurface else p.BottomSurface
		else return if objN.Z > 0 then p.BackSurface else p.FrontSurface end
	end

	local function getBoundsForAxis(b: AlignedBlock, axis: string): (number, number)
		if axis == "X" then return b.minX, b.maxX elseif axis == "Y" then return b.minY, b.maxY else return b.minZ, b.maxZ end
	end

	type PlaneBucket = { groupKey: string, meta: any, fd: any, planeCoord: number, rects: { Rect2D } }
	local planeBuckets: { [string]: PlaneBucket } = {}
	local coplanarOpaqueByPlane: { [string]: { Rect2D } } = {}

	for _, ab in ipairs(alignedBlocks) do
		for _, fd in ipairs(FACE_DEFS) do
			stats.RawFaces += 1
			local rawST = getWorldFaceSurface(ab, fd.normal)
			local mat, mvName, presetName = resolveAppearance(ab.part, rawST, opts)
			local pMin, pMax = getBoundsForAxis(ab, fd.planeAxis)
			local planeVal = if fd.sign > 0 then pMax else pMin

			local ua0, ua1 = getBoundsForAxis(ab, fd.uComp)
			local va0, va1 = getBoundsForAxis(ab, fd.vComp)
			local u0, u1 = math.min(ua0 * fd.uSign, ua1 * fd.uSign), math.max(ua0 * fd.uSign, ua1 * fd.uSign)
			local v0, v1 = math.min(va0 * fd.vSign, va1 * fd.vSign), math.max(va0 * fd.vSign, va1 * fd.vSign)

			-- Exact native Roblox Part stud UV alignment: starts at (0, 0) on the face's min corner!
			local preset = if presetName ~= "" then SURFACE_PRESETS[presetName] else nil
			local tile = if preset then preset.studsPerTile else 1
			local uvOffU, uvOffV = -u0, -v0
			local pKey = if not preset
				then "S"
				else string.format("%d_%d", math.floor(modN(uvOffU, tile) * 200 + 0.5), math.floor(modN(uvOffV, tile) * 200 + 0.5))

			local originalRect: Rect2D = {
				u0 = u0, u1 = u1, v0 = v0, v1 = v1,
				color = ab.part.Color, cKey = colorKey(ab.part.Color),
				uvOffU = uvOffU, uvOffV = uvOffV, tile = tile, pKey = pKey,
			}
			local rects: { Rect2D } = { originalRect }

			-- Non-regressive hidden-face occlusion culling
			if ab.opaque then
				for _, occ in ipairs(opaqueOccluders) do
					if occ ~= ab then
						local oMin, oMax = getBoundsForAxis(occ, fd.planeAxis)
						local coversFront = if fd.sign > 0
							then (oMin <= planeVal + EPS and oMax > planeVal + EPS)
							else (oMax >= planeVal - EPS and oMin < planeVal - EPS)
						if coversFront then
							local oa0, oa1 = getBoundsForAxis(occ, fd.uComp)
							local ob0, ob1 = getBoundsForAxis(occ, fd.vComp)
							local bu0, bu1 = math.min(oa0 * fd.uSign, oa1 * fd.uSign), math.max(oa0 * fd.uSign, oa1 * fd.uSign)
							local bv0, bv1 = math.min(ob0 * fd.vSign, ob1 * fd.vSign), math.max(ob0 * fd.vSign, ob1 * fd.vSign)
							rects = subtractList(rects, bu0, bu1, bv0, bv1)
							if #rects == 0 then break end
						end
					end
				end
				if #rects > 1 then rects = { originalRect } end
			end

			-- Flush coplanar duplicate elimination (prevents Z-fighting)
			if #rects > 0 and ab.opaque then
				local geomPlaneKey = string.format("%s|%d|%d", fd.planeAxis, fd.sign, roundKey(planeVal, 1000))
				local prev = coplanarOpaqueByPlane[geomPlaneKey]
				if prev then
					for _, pr in ipairs(prev) do
						rects = subtractList(rects, pr.u0, pr.u1, pr.v0, pr.v1)
						if #rects == 0 then break end
					end
				else
					prev = {}
					coplanarOpaqueByPlane[geomPlaneKey] = prev
				end
				if #rects > 0 then
					for _, nr in ipairs(rects) do table.insert(prev, nr) end
				end
			end

			if #rects > 0 then
				local gk, meta = buildGroupKey(ab.part, mat, mvName, presetName, opts)
				local pk = string.format("%s|%s|%d|%d", gk, fd.planeAxis, fd.sign, roundKey(planeVal, 1000))
				local bucket = planeBuckets[pk]
				if not bucket then
					bucket = { groupKey = gk, meta = meta, fd = fd, planeCoord = planeVal, rects = {} }
					planeBuckets[pk] = bucket
				end
				for _, nr in ipairs(rects) do
					stats.FacesAfterCulling += 1
					table.insert(bucket.rects, nr)
				end
			end
		end
	end

	for _, bucket in pairs(planeBuckets) do
		local merged = mergeCoplanarRects(bucket.rects)
		local list = groupTris[bucket.groupKey]
		if not list then list = {}; groupTris[bucket.groupKey] = list; groupMetas[bucket.groupKey] = bucket.meta end
		local fd, pVal = bucket.fd, bucket.planeCoord
		for _, r in ipairs(merged) do
			stats.MergedQuads += 1
			local p0 = makeVecFromPlaneUV(fd.planeAxis, pVal, fd.uComp, fd.uSign, r.u0, fd.vComp, fd.vSign, r.v0)
			local p1 = makeVecFromPlaneUV(fd.planeAxis, pVal, fd.uComp, fd.uSign, r.u1, fd.vComp, fd.vSign, r.v0)
			local p2 = makeVecFromPlaneUV(fd.planeAxis, pVal, fd.uComp, fd.uSign, r.u1, fd.vComp, fd.vSign, r.v1)
			local p3 = makeVecFromPlaneUV(fd.planeAxis, pVal, fd.uComp, fd.uSign, r.u0, fd.vComp, fd.vSign, r.v1)
			local t = r.tile
			appendQuad(list, {
				p0 = p0, p1 = p1, p2 = p2, p3 = p3, normal = fd.normal, color = r.color,
				uv0 = Vector2.new((r.u0 + r.uvOffU) / t, (r.v0 + r.uvOffV) / t),
				uv1 = Vector2.new((r.u1 + r.uvOffU) / t, (r.v0 + r.uvOffV) / t),
				uv2 = Vector2.new((r.u1 + r.uvOffU) / t, (r.v1 + r.uvOffV) / t),
				uv3 = Vector2.new((r.u0 + r.uvOffU) / t, (r.v1 + r.uvOffV) / t),
			})
		end
	end

	for _, ep in ipairs(extraPrimitives) do
		local p = ep.part
		if isPartBlock(p) then
			for _, fd in ipairs(FACE_DEFS) do
				local rawST = (p :: any)[fd.prop] :: Enum.SurfaceType
				local mat, mvName, presetName = resolveAppearance(p, rawST, opts)
				local tile = if presetName ~= "" then SURFACE_PRESETS[presetName].studsPerTile else 1
				emitOrientedBlockTris(ensureGroup(p, mat, mvName, presetName), ep.localCF, p.Size, p, fd, tile)
			end
		elseif p:IsA("Part") and p.Shape == Enum.PartType.Wedge then
			local mat, mvName, presetName = resolveAppearance(p, p.TopSurface, opts)
			emitWedgeTris(ensureGroup(p, mat, mvName, presetName), ep.localCF, p.Size, p.Color)
		elseif p:IsA("Part") and p.Shape == Enum.PartType.CornerWedge then
			local mat, mvName, presetName = resolveAppearance(p, p.TopSurface, opts)
			emitCornerWedgeTris(ensureGroup(p, mat, mvName, presetName), ep.localCF, p.Size, p.Color)
		elseif p:IsA("Part") and p.Shape == Enum.PartType.Cylinder then
			local mat, mvName, presetName = resolveAppearance(p, p.TopSurface, opts)
			emitCylinderTris(ensureGroup(p, mat, mvName, presetName), ep.localCF, p.Size, p.Color)
		elseif p:IsA("Part") and p.Shape == Enum.PartType.Ball then
			local mat, mvName, presetName = resolveAppearance(p, p.TopSurface, opts)
			emitBallTris(ensureGroup(p, mat, mvName, presetName), ep.localCF, p.Size, p.Color)
		end
	end

	for _, p in ipairs(partsToDestroy) do p:Destroy() end

	-- Neutralize a converted PrimaryPart so it stays as an invisible pivot anchor without Z-fighting
	if targetModel:IsA("Model") and targetModel.PrimaryPart then
		local prim = targetModel.PrimaryPart
		for _, ab in ipairs(alignedBlocks) do
			if ab.part == prim then
				prim.Transparency = 1
				prim.CanCollide = false
				prim.CanTouch = false
				prim.CanQuery = false
				prim.CastShadow = false
				break
			end
		end
		for _, ep in ipairs(extraPrimitives) do
			if ep.part == prim then
				prim.Transparency = 1
				prim.CanCollide = false
				prim.CanTouch = false
				prim.CanQuery = false
				prim.CastShadow = false
				break
			end
		end
	end

	for gk, tris in pairs(groupTris) do
		if #tris > 0 then
			local meta = groupMetas[gk]
			local suffix = if meta.surfacePreset ~= "" then ("_" .. meta.surfacePreset) elseif meta.materialVariant ~= "" then ("_" .. meta.materialVariant) else ""
			local friendlyName = string.format("%s_%s%s", targetModel.Name, meta.material.Name, suffix)
			if meta.transparency > 0 then friendlyName ..= string.format("_T%d", math.floor(meta.transparency * 100 + 0.5)) end
			local mps = buildMeshPartsFromTriangles(tris, pivotCF, meta, opts, friendlyName)
			for _, mp in ipairs(mps) do mp.Parent = targetModel; stats.FinalMeshParts += 1 end
			stats.FinalTriangles += #tris
		end
	end

	for _, anchor in ipairs(nonGeomContainers) do anchor.Parent = targetModel end
	if targetModel:IsA("Model") then targetModel.WorldPivot = pivotCF end

	if stats.OriginalTriangles > 0 then stats.TriangleReductionPct = math.floor((1 - stats.FinalTriangles / stats.OriginalTriangles) * 1000 + 0.5) / 10 end
	if stats.ConvertedParts > 0 then stats.PartReductionPct = math.floor((1 - stats.FinalMeshParts / stats.ConvertedParts) * 1000 + 0.5) / 10 end
	stats.ElapsedSeconds = math.floor((os.clock() - t0) * 1000 + 0.5) / 1000

	return targetModel, stats
end

-- Swap surface preset on any already-optimized model(s) (e.g. "Studs" -> "Universal"!)
function MeshOptimizer.SwapSurface(root: Instance, newPresetName: string): number
	local preset = SURFACE_PRESETS[newPresetName]
	if not preset then
		warn("[MeshOptimizer] Unknown SurfacePreset: " .. tostring(newPresetName))
		return 0
	end
	local count = 0
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("MeshPart") and d:GetAttribute("SurfacePreset") then
			local sa = d:FindFirstChildOfClass("SurfaceAppearance")
			if not sa then
				sa = Instance.new("SurfaceAppearance")
				sa.Parent = d
			end
			sa.Name = "Surface_" .. newPresetName
			sa.NormalMap = preset.normalMap
			sa.RoughnessMap = preset.roughnessMap
			if preset.colorMap and preset.colorMap ~= "" then
				sa.ColorMap = preset.colorMap
				sa.AlphaMode = Enum.AlphaMode.Overlay
			else
				sa.ColorMap = ""
				sa.AlphaMode = Enum.AlphaMode.Overlay
			end
			d:SetAttribute("SurfacePreset", newPresetName)
			count += 1
		end
	end
	return count
end

function MeshOptimizer.OptimizeBatch(models: { Instance }, userOptions: Options?): ({ Model }, { Stats })
	local outModels: { Model } = {}
	local outStats: { Stats } = {}
	local lastYield = os.clock()
	local maxYield = (userOptions and userOptions.MaxBatchYieldSeconds) or DEFAULT_OPTIONS.MaxBatchYieldSeconds or 0.02
	for _, m in ipairs(models) do
		local res, st = MeshOptimizer.OptimizeModel(m, userOptions)
		table.insert(outModels, res)
		table.insert(outStats, st)
		if os.clock() - lastYield >= maxYield then task.wait(); lastYield = os.clock() end
	end
	return outModels, outStats
end

return MeshOptimizer
