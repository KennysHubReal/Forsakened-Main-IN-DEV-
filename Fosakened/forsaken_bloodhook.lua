--[[
  Auto Bloodhook - Nosferatu hook tug-of-war QTE
  --------------------------------------------------------------------
  When Nosferatu lands Bloodhook, a tug-of-war QTE starts: the client
  decides whether your key press was correct and sends a boolean to the
  server (connection "{NosferatuName}NosHookQTE"). Pulling toward you =
  escape. This auto-sends "correct" repeatedly while the QTE is up, so
  you win the tug and slip the hook. The QTE UI is a frame named "QTE"
  cloned into PlayerGui.TemporaryUI; we fire only while it exists.
--]]

local genv = (typeof(getgenv) == "function") and getgenv() or _G
genv.BloodhookAuto = genv.BloodhookAuto or { Enabled = false }
local CFG = genv.BloodhookAuto

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local LP = Players.LocalPlayer

local Network, Util
pcall(function() Network = require(RS.Modules.Network.Network) end)
pcall(function() Util = require(RS.Modules.Utilities.Util) end)

-- the Nosferatu's player name (the connection key uses the killer's name)
local function killerName()
    if Util then
        for _, p in ipairs(Players:GetPlayers()) do
            local ok, isK = pcall(function() return Util:IsPlayerKiller(p) end)
            if ok and isK then return p.Name end
        end
    end
    local pl = workspace:FindFirstChild("Players")
    local k = pl and pl:FindFirstChild("Killers")
    if k then
        local c = k:GetChildren()[1]
        if c then return c.Name end
    end
    return nil
end

-- the Bloodhook QTE UI is a frame named "QTE" under our TemporaryUI
local function qteActive()
    local gui = LP:FindFirstChild("PlayerGui")
    local tmp = gui and gui:FindFirstChild("TemporaryUI")
    return tmp ~= nil and tmp:FindFirstChild("QTE") ~= nil
end

local function sendWin(name)
    if not Network then return end
    pcall(function()
        Network:FireServerConnection(name .. "NosHookQTE", "REMOTE_EVENT", true)
    end)
end

genv.__BloodhookGen = (genv.__BloodhookGen or 0) + 1
local myGen = genv.__BloodhookGen
task.spawn(function()
    while genv.__BloodhookGen == myGen do
        if CFG.Enabled and qteActive() then
            local name = killerName()
            if name then
                sendWin(name)
                task.wait(0.12)
            else
                task.wait(0.2)
            end
        else
            task.wait(0.15)
        end
    end
end)

genv.__FosakenedBloodhookHooked = true
