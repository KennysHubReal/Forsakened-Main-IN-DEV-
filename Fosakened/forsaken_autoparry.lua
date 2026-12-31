--[[
  Forsaken - Guest 1337 Auto-Parry Helper (+ hitbox viewer)
  ---------------------------------------------------------
  Parry:
    Guest 1337's parry is the "Block" ability (key Q by default). It only parries
    the killer's BASIC M1 attack. This watches every other character's animator
    and, when one in range plays a known M1 animation, presses Block for you.

  Hitbox viewer:
    The game spawns a real (invisible) Part named "<Killer>Hitbox" in
    workspace.Hitboxes for every attack it checks. We reveal a copy of it, so you
    see the EXACT hitbox the game used (size/shape/position), flashing for ~0.5s.

  Limits:
    * Block has a ~27s cooldown, so only ONE parry per ~27s.
    * You must be playing Guest 1337 for Block to exist.
    * Re-running this script safely replaces the previous instance.

  While running:
    getgenv().AutoParry.Config.Enabled    = false  -- pause parrying
    getgenv().AutoParry.Config.ShowHitbox = false  -- hide hitbox boxes
    getgenv().AutoParry.Config.ShowRange  = true   -- also show the parry range sphere
    getgenv().AutoParry.Stop()                     -- fully stop & clean up
]]

local Players    = game:GetService("Players")
local VIM        = game:GetService("VirtualInputManager")
local RS         = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Debris     = game:GetService("Debris")
local LP         = Players.LocalPlayer

----------------------------------------------------------------------
-- CONFIG
----------------------------------------------------------------------
local CONFIG = {
    Enabled       = true,
    Key           = Enum.KeyCode.Q,
    Range         = 24,     -- default forward reach (studs) before a real hitbox is learned
    StrikeRange   = 15,     -- if the killer swings while this close + facing you, block NOW
    HalfWidth     = 5,      -- default swing half-width to the sides
    HalfHeight    = 7,      -- default vertical half-extent
    BackReach     = 2.5,    -- small allowance behind (point-blank)
    FaceDot       = 0.15,   -- killer must be roughly facing you to count as a threat
    ThreatWindow  = 2.5,    -- after an M1, keep tracking this killer this long (they may run in)
    BlockLead     = 0.18,   -- press block this many seconds before contact (block startup)
    BodyMargin    = 3,      -- your body radius added to the hit box
    LearnHitboxes = true,   -- learn each killer's real hitbox from spawned hitboxes
    PressCooldown = 0.25,
    ReleaseAfter  = 0.04,
    TargetName    = nil,
    Debug         = false,

    -- Hitbox viewer (the REAL hitbox parts the game spawns), colour-coded by owner
    ShowHitbox        = true,
    HideOwnHitbox     = false,              -- true = don't draw your own hitboxes at all
    KillerColor       = Color3.fromRGB(255, 40, 40),   -- the killer
    OwnColor          = Color3.fromRGB(40, 255, 90),   -- you
    OtherColor        = Color3.fromRGB(255, 210, 0),   -- other survivors
    HitboxTransparency= 0.55,
    HitboxLinger      = 0.5,                -- seconds to keep each box visible

    -- Optional: the parry detection-range sphere around you
    ShowRange         = false,
    RangeColor        = Color3.fromRGB(0, 170, 255),
}

----------------------------------------------------------------------
-- boot / clean previous instance
----------------------------------------------------------------------
local genv = (typeof(getgenv) == "function") and getgenv() or _G
genv.AutoParry = genv.AutoParry or {}
local AP = genv.AutoParry
if type(AP.Stop) == "function" then pcall(AP.Stop) end

local conns     = {}
local hooked    = setmetatable({}, { __mode = "k" })
local lastPress = 0

local function dbg(...) if CONFIG.Debug then print("[AutoParry]", ...) end end
local function myRoot()
    local c = LP.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

-- Util is used to tell whether a hitbox owner is the killer
local _okUtil, Util = pcall(function() return require(RS.Modules.Utilities.Util) end)
local function isKiller(plr)
    if not (plr and _okUtil and Util) then return false end
    local ok, res = pcall(function() return Util:IsPlayerKiller(plr) end)
    return ok and res == true
end

----------------------------------------------------------------------
-- accurate hit detection: learn each killer's real attack box, then
-- test our (predicted) position against an ORIENTED box in front of
-- the killer instead of a dumb radius circle.
----------------------------------------------------------------------
local reachCache = {}   -- playerName -> { offset = Vector3 (killer-local), size = Vector3 }

local function learnHitbox(part)
    if not CONFIG.LearnHitboxes then return end
    if not (part and part:IsA("BasePart")) then return end
    local who = part.Name:match("^(.-)Hitbox$")
    if not who or who == LP.Name then return end
    local owner = Players:FindFirstChild(who)
    if not (owner and isKiller(owner)) then return end
    local ch = owner.Character
    local kr = ch and ch:FindFirstChild("HumanoidRootPart")
    if not kr then return end
    -- store the hitbox position/size relative to the killer's facing
    reachCache[who] = { offset = kr.CFrame:PointToObjectSpace(part.Position), size = part.Size }
end

-- how fast the gap to the killer is shrinking -> how far they'll move before
-- the block is active, so we can press BEFORE contact (block has startup).
local function closingLead(myR, kr)
    local to = myR.Position - kr.Position
    local dist = to.Magnitude
    if dist < 0.01 then return 0 end
    local rel = kr.AssemblyLinearVelocity - myR.AssemblyLinearVelocity
    local closing = -rel:Dot(to.Unit)         -- + when they're closing on us
    if closing <= 0 then return 0 end
    return closing * CONFIG.BlockLead
end

-- Is the killer's attack hitbox (reconstructed at their CURRENT position, so it
-- "drags" with them) about to contain us? This is what makes a run-in M1 block
-- at the moment of contact instead of once at the swing start.
local function hittingUs(char, plr)
    local myR = myRoot()
    local kr = char and char:FindFirstChild("HumanoidRootPart")
    if not (myR and kr) then return false end
    local lead = closingLead(myR, kr)
    local lp = kr.CFrame:PointToObjectSpace(myR.Position)   -- +X right, +Y up, -Z forward
    local learned = plr and reachCache[plr.Name]
    if learned then
        local d = lp - learned.offset
        local e = learned.size * 0.5
        return math.abs(d.X) <= e.X + CONFIG.BodyMargin
           and math.abs(d.Y) <= e.Y + CONFIG.BodyMargin
           and math.abs(d.Z) <= e.Z + CONFIG.BodyMargin + lead
    end
    -- no real hitbox learned yet: oriented default box that grows with closing speed
    local forward = -lp.Z
    return forward >= -CONFIG.BackReach and forward <= CONFIG.Range + lead
       and math.abs(lp.X) <= CONFIG.HalfWidth + CONFIG.BodyMargin
       and math.abs(lp.Y) <= CONFIG.HalfHeight
end

-- Are we already inside melee range of a killer that is facing us? If a killer
-- swings its M1 while this is true, the hit will land within Block's 1s window,
-- so we block IMMEDIATELY (handles fast point-blank M1s - JohnDoe, 1x1x1x1, Noli
-- etc.) instead of waiting for a frame-perfect contact test that can arrive late.
-- Deliberately uses plain distance + facing (not the fragile learned-box test),
-- so odd per-killer hitbox geometry can't make it miss.
local function inStrikeZone(char, plr)
    local myR = myRoot()
    local kr = char and char:FindFirstChild("HumanoidRootPart")
    if not (myR and kr) then return false end
    local to = myR.Position - kr.Position
    local dist = to.Magnitude
    local reach = CONFIG.StrikeRange
    local learned = plr and reachCache[plr.Name]
    if learned then   -- once we know the real reach, honour it if it's longer
        reach = math.max(reach, math.abs(learned.offset.Z) + learned.size.Z * 0.5 + CONFIG.BodyMargin)
    end
    if dist > reach then return false end
    if dist > 0.01 and kr.CFrame.LookVector:Dot(to.Unit) < CONFIG.FaceDot then return false end
    return true
end

----------------------------------------------------------------------
-- M1 whitelist (every killer's basic-attack animation ids)
----------------------------------------------------------------------
local M1Ids = {}
do
    local function isM1Key(k)
        return k:match("^Slash%d*$") or k:match("^EnragedSlash%d*$")
            or k:match("^Stab%d*$")  or k:match("^EnragedStab%d*$")
            or k:match("^Swipe%d*$") or k:match("^M1") or k:match("^Attack%d*$")
    end
    local function add(v)
        if typeof(v) == "string" then
            M1Ids[v] = true
        elseif typeof(v) == "table" then
            for _, x in pairs(v) do if typeof(x) == "string" then M1Ids[x] = true end end
        end
    end
    local function scan(folder)
        local cfgInst = folder:FindFirstChild("Config")
        if not cfgInst then return end
        local ok, cfg = pcall(require, cfgInst)
        if not (ok and type(cfg) == "table" and type(cfg.Animations) == "table") then return end
        local anims = cfg.Animations
        for k, v in pairs(anims) do if isM1Key(k) then add(v) end end
        local behInst = folder:FindFirstChild("Behavior")
        if behInst then
            local okB, beh = pcall(require, behInst)
            if okB and type(beh) == "table" and type(beh.Abilities) == "table" then
                for name, ab in pairs(beh.Abilities) do
                    if type(ab) == "table" and ab.KeybindType == "MainAbility" and anims[name] then
                        add(anims[name])
                    end
                end
            end
        end
    end
    local assets = RS:FindFirstChild("Assets")
    local killers = assets and assets:FindFirstChild("Killers")
    if killers then for _, f in ipairs(killers:GetChildren()) do scan(f) end end
    local skins = assets and assets:FindFirstChild("Skins")
    skins = skins and skins:FindFirstChild("Killers")
    if skins then
        for _, kf in ipairs(skins:GetChildren()) do
            for _, sk in ipairs(kf:GetChildren()) do scan(sk) end
        end
    end
end
local M1Count = 0; for _ in pairs(M1Ids) do M1Count = M1Count + 1 end

----------------------------------------------------------------------
-- HITBOX VIEWER: reveal a copy of each real hitbox part the game spawns
----------------------------------------------------------------------
local function revealHitbox(part)
    if not CONFIG.ShowHitbox then return end
    if not (part and part:IsA("BasePart")) then return end
    -- the game names them "<PlayerName>Hitbox"
    local who = part.Name:match("^(.-)Hitbox$")
    if not who then return end

    local isOwn = (who == LP.Name)
    if CONFIG.HideOwnHitbox and isOwn then return end

    -- classify owner -> colour
    local color, label
    if isOwn then
        color, label = CONFIG.OwnColor, "you"
    else
        local owner = Players:FindFirstChild(who)
        if owner and isKiller(owner) then
            color, label = CONFIG.KillerColor, "KILLER"
        elseif owner then
            color, label = CONFIG.OtherColor, "survivor"
        else
            -- non-player source (minion/clone/etc.) - treat as hostile
            color, label = CONFIG.KillerColor, "npc"
        end
    end

    local box = Instance.new("Part")
    box.Name          = "AP_HitboxView"
    box.Anchored      = true
    box.CanCollide    = false
    box.CanQuery      = false
    box.CanTouch      = false
    box.CastShadow    = false
    box.Shape         = part.Shape
    box.Size          = part.Size
    box.CFrame        = part.CFrame
    box.Color         = color
    box.Material      = Enum.Material.ForceField
    box.Transparency  = CONFIG.HitboxTransparency
    box.Parent        = workspace
    -- always-on-top highlight so the hitbox is clearly visible even through walls
    local hl = Instance.new("Highlight")
    hl.Adornee = box; hl.FillColor = color; hl.OutlineColor = color
    hl.FillTransparency = 0.55; hl.OutlineTransparency = 0
    hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    hl.Parent = box
    -- clamp the on-screen time so a stale/short config value can't make it blink by
    Debris:AddItem(box, math.max(0.45, CONFIG.HitboxLinger))
    dbg(("hitbox from %s [%s]  size=%s"):format(who, label, tostring(part.Size)))
end

local function watchFolder(folder)
    conns[#conns+1] = folder.ChildAdded:Connect(function(c) learnHitbox(c); revealHitbox(c) end)
    for _, c in ipairs(folder:GetChildren()) do learnHitbox(c); revealHitbox(c) end
end
do
    local hf = workspace:FindFirstChild("Hitboxes")
    if hf then
        watchFolder(hf)
    else
        local c
        c = workspace.ChildAdded:Connect(function(child)
            if child.Name == "Hitboxes" then
                watchFolder(child)
                if c then c:Disconnect() end
            end
        end)
        conns[#conns+1] = c
    end
end

----------------------------------------------------------------------
-- Optional parry-range sphere
----------------------------------------------------------------------
local sphere = Instance.new("Part")
sphere.Name = "AP_RangeSphere"; sphere.Shape = Enum.PartType.Ball
sphere.Anchored = true; sphere.CanCollide = false; sphere.CanQuery = false
sphere.CanTouch = false; sphere.CastShadow = false
sphere.Material = Enum.Material.ForceField; sphere.Transparency = 1
sphere.Color = CONFIG.RangeColor
sphere.Parent = workspace
conns[#conns+1] = RunService.Heartbeat:Connect(function()
    if not CONFIG.ShowRange then sphere.Transparency = 1; return end
    local root = myRoot()
    if not root then sphere.Transparency = 1; return end
    local d = CONFIG.Range * 2
    sphere.Size = Vector3.new(d, d, d)
    sphere.CFrame = CFrame.new(root.Position)
    sphere.Color = CONFIG.RangeColor
    sphere.Transparency = 0.8
end)

----------------------------------------------------------------------
-- parry detection
----------------------------------------------------------------------
-- Block (Q) only exists on Guest 1337 -- never fire it on any other survivor,
-- or we'd waste their Q ability every time the killer swings.
local function isGuest()
    local c = LP.Character
    if not c then return false end
    return c.Name == "Guest1337" or c.Name:find("Guest") ~= nil
end

local function pressBlock()
    if not isGuest() then return end
    VIM:SendKeyEvent(true, CONFIG.Key, false, game)
    task.delay(CONFIG.ReleaseAfter, function()
        VIM:SendKeyEvent(false, CONFIG.Key, false, game)
    end)
end

-- active M1 threats: char -> { expiry = clock, plr = player }
local threats = {}

-- an M1 animation just marks the killer as a live threat; the monitor below
-- decides WHEN to block (at contact), so a run-in after the swing still lands.
local function onSwing(char, track)
    if not CONFIG.Enabled then return end
    if char == LP.Character then return end
    local plr = Players:GetPlayerFromCharacter(char)
    if CONFIG.TargetName and (not plr or plr.Name ~= CONFIG.TargetName) then return end
    local anim = track.Animation
    local id = anim and anim.AnimationId
    if not (id and M1Ids[id]) then return end
    -- already in melee range + facing us: the hit lands within Block's 1s window,
    -- so block right now (reliable for fast point-blank M1s).
    if inStrikeZone(char, plr) then
        if tick() - lastPress >= CONFIG.PressCooldown then
            lastPress = tick()
            pressBlock()
            dbg("parry (on swing) vs", plr and plr.Name or "?")
        end
        return
    end
    -- otherwise they swung from range: track them and block the moment they reach us.
    threats[char] = { expiry = os.clock() + CONFIG.ThreatWindow, plr = plr }
end

-- per-frame monitor: track every live threat's moving hitbox and block the
-- instant it's about to reach us.
conns[#conns+1] = RunService.Heartbeat:Connect(function()
    if not CONFIG.Enabled then return end
    local nowc = os.clock()
    for char, info in pairs(threats) do
        if nowc > info.expiry or not char.Parent or char == LP.Character then
            threats[char] = nil
        elseif hittingUs(char, info.plr) then
            if tick() - lastPress >= CONFIG.PressCooldown then
                lastPress = tick()
                pressBlock()
                dbg("parry vs", info.plr and info.plr.Name or "?",
                    (info.plr and reachCache[info.plr.Name]) and "[learned]" or "[default]")
            end
            threats[char] = nil   -- one block per swing
        end
    end
end)

local function hookChar(char)
    if char == LP.Character then return end
    task.spawn(function()
        local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 8)
        if not hum then return end
        local animator = hum:FindFirstChildOfClass("Animator") or hum:WaitForChild("Animator", 8)
        if not animator or hooked[animator] then return end
        hooked[animator] = true
        conns[#conns+1] = animator.AnimationPlayed:Connect(function(track)
            onSwing(char, track)
        end)
    end)
end

local function hookPlayer(p)
    if p == LP then return end
    conns[#conns+1] = p.CharacterAdded:Connect(hookChar)
    if p.Character then hookChar(p.Character) end
end

for _, p in ipairs(Players:GetPlayers()) do hookPlayer(p) end
conns[#conns+1] = Players.PlayerAdded:Connect(hookPlayer)

----------------------------------------------------------------------
-- public handle
----------------------------------------------------------------------
AP.Config = CONFIG
AP.M1Ids  = M1Ids
AP.Stop = function()
    for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    conns = {}
    pcall(function() sphere:Destroy() end)
    for _, b in ipairs(workspace:GetChildren()) do
        if b.Name == "AP_HitboxView" then b:Destroy() end
    end
    AP.Stop = nil
    print("[AutoParry] stopped.")
end

print(("[AutoParry] ACTIVE | key=%s range=%d M1anims=%d | hitboxView=%s")
    :format(CONFIG.Key.Name, CONFIG.Range, M1Count, tostring(CONFIG.ShowHitbox)))
