--[[
  Veeronica helpers
  --------------------------------------------------------------------
  1) Auto Sk8 Trick
     While Vee skates, the game sets a Highlight's Adornee to her rig ONLY
     when a trick will actually land (trickable surface in reach + off
     cooldown) -- the "glow". That Highlight is parented to her Behavior
     module, so we watch it and tap Space (via VirtualInputManager) only
     during that window: she tricks exactly when she can, never wasting one.

  2) Spray ESP
     Each spray is a server Model named "<Owner>Spray" under
     workspace.Map.Ingame (PrimaryPart "Hitbox", tagged "<Owner>VeeGraffiti").
     The owner is in the name, so we can mark YOUR sprays and, optionally,
     everyone else's -- outline + a floating label with distance.
--]]

local genv = (typeof(getgenv) == "function") and getgenv() or _G
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local CAS = game:GetService("ContextActionService")
local VIM = game:GetService("VirtualInputManager")
local RunService = game:GetService("RunService")
local LP = Players.LocalPlayer

----------------------------------------------------------------------
-- 1) AUTO SK8 TRICK
----------------------------------------------------------------------
genv.VeeAutoTrick = genv.VeeAutoTrick or { Enabled = false, Debug = false }
local CFG = genv.VeeAutoTrick

local VEE_BEHAVIOR
pcall(function()
    local a = RS:FindFirstChild("Assets")
    local s = a and a:FindFirstChild("Survivors")
    local v = s and s:FindFirstChild("Veeronica")
    VEE_BEHAVIOR = v and v:FindFirstChild("Behavior")
end)

local function skating()
    local ok, info = pcall(function() return CAS:GetAllBoundActionInfo() end)
    return ok and info ~= nil and info["TrickInput"] ~= nil
end

local function trickWindowOpen()
    if not VEE_BEHAVIOR then return false end
    local ok, h = pcall(function() return VEE_BEHAVIOR:FindFirstChildOfClass("Highlight") end)
    if not ok or not h then return false end
    local adornee = h.Adornee
    if not adornee then return false end
    local char = LP.Character
    return char ~= nil and (adornee == char or adornee:IsDescendantOf(char) or char:IsDescendantOf(adornee))
end

local function tapTrick()
    pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.Space, false, game) end)
    task.wait(0.045)
    pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.Space, false, game) end)
end

local myGen = (genv.__VeeTrickGen or 0) + 1
genv.__VeeTrickGen = myGen
task.spawn(function()
    while genv.__VeeTrickGen == myGen do
        if CFG.Enabled and skating() and trickWindowOpen() then
            tapTrick()
            task.wait(0.14)
        else
            task.wait(0.05)
        end
    end
end)

----------------------------------------------------------------------
-- 2) SPRAY ESP
----------------------------------------------------------------------
genv.VeeSprayESP = genv.VeeSprayESP or { Mine = false, Others = false }
local ESP = genv.VeeSprayESP

local MINE_COLOR  = Color3.fromRGB(241, 85, 255)   -- Vee pink = yours
local OTHER_COLOR = Color3.fromRGB(80, 200, 255)   -- cyan = others

-- holder for our adornments (gethui() can throw on some states -> fall back)
local holder = Instance.new("Folder")
holder.Name = "VeeSprayESP"
do
    local ok = pcall(function() holder.Parent = (typeof(gethui) == "function") and gethui() or nil end)
    if not ok or not holder.Parent then
        pcall(function() holder.Parent = game:GetService("CoreGui") end)
    end
end

local active = {}  -- [model] = { hl, bb, dist, mine }

local function sprayModels()
    local list = {}
    local map = workspace:FindFirstChild("Map")
    local ingame = map and map:FindFirstChild("Ingame")
    if not ingame then return list end
    for _, m in ipairs(ingame:GetChildren()) do
        if m:IsA("Model") and m.PrimaryPart and tostring(m.Name):match("^(.+)Spray$") then
            list[#list + 1] = m
        end
    end
    return list
end

local function makeEsp(model, mine)
    local color = mine and MINE_COLOR or OTHER_COLOR
    local hl = Instance.new("Highlight")
    hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    hl.FillColor = color
    hl.FillTransparency = 0.55
    hl.OutlineColor = color
    hl.OutlineTransparency = 0
    hl.Adornee = model
    hl.Parent = holder

    local bb = Instance.new("BillboardGui")
    bb.Name = "SprayTag"
    bb.Adornee = model.PrimaryPart
    bb.Size = UDim2.fromOffset(130, 36)
    bb.StudsOffset = Vector3.new(0, 1.6, 0)
    bb.AlwaysOnTop = true
    bb.MaxDistance = 1200
    bb.Parent = holder

    local title = Instance.new("TextLabel")
    title.BackgroundTransparency = 1
    title.Size = UDim2.new(1, 0, 0.58, 0)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 14
    title.TextColor3 = color
    title.TextStrokeTransparency = 0.35
    title.Text = mine and "YOUR SPRAY" or "SPRAY"
    title.Parent = bb

    local dist = Instance.new("TextLabel")
    dist.BackgroundTransparency = 1
    dist.Position = UDim2.new(0, 0, 0.58, 0)
    dist.Size = UDim2.new(1, 0, 0.42, 0)
    dist.Font = Enum.Font.Gotham
    dist.TextSize = 12
    dist.TextColor3 = Color3.fromRGB(235, 240, 248)
    dist.TextStrokeTransparency = 0.5
    dist.Text = ""
    dist.Parent = bb

    return { hl = hl, bb = bb, dist = dist, mine = mine }
end

local function removeEsp(model)
    local e = active[model]
    if e then
        pcall(function() e.hl:Destroy() end)
        pcall(function() e.bb:Destroy() end)
        active[model] = nil
    end
end

local sgen = (genv.__VeeSprayGen or 0) + 1
genv.__VeeSprayGen = sgen
task.spawn(function()
    while genv.__VeeSprayGen == sgen do
        local char = LP.Character
        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        local want = {}

        if ESP.Mine or ESP.Others then
            for _, m in ipairs(sprayModels()) do
                local owner = tostring(m.Name):match("^(.+)Spray$")
                local mine = (owner == LP.Name)
                if (mine and ESP.Mine) or (not mine and ESP.Others) then
                    want[m] = mine
                end
            end
        end

        for m, mine in pairs(want) do
            local e = active[m]
            if not e then
                active[m] = makeEsp(m, mine)
                e = active[m]
            elseif e.mine ~= mine then
                removeEsp(m)
                active[m] = makeEsp(m, mine)
                e = active[m]
            end
            if hrp and m.PrimaryPart then
                local d = (m.PrimaryPart.Position - hrp.Position).Magnitude
                e.dist.Text = string.format("%d studs", math.floor(d + 0.5))
            end
        end

        for m in pairs(active) do
            if not want[m] or not m.Parent then removeEsp(m) end
        end

        task.wait(0.2)
    end
    for m in pairs(active) do removeEsp(m) end  -- cleanup when superseded
end)

genv.__FosakenedVeeTrickHooked = true
