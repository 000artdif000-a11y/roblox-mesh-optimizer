--!strict
--[[
	PluginMain.server.luau
	Roblox Studio Plugin wrapper for MeshOptimizer.
]]

local ChangeHistoryService = game:GetService("ChangeHistoryService")
local CollectionService = game:GetService("CollectionService")
local Selection = game:GetService("Selection")
local ServerStorage = game:GetService("ServerStorage")

local MeshOptimizer = require(script.Parent:WaitForChild("MeshOptimizer"))

local TOOLBAR_NAME = "MeshOptimizer"
local WIDGET_ID = "MeshOptimizer_DockWidget_v1"

local toolbar = plugin:CreateToolbar(TOOLBAR_NAME)
local toggleBtn = toolbar:CreateButton(
	"MeshOptimizerToggle",
	"Open MeshOptimizer (Part-to-Mesh converter)",
	"rbxassetid://126741526915207"
)
toggleBtn.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Right,
	false,
	false,
	300,
	510,
	260,
	420
)
local widget = plugin:CreateDockWidgetPluginGui(WIDGET_ID, widgetInfo)
widget.Title = "MeshOptimizer"
widget.Name = "MeshOptimizerWidget"
widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

--------------------------------------------------------------------------------
-- Studio Theme Colors
--------------------------------------------------------------------------------
local function getPalette()
	local ok, theme = pcall(function() return settings().Studio.Theme end)
	local function col(item: Enum.StudioStyleGuideColor, mod: Enum.StudioStyleGuideModifier?, fallback: Color3): Color3
		if ok and theme then
			local okC, c = pcall(function() return theme:GetColor(item, mod or Enum.StudioStyleGuideModifier.Default) end)
			if okC and c then return c end
		end
		return fallback
	end
	return {
		bg = col(Enum.StudioStyleGuideColor.MainBackground, nil, Color3.fromRGB(46, 46, 46)),
		panel = col(Enum.StudioStyleGuideColor.ScrollBarBackground, nil, Color3.fromRGB(37, 37, 37)),
		border = col(Enum.StudioStyleGuideColor.Border, nil, Color3.fromRGB(64, 64, 64)),
		text = col(Enum.StudioStyleGuideColor.MainText, nil, Color3.fromRGB(224, 224, 224)),
		sub = col(Enum.StudioStyleGuideColor.DimmedText, nil, Color3.fromRGB(160, 160, 160)),
		btn = col(Enum.StudioStyleGuideColor.Button, nil, Color3.fromRGB(60, 60, 60)),
		btnPrimary = col(Enum.StudioStyleGuideColor.DialogMainButton, nil, Color3.fromRGB(0, 118, 214)),
		btnPrimaryText = col(Enum.StudioStyleGuideColor.DialogMainButtonText, nil, Color3.new(1, 1, 1)),
		input = col(Enum.StudioStyleGuideColor.InputFieldBackground, nil, Color3.fromRGB(30, 30, 30)),
		ok = Color3.fromRGB(76, 186, 112),
		warn = Color3.fromRGB(235, 174, 72),
		err = Color3.fromRGB(228, 92, 92),
	}
end

local P = getPalette()

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------
local state = {
	FolderMode = false,
	CloneOnly = true,
	PublishAssets = true,
	PreciseFidelity = true,
	ShareTemplates = true,
	PreserveCollision = true,
	PreserveTextured = true,
	SurfacePreset = "Auto", -- "Auto" | "Studs" | "Universal" | "Inlet" | "Weld" | "Glue"
}

local isRunning = false
local cancelRequested = false

--------------------------------------------------------------------------------
-- UI Builder
--------------------------------------------------------------------------------
local root = Instance.new("ScrollingFrame")
root.Size = UDim2.fromScale(1, 1)
root.CanvasSize = UDim2.new(0, 0, 0, 0)
root.AutomaticCanvasSize = Enum.AutomaticSize.Y
root.ScrollBarThickness = 6
root.BackgroundColor3 = P.bg
root.BorderSizePixel = 0
root.Parent = widget

local pad = Instance.new("UIPadding")
pad.PaddingTop = UDim.new(0, 10)
pad.PaddingBottom = UDim.new(0, 12)
pad.PaddingLeft = UDim.new(0, 10)
pad.PaddingRight = UDim.new(0, 10)
pad.Parent = root

local layout = Instance.new("UIListLayout")
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Padding = UDim.new(0, 8)
layout.Parent = root

local order = 0
local function nextOrder(): number
	order += 1
	return order
end

local function makeLabel(text: string, size: number, color: Color3, bold: boolean?): TextLabel
	local lbl = Instance.new("TextLabel")
	lbl.LayoutOrder = nextOrder()
	lbl.Size = UDim2.new(1, 0, 0, size + 6)
	lbl.BackgroundTransparency = 1
	lbl.Text = text
	lbl.TextColor3 = color
	lbl.TextSize = size
	lbl.Font = if bold then Enum.Font.SourceSansBold else Enum.Font.SourceSans
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.TextWrapped = true
	lbl.Parent = root
	return lbl
end

local function makeSection(title: string): Frame
	local box = Instance.new("Frame")
	box.LayoutOrder = nextOrder()
	box.Size = UDim2.new(1, 0, 0, 0)
	box.AutomaticSize = Enum.AutomaticSize.Y
	box.BackgroundColor3 = P.panel
	box.BorderSizePixel = 0
	box.Parent = root

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 5)
	corner.Parent = box

	local stroke = Instance.new("UIStroke")
	stroke.Color = P.border
	stroke.Thickness = 1
	stroke.Parent = box

	local bp = Instance.new("UIPadding")
	bp.PaddingTop = UDim.new(0, 8)
	bp.PaddingBottom = UDim.new(0, 8)
	bp.PaddingLeft = UDim.new(0, 8)
	bp.PaddingRight = UDim.new(0, 8)
	bp.Parent = box

	local bl = Instance.new("UIListLayout")
	bl.SortOrder = Enum.SortOrder.LayoutOrder
	bl.Padding = UDim.new(0, 5)
	bl.Parent = box

	local hdr = Instance.new("TextLabel")
	hdr.LayoutOrder = 0
	hdr.Size = UDim2.new(1, 0, 0, 16)
	hdr.BackgroundTransparency = 1
	hdr.Text = string.upper(title)
	hdr.TextColor3 = P.sub
	hdr.TextSize = 11
	hdr.Font = Enum.Font.SourceSansBold
	hdr.TextXAlignment = Enum.TextXAlignment.Left
	hdr.Parent = box

	return box
end

local function makeToggle(parent: Instance, idx: number, labelText: string, key: string)
	local row = Instance.new("TextButton")
	row.LayoutOrder = idx
	row.Size = UDim2.new(1, 0, 0, 22)
	row.BackgroundTransparency = 1
	row.Text = ""
	row.AutoButtonColor = false
	row.Parent = parent

	local chk = Instance.new("Frame")
	chk.Size = UDim2.fromOffset(14, 14)
	chk.Position = UDim2.new(0, 0, 0.5, -7)
	chk.BackgroundColor3 = P.input
	chk.BorderSizePixel = 0
	chk.Parent = row

	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 3)
	cc.Parent = chk

	local cs = Instance.new("UIStroke")
	cs.Color = P.border
	cs.Thickness = 1
	cs.Parent = chk

	local mark = Instance.new("Frame")
	mark.Size = UDim2.fromOffset(8, 8)
	mark.Position = UDim2.fromOffset(3, 3)
	mark.BackgroundColor3 = P.btnPrimary
	mark.BorderSizePixel = 0
	mark.Visible = (state :: any)[key]
	mark.Parent = chk

	local mc = Instance.new("UICorner")
	mc.CornerRadius = UDim.new(0, 2)
	mc.Parent = mark

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -22, 1, 0)
	lbl.Position = UDim2.fromOffset(22, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text = labelText
	lbl.TextColor3 = P.text
	lbl.TextSize = 14
	lbl.Font = Enum.Font.SourceSans
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Parent = row

	row.MouseButton1Click:Connect(function()
		local nextVal = not (state :: any)[key]
		local stAny: any = state
		stAny[key] = nextVal
		mark.Visible = nextVal
	end)
end

local function makeButton(parent: Instance, idx: number, text: string, primary: boolean, height: number?): TextButton
	local btn = Instance.new("TextButton")
	btn.LayoutOrder = idx
	btn.Size = UDim2.new(1, 0, 0, height or 30)
	btn.BackgroundColor3 = if primary then P.btnPrimary else P.btn
	btn.BorderSizePixel = 0
	btn.Text = text
	btn.TextColor3 = if primary then P.btnPrimaryText else P.text
	btn.TextSize = 14
	btn.Font = if primary then Enum.Font.SourceSansBold else Enum.Font.SourceSansSemibold
	btn.Parent = parent

	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 4)
	c.Parent = btn

	if not primary then
		local s = Instance.new("UIStroke")
		s.Color = P.border
		s.Thickness = 1
		s.Parent = btn
	end
	return btn
end

-- Header
makeLabel("MeshOptimizer v1.0", 18, P.text, true)
local selLabel = makeLabel("Selected: 0 models", 13, P.sub, false)

-- Options section
local optSec = makeSection("Options")
makeToggle(optSec, 1, "Use children of selected Folder", "FolderMode")
makeToggle(optSec, 2, "CloneOnly (keep originals)", "CloneOnly")
makeToggle(optSec, 3, "PublishAssets (persistent Mesh IDs)", "PublishAssets")
makeToggle(optSec, 4, "RenderFidelity = Precise", "PreciseFidelity")
makeToggle(optSec, 5, "Dedupe identical templates (ScaleTo)", "ShareTemplates")
makeToggle(optSec, 6, "Preserve collisions & flags", "PreserveCollision")
makeToggle(optSec, 7, "Keep Decal / Texture parts", "PreserveTextured")

-- Surface preset section
local surfSec = makeSection("Surface Preset (Plastic)")
local surfGrid = Instance.new("Frame")
surfGrid.LayoutOrder = 1
surfGrid.Size = UDim2.new(1, 0, 0, 52)
surfGrid.BackgroundTransparency = 1
surfGrid.Parent = surfSec

local gridLayout = Instance.new("UIGridLayout")
gridLayout.CellSize = UDim2.new(0.32, 0, 0, 23)
gridLayout.CellPadding = UDim2.new(0.02, 0, 0, 5)
gridLayout.SortOrder = Enum.SortOrder.LayoutOrder
gridLayout.Parent = surfGrid

local presetNames = { "Auto", "Studs", "Universal", "Inlet", "Weld", "Glue" }
local presetButtons: { [string]: TextButton } = {}
local function refreshPresetButtons()
	for name, b in pairs(presetButtons) do
		local active = (state.SurfacePreset == name)
		b.BackgroundColor3 = if active then P.btnPrimary else P.btn
		b.TextColor3 = if active then P.btnPrimaryText else P.text
	end
end
for i, name in ipairs(presetNames) do
	local b = Instance.new("TextButton")
	b.LayoutOrder = i
	b.Text = name
	b.TextSize = 13
	b.Font = Enum.Font.SourceSansSemibold
	b.BorderSizePixel = 0
	b.Parent = surfGrid
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 3)
	c.Parent = b
	presetButtons[name] = b
	b.MouseButton1Click:Connect(function()
		state.SurfacePreset = name
		refreshPresetButtons()
	end)
end
refreshPresetButtons()

local swapBtn = makeButton(surfSec, 2, "Swap Surface on Selection", false, 26)

-- Actions
local actSec = makeSection("Actions")
local convertBtn = makeButton(actSec, 1, "Convert Selected", true, 32)
local preciseBtn = makeButton(actSec, 2, "Set RenderFidelity = Precise", false, 26)
local cancelBtn = makeButton(actSec, 3, "Cancel", false, 24)
cancelBtn.Visible = false

-- Progress bar
local barBg = Instance.new("Frame")
barBg.LayoutOrder = 4
barBg.Size = UDim2.new(1, 0, 0, 8)
barBg.BackgroundColor3 = P.input
barBg.BorderSizePixel = 0
barBg.Parent = actSec
local barBgC = Instance.new("UICorner")
barBgC.CornerRadius = UDim.new(0, 4)
barBgC.Parent = barBg

local barFill = Instance.new("Frame")
barFill.Size = UDim2.fromScale(0, 1)
barFill.BackgroundColor3 = P.btnPrimary
barFill.BorderSizePixel = 0
barFill.Parent = barBg
local barFillC = Instance.new("UICorner")
barFillC.CornerRadius = UDim.new(0, 4)
barFillC.Parent = barFill

-- Status / Log
local logSec = makeSection("Output")
local statusLbl = Instance.new("TextLabel")
statusLbl.LayoutOrder = 1
statusLbl.Size = UDim2.new(1, 0, 0, 0)
statusLbl.AutomaticSize = Enum.AutomaticSize.Y
statusLbl.BackgroundTransparency = 1
statusLbl.Text = "Ready. Select Model(s) or Folder in Explorer."
statusLbl.TextColor3 = P.sub
statusLbl.TextSize = 13
statusLbl.Font = Enum.Font.Code
statusLbl.TextXAlignment = Enum.TextXAlignment.Left
statusLbl.TextYAlignment = Enum.TextYAlignment.Top
statusLbl.TextWrapped = true
statusLbl.Parent = logSec

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------
local function setStatus(msg: string, color: Color3?)
	statusLbl.Text = msg
	statusLbl.TextColor3 = color or P.sub
end

local function collectTargets(): { Instance }
	local out: { Instance } = {}
	local seen: { [Instance]: boolean } = {}
	local function add(inst: Instance)
		if not seen[inst] and (inst:IsA("Model") or inst:IsA("BasePart")) then
			seen[inst] = true
			table.insert(out, inst)
		end
	end
	for _, s in ipairs(Selection:Get()) do
		if state.FolderMode and (s:IsA("Folder") or s:IsA("Configuration")) then
			for _, d in ipairs(s:GetChildren()) do
				add(d)
			end
		elseif state.FolderMode and s:IsA("Model") then
			local hasChildModels = false
			for _, d in ipairs(s:GetChildren()) do
				if d:IsA("Model") then
					hasChildModels = true
					add(d)
				end
			end
			if not hasChildModels then add(s) end
		else
			add(s)
		end
	end
	return out
end

local function updateSelectionCount()
	local t = collectTargets()
	selLabel.Text = string.format("Targets: %d model(s) / part(s)", #t)
end

local function templateSignature(m: Instance): string
	if not m:IsA("Model") then
		return ""
	end
	local piv = m:GetPivot()
	local s = m:GetScale()
	local items: { string } = {}
	for _, d in ipairs(m:GetDescendants()) do
		if d:IsA("BasePart") then
			if d.Transparency >= 0.999 then continue end
			local lcf = piv:ToObjectSpace(d.CFrame)
			local lp = lcf.Position / s
			local sz = d.Size / s
			local c = d.Color
			local r00, r01, r02 = select(4, lcf:GetComponents())
			local surfs = d.TopSurface.Name .. d.BottomSurface.Name .. d.FrontSurface.Name
				.. d.BackSurface.Name .. d.LeftSurface.Name .. d.RightSurface.Name
			table.insert(items, string.format(
				"%.1f,%.1f,%.1f|%.1f,%.1f,%.1f|%.1f,%.1f,%.1f|%d,%d,%d|%s|%s|%.2f|%.2f|%s|%s",
				lp.X, lp.Y, lp.Z, sz.X, sz.Y, sz.Z, r00, r01, r02,
				math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5),
				d.Material.Name, d.MaterialVariant, d.Transparency, d.Reflectance,
				tostring(d.CanCollide), surfs
			))
		end
	end
	if #items == 0 then return "" end
	table.sort(items)
	return m.Name .. "::" .. table.concat(items, ";")
end

local function copyMeta(src: Instance, dst: Instance)
	for k, v in pairs(src:GetAttributes()) do
		dst:SetAttribute(k, v)
	end
	for _, tg in ipairs(CollectionService:GetTags(src)) do
		CollectionService:AddTag(dst, tg)
	end
end

local function applyRenderFidelity(inst: Instance)
	local rf = if state.PreciseFidelity then Enum.RenderFidelity.Precise else Enum.RenderFidelity.Automatic
	for _, d in ipairs(inst:GetDescendants()) do
		if d:IsA("MeshPart") then
			d.RenderFidelity = rf
		end
	end
end

--------------------------------------------------------------------------------
-- Conversion Pipeline
--------------------------------------------------------------------------------
local function runConvert()
	if isRunning then return end
	local targets = collectTargets()
	if #targets == 0 then
		setStatus("No targets selected. Select Model(s) or a Folder.", P.warn)
		return
	end

	isRunning = true
	cancelRequested = false
	convertBtn.Active = false
	convertBtn.AutoButtonColor = false
	cancelBtn.Visible = true
	barFill.Size = UDim2.fromScale(0, 1)

	local recording = ChangeHistoryService:TryBeginRecording("MeshOptimizer_Convert")
	local surfaceOverride: string? = if state.SurfacePreset == "Auto" then nil else state.SurfacePreset

	local outFolder: Folder? = nil
	if state.CloneOnly then
		local existing = workspace:FindFirstChild("OptimizedDecorations")
		if existing and existing:IsA("Folder") then
			outFolder = existing
		else
			local f = Instance.new("Folder")
			f.Name = "OptimizedDecorations"
			f.Parent = workspace
			outFolder = f
		end
	end

	local backupFolder: Folder? = nil
	if not state.CloneOnly and state.ShareTemplates then
		local rootB = ServerStorage:FindFirstChild("AssetBackups")
		if not rootB then
			rootB = Instance.new("Folder")
			rootB.Name = "AssetBackups"
			rootB.Parent = ServerStorage
		end
		local b = rootB:FindFirstChild("PreMeshDecor")
		if not b then
			b = Instance.new("Folder")
			b.Name = "PreMeshDecor"
			b.Parent = rootB
		end
		backupFolder = b :: Folder
	end

	local tmplCache: { [string]: Model } = {}
	local totalOrigParts, totalMeshParts = 0, 0
	local totalOrigTris, totalFinalTris = 0, 0
	local okCount, errCount, reusedCount = 0, 0, 0
	local lastErr = ""
	local t0 = os.clock()

	local opts = {
		CloneOnly = false,
		PreserveCollision = state.PreserveCollision,
		PreserveSurfaceTypes = true,
		PreserveTexturedParts = state.PreserveTextured,
		SurfaceOverride = surfaceOverride,
		UseMaterialVariantForSurfaces = false,
		PublishAssets = state.PublishAssets,
		AssetNamePrefix = "OptMesh_",
		ChunkTriangleLimit = 18000,
		RenderFidelity = if state.PreciseFidelity then Enum.RenderFidelity.Precise else Enum.RenderFidelity.Automatic,
	}

	for i, src in ipairs(targets) do
		if cancelRequested then break end
		barFill.Size = UDim2.fromScale(i / #targets, 1)
		setStatus(string.format("Converting %d/%d: %s ...", i, #targets, src.Name), P.text)

		local sig = if state.ShareTemplates then templateSignature(src) else ""
		local cached = if sig ~= "" then tmplCache[sig] else nil

		if cached and src:IsA("Model") and src.Parent then
			local clone = cached:Clone()
			clone.Name = if state.CloneOnly then (src.Name .. "_Mesh") else src.Name
			copyMeta(src, clone)
			local targetScale = src:GetScale()
			if math.abs(targetScale - 1.0) > 1e-4 then
				clone:ScaleTo(targetScale)
			end
			clone:PivotTo(src:GetPivot())
			applyRenderFidelity(clone)
			if state.CloneOnly and outFolder then
				clone.Parent = outFolder
			else
				clone.Parent = src.Parent
				if backupFolder then
					src:SetAttribute("OrigParentPath", src.Parent:GetFullName())
					src.Parent = backupFolder
				else
					src:Destroy()
				end
			end
			for _, c in ipairs(src:GetDescendants()) do
				if c:IsA("BasePart") and c.Transparency < 0.999 then totalOrigParts += 1 end
			end
			for _, c in ipairs(clone:GetDescendants()) do
				if c:IsA("MeshPart") then totalMeshParts += 1 end
			end
			okCount += 1
			reusedCount += 1
		else
			local ok, res, st = pcall(function()
				if state.ShareTemplates and src:IsA("Model") and sig ~= "" then
					local tmplSrc = src:Clone()
					tmplSrc:ScaleTo(1.0)
					local built, bStats = MeshOptimizer.OptimizeModel(tmplSrc, opts)
					tmplCache[sig] = built:Clone()
					local out = built
					if state.CloneOnly then
						out.Name = src.Name .. "_Mesh"
					else
						out.Name = src.Name
						copyMeta(src, out)
					end
					local targetScale = src:GetScale()
					if math.abs(targetScale - 1.0) > 1e-4 then
						out:ScaleTo(targetScale)
					end
					out:PivotTo(src:GetPivot())
					applyRenderFidelity(out)
					if state.CloneOnly and outFolder then
						out.Parent = outFolder
					elseif src.Parent then
						out.Parent = src.Parent
						if backupFolder then
							src:SetAttribute("OrigParentPath", src.Parent:GetFullName())
							src.Parent = backupFolder
						else
							src:Destroy()
						end
					end
					return out, bStats
				else
					local clonedOpts = table.clone(opts)
					clonedOpts.CloneOnly = state.CloneOnly
					local out, bStats = MeshOptimizer.OptimizeModel(src, clonedOpts)
					applyRenderFidelity(out)
					if state.CloneOnly and outFolder then
						out.Name = src.Name .. "_Mesh"
						out.Parent = outFolder
					end
					return out, bStats
				end
			end)

			if ok and res and st then
				okCount += 1
				totalOrigParts += st.ConvertedParts
				totalMeshParts += st.FinalMeshParts
				totalOrigTris += st.OriginalTriangles
				totalFinalTris += st.FinalTriangles
			else
				errCount += 1
				lastErr = src.Name .. ": " .. tostring(res)
				warn("[MeshOptimizer] " .. lastErr)
			end
		end

		if i % 3 == 0 then task.wait() end
	end

	-- Cleanup cached template clones
	for _, m in pairs(tmplCache) do
		m:Destroy()
	end

	if recording then
		ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
	end

	local elapsed = os.clock() - t0
	local partPct = if totalOrigParts > 0 then (1 - totalMeshParts / totalOrigParts) * 100 else 0
	local triPct = if totalOrigTris > 0 then (1 - totalFinalTris / totalOrigTris) * 100 else 0
	local summary = string.format(
		"%s in %.2fs\nModels: %d ok (%d reused), %d err\nParts: %d -> %d (-%.1f%%)\nTris (unique): %d -> %d (-%.1f%%)",
		if cancelRequested then "Cancelled" else "Done",
		elapsed, okCount, reusedCount, errCount,
		totalOrigParts, totalMeshParts, partPct,
		totalOrigTris, totalFinalTris, triPct
	)
	if errCount > 0 then
		summary ..= "\nLast error: " .. lastErr
		setStatus(summary, P.warn)
	else
		setStatus(summary, P.ok)
	end

	cancelBtn.Visible = false
	convertBtn.Active = true
	convertBtn.AutoButtonColor = true
	isRunning = false
	updateSelectionCount()
end

--------------------------------------------------------------------------------
-- Connections
--------------------------------------------------------------------------------
toggleBtn.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	toggleBtn:SetActive(widget.Enabled)
	if widget.Enabled then updateSelectionCount() end
end)

Selection.SelectionChanged:Connect(updateSelectionCount)

convertBtn.MouseButton1Click:Connect(runConvert)
cancelBtn.MouseButton1Click:Connect(function()
	cancelRequested = true
end)

swapBtn.MouseButton1Click:Connect(function()
	if state.SurfacePreset == "Auto" then
		setStatus("Pick Studs / Universal / Inlet / Weld / Glue first.", P.warn)
		return
	end
	local rec = ChangeHistoryService:TryBeginRecording("MeshOptimizer_SwapSurface")
	local count = 0
	for _, s in ipairs(Selection:Get()) do
		count += MeshOptimizer.SwapSurface(s, state.SurfacePreset)
	end
	if rec then ChangeHistoryService:FinishRecording(rec, Enum.FinishRecordingOperation.Commit) end
	setStatus(string.format("Swapped surface -> %s on %d MeshPart(s).", state.SurfacePreset, count), P.ok)
end)

preciseBtn.MouseButton1Click:Connect(function()
	local rec = ChangeHistoryService:TryBeginRecording("MeshOptimizer_SetPrecise")
	local count = 0
	for _, s in ipairs(Selection:Get()) do
		if s:IsA("MeshPart") then
			s.RenderFidelity = Enum.RenderFidelity.Precise
			count += 1
		end
		for _, d in ipairs(s:GetDescendants()) do
			if d:IsA("MeshPart") then
				d.RenderFidelity = Enum.RenderFidelity.Precise
				count += 1
			end
		end
	end
	if rec then ChangeHistoryService:FinishRecording(rec, Enum.FinishRecordingOperation.Commit) end
	setStatus(string.format("Set RenderFidelity = Precise on %d MeshPart(s).", count), P.ok)
end)

plugin.Unloading:Connect(function()
	cancelRequested = true
end)

updateSelectionCount()
