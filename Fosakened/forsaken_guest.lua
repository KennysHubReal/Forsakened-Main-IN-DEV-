--[[
  Guest 1337 - Punch aimbot (punch-triggered)
  --------------------------------------------------------------------
  Only locks on WHILE you're punching. Guest's Punch/ParryPunch plays a
  specific animation; we watch for it, snap the camera onto the nearest
  killer for the duration of that punch, then release the moment the
  punch animation ends. No lingering lock the rest of the time.
--]]

local genv = (typeof(getgenv) == "function") and getgenv() or _G
genv.GuestAimbot = genv.GuestAimbot or { Enabled = false, Range = 28, Smooth = 0.35 }
local CFG = genv.GuestAimbot

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local LP = Players.LocalPlayer

-- Punch + ParryPunch share this animation id (from Guest1337 Config)
local PUNCH_ANIM = "87259391926321"

local aiming = false      -- true only while a punch animation is active
local aimUntil = 0        -- safety cap so the lock can never get stuck on

-- nearest living killer within CFG.Range of fromPos
local function nearestKiller(fromPos)
    local pl = workspace:FindFirstChild("Players")
    local killers = pl and pl:FindFirstChild("Killers")
    if not killers then return nil end
    local best, bestd
    local range = CFG.Range or 28
    for _, m in ipairs(killers:GetChildren()) do
        if m:IsA("Model") then
            local hrp = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
            local hum = m:FindFirstChildOfClass("Humanoid")
            if hrp and hum and hum.Health > 0 then
                local d = (hrp.Position - fromPos).Magnitude
                if d <= range and (not bestd or d < bestd) then
                    best, bestd = hrp, d
                end
            end
        end
    end
    return best
end

-- aim the camera, but ONLY while a punch is active
local BIND = "FosakenedGuestAim"
pcall(function() RunService:UnbindFromRenderStep(BIND) end)
RunService:BindToRenderStep(BIND, Enum.RenderPriority.Camera.Value + 1, function()
    if not (CFG.Enabled and aiming) then return end
    if os.clock() > aimUntil then aiming = false; return end
    local char = LP.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if not hrp then return end
    local target = nearestKiller(hrp.Position)
    if not target then return end
    local a = math.clamp(CFG.Smooth or 0.35, 0.05, 1)

    -- aim the camera at the killer (visual + charge direction)
    local cam = workspace.CurrentCamera
    if cam then
        cam.CFrame = cam.CFrame:Lerp(CFrame.lookAt(cam.CFrame.Position, target.Position), a)
    end

    -- turn the BODY to face the killer too: Guest's punch hit is resolved
    -- from his facing, so the camera alone won't land it. Yaw only (level).
    local flat = Vector3.new(target.Position.X, hrp.Position.Y, target.Position.Z)
    if (flat - hrp.Position).Magnitude > 0.1 then
        hrp.CFrame = hrp.CFrame:Lerp(CFrame.lookAt(hrp.Position, flat), math.max(a, 0.5))
    end
end)

-- drop any hooks from a previous run
if genv.__GuestConns then
    for _, c in ipairs(genv.__GuestConns) do pcall(function() c:Disconnect() end) end
end
genv.__GuestConns = {}

-- watch the character's animator for the punch animation
local function hookChar(char)
    local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
    local animator = hum and (hum:FindFirstChildOfClass("Animator") or hum:WaitForChild("Animator", 5))
    if not animator then return end
    local c = animator.AnimationPlayed:Connect(function(track)
        local anim = track and track.Animation
        if anim and string.find(tostring(anim.AnimationId), PUNCH_ANIM, 1, true) then
            aiming = true
            aimUntil = os.clock() + 1.5   -- safety cap in case Stopped never fires
            local stopConn
            stopConn = track.Stopped:Connect(function()
                aiming = false
                if stopConn then stopConn:Disconnect() end
            end)
        end
    end)
    table.insert(genv.__GuestConns, c)
end

table.insert(genv.__GuestConns, LP.CharacterAdded:Connect(hookChar))
if LP.Character then hookChar(LP.Character) end

genv.__FosakenedGuestHooked = true
