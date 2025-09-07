--[[
    This script provides an aim-lock feature similar to one you might find in Arsenal.
    It is a self-contained, client-side script that can be executed via loadstring() or placed in any
    LocalScript container.
    
    This script works by:
    1. Creating a GUI to toggle the aim-lock on and off.
    2. Listening for the right mouse button to be held down.
    3. Finding the closest enemy player in range.
    4. Smoothly adjusting the camera to face the closest enemy.
--]]

-- SERVICES AND VARIABLES
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Teams = game:GetService("Teams")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local localPlayer = Players.LocalPlayer
local Character
local HumanoidRootPart
local Camera = Workspace.CurrentCamera

-- Persistent variables (saved/loaded via attributes)
local fovRadius = localPlayer:GetAttribute("FOVRadius") or 150
local fovPosition = localPlayer:GetAttribute("FOVPosition") or Vector2.new(0.5, 0.5)
local isAimLockEnabled = localPlayer:GetAttribute("IsAimLockEnabled") or false
local isFovCircleVisible = localPlayer:GetAttribute("IsFovCircleVisible") or true
local isCreditsCollapsed = localPlayer:GetAttribute("IsCreditsCollapsed") or false

-- Temporary state variables
local isRightMouseButtonDown = false
local currentTarget = nil
local maxDistance = 150 -- Maximum distance to lock onto a player
local highlightInstance = nil
local cameraSmoothness = 0.3 -- Higher value = faster camera lock
local isResizing = false
local isDragging = false

-- Global GUI element references (reset on cleanup)
local fovCircle = nil
local toggleButton = nil
local creditsPanel = nil
local radiusLabel = nil
local keybindsLabel = nil

-- Table to hold all connections for cleanup
local connections = {}
local function cleanupConnections()
	for _, connection in ipairs(connections) do
		connection:Disconnect()
	end
	connections = {} -- Reset the table
	
	-- Clean up GUI and highlight from old character
	if highlightInstance then
		highlightInstance:Destroy()
		highlightInstance = nil
	end
	if localPlayer.PlayerGui:FindFirstChild("AimLockGui") then
		localPlayer.PlayerGui.AimLockGui:Destroy()
	end

	-- Reset global GUI element references to prevent stale pointers
	fovCircle = nil
	toggleButton = nil
	creditsPanel = nil
	radiusLabel = nil
	keybindsLabel = nil
end

-- New: Moved to global scope to be accessible by event handlers
local function updateButtonState()
	-- Patch 2: Add nil-safety to prevent errors on first load
	if not toggleButton then return end
	
	localPlayer:SetAttribute("IsAimLockEnabled", isAimLockEnabled)
	if isAimLockEnabled then
		toggleButton.Text = "Aim Lock: ON"
		toggleButton.BackgroundColor3 = Color3.fromRGB(0, 200, 50) -- Green
		if fovCircle and isFovCircleVisible then
			fovCircle.Visible = true -- Show the FOV circle
		end
	else
		toggleButton.Text = "Aim Lock: OFF"
		toggleButton.BackgroundColor3 = Color3.fromRGB(255, 0, 0) -- Red
		if fovCircle then
			fovCircle.Visible = false -- Hide the FOV circle
		end
		removeHighlight()
		currentTarget = nil
	end
end

-- HIGHLIGHTING LOGIC
local function createHighlight(instanceToHighlight)
	if highlightInstance then
		highlightInstance:Destroy()
	end
	
	highlightInstance = Instance.new("Highlight")
	highlightInstance.Name = "AimLockHighlight"
	highlightInstance.FillColor = Color3.fromRGB(0, 255, 255)
	highlightInstance.OutlineColor = Color3.fromRGB(0, 0, 0)
	highlightInstance.FillTransparency = 1
	highlightInstance.OutlineTransparency = 0
	highlightInstance.Adornee = instanceToHighlight
	
	highlightInstance.Parent = instanceToHighlight.Parent
end

local function removeHighlight()
	if highlightInstance then
		highlightInstance:Destroy()
		highlightInstance = nil
	end
end

-- NEW FOV CHECK LOGIC
local function isTargetInFOV(targetPart)
	-- Nil protection for fovCircle
	if not fovCircle then return false end
	
    local screenPosition, onScreen = Camera:WorldToScreenPoint(targetPart.Position)
    if not onScreen then return false end

    -- Use the circle's true center by adding half of its size to its position
    local circleCenter = fovCircle.AbsolutePosition + (fovCircle.AbsoluteSize / 2)
    local distanceToCenter = (Vector2.new(screenPosition.X, screenPosition.Y) - circleCenter).Magnitude

    return distanceToCenter <= fovRadius
end

local function hasLineOfSight(targetPart)
	local raycastParams = RaycastParams.new()
	raycastParams.FilterDescendantsInstances = {Character}
	raycastParams.FilterType = Enum.RaycastFilterType.Exclude

	local direction = targetPart.Position - Camera.CFrame.Position
	local raycastResult = Workspace:Raycast(Camera.CFrame.Position, direction.Unit * maxDistance, raycastParams)
	
	if raycastResult and raycastResult.Instance:IsDescendantOf(targetPart.Parent) then
		return true
	end

	-- Fallback to torso if head is blocked
	local torso = targetPart.Parent:FindFirstChild("Torso") or targetPart.Parent:FindFirstChild("UpperTorso")
	if torso and torso ~= targetPart then
		direction = torso.Position - Camera.CFrame.Position
		raycastResult = Workspace:Raycast(Camera.CFrame.Position, direction.Unit * maxDistance, raycastParams)
		if raycastResult and raycastResult.Instance:IsDescendantOf(torso.Parent) then
			return true
		end
	end
	
	return false
end

-- AIM-LOCK LOGIC
local function getClosestValidTarget()
	if not Character or not HumanoidRootPart then
		return nil
	end
	
	-- Target stickiness. Keep the current target if it's still valid.
	if currentTarget and currentTarget.Parent then
		local humanoid = currentTarget.Parent:FindFirstChildOfClass("Humanoid")
		-- New: Check if the target is within maxDistance and not dead
		if (HumanoidRootPart.Position - currentTarget.Position).Magnitude <= maxDistance and humanoid and humanoid.Health > 0 and isTargetInFOV(currentTarget) and hasLineOfSight(currentTarget) then
			return currentTarget
		else
			-- New: Reset target if they are too far or invalid
			currentTarget = nil
		end
	end
	
	local closestTarget = nil
	local closestDistance = math.huge
	
	for _, player in ipairs(Players:GetPlayers()) do
		-- Use TeamColor for a more robust team check that works in both team-based and FFA modes
		if player ~= localPlayer and player.TeamColor ~= localPlayer.TeamColor then
			local targetCharacter = player.Character
			if targetCharacter and targetCharacter:FindFirstChild("HumanoidRootPart") then
				local humanoid = targetCharacter:FindFirstChildOfClass("Humanoid")
				-- New: Check if humanoid is valid and alive before getting parts
				if humanoid and humanoid.Health > 0 then
					local targetPart = targetCharacter:FindFirstChild("Head") or targetCharacter:FindFirstChild("UpperTorso") or targetCharacter:FindFirstChild("LowerTorso") or targetCharacter:FindFirstChild("Torso")
					
					if targetPart and isTargetInFOV(targetPart) and hasLineOfSight(targetPart) then
						local distance = (HumanoidRootPart.Position - targetPart.Position).Magnitude
						
						if distance < maxDistance and distance < closestDistance then
							closestTarget = targetPart
							closestDistance = distance
						end
					end
				end
			end
		end
	end
	
	return closestTarget
end

local function updateAimLock()
	currentTarget = getClosestValidTarget()
	
	if currentTarget and HumanoidRootPart then
		if highlightInstance and highlightInstance.Adornee ~= currentTarget then
			createHighlight(currentTarget)
		elseif not highlightInstance then
			createHighlight(currentTarget)
		end
		
		local lookAtCFrame = CFrame.lookAt(Camera.CFrame.Position, currentTarget.Position)
		Camera.CFrame = Camera.CFrame:lerp(lookAtCFrame, cameraSmoothness)
	else
		removeHighlight()
	end
end

-- GUI SETUP
local function setupGui()
	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "AimLockGui"
	screenGui.Parent = localPlayer:WaitForChild("PlayerGui")
	
	-- FOV circle GUI element
	fovCircle = Instance.new("Frame")
	fovCircle.Name = "FOVCircle"
	fovCircle.Size = UDim2.new(0, fovRadius * 2, 0, fovRadius * 2)
	-- New: Restore position from attributes, which now saves in pixels
	fovCircle.Position = UDim2.new(0, fovPosition.X, 0, fovPosition.Y)
	fovCircle.AnchorPoint = Vector2.new(0.5, 0.5)
	fovCircle.BackgroundTransparency = 0.8
	fovCircle.BackgroundColor3 = Color3.fromRGB(0, 255, 255)
	fovCircle.BorderSizePixel = 2
	fovCircle.BorderColor3 = Color3.fromRGB(0, 255, 255)
	fovCircle.ZIndex = 0
	fovCircle.Visible = isAimLockEnabled and isFovCircleVisible
	fovCircle.Parent = screenGui
	
	local fovCorner = Instance.new("UICorner")
	fovCorner.CornerRadius = UDim.new(1, 0)
	fovCorner.Parent = fovCircle

	-- Radius display
	radiusLabel = Instance.new("TextLabel")
	radiusLabel.Name = "RadiusLabel"
	radiusLabel.Size = UDim2.new(1, 0, 1, 0)
	radiusLabel.BackgroundTransparency = 1
	radiusLabel.Font = Enum.Font.SourceSansBold
	radiusLabel.TextSize = 18
	radiusLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	radiusLabel.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	radiusLabel.TextStrokeTransparency = 0
	-- Patch 3: Sync FOV radius label on load
	radiusLabel.Text = tostring(math.floor(fovRadius)) .. " px"
	radiusLabel.Parent = fovCircle

	-- Resizing handle
	local resizeHandle = Instance.new("Frame")
	resizeHandle.Name = "ResizeHandle"
	resizeHandle.Size = UDim2.new(0, 20, 0, 20)
	resizeHandle.Position = UDim2.new(1, -10, 0.5, 0)
	resizeHandle.AnchorPoint = Vector2.new(0.5, 0.5)
	resizeHandle.BackgroundTransparency = 0
	resizeHandle.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	resizeHandle.BorderSizePixel = 1
	resizeHandle.BorderColor3 = Color3.fromRGB(0, 0, 0)
	resizeHandle.ZIndex = 1
	resizeHandle.Parent = fovCircle
	
	local handleCorner = Instance.new("UICorner")
	handleCorner.CornerRadius = UDim.new(1, 0)
	handleCorner.Parent = resizeHandle

	-- Dragging and resizing logic
	table.insert(connections, fovCircle.MouseButton1Down:Connect(function()
		isDragging = true
	end))

	table.insert(connections, resizeHandle.MouseButton1Down:Connect(function()
		isResizing = true
		lastMousePosition = UserInputService:GetMouseLocation()
	end))

	table.insert(connections, UserInputService.InputEnded:Connect(function(input, gameProcessedEvent)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			if isResizing then
				localPlayer:SetAttribute("FOVRadius", fovRadius)
			end
			-- New: Save FOV position as absolute pixels
			if isDragging then
				localPlayer:SetAttribute("FOVPosition", Vector2.new(fovCircle.AbsolutePosition.X, fovCircle.AbsolutePosition.Y))
			end
			isResizing = false
			isDragging = false
		end
	end))

	local function updateFov()
		if isResizing then
			local mousePosition = UserInputService:GetMouseLocation()
			local viewportCenter = fovCircle.AbsolutePosition + (fovCircle.AbsoluteSize / 2)
			local newRadius = (mousePosition - viewportCenter).Magnitude
			
			-- Clamp the radius to a reasonable range
			newRadius = math.clamp(newRadius, 50, 400)
			
			fovRadius = newRadius
			fovCircle.Size = UDim2.new(0, newRadius * 2, 0, newRadius * 2)
			-- New: Smooth radius display by rounding to nearest 5
			radiusLabel.Text = tostring(math.round(newRadius / 5) * 5) .. " px"
		elseif isDragging then
			local mousePosition = UserInputService:GetMouseLocation()
			-- New: Clamp dragging to stay within the screen bounds
			local clampedX = math.clamp(mousePosition.X, 0, Camera.ViewportSize.X)
			local clampedY = math.clamp(mousePosition.Y, 0, Camera.ViewportSize.Y)
			fovCircle.Position = UDim2.new(0, clampedX, 0, clampedY)
		end
	end

	table.insert(connections, RunService.RenderStepped:Connect(updateFov))
	
	toggleButton = Instance.new("TextButton")
	toggleButton.Name = "ToggleButton"
	toggleButton.Size = UDim2.new(0, 150, 0, 40)
	toggleButton.Position = UDim2.new(0.5, -75, 0.9, 0)
	toggleButton.AnchorPoint = Vector2.new(0.5, 0.5)
	toggleButton.Font = Enum.Font.SourceSansBold
	toggleButton.TextSize = 18
	toggleButton.TextColor3 = Color3.fromRGB(255, 255, 255)
	toggleButton.BackgroundColor3 = Color3.fromRGB(0, 150, 255)
	toggleButton.BorderColor3 = Color3.fromRGB(0, 0, 0)
	toggleButton.Text = "Aim Lock: OFF"
	toggleButton.Parent = screenGui
	
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = toggleButton
	
	table.insert(connections, toggleButton.MouseButton1Click:Connect(function()
		isAimLockEnabled = not isAimLockEnabled
		updateButtonState()
	end))

	-- New: Keybind reminder tooltip
	keybindsLabel = Instance.new("TextLabel")
	keybindsLabel.Name = "KeybindsLabel"
	keybindsLabel.Size = UDim2.new(0, 250, 0, 20)
	keybindsLabel.Position = UDim2.new(0.5, -125, 0.95, 0)
	keybindsLabel.AnchorPoint = Vector2.new(0.5, 0.5)
	keybindsLabel.BackgroundTransparency = 1
	keybindsLabel.Font = Enum.Font.SourceSansPro
	keybindsLabel.TextSize = 14
	keybindsLabel.TextColor3 = Color3.fromRGB(200, 200, 200)
	keybindsLabel.Text = "F = Toggle • RMB = Aim • H = FOV Circle"
	keybindsLabel.Parent = screenGui
	
	updateButtonState()
	
	-- Credits Panel
	creditsPanel = Instance.new("Frame")
	creditsPanel.Name = "CreditsPanel"
	creditsPanel.Size = isCreditsCollapsed and UDim2.new(0, 20, 0, 30) or UDim2.new(0, 200, 0, 30)
	creditsPanel.Position = UDim2.new(0, 10, 1, -40)
	creditsPanel.AnchorPoint = Vector2.new(0, 1)
	creditsPanel.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
	creditsPanel.BackgroundTransparency = 0.5
	creditsPanel.BorderSizePixel = 0
	creditsPanel.Parent = screenGui
	
	local creditsCorner = Instance.new("UICorner")
	creditsCorner.CornerRadius = UDim.new(0, 8)
	creditsCorner.Parent = creditsPanel
	
	local creditsLabel = Instance.new("TextLabel")
	creditsLabel.Name = "CreditsLabel"
	creditsLabel.Size = UDim2.new(1, 0, 1, 0)
	creditsLabel.BackgroundTransparency = 1
	creditsLabel.Font = Enum.Font.SourceSansPro
	creditsLabel.TextSize = 16
	creditsLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	creditsLabel.Text = "DEVELOPER: Sp3ctr@l"
	creditsLabel.Parent = creditsPanel
	
	-- New: Collapse/Expand button for credits
	local collapseButton = Instance.new("TextButton")
	collapseButton.Name = "CollapseButton"
	collapseButton.Size = UDim2.new(0, 20, 1, 0)
	collapseButton.Position = UDim2.new(1, -20, 0, 0)
	collapseButton.AnchorPoint = Vector2.new(1, 0)
	collapseButton.BackgroundTransparency = 1
	collapseButton.Text = isCreditsCollapsed and "⬆" or "⬇"
	collapseButton.Font = Enum.Font.SourceSansBold
	collapseButton.TextSize = 20
	collapseButton.TextColor3 = Color3.fromRGB(255, 255, 255)
	collapseButton.Parent = creditsPanel
	
	table.insert(connections, collapseButton.MouseButton1Click:Connect(function()
		isCreditsCollapsed = not isCreditsCollapsed
		localPlayer:SetAttribute("IsCreditsCollapsed", isCreditsCollapsed)
		local targetSize = isCreditsCollapsed and UDim2.new(0, 20, 0, 30) or UDim2.new(0, 200, 0, 30)
		local tweenInfo = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		
		TweenService:Create(creditsPanel, tweenInfo, { Size = targetSize }):Play()
		collapseButton.Text = isCreditsCollapsed and "⬆" or "⬇"
	end))
end

-- Fix for issue #2: Separating permanent connections from temporary ones.
-- This section runs once at the start of the script's lifetime.
localPlayer.CharacterAdded:Connect(function(newChar)
	-- This function handles the setup for a new character and will correctly
	-- call cleanupConnections() to prevent listener stacking.
	cleanupConnections()

	Character = newChar
	HumanoidRootPart = newChar:WaitForChild("HumanoidRootPart")
	setupGui()
	
	local humanoid = Character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		-- This is a per-character connection, so it's added to the list for cleanup.
		table.insert(connections, humanoid.Died:Connect(function()
			removeHighlight()
			currentTarget = nil
		end))
	end
end)

UserInputService.InputBegan:Connect(function(input, gameProcessedEvent)
	if input.UserInputType == Enum.UserInputType.MouseButton2 and not gameProcessedEvent then
		isRightMouseButtonDown = true
	end
	if input.KeyCode == Enum.KeyCode.F and not gameProcessedEvent then
		isAimLockEnabled = not isAimLockEnabled
		updateButtonState()
	end
	if input.KeyCode == Enum.KeyCode.H and not gameProcessedEvent then
		isFovCircleVisible = not isFovCircleVisible
		localPlayer:SetAttribute("IsFovCircleVisible", isFovCircleVisible)
		if fovCircle then
			fovCircle.Visible = isFovCircleVisible and isAimLockEnabled
		end
	end
end)

UserInputService.InputEnded:Connect(function(input, gameProcessedEvent)
	if input.UserInputType == Enum.UserInputType.MouseButton2 and not gameProcessedEvent then
		isRightMouseButtonDown = false
		removeHighlight()
		currentTarget = nil
	end
end)

-- The camera update loop is also a permanent connection.
RunService.RenderStepped:Connect(function()
	if isAimLockEnabled and isRightMouseButtonDown then
		updateAimLock()
	end
end)

-- Patch 1: Correctly initialize the script if the character is already loaded.
if localPlayer.Character then
	cleanupConnections()
	Character = localPlayer.Character
	HumanoidRootPart = Character:WaitForChild("HumanoidRootPart")
	setupGui()
	
	local humanoid = Character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		table.insert(connections, humanoid.Died:Connect(function()
			removeHighlight()
			currentTarget = nil
		end))
	end
end
