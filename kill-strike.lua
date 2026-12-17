local Players = game:GetService("Players")
local CoreGui = game:GetService("CoreGui")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- При запуске меню все кнопки всегда OFF
local espEnabled = false
local aimbotEnabled = false
local aimTeamCheckEnabled = false
local wallCheckEnabled = true
local aimPartMode = "Head" -- "Head" или "Body"
local aimFovRadius = 130 -- радиус круга в пикселях (20..400)
local aimStiffness = 90 -- жёсткость притяжения (1..100)
local aimMaxDistance = 1000 -- максимальная дистанция срабатывания аимбота (0..1000)

local HIGHLIGHT_NAME = "Reydik_Characters_ESP"
local activeHighlights = {}
local scanLoopId = 0

local cachedCharactersFolder = nil
local cachedTargets = {}
local lastTargetCacheClock = 0
local TEAM_CACHE_INTERVAL = 0.5

local ALLY_FILL = Color3.fromRGB(25, 225, 85)
local ALLY_OUTLINE = Color3.fromRGB(110, 255, 145)
local ENEMY_FILL = Color3.fromRGB(255, 20, 20)
local ENEMY_OUTLINE = Color3.fromRGB(255, 90, 90)

local function resolveGuiParent()
	local ok, res = pcall(function()
		local f = Instance.new("Folder")
		f.Parent = CoreGui
		f:Destroy()
		return CoreGui
	end)
	return (ok and res) and CoreGui or PlayerGui
end

local GuiParent = resolveGuiParent()

for _, parentTarget in ipairs({ PlayerGui, CoreGui }) do
	local old = parentTarget:FindFirstChild("CharactersESP_UI")
	if old then
		pcall(function() old:Destroy() end)
	end
end

local function getCharactersFolder(forceRefresh)
	if not forceRefresh and cachedCharactersFolder and cachedCharactersFolder.Parent then
		return cachedCharactersFolder
	end

	local direct = Workspace:FindFirstChild("Characters")
	if direct and direct:IsA("Folder") then
		cachedCharactersFolder = direct
		return direct
	end

	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("Folder") and desc.Name == "Characters" then
			cachedCharactersFolder = desc
			return desc
		end
	end

	cachedCharactersFolder = nil
	return nil
end

-- Проверяем, похож ли цвет на синий/голубой (союзник) или красный (враг)
local function isBlueColor(c)
	if not c then return false end
	return (c.B > 0.45) and (c.B > c.R + 0.2)
end

local function isRedColor(c)
	if not c then return false end
	return (c.R > 0.5) and (c.R > c.B + 0.2)
end

-- Ищем BillboardGui над головой и смотрим цвет полосы/текста (true = союзник с синей полосой, false = враг/FFA)
local function checkOverheadTeam(obj)
	local blueScore = 0
	local redScore = 0

	for _, desc in ipairs(obj:GetDescendants()) do
		if desc:IsA("BillboardGui") then
			for _, ui in ipairs(desc:GetDescendants()) do
				if ui:IsA("Frame") and ui.BackgroundTransparency < 0.85 then
					if isBlueColor(ui.BackgroundColor3) then
						blueScore = blueScore + 2
					elseif isRedColor(ui.BackgroundColor3) then
						redScore = redScore + 2
					end
				elseif ui:IsA("ImageLabel") and ui.ImageTransparency < 0.85 then
					if isBlueColor(ui.ImageColor3) then
						blueScore = blueScore + 2
					elseif isRedColor(ui.ImageColor3) then
						redScore = redScore + 2
					end
				elseif ui:IsA("TextLabel") and ui.TextTransparency < 0.85 then
					if isBlueColor(ui.TextColor3) then
						blueScore = blueScore + 1
					elseif isRedColor(ui.TextColor3) then
						redScore = redScore + 1
					end
				elseif ui:IsA("UIStroke") and ui.Transparency < 0.85 then
					if isBlueColor(ui.Color) then
						blueScore = blueScore + 1
					elseif isRedColor(ui.Color) then
						redScore = redScore + 1
					end
				elseif ui:IsA("UIGradient") then
					local kps = ui.Color.Keypoints
					if kps and #kps > 0 then
						local col = kps[1].Value
						if isBlueColor(col) then
							blueScore = blueScore + 1
						elseif isRedColor(col) then
							redScore = redScore + 1
						end
					end
				end
			end
		end
	end

	if blueScore > 0 and blueScore > redScore then
		return true
	end
	return false
end

local function removeHighlight(obj)
	local hl = activeHighlights[obj]
	if hl then
		pcall(function() hl:Destroy() end)
		activeHighlights[obj] = nil
	end
	if obj and obj.Parent then
		local existing = obj:FindFirstChild(HIGHLIGHT_NAME)
		if existing then
			pcall(function() existing:Destroy() end)
		end
	end
end

local function clearAllHighlights()
	for obj, hl in pairs(activeHighlights) do
		pcall(function()
			if hl then hl:Destroy() end
		end)
		activeHighlights[obj] = nil
	end
	local folder = getCharactersFolder(false)
	if folder then
		for _, child in ipairs(folder:GetChildren()) do
			removeHighlight(child)
		end
	end
end

local function applyHighlight(obj)
	if not espEnabled or not obj or not obj.Parent then return end
	if not (obj:IsA("Model") or obj:IsA("BasePart")) then return end
	if obj == LocalPlayer.Character or obj.Name == LocalPlayer.Name then
		removeHighlight(obj)
		return
	end

	local ally = checkOverheadTeam(obj)
	local fillCol = ally and ALLY_FILL or ENEMY_FILL
	local outCol = ally and ALLY_OUTLINE or ENEMY_OUTLINE

	local existing = obj:FindFirstChild(HIGHLIGHT_NAME)
	if existing and existing:IsA("Highlight") then
		existing.FillColor = fillCol
		existing.OutlineColor = outCol
		existing.FillTransparency = 0.22
		existing.OutlineTransparency = 0
		existing.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		existing.Enabled = true
		activeHighlights[obj] = existing
		return
	end

	local ok, hl = pcall(function()
		local h = Instance.new("Highlight")
		h.Name = HIGHLIGHT_NAME
		h.Adornee = obj
		h.FillColor = fillCol
		h.OutlineColor = outCol
		h.FillTransparency = 0.22
		h.OutlineTransparency = 0
		h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		h.Parent = obj
		return h
	end)

	if ok and hl then
		activeHighlights[obj] = hl
	end
end

local function scanCharactersOnce()
	if not espEnabled then return end
	local folder = getCharactersFolder(true)
	if not folder then return end

	for obj, hl in pairs(activeHighlights) do
		if not obj or not obj.Parent or obj.Parent ~= folder then
			pcall(function()
				if hl then hl:Destroy() end
			end)
			activeHighlights[obj] = nil
		end
	end

	local children = folder:GetChildren()
	for i = 1, #children do
		applyHighlight(children[i])
	end
end

local function startScanLoop()
	scanLoopId = scanLoopId + 1
	local myId = scanLoopId

	task.spawn(function()
		while espEnabled and scanLoopId == myId do
			scanCharactersOnce()
			task.wait(1)
		end
	end)
end

local function setEspState(state)
	espEnabled = state and true or false
	if espEnabled then
		startScanLoop()
	else
		scanLoopId = scanLoopId + 1
		clearAllHighlights()
	end
end

-- ==========================================
-- UI ПОВЕРХ ESC + ПЕРЕТАСКИВАНИЕ
-- ==========================================
local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "CharactersESP_UI"
ScreenGui.ResetOnSpawn = false
ScreenGui.IgnoreGuiInset = true
ScreenGui.DisplayOrder = 999999
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.Parent = GuiParent

-- Радужный круг FOV (строим из сегментов по кругу, чтобы радуга всегда была яркой)
local FovCircle = Instance.new("Frame")
FovCircle.Name = "RainbowFovCircle"
FovCircle.AnchorPoint = Vector2.new(0.5, 0.5)
FovCircle.Position = UDim2.fromScale(0.5, 0.5)
FovCircle.Size = UDim2.fromOffset(aimFovRadius * 2, aimFovRadius * 2)
FovCircle.BackgroundTransparency = 1
FovCircle.Visible = false
FovCircle.Parent = ScreenGui

local FOV_SEGMENTS = 48
local fovSegments = {}

for i = 1, FOV_SEGMENTS do
	local seg = Instance.new("Frame")
	seg.Name = "FovSeg_" .. tostring(i)
	seg.AnchorPoint = Vector2.new(0.5, 0.5)
	seg.BorderSizePixel = 0
	seg.Parent = FovCircle

	local sc = Instance.new("UICorner")
	sc.CornerRadius = UDim.new(1, 0)
	sc.Parent = seg

	table.insert(fovSegments, seg)
end

local function updateRainbowFovVisual(phase)
	local radius = aimFovRadius
	local diameter = radius * 2
	FovCircle.Size = UDim2.fromOffset(diameter, diameter)

	local segLen = math.clamp((2 * math.pi * radius) / FOV_SEGMENTS * 1.28, 6, 42)
	local thickness = 2.5

	for i = 1, FOV_SEGMENTS do
		local seg = fovSegments[i]
		local frac = (i - 1) / FOV_SEGMENTS
		local angle = frac * math.pi * 2
		local x = radius + math.cos(angle) * radius
		local y = radius + math.sin(angle) * radius

		local hue = (frac + phase) % 1
		seg.BackgroundColor3 = Color3.fromHSV(hue, 1, 1)
		seg.Size = UDim2.fromOffset(segLen, thickness)
		seg.Position = UDim2.fromOffset(x, y)
		seg.Rotation = math.deg(angle) + 90
	end
end

local MainFrame = Instance.new("Frame")
MainFrame.Size = UDim2.fromOffset(316, 456)
MainFrame.Position = UDim2.new(1, -332, 0.5, -228)
MainFrame.BackgroundColor3 = Color3.fromRGB(16, 18, 25)
MainFrame.BorderSizePixel = 0
MainFrame.Active = true
MainFrame.Parent = ScreenGui

local mainCorner = Instance.new("UICorner")
mainCorner.CornerRadius = UDim.new(0, 12)
mainCorner.Parent = MainFrame

local mainStroke = Instance.new("UIStroke")
mainStroke.Color = Color3.fromRGB(64, 72, 92)
mainStroke.Thickness = 1.2
mainStroke.Parent = MainFrame

local Header = Instance.new("Frame")
Header.Size = UDim2.new(1, 0, 0, 28)
Header.BackgroundColor3 = Color3.fromRGB(24, 28, 38)
Header.BorderSizePixel = 0
Header.Parent = MainFrame

local headerCorner = Instance.new("UICorner")
headerCorner.CornerRadius = UDim.new(0, 12)
headerCorner.Parent = Header

local Title = Instance.new("TextLabel")
Title.Size = UDim2.new(1, -16, 1, 0)
Title.Position = UDim2.fromOffset(10, 0)
Title.BackgroundTransparency = 1
Title.Text = "CHARACTERS ESP + AIM // REYDIK"
Title.TextColor3 = Color3.fromRGB(242, 246, 255)
Title.TextSize = 11
Title.Font = Enum.Font.GothamBold
Title.TextXAlignment = Enum.TextXAlignment.Left
Title.Parent = Header

local tweenInfo = TweenInfo.new(0.16, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local activeSliderFn = nil

local function createToggle(yTop, titleText, subText, initState, onColor, onChanged)
	local btn = Instance.new("TextButton")
	btn.Size = UDim2.new(1, -16, 0, 42)
	btn.Position = UDim2.fromOffset(8, yTop)
	btn.BorderSizePixel = 0
	btn.Text = ""
	btn.AutoButtonColor = false
	btn.Parent = MainFrame

	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 9)
	c.Parent = btn

	local mainLbl = Instance.new("TextLabel")
	mainLbl.Size = UDim2.new(1, -58, 0, 17)
	mainLbl.Position = UDim2.fromOffset(10, 4)
	mainLbl.BackgroundTransparency = 1
	mainLbl.Text = titleText
	mainLbl.TextColor3 = Color3.fromRGB(255, 255, 255)
	mainLbl.TextSize = 11
	mainLbl.Font = Enum.Font.GothamBold
	mainLbl.TextXAlignment = Enum.TextXAlignment.Left
	mainLbl.Parent = btn

	local subLbl = Instance.new("TextLabel")
	subLbl.Size = UDim2.new(1, -58, 0, 14)
	subLbl.Position = UDim2.fromOffset(10, 20)
	subLbl.BackgroundTransparency = 1
	subLbl.Text = subText
	subLbl.TextColor3 = Color3.fromRGB(228, 234, 248)
	subLbl.TextSize = 9
	subLbl.Font = Enum.Font.GothamMedium
	subLbl.TextXAlignment = Enum.TextXAlignment.Left
	subLbl.TextTruncate = Enum.TextTruncate.AtEnd
	subLbl.Parent = btn

	local pill = Instance.new("TextLabel")
	pill.Size = UDim2.fromOffset(44, 20)
	pill.Position = UDim2.new(1, -52, 0.5, -10)
	pill.TextColor3 = Color3.fromRGB(255, 255, 255)
	pill.TextSize = 10
	pill.Font = Enum.Font.GothamBold
	pill.Parent = btn

	local pc = Instance.new("UICorner")
	pc.CornerRadius = UDim.new(1, 0)
	pc.Parent = pill

	local state = initState
	local function setState(s)
		state = s and true or false
		if state then
			TweenService:Create(btn, tweenInfo, { BackgroundColor3 = onColor }):Play()
			pill.BackgroundColor3 = Color3.fromRGB(36, 185, 98)
			pill.Text = "ON"
		else
			TweenService:Create(btn, tweenInfo, { BackgroundColor3 = Color3.fromRGB(115, 34, 42) }):Play()
			pill.BackgroundColor3 = Color3.fromRGB(72, 76, 90)
			pill.Text = "OFF"
		end
		onChanged(state)
	end

	btn.MouseButton1Click:Connect(function()
		setState(not state)
	end)

	setState(initState)
	return setState
end

local function createSlider(yLabel, yTrack, minVal, maxVal, initVal, prefix, fillColor, onChanged)
	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -16, 0, 16)
	lbl.Position = UDim2.fromOffset(8, yLabel)
	lbl.BackgroundTransparency = 1
	lbl.Text = prefix .. ": " .. tostring(initVal)
	lbl.TextColor3 = Color3.fromRGB(220, 230, 246)
	lbl.TextSize = 11
	lbl.Font = Enum.Font.GothamSemibold
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Parent = MainFrame

	local track = Instance.new("Frame")
	track.Size = UDim2.new(1, -16, 0, 14)
	track.Position = UDim2.fromOffset(8, yTrack)
	track.BackgroundColor3 = Color3.fromRGB(28, 32, 44)
	track.BorderSizePixel = 0
	track.Active = true
	track.Parent = MainFrame

	local tc = Instance.new("UICorner")
	tc.CornerRadius = UDim.new(1, 0)
	tc.Parent = track

	local ts = Instance.new("UIStroke")
	ts.Color = Color3.fromRGB(64, 72, 92)
	ts.Thickness = 1
	ts.Parent = track

	local fill = Instance.new("Frame")
	fill.BackgroundColor3 = fillColor
	fill.BorderSizePixel = 0
	fill.Parent = track

	local fc = Instance.new("UICorner")
	fc.CornerRadius = UDim.new(1, 0)
	fc.Parent = fill

	local knob = Instance.new("Frame")
	knob.Size = UDim2.fromOffset(14, 18)
	knob.BackgroundColor3 = Color3.fromRGB(245, 250, 255)
	knob.BorderSizePixel = 0
	knob.Parent = track

	local kc = Instance.new("UICorner")
	kc.CornerRadius = UDim.new(0, 5)
	kc.Parent = knob

	local function setVal(v)
		local clamped = math.clamp(math.floor(v + 0.5), minVal, maxVal)
		lbl.Text = prefix .. ": " .. tostring(clamped)
		local ratio = (clamped - minVal) / math.max(1, maxVal - minVal)
		fill.Size = UDim2.new(ratio, 0, 1, 0)
		knob.Position = UDim2.new(ratio, -7, 0.5, -9)
		onChanged(clamped)
	end

	local function fromX(mx)
		local absX = track.AbsolutePosition.X
		local absW = track.AbsoluteSize.X
		if absW <= 0 then return end
		setVal(minVal + math.clamp((mx - absX) / absW, 0, 1) * (maxVal - minVal))
	end

	track.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			activeSliderFn = fromX
			fromX(input.Position.X)
		end
	end)

	setVal(initVal)
	return setVal
end

createToggle(34, "Team Check ESP", "Синяя полоса = зелёный • Иначе красный", espEnabled, Color3.fromRGB(28, 138, 76), function(s)
	setEspState(s)
end)

createToggle(80, "Aimbot (Characters)", "Жёсткая фиксация камеры без тряски", aimbotEnabled, Color3.fromRGB(168, 48, 210), function(s)
	aimbotEnabled = s and true or false
	FovCircle.Visible = aimbotEnabled
	if aimbotEnabled then
		updateRainbowFovVisual(0)
	end
end)

createToggle(126, "Aim Team Check", "Не тянет к союзникам с синей полосой", aimTeamCheckEnabled, Color3.fromRGB(224, 128, 24), function(s)
	aimTeamCheckEnabled = s and true or false
	lastTargetCacheClock = 0
end)

createToggle(172, "Wall Check", "Не тянет через стены и стёкла", wallCheckEnabled, Color3.fromRGB(36, 128, 196), function(s)
	wallCheckEnabled = s and true or false
end)

-- Переключатель части тела: Голова или Тело
local partBtn = Instance.new("TextButton")
partBtn.Size = UDim2.new(1, -16, 0, 32)
partBtn.Position = UDim2.fromOffset(8, 219)
partBtn.BackgroundColor3 = Color3.fromRGB(42, 48, 68)
partBtn.BorderSizePixel = 0
partBtn.AutoButtonColor = false
partBtn.Font = Enum.Font.GothamBold
partBtn.TextSize = 11
partBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
partBtn.Parent = MainFrame

local partCorner = Instance.new("UICorner")
partCorner.CornerRadius = UDim.new(0, 8)
partCorner.Parent = partBtn

local function syncPartBtnText()
	if aimPartMode == "Head" then
		partBtn.Text = "Цель: ГОЛОВА (нажми для Тела)"
		partBtn.BackgroundColor3 = Color3.fromRGB(178, 56, 56)
	else
		partBtn.Text = "Цель: ТЕЛО (нажми для Головы)"
		partBtn.BackgroundColor3 = Color3.fromRGB(46, 118, 186)
	end
end

partBtn.MouseButton1Click:Connect(function()
	aimPartMode = (aimPartMode == "Head") and "Body" or "Head"
	syncPartBtnText()
end)
syncPartBtnText()

createSlider(258, 275, 20, 400, aimFovRadius, "Размер радужного круга", Color3.fromRGB(235, 75, 165), function(v)
	aimFovRadius = v
	if aimbotEnabled then
		updateRainbowFovVisual((os.clock() * 0.35) % 1)
	end
end)

createSlider(296, 313, 1, 100, aimStiffness, "Жёсткость притяжения", Color3.fromRGB(255, 165, 35), function(v)
	aimStiffness = v
end)

createSlider(334, 351, 0, 1000, aimMaxDistance, "Макс. дистанция аима", Color3.fromRGB(45, 185, 145), function(v)
	aimMaxDistance = v
end)

-- ==========================================
-- МОДУЛЬ AIMBOT (СТАБИЛЬНАЯ ФИКСАЦИЯ БЕЗ ТРЯСКИ)
-- ==========================================
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = false

local function refreshTargetCache(refreshTeamFlags)
	local folder = getCharactersFolder(false)
	if not folder then
		table.clear(cachedTargets)
		return
	end

	local oldAllyByModel = {}
	if not refreshTeamFlags then
		for i = 1, #cachedTargets do
			local prev = cachedTargets[i]
			if prev and prev.model then
				oldAllyByModel[prev.model] = prev.isAlly
			end
		end
	end

	local list = {}
	local myChar = LocalPlayer.Character
	local children = folder:GetChildren()

	for i = 1, #children do
		local obj = children[i]
		if obj and obj.Parent and obj ~= myChar and obj.Name ~= LocalPlayer.Name then
			if obj:IsA("Model") then
				local hum = obj:FindFirstChildOfClass("Humanoid")
				if not hum or hum.Health > 0 then
					local head = obj:FindFirstChild("Head")
					local body = obj:FindFirstChild("HumanoidRootPart") or obj:FindFirstChild("UpperTorso") or obj:FindFirstChild("Torso") or obj:FindFirstChildWhichIsA("BasePart")
					if head or body then
						local allyFlag = false
						if aimTeamCheckEnabled then
							if refreshTeamFlags or oldAllyByModel[obj] == nil then
								allyFlag = checkOverheadTeam(obj)
							else
								allyFlag = oldAllyByModel[obj]
							end
						end

						table.insert(list, {
							model = obj,
							head = head,
							body = body,
							isAlly = allyFlag,
						})
					end
				end
			elseif obj:IsA("BasePart") then
				local allyFlag = false
				if aimTeamCheckEnabled then
					if refreshTeamFlags or oldAllyByModel[obj] == nil then
						allyFlag = checkOverheadTeam(obj)
					else
						allyFlag = oldAllyByModel[obj]
					end
				end

				table.insert(list, {
					model = obj,
					head = obj,
					body = obj,
					isAlly = allyFlag,
				})
			end
		end
	end

	cachedTargets = list
end

local function getChosenPart(entry)
	if not entry then return nil end
	if aimPartMode == "Head" then
		if entry.head and entry.head.Parent then
			return entry.head
		end
		if entry.body and entry.body.Parent then
			return entry.body
		end
	else
		if entry.body and entry.body.Parent then
			return entry.body
		end
		if entry.head and entry.head.Parent then
			return entry.head
		end
	end
	return nil
end

local function getOriginDistance(camPos, targetPos)
	local myChar = LocalPlayer.Character
	local myHrp = myChar and (myChar:FindFirstChild("HumanoidRootPart") or myChar:FindFirstChildWhichIsA("BasePart"))
	if myHrp then
		local distFromBody = (targetPos - myHrp.Position).Magnitude
		local distFromCam = (targetPos - camPos).Magnitude
		return math.min(distFromBody, distFromCam)
	end
	return (targetPos - camPos).Magnitude
end

-- Возвращает true, если между камерой и целью нет стен или стёкол
local function hasClearLineOfSight(camPos, targetPart, targetModel)
	if not wallCheckEnabled then
		return true
	end

	local toTarget = targetPart.Position - camPos
	local dist = toTarget.Magnitude
	if dist <= 0.1 then
		return true
	end

	local filterList = {}
	if LocalPlayer.Character then
		table.insert(filterList, LocalPlayer.Character)
	end
	if targetModel then
		table.insert(filterList, targetModel)
	end

	rayParams.FilterDescendantsInstances = filterList

	local currentOrigin = camPos
	local remaining = dist
	local dir = toTarget / dist

	for _ = 1, 6 do
		local result = Workspace:Raycast(currentOrigin, dir * remaining, rayParams)
		if not result then
			return true
		end

		local hitInst = result.Instance
		if hitInst and hitInst:IsA("BasePart") then
			local isGlassOrWindow = (hitInst.Material == Enum.Material.Glass)
				or (hitInst.Transparency > 0.05)
				or (string.find(string.lower(hitInst.Name), "glass") ~= nil)
				or (string.find(string.lower(hitInst.Name), "window") ~= nil)

			if hitInst.CanCollide or isGlassOrWindow then
				return false
			end
		end

		local stepDist = (result.Position - currentOrigin).Magnitude + 0.05
		remaining = remaining - stepDist
		if remaining <= 0.05 then
			return true
		end
		currentOrigin = result.Position + (dir * 0.05)
	end

	return true
end

local function findBestTargetInFov(cam)
	if aimMaxDistance <= 0 then
		return nil, nil
	end

	local now = os.clock()
	if now - lastTargetCacheClock >= TEAM_CACHE_INTERVAL then
		lastTargetCacheClock = now
		refreshTargetCache(true)
	elseif #cachedTargets == 0 then
		refreshTargetCache(aimTeamCheckEnabled)
	end

	if #cachedTargets == 0 then
		return nil, nil
	end

	local vpSize = cam.ViewportSize
	local center = Vector2.new(vpSize.X * 0.5, vpSize.Y * 0.5)
	local camPos = cam.CFrame.Position
	local bestPart = nil
	local bestModel = nil
	local bestDist = aimFovRadius

	for i = 1, #cachedTargets do
		local entry = cachedTargets[i]
		if aimTeamCheckEnabled and entry.isAlly then
			continue
		end

		local part = getChosenPart(entry)
		if part and part.Parent then
			local worldDist = getOriginDistance(camPos, part.Position)
			if worldDist <= aimMaxDistance then
				local screenPos, onScreen = cam:WorldToViewportPoint(part.Position)
				if onScreen and screenPos.Z > 0 then
					local pt = Vector2.new(screenPos.X, screenPos.Y)
					local screenDist = (pt - center).Magnitude
					if screenDist <= bestDist then
						if hasClearLineOfSight(camPos, part, entry.model) then
							bestDist = screenDist
							bestPart = part
							bestModel = entry.model
						end
					end
				end
			end
		end
	end

	return bestPart, bestModel
end

local function alignBodySmoothly(targetPos)
	local myChar = LocalPlayer.Character
	if not myChar then return end
	local myHrp = myChar:FindFirstChild("HumanoidRootPart")
	local myHum = myChar:FindFirstChildOfClass("Humanoid")
	if not myHrp then return end

	if myHum and not myHum.AutoRotate then
		myHum.AutoRotate = true
	end

	-- Мягко доворачиваем корпус без резких скачков CFrame, чтобы не дёргало камеру
	local flatDelta = Vector3.new(targetPos.X - myHrp.Position.X, 0, targetPos.Z - myHrp.Position.Z)
	if flatDelta.Magnitude > 0.25 then
		local desiredYaw = math.atan2(-flatDelta.X, -flatDelta.Z)
		local currentCf = myHrp.CFrame
		local targetYawCf = CFrame.new(currentCf.Position) * CFrame.Angles(0, desiredYaw, 0)
		local blend = math.clamp((aimStiffness / 100) * 0.22, 0.04, 0.25)
		myHrp.CFrame = currentCf:Lerp(targetYawCf, blend)
	end
end

RunService.RenderStepped:Connect(function(dt)
	if not aimbotEnabled then
		FovCircle.Visible = false
		return
	end

	FovCircle.Visible = true
	updateRainbowFovVisual((os.clock() * 0.45) % 1)

	local cam = Workspace.CurrentCamera
	if not cam then return end

	local targetPart = findBestTargetInFov(cam)
	if targetPart then
		local camPos = cam.CFrame.Position
		local aimCf = CFrame.lookAt(camPos, targetPart.Position)

		-- При высокой жёсткости фиксируем камеру ровно на цели без дрожания
		if aimStiffness >= 85 then
			cam.CFrame = aimCf
		else
			local smoothAlpha = math.clamp((aimStiffness / 100) * 0.65, 0.08, 0.65)
			cam.CFrame = cam.CFrame:Lerp(aimCf, smoothAlpha)
		end

		alignBodySmoothly(targetPart.Position)
	end
end)

local FooterLabel = Instance.new("TextLabel")
FooterLabel.Size = UDim2.new(1, -16, 0, 74)
FooterLabel.Position = UDim2.fromOffset(8, 374)
FooterLabel.BackgroundTransparency = 1
FooterLabel.Text = "RightShift — скрыть • Старт всегда в OFF\nЖёсткая фиксация камеры без тряски на цели\nГолова / Тело в Characters • Без лагов"
FooterLabel.TextColor3 = Color3.fromRGB(155, 168, 190)
FooterLabel.TextSize = 10
FooterLabel.Font = Enum.Font.GothamMedium
FooterLabel.TextXAlignment = Enum.TextXAlignment.Left
FooterLabel.TextWrapped = true
FooterLabel.Parent = MainFrame

local draggingWindow = false
local dragStartMouse = nil
local dragStartPos = nil

MainFrame.InputBegan:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		if not activeSliderFn then
			draggingWindow = true
			dragStartMouse = Vector2.new(input.Position.X, input.Position.Y)
			dragStartPos = MainFrame.Position
		end
	end
end)

UserInputService.InputChanged:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
		if activeSliderFn then
			activeSliderFn(input.Position.X)
		elseif draggingWindow and dragStartMouse and dragStartPos then
			local delta = Vector2.new(input.Position.X, input.Position.Y) - dragStartMouse
			MainFrame.Position = UDim2.new(
				dragStartPos.X.Scale,
				dragStartPos.X.Offset + delta.X,
				dragStartPos.Y.Scale,
				dragStartPos.Y.Offset + delta.Y
			)
		end
	end
end)

UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		activeSliderFn = nil
		draggingWindow = false
		dragStartMouse = nil
		dragStartPos = nil
	end
end)

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed or input.UserInputType ~= Enum.UserInputType.Keyboard then return end
	if input.KeyCode == Enum.KeyCode.RightShift then
		MainFrame.Visible = not MainFrame.Visible
	end
end)
