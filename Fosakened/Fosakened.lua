do local ok,err = pcall(function()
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

end) if not ok then warn('[Fosakened] section error (forsaken_autoparry.lua): '..tostring(err)) end end

do local ok,err = pcall(function()
--[[
  Fosakened - Auto-complete Generators
  ------------------------------------------------------------------
  Solves the gen minigames the moment they open on you (you still walk up
  and start the puzzle yourself). Humane pacing: waits a randomized delay
  before solving so it's not an instant / perfectly-even solve.

  WARNING: Forsaken's rules list "Generator exploits (instant or perfectly
  even solves)" as an INSTANT PERMANENT BAN, and they detect it server-side.
  Randomized pacing lowers the signature; it does NOT make this safe.

  Types:
    Connect (Wires)  - pairs same-coloured blobs            -> one-shot Submit
    Flow             - non-overlapping paths between pairs   -> one-shot Submit
    Lock (Pop lock)  - presses when the pointer is on target -> timed presses
    Gear             - needs gears collected around the map  -> best effort
]]

local Players    = game:GetService("Players")
local RS         = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local LP         = Players.LocalPlayer

local genv = (typeof(getgenv) == "function") and getgenv() or _G
genv.FosakenedGens = genv.FosakenedGens or { Enabled = false, MinDelay = 3, MaxDelay = 6, Debug = false }
local CFG = genv.FosakenedGens

-- stop a previous instance
if type(genv.__FosakenedGensStop) == "function" then pcall(genv.__FosakenedGensStop) end
local conns = {}
local function dbg(...) if CFG.Debug then print("[AutoGen]", ...) end end
local function rdelay() return CFG.MinDelay + math.random() * math.max(0, CFG.MaxDelay - CFG.MinDelay) end

----------------------------------------------------------------------
-- SOLVERS (pure functions, unit-testable)
----------------------------------------------------------------------
-- Connect: Blobs[i] = colour; pair each colour's two blobs.
local function solveConnect(blobs)
    local firstOf, pairs_ = {}, {}
    for i, color in pairs(blobs) do
        if firstOf[color] then
            pairs_[#pairs_ + 1] = { firstOf[color], i }
            firstOf[color] = nil
        else
            firstOf[color] = i
        end
    end
    return pairs_
end

-- Flow: route non-overlapping adjacent paths between each pair of dots on a
-- size x size grid. Unified backtracking: route pair 1 fully, recurse to pair 2,
-- etc.; on any downstream failure, backtrack and try the next route.
local function solveFlow(size, pairsList)
    local function rc(cell) return (cell - 1) // size, (cell - 1) % size end
    local function neighbors(cell, goal)
        local r, c = rc(cell)
        local out = {}
        if r > 0        then out[#out+1] = cell - size end
        if r < size - 1 then out[#out+1] = cell + size end
        if c > 0        then out[#out+1] = cell - 1 end
        if c < size - 1 then out[#out+1] = cell + 1 end
        local gr, gc = rc(goal)
        table.sort(out, function(x, y)
            local xr,xc = rc(x); local yr,yc = rc(y)
            return (math.abs(xr-gr)+math.abs(xc-gc)) < (math.abs(yr-gr)+math.abs(yc-gc))
        end)
        return out
    end
    local used = {}                       -- cell -> true (committed interiors + all dots)
    for _, p in ipairs(pairsList) do used[p[1]] = true; used[p[2]] = true end
    local paths = {}
    local steps, CAP = 0, 400000   -- ~<1s worst case; real puzzles solve instantly

    local function extend(idx, cur, goal, path)
        steps = steps + 1
        if steps > CAP then return "cap" end
        if cur == goal then
            paths[idx] = { table.unpack(path) }
            if idx == #pairsList then return true end
            local np = pairsList[idx + 1]
            local r = extend(idx + 1, np[1], np[2], { np[1] })
            if r == true or r == "cap" then return r end
            paths[idx] = nil
            return false
        end
        for _, nb in ipairs(neighbors(cur, goal)) do
            if nb == goal then
                path[#path + 1] = nb
                local r = extend(idx, nb, goal, path)
                if r == true or r == "cap" then return r end
                path[#path] = nil
            elseif not used[nb] then
                used[nb] = true; path[#path + 1] = nb
                local r = extend(idx, nb, goal, path)
                if r == true or r == "cap" then return r end
                path[#path] = nil; used[nb] = false
            end
        end
        return false
    end

    local f = pairsList[1]
    if not f then return {} end
    local r = extend(1, f[1], f[2], { f[1] })
    if r == true then return paths end
    return nil
end

----------------------------------------------------------------------
-- intercept via MinigameController (the one hookable, central point).
-- Each minigame object stores its lifecycle handlers in a proxied table
-- that isn't readable, so we hook the controller instead: RegisterProperties
-- hands us the live Properties when a puzzle opens, and FireServer(index,
-- sessionId, event, data) is exactly how the game submits a solve.
----------------------------------------------------------------------
local MC = require(RS.Systems.Player.MinigameController)
local LockBoard = select(2, pcall(function() return require(RS.Modules.Minigames.LockBoard) end))
local solved = {}   -- sessionId -> true (solve each puzzle once)

local function propGet(props, key)
    local ok, v = pcall(function() return props:Get(key) end)
    if ok then return v end
    return nil
end
local function waitFor(fn, secs)   -- poll until fn() is truthy or timeout
    local t = os.clock()
    local v = fn()
    while not v and os.clock() - t < (secs or 6) do task.wait(0.2); v = fn() end
    return v
end

local function doConnect(index, sessionId, props)
    local blobs = waitFor(function()
        local b = propGet(props, "Blobs"); return (type(b) == "table" and next(b) ~= nil) and b or nil
    end, 6)
    if not blobs then return end
    task.wait(rdelay())
    if not CFG.Enabled then return end
    MC:FireServer(index, sessionId, "Submit", solveConnect(blobs))
    dbg("Connect submitted")
end

local function doFlow(index, sessionId, props)
    local prs = waitFor(function()
        local p = propGet(props, "Pairs"); return (type(p) == "table" and next(p) ~= nil) and p or nil
    end, 6)
    local size = propGet(props, "GridSize")
    if not prs or type(size) ~= "number" then return end
    local sol = solveFlow(size, prs)
    if not sol then dbg("Flow: no solution found"); return end
    task.wait(rdelay())
    if not CFG.Enabled then return end
    MC:FireServer(index, sessionId, "Submit", sol)
    dbg("Flow submitted")
end

local function doLock(index, sessionId, props)
    if not LockBoard then return end
    local cfg = waitFor(function()
        local c = propGet(props, "Config"); return (type(c) == "table" and type(c.Seed) == "number") and c or nil
    end, 6)
    if not cfg then return end
    task.wait(rdelay())                      -- humane: don't start pressing instantly
    if not CFG.Enabled then return end
    local board = LockBoard.new(cfg)
    local c
    c = RunService.Heartbeat:Connect(function()
        if not CFG.Enabled then c:Disconnect(); return end
        if board:IsBroken() then c:Disconnect(); return end
        local now = workspace:GetServerTimeNow()
        if board:IsOnTarget(board:AngleAt(now)) then
            if board:Press(now) then MC:FireServer(index, sessionId, "Press", now) end
        end
    end)
    conns[#conns + 1] = c
end

local function dispatch(index, sessionId, props)
    if solved[sessionId] then return end
    -- confirm it's OUR puzzle (FixerUserId can populate a moment late)
    local mine = waitFor(function() return propGet(props, "FixerUserId") == LP.UserId end, 6)
    if not mine then return end
    solved[sessionId] = true
    if propGet(props, "Blobs") ~= nil then
        doConnect(index, sessionId, props)
    elseif propGet(props, "GridSize") ~= nil then
        doFlow(index, sessionId, props)
    elseif propGet(props, "Config") ~= nil then
        doLock(index, sessionId, props)
    else
        dbg("Gear/other puzzle - needs gears, solve manually")
    end
end

-- install controller hooks (idempotent across re-runs)
if MC.__fsOrigReg then MC.RegisterProperties = MC.__fsOrigReg end
MC.__fsOrigReg = MC.RegisterProperties
MC.RegisterProperties = function(self, index, sessionId, props, ...)
    local r = MC.__fsOrigReg(self, index, sessionId, props, ...)
    if CFG.Enabled and props then
        task.spawn(function() pcall(dispatch, index, sessionId, props) end)
    end
    return r
end

if MC.__fsOrigUnreg then MC.UnregisterProperties = MC.__fsOrigUnreg end
MC.__fsOrigUnreg = MC.UnregisterProperties
MC.UnregisterProperties = function(self, index, sessionId, ...)
    solved[sessionId] = nil
    return MC.__fsOrigUnreg(self, index, sessionId, ...)
end

genv.__FosakenedGensHooked = true
genv.__FosakenedGensStop = function()
    for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    conns = {}
end
genv.FosakenedSolveConnect = solveConnect   -- exposed for testing
genv.FosakenedSolveFlow    = solveFlow

print("[AutoGen] ready | enable via getgenv().FosakenedGens.Enabled = true")

end) if not ok then warn('[Fosakened] section error (forsaken_autogen.lua): '..tostring(err)) end end

do local ok,err = pcall(function()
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

end) if not ok then warn('[Fosakened] section error (forsaken_veetrick.lua): '..tostring(err)) end end

do local ok,err = pcall(function()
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

end) if not ok then warn('[Fosakened] section error (forsaken_guest.lua): '..tostring(err)) end end

do local ok,err = pcall(function()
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

end) if not ok then warn('[Fosakened] section error (forsaken_bloodhook.lua): '..tostring(err)) end end

do local ok,err = pcall(function()
--[[
  Fosakened - dashboard UI (replica) + Parry control tab
  ------------------------------------------------------
  * Fosakened tab : Lobby card + Live Stats (FPS/Ping/KillerChance/Money/Players).
  * Parry tab     : controls for the auto-parry / hitbox viewer, bound to
                    getgenv().AutoParry.Config (load forsaken_autoparry.lua too).
  Drag the top bar to move. ✕ hides it. Re-running replaces the previous UI.
]]

local Players    = game:GetService("Players")
local RunService = game:GetService("RunService")
local Stats      = game:GetService("Stats")
local UIS        = game:GetService("UserInputService")
local RS         = game:GetService("ReplicatedStorage")
local TweenSvc   = game:GetService("TweenService")
local Debris     = game:GetService("Debris")
local LP         = Players.LocalPlayer

local C = {
    Panel = Color3.fromRGB(13,15,21), Rail = Color3.fromRGB(10,12,17),
    Card = Color3.fromRGB(21,25,33), Card2 = Color3.fromRGB(28,33,43),
    Stroke = Color3.fromRGB(44,51,64), Text = Color3.fromRGB(238,241,247),
    Sub = Color3.fromRGB(138,148,165), Accent = Color3.fromRGB(150,196,255),
    Good = Color3.fromRGB(70,210,120), Warn = Color3.fromRGB(240,190,70),
    Off = Color3.fromRGB(58,65,80),
}

-- pearlescent / iridescent sheen: a soft shifting color gradient we animate
local PEARL = ColorSequence.new({
    ColorSequenceKeypoint.new(0.00, Color3.fromRGB(255,255,255)),
    ColorSequenceKeypoint.new(0.20, Color3.fromRGB(255,206,236)),
    ColorSequenceKeypoint.new(0.42, Color3.fromRGB(193,219,255)),
    ColorSequenceKeypoint.new(0.63, Color3.fromRGB(201,255,243)),
    ColorSequenceKeypoint.new(0.82, Color3.fromRGB(230,212,255)),
    ColorSequenceKeypoint.new(1.00, Color3.fromRGB(255,255,255)),
})
local pearls = {}  -- animated UIGradients: { g, spin, sway, phase }

local function new(class, props, kids)
    local o = Instance.new(class)
    for k, v in pairs(props or {}) do if k ~= "Parent" then o[k] = v end end
    for _, c in ipairs(kids or {}) do c.Parent = o end
    if props and props.Parent then o.Parent = props.Parent end
    return o
end
local function corner(r) return new("UICorner", { CornerRadius = UDim.new(0, r or 10) }) end
local function stroke(col, th) return new("UIStroke", { Color = col or C.Stroke, Thickness = th or 1, Transparency = 0.2 }) end
local function pad(a) return new("UIPadding", { PaddingLeft=UDim.new(0,a), PaddingRight=UDim.new(0,a), PaddingTop=UDim.new(0,a), PaddingBottom=UDim.new(0,a) }) end
-- attach an animated pearlescent gradient to any GuiObject / UIStroke
local function pearl(parent, spin, sway)
    local g = new("UIGradient", { Parent=parent, Color=PEARL, Rotation=math.random(0,359) })
    pearls[#pearls+1] = { g=g, spin=spin or 18, sway=sway or 0.25, phase=math.random()*6.28 }
    return g
end

-- a drifting dark "flow" layer: a soft band of `color` that slowly moves over
-- black, so several layered together read as flowing black liquid.
local flows = {}
local function flowGrad(parent, color, spin, drift)
    local f = new("Frame", { Parent=parent, Size=UDim2.fromScale(1,1), BackgroundColor3=color, BorderSizePixel=0 })
    local g = new("UIGradient", { Parent=f, Rotation=math.random(0,359),
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0.00, 1),
            NumberSequenceKeypoint.new(0.34, 1),
            NumberSequenceKeypoint.new(0.50, 0.45),
            NumberSequenceKeypoint.new(0.66, 1),
            NumberSequenceKeypoint.new(1.00, 1),
        }) })
    flows[#flows+1] = { g=g, spin=spin or 5, drift=drift or 0.4, phase=math.random()*6.28 }
    return f
end

local genv = (typeof(getgenv) == "function") and getgenv() or _G
if genv.FosakenedUI then pcall(function() genv.FosakenedUI:Destroy() end) end
-- Resolve a safe parent for our GUIs. gethui() can THROW on some executors /
-- game states (e.g. "RobloxGui is not a valid member of CoreGui"), so pcall it
-- and fall back to CoreGui, then PlayerGui, so the menu loads for everyone.
local parentGui
do
    if typeof(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and typeof(hui) == "Instance" then parentGui = hui end
    end
    if not parentGui then
        local ok, cg = pcall(function() return game:GetService("CoreGui") end)
        if ok and cg then parentGui = cg end
    end
    if not parentGui then
        parentGui = LP:WaitForChild("PlayerGui")
    end
end
local gui = new("ScreenGui", { Name="FosakenedUI", ResetOnSpawn=false, IgnoreGuiInset=true, ZIndexBehavior=Enum.ZIndexBehavior.Sibling, Parent=parentGui })
genv.FosakenedUI = gui

local win = new("Frame", { Parent=gui, Size=UDim2.fromOffset(1120,720), Position=UDim2.fromScale(0.5,0.5), AnchorPoint=Vector2.new(0.5,0.5), BackgroundColor3=Color3.fromRGB(8,9,12), BorderSizePixel=0, ClipsDescendants=true }, { corner(16) })
-- flowing black background (sits behind the rail/content, shows through the gaps
-- between the grey option cards)
local bgFlow = new("Frame", { Parent=win, Size=UDim2.fromScale(1,1), BackgroundColor3=Color3.fromRGB(8,9,12), BorderSizePixel=0, ZIndex=0, ClipsDescendants=true }, { corner(16) })
flowGrad(bgFlow, Color3.fromRGB(24,32,52),  5,  0.34)   -- dark blue
flowGrad(bgFlow, Color3.fromRGB(32,22,50), -4,  0.27)   -- dark indigo
flowGrad(bgFlow, Color3.fromRGB(16,36,44),  3,  0.46)   -- dark teal
-- animated pearlescent border
local winStroke = new("UIStroke", { Parent=win, Thickness=1.6, Transparency=0.05, ApplyStrokeMode=Enum.ApplyStrokeMode.Border })
pearl(winStroke, 10, 0.18)

-- click ripple overlay (does not block clicks: plain, inactive frame on top)
local rippleLayer = new("Frame", { Parent=win, Size=UDim2.fromScale(1,1), BackgroundTransparency=1, BorderSizePixel=0, ClipsDescendants=true, Active=false, ZIndex=60 }, { corner(16) })
local function spawnRipple(px, py)
    local lx = px - rippleLayer.AbsolutePosition.X
    local ly = py - rippleLayer.AbsolutePosition.Y
    local r = new("Frame", { Parent=rippleLayer, AnchorPoint=Vector2.new(0.5,0.5), Position=UDim2.fromOffset(lx,ly),
        Size=UDim2.fromOffset(0,0), BackgroundColor3=Color3.fromRGB(196,216,255), BackgroundTransparency=0.45,
        BorderSizePixel=0, ZIndex=61 }, { corner(999) })
    local ring = new("UIStroke", { Parent=r, Color=Color3.fromRGB(220,232,255), Thickness=1.5, Transparency=0.3 })
    local sz = 240
    TweenSvc:Create(r,    TweenInfo.new(0.55, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), { Size=UDim2.fromOffset(sz,sz), BackgroundTransparency=1 }):Play()
    TweenSvc:Create(ring, TweenInfo.new(0.55, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), { Transparency=1 }):Play()
    Debris:AddItem(r, 0.6)
end
UIS.InputBegan:Connect(function(input)
    if not gui.Parent or not gui.Enabled then return end
    if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
    local p = input.Position
    local wp, ws = win.AbsolutePosition, win.AbsoluteSize
    if p.X >= wp.X and p.X <= wp.X + ws.X and p.Y >= wp.Y and p.Y <= wp.Y + ws.Y then
        spawnRipple(p.X, p.Y)
    end
end)

-- drag
local dragBar = new("TextButton", { Parent=win, Size=UDim2.new(1,0,0,44), BackgroundTransparency=1, Text="", AutoButtonColor=false })
do
    local dragging, sp, sm
    dragBar.InputBegan:Connect(function(i) if i.UserInputType==Enum.UserInputType.MouseButton1 then dragging=true; sp=win.Position; sm=UIS:GetMouseLocation() end end)
    UIS.InputChanged:Connect(function(i) if dragging and i.UserInputType==Enum.UserInputType.MouseMovement then local d=UIS:GetMouseLocation()-sm; win.Position=UDim2.new(sp.X.Scale, sp.X.Offset+d.X, sp.Y.Scale, sp.Y.Offset+d.Y) end end)
    UIS.InputEnded:Connect(function(i) if i.UserInputType==Enum.UserInputType.MouseButton1 then dragging=false end end)
end
new("TextButton", { Parent=win, Text="✕", Font=Enum.Font.GothamBold, TextSize=16, TextColor3=C.Sub, BackgroundTransparency=1, Size=UDim2.fromOffset(34,34), Position=UDim2.new(1,-40,0,8) }).MouseButton1Click:Connect(function() gui.Enabled=false end)

local rail = new("Frame", { Parent=win, Size=UDim2.new(0,96,1,-24), Position=UDim2.fromOffset(12,12), BackgroundColor3=C.Rail, BorderSizePixel=0 }, { corner(12), new("UIListLayout",{Padding=UDim.new(0,10), HorizontalAlignment=Enum.HorizontalAlignment.Center, SortOrder=Enum.SortOrder.LayoutOrder}), pad(10) })
local content = new("Frame", { Parent=win, BackgroundTransparency=1, Position=UDim2.fromOffset(120,12), Size=UDim2.new(1,-132,1,-24), ClipsDescendants=true })

local tabs = {}  -- name -> {btn, ico, lbl, bar, page}
local function selectTab(name)
    for n, t in pairs(tabs) do
        local on = (n == name)
        t.ico.TextColor3 = on and C.Accent or C.Sub
        t.lbl.TextColor3 = on and C.Text or C.Sub
        t.bar.Visible = on
        TweenSvc:Create(t.btn, TweenInfo.new(0.22, Enum.EasingStyle.Quad), { BackgroundColor3 = on and C.Card2 or C.Rail }):Play()
        if on then
            local pg = t.page
            pg.Visible = true
            pg.GroupTransparency = 1
            pg.Position = UDim2.fromOffset(26, 0)
            TweenSvc:Create(pg, TweenInfo.new(0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
                { GroupTransparency = 0, Position = UDim2.fromOffset(0,0) }):Play()
        else
            t.page.Visible = false
        end
    end
end
local function addTab(order, name, icon)
    local b = new("TextButton", { Parent=rail, LayoutOrder=order, Size=UDim2.new(1,0,0,66), BackgroundColor3=C.Rail, Text="", AutoButtonColor=false }, { corner(10) })
    local bar = new("Frame", { Parent=b, Size=UDim2.fromOffset(4,36), Position=UDim2.new(0,0,0.5,0), AnchorPoint=Vector2.new(0,0.5), BackgroundColor3=Color3.fromRGB(255,255,255), BorderSizePixel=0, Visible=false }, { corner(2) })
    pearl(bar, 14, 0.22)
    local ico = new("TextLabel", { Parent=b, BackgroundTransparency=1, Text=icon, Font=Enum.Font.GothamBold, TextSize=20, TextColor3=C.Sub, Size=UDim2.new(1,0,0,30), Position=UDim2.fromOffset(0,10) })
    local lbl = new("TextLabel", { Parent=b, BackgroundTransparency=1, Text=name, Font=Enum.Font.Gotham, TextSize=11, TextColor3=C.Sub, Size=UDim2.new(1,0,0,16), Position=UDim2.new(0,0,1,-22) })
    -- hover lift
    b.MouseEnter:Connect(function() if not bar.Visible then TweenSvc:Create(b, TweenInfo.new(0.15), {BackgroundColor3=Color3.fromRGB(20,23,31)}):Play() end end)
    b.MouseLeave:Connect(function() if not bar.Visible then TweenSvc:Create(b, TweenInfo.new(0.15), {BackgroundColor3=C.Rail}):Play() end end)
    local pg = new("CanvasGroup", { Parent=content, BackgroundTransparency=1, Size=UDim2.fromScale(1,1), Position=UDim2.fromOffset(0,0), Visible=false, GroupTransparency=0 })
    tabs[name] = { btn=b, ico=ico, lbl=lbl, bar=bar, page=pg }
    b.MouseButton1Click:Connect(function() selectTab(name) end)
    return pg
end

----------------------------------------------------------------------
-- widgets (return data in Lua tables, never on the Instance)
----------------------------------------------------------------------
local function card(parent, size, posUDim)
    local f = new("Frame", { Parent=parent, Size=size, BackgroundColor3=C.Card, BorderSizePixel=0 }, { corner(12), stroke(Color3.fromRGB(36,41,52),1) })
    if typeof(posUDim)=="UDim2" then f.Position = posUDim end
    return f
end

local statUpdaters = {}
local function statCard(parent, title, getValue, subGetter)
    local f = card(parent, UDim2.new(0,0,0,0)); pad(16).Parent = f
    new("TextLabel", { Parent=f, BackgroundTransparency=1, Text=title, Font=Enum.Font.Gotham, TextSize=13, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,0,0,16) })
    local val = new("TextLabel", { Parent=f, BackgroundTransparency=1, Text="--", Font=Enum.Font.GothamBold, TextSize=30, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.new(0,0,1,-38), Size=UDim2.new(1,0,0,34) })
    local sub = subGetter and new("TextLabel", { Parent=f, BackgroundTransparency=1, Text="", Font=Enum.Font.Gotham, TextSize=11, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Right, Position=UDim2.new(0,0,1,-20), Size=UDim2.new(1,0,0,16) }) or nil
    table.insert(statUpdaters, function()
        val.Text = tostring(getValue())
        if sub then sub.Text = tostring(subGetter()) end
    end)
    return f
end

local function gauge(parent, dotted)
    local g = new("Frame", { Parent=parent, BackgroundTransparency=1, Size=UDim2.new(1,-24,0,70), Position=UDim2.new(0,12,0,38) })
    local N, dots = 26, {}
    for i=0,N do
        local t=i/N; local a=math.pi*(1+t)
        local x=0.5+0.48*math.cos(a); local y=1+0.95*math.sin(a)
        dots[i] = new("Frame", { Parent=g, AnchorPoint=Vector2.new(0.5,0.5), Position=UDim2.fromScale(x,y), Size=UDim2.fromOffset(dotted and 5 or 7, dotted and 5 or 7), BackgroundColor3=C.Off, BorderSizePixel=0 }, { corner(99) })
    end
    return function(frac, col)
        frac = math.clamp(frac,0,1)
        for i=0,N do dots[i].BackgroundColor3 = (i/N<=frac) and (col or C.Accent) or C.Off end
    end
end

local renders = {}  -- render fns for all toggles/sliders, re-run after loading a config
local function toggle(parent, title, desc, get, set)
    local f = card(parent, UDim2.new(1,0,0,68)); pad(16).Parent=f
    new("TextLabel", { Parent=f, BackgroundTransparency=1, Text=title, Font=Enum.Font.GothamSemibold, TextSize=15, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,-70,0,20) })
    new("TextLabel", { Parent=f, BackgroundTransparency=1, Text=desc or "", Font=Enum.Font.Gotham, TextSize=12, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.new(0,0,0,24), Size=UDim2.new(1,-70,0,16) })
    local track = new("TextButton", { Parent=f, Text="", AutoButtonColor=false, Size=UDim2.fromOffset(52,28), Position=UDim2.new(1,-52,0.5,0), AnchorPoint=Vector2.new(0,0.5), BackgroundColor3=C.Off, BorderSizePixel=0 }, { corner(14) })
    local knob = new("Frame", { Parent=track, Size=UDim2.fromOffset(22,22), Position=UDim2.fromOffset(3,3), BackgroundColor3=Color3.fromRGB(240,240,245), BorderSizePixel=0 }, { corner(11) })
    local function render() local on=get() and true or false; track.BackgroundColor3=on and C.Accent or C.Off; knob.Position=on and UDim2.fromOffset(27,3) or UDim2.fromOffset(3,3) end
    track.MouseButton1Click:Connect(function() set(not get()); render() end)
    renders[#renders+1] = render
    render()
end

local function slider(parent, title, desc, min, max, get, set, fmt)
    local f = card(parent, UDim2.new(1,0,0,92)); pad(16).Parent=f
    new("TextLabel", { Parent=f, BackgroundTransparency=1, Text=title, Font=Enum.Font.GothamSemibold, TextSize=15, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,-60,0,20) })
    new("TextLabel", { Parent=f, BackgroundTransparency=1, Text=desc or "", Font=Enum.Font.Gotham, TextSize=12, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.new(0,0,0,23), Size=UDim2.new(1,-60,0,16) })
    local valLbl = new("TextLabel", { Parent=f, BackgroundTransparency=1, Text="", Font=Enum.Font.GothamBold, TextSize=14, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Right, Position=UDim2.new(1,-50,0,0), Size=UDim2.fromOffset(50,20) })
    local track = new("Frame", { Parent=f, Size=UDim2.new(1,0,0,6), Position=UDim2.new(0,0,0,52), BackgroundColor3=C.Off, BorderSizePixel=0 }, { corner(3) })
    local fill = new("Frame", { Parent=track, Size=UDim2.new(0,0,1,0), BackgroundColor3=C.Accent, BorderSizePixel=0 }, { corner(3) })
    local knob = new("Frame", { Parent=track, Size=UDim2.fromOffset(14,14), AnchorPoint=Vector2.new(0.5,0.5), Position=UDim2.new(0,0,0.5,0), BackgroundColor3=Color3.fromRGB(240,240,245), BorderSizePixel=0 }, { corner(7) })
    local function render() local v=get(); local a=math.clamp((v-min)/(max-min),0,1); fill.Size=UDim2.new(a,0,1,0); knob.Position=UDim2.new(a,0,0.5,0); valLbl.Text=fmt and fmt(v) or tostring(v) end
    renders[#renders+1] = render
    local dragging=false
    local function setFromX(px) local rel=math.clamp((px-track.AbsolutePosition.X)/track.AbsoluteSize.X,0,1); set(min+rel*(max-min)); render() end
    track.InputBegan:Connect(function(i) if i.UserInputType==Enum.UserInputType.MouseButton1 then dragging=true; setFromX(i.Position.X) end end)
    UIS.InputChanged:Connect(function(i) if dragging and i.UserInputType==Enum.UserInputType.MouseMovement then setFromX(i.Position.X) end end)
    UIS.InputEnded:Connect(function(i) if i.UserInputType==Enum.UserInputType.MouseButton1 then dragging=false end end)
    render()
end

-- a full-page scroll list styled like the dashboard (header + grouped cards)
local function pageList(parent)
    return new("ScrollingFrame", { Parent=parent, BackgroundTransparency=1, BorderSizePixel=0, Position=UDim2.fromOffset(0,0), Size=UDim2.new(1,0,1,0), CanvasSize=UDim2.new(), AutomaticCanvasSize=Enum.AutomaticSize.Y, ScrollBarThickness=4, ScrollBarImageColor3=C.Stroke },
        { new("UIListLayout",{Padding=UDim.new(0,12), SortOrder=Enum.SortOrder.LayoutOrder}), new("UIPadding",{PaddingRight=UDim.new(0,10), PaddingBottom=UDim.new(0,8)}) })
end
-- big section title with optional right-aligned sub-label (matches "Live Stats"/"Recent Rounds")
local function pageHeader(parent, title, sub, subColor, order)
    local h = new("Frame", { Parent=parent, BackgroundTransparency=1, Size=UDim2.new(1,0,0,30), LayoutOrder=order or 0 })
    local t = new("TextLabel", { Parent=h, BackgroundTransparency=1, Text=title, Font=Enum.Font.GothamBold, TextSize=20, TextColor3=Color3.fromRGB(255,255,255), TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(0.5,0,1,0) })
    pearl(t, 7, 0.45)
    if sub then new("TextLabel", { Parent=h, BackgroundTransparency=1, Text=sub, Font=Enum.Font.Gotham, TextSize=12, TextColor3=subColor or C.Sub, TextXAlignment=Enum.TextXAlignment.Right, Position=UDim2.new(0.5,0,0,0), Size=UDim2.new(0.5,0,1,0) }) end
    return h
end
-- smaller group divider inside a page (matches "Settings" sub-sections)
local function groupLabel(parent, text, order)
    local f = new("Frame", { Parent=parent, BackgroundTransparency=1, Size=UDim2.new(1,0,0,22), LayoutOrder=order or 0 })
    new("TextLabel", { Parent=f, BackgroundTransparency=1, Text=text, Font=Enum.Font.GothamSemibold, TextSize=14, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.new(0,2,0,0), Size=UDim2.new(1,0,1,0) })
    return f
end

----------------------------------------------------------------------
-- DASHBOARD
----------------------------------------------------------------------
local refreshDash
do
    local dash = addTab(1, "Fosakened", "❄")

    local lobby = card(dash, UDim2.fromOffset(360,410), UDim2.fromOffset(0,0)); pad(20).Parent=lobby
    new("ImageLabel", { Parent=lobby, Image="rbxthumb://type=AvatarHeadShot&id="..LP.UserId.."&w=150&h=150", Size=UDim2.fromOffset(110,110), BackgroundColor3=C.Card2, BorderSizePixel=0 }, { corner(99), stroke(C.Accent,2) })
    new("TextLabel", { Parent=lobby, BackgroundTransparency=1, Text="Lobby  🟡", Font=Enum.Font.Gotham, TextSize=13, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Right, Position=UDim2.new(0,0,0,4), Size=UDim2.new(1,0,0,18) })
    new("TextLabel", { Parent=lobby, Text="0:00", Font=Enum.Font.GothamBold, TextSize=46, TextColor3=C.Text, BackgroundTransparency=1, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.fromOffset(0,122), Size=UDim2.new(1,0,0,50) })
    new("TextLabel", { Parent=lobby, Text="Waiting for more players.", Font=Enum.Font.Gotham, TextSize=14, TextColor3=C.Sub, BackgroundTransparency=1, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.fromOffset(0,176), Size=UDim2.new(1,0,0,20) })
    new("Frame", { Parent=lobby, BackgroundColor3=C.Stroke, BorderSizePixel=0, Size=UDim2.new(1,0,0,1), Position=UDim2.fromOffset(0,214) })
    local function kv(y,k,v)
        new("TextLabel", { Parent=lobby, BackgroundTransparency=1, Text=k, Font=Enum.Font.Gotham, TextSize=13, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.fromOffset(0,y), Size=UDim2.new(0.5,0,0,18) })
        new("TextLabel", { Parent=lobby, BackgroundTransparency=1, Text=v, Font=Enum.Font.GothamSemibold, TextSize=13, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Right, Position=UDim2.fromOffset(0,y), Size=UDim2.new(1,0,0,18) })
    end
    kv(230, "Player", LP.DisplayName)
    kv(258, "Role", "Spectating")

    new("TextLabel", { Parent=dash, BackgroundTransparency=1, Text="Live Stats", Font=Enum.Font.GothamSemibold, TextSize=16, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.fromOffset(380,2), Size=UDim2.fromOffset(200,20) })
    local hold = new("Frame", { Parent=dash, BackgroundTransparency=1, Position=UDim2.fromOffset(380,28), Size=UDim2.new(1,-380,0,382) })
    new("UIGridLayout", { Parent=hold, CellSize=UDim2.new(1/3,-11,0,182), CellPadding=UDim2.fromOffset(16,18), SortOrder=Enum.SortOrder.LayoutOrder })

    statCard(hold, "FPS", function() return _G.__ap_fps or 0 end, function() return "Lowest "..(_G.__ap_fpslow or 0) end)

    local kc = card(hold, UDim2.new(0,0,0,0)); pad(16).Parent=kc
    new("TextLabel", { Parent=kc, BackgroundTransparency=1, Text="Killer Chance", Font=Enum.Font.Gotham, TextSize=13, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,0,0,16) })
    local kcSet = gauge(kc, false)
    local kcVal = new("TextLabel", { Parent=kc, BackgroundTransparency=1, Text="--", Font=Enum.Font.GothamBold, TextSize=26, TextColor3=C.Text, Position=UDim2.new(0,0,1,-30), Size=UDim2.new(1,0,0,28) })

    local rp = card(hold, UDim2.new(0,0,0,0)); pad(16).Parent=rp
    new("TextLabel", { Parent=rp, BackgroundTransparency=1, Text="Round Progress", Font=Enum.Font.Gotham, TextSize=13, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,0,0,16) })
    gauge(rp, true)(0.08, C.Warn)
    new("TextLabel", { Parent=rp, BackgroundTransparency=1, Text="Lobby", Font=Enum.Font.Gotham, TextSize=12, TextColor3=C.Sub, Position=UDim2.new(0,0,1,-20), Size=UDim2.new(1,0,0,16) })

    statCard(hold, "Ping", function() local ok,p=pcall(function() return Stats.Network.ServerStatsItem["Data Ping"]:GetValue() end); return (ok and math.floor(p) or "--").." ms" end)
    statCard(hold, "Survivors / Killers", function() return (_G.__ap_surv or 0).." / "..(_G.__ap_kill or 0) end, function() return #Players:GetPlayers().." in server" end)
    statCard(hold, "Money", function() local m=LP:FindFirstChild("leaderstats") and LP.leaderstats:FindFirstChild("Money"); return "$"..(m and tostring(m.Value) or "--") end)

    refreshDash = function()
        for _, u in ipairs(statUpdaters) do pcall(u) end
        local k = LP:FindFirstChild("leaderstats") and LP.leaderstats:FindFirstChild("KillerChance")
        local v = k and k.Value or 0
        kcVal.Text = string.format("%.1f", v)
        kcSet(v/100, C.Accent)
    end
end

----------------------------------------------------------------------
-- CHAMS / ESP TAB
----------------------------------------------------------------------
do
    local chams = addTab(3, "Chams", "👁")
    genv.FosakenedESP = genv.FosakenedESP or {
        Killers=true, Survivors=false, Generators=true, Wallhack=true,
        Gears=false, Medkits=false, Bloxy=false,
        KillerColor=Color3.fromRGB(255,45,45),
        SurvivorColor=Color3.fromRGB(60,210,120),
        GenColor=Color3.fromRGB(255,210,0),
        GearColor=Color3.fromRGB(255,170,60),
        MedkitColor=Color3.fromRGB(120,255,200),
        BloxyColor=Color3.fromRGB(90,150,255),
    }
    local ESP = genv.FosakenedESP
    if ESP.Gears==nil then ESP.Gears=false end
    if ESP.Medkits==nil then ESP.Medkits=false end
    if ESP.Bloxy==nil then ESP.Bloxy=false end
    ESP.GearColor = ESP.GearColor or Color3.fromRGB(255,170,60)
    ESP.MedkitColor = ESP.MedkitColor or Color3.fromRGB(120,255,200)
    ESP.BloxyColor = ESP.BloxyColor or Color3.fromRGB(90,150,255)
    local function G(k) return function() return ESP[k] end end
    local function S(k) return function(v) ESP[k]=v end end

    local list = pageList(chams)
    pageHeader(list, "ESP / Chams", "render through walls")

    groupLabel(list, "Players")
    toggle(list, "Killer chams", "Highlight the killer in red", G("Killers"), S("Killers"))
    toggle(list, "Survivor chams", "Highlight other survivors in green", G("Survivors"), S("Survivors"))

    groupLabel(list, "Objectives")
    toggle(list, "Generator chams", "Highlight generators (hides once completed)", G("Generators"), S("Generators"))

    groupLabel(list, "Items")
    toggle(list, "Gear chams", "Highlight gears in orange", G("Gears"), S("Gears"))
    toggle(list, "Medkit chams", "Highlight medkits in mint", G("Medkits"), S("Medkits"))
    toggle(list, "Bloxy Cola chams", "Highlight bloxy colas in blue", G("Bloxy"), S("Bloxy"))

    groupLabel(list, "Render")
    toggle(list, "Wall-hack (see through walls)", "Draw highlights on top of everything", G("Wallhack"), S("Wallhack"))

    -- ESP engine
    local okUtil, Util = pcall(function() return require(RS.Modules.Utilities.Util) end)
    local hls = {}  -- instance -> Highlight
    local function setHL(inst, col)
        if not (inst and inst.Parent) then return end
        local h = hls[inst]
        if not (h and h.Parent) then
            h = Instance.new("Highlight")
            h.Name = "FS_ESP"; h.Adornee = inst; h.Parent = inst
            hls[inst] = h
        end
        h.FillColor = col; h.OutlineColor = col
        h.FillTransparency = 0.55; h.OutlineTransparency = 0
        h.DepthMode = ESP.Wallhack and Enum.HighlightDepthMode.AlwaysOnTop or Enum.HighlightDepthMode.Occluded
    end
    local genLabels = {}  -- gen -> BillboardGui
    local function clearAll()
        for i,h in pairs(hls) do pcall(function() h:Destroy() end); hls[i]=nil end
        for i,b in pairs(genLabels) do pcall(function() b:Destroy() end); genLabels[i]=nil end
    end

    -- friendly puzzle-type name from the gen's "Puzzle" attribute
    local PUZZLE_NAMES = {
        FlowServerMinigame = "FLOW",
        ConnectServerMinigame = "WIRES",
        LockServerMinigame = "POP THE LOCK",
        GearServerMinigame = "GEARS",
    }
    local PUZZLE_COLORS = {
        FLOW = Color3.fromRGB(96,182,255),
        WIRES = Color3.fromRGB(255,184,74),
        ["POP THE LOCK"] = Color3.fromRGB(255,112,150),
        GEARS = Color3.fromRGB(122,228,140),
    }
    local function puzzleName(gen)
        local p = gen:GetAttribute("Puzzle")
        if not p then return "UNKNOWN" end
        return PUZZLE_NAMES[p] or tostring(p):gsub("ServerMinigame",""):upper()
    end
    -- a small polished floating card: GENERATOR eyebrow, bold type name (type-coloured),
    -- a live % and a slim progress bar.
    local function mk(class, props, parent)
        local o = Instance.new(class)
        for k,v in pairs(props) do o[k]=v end
        if parent then o.Parent = parent end
        return o
    end
    local function setGenLabel(gen, frac)
        local b = genLabels[gen]
        if not (b and b.Parent) then
            local adornee = gen:FindFirstChild("Main") or gen.PrimaryPart or gen:FindFirstChildWhichIsA("BasePart")
            if not adornee then return end
            b = mk("BillboardGui", { Name="FS_GENLABEL", Adornee=adornee, Size=UDim2.fromOffset(182,48),
                StudsOffsetWorldSpace=Vector3.new(0,5.5,0), AlwaysOnTop=true, MaxDistance=1400 }, adornee)
            local bg = mk("Frame", { Name="BG", Size=UDim2.fromScale(1,1),
                BackgroundColor3=Color3.fromRGB(12,14,20), BackgroundTransparency=0.22, BorderSizePixel=0 }, b)
            mk("UICorner", { CornerRadius=UDim.new(0,9) }, bg)
            mk("UIStroke", { Color=Color3.fromRGB(255,255,255), Transparency=0.62, Thickness=1 }, bg)
            mk("UIGradient", { Rotation=90, Color=ColorSequence.new(Color3.fromRGB(28,32,42), Color3.fromRGB(12,14,20)) }, bg)
            mk("UIPadding", { PaddingLeft=UDim.new(0,11), PaddingRight=UDim.new(0,11), PaddingTop=UDim.new(0,6) }, bg)
            mk("TextLabel", { Name="Eye", BackgroundTransparency=1, Size=UDim2.new(1,0,0,10),
                Font=Enum.Font.GothamBold, TextSize=9, TextColor3=Color3.fromRGB(150,160,180),
                TextXAlignment=Enum.TextXAlignment.Left, Text="GENERATOR" }, bg)
            mk("TextLabel", { Name="Type", BackgroundTransparency=1, Position=UDim2.fromOffset(0,11),
                Size=UDim2.new(0.66,0,0,17), Font=Enum.Font.GothamBlack, TextSize=15,
                TextXAlignment=Enum.TextXAlignment.Left, Text="…", TextStrokeTransparency=0.6 }, bg)
            mk("TextLabel", { Name="Pct", BackgroundTransparency=1, Position=UDim2.new(0.62,0,0,11),
                Size=UDim2.new(0.38,0,0,17), Font=Enum.Font.GothamBold, TextSize=14,
                TextColor3=Color3.fromRGB(240,243,248), TextXAlignment=Enum.TextXAlignment.Right, Text="0%" }, bg)
            local track = mk("Frame", { Name="Track", AnchorPoint=Vector2.new(0,1), Position=UDim2.new(0,0,1,-5),
                Size=UDim2.new(1,0,0,4), BackgroundColor3=Color3.fromRGB(42,48,60), BorderSizePixel=0 }, bg)
            mk("UICorner", { CornerRadius=UDim.new(1,0) }, track)
            local fill = mk("Frame", { Name="Fill", Size=UDim2.new(0,0,1,0), BorderSizePixel=0 }, track)
            mk("UICorner", { CornerRadius=UDim.new(1,0) }, fill)
            genLabels[gen] = b
        end
        local bg = b:FindFirstChild("BG")
        if not bg then return end
        local name = puzzleName(gen)
        local col = PUZZLE_COLORS[name] or ESP.GenColor
        local f = math.clamp(frac or 0, 0, 1)
        local pct = math.floor(f * 100 + 0.5)
        local ty = bg:FindFirstChild("Type"); if ty then ty.Text = name; ty.TextColor3 = col end
        local pc = bg:FindFirstChild("Pct"); if pc then pc.Text = pct.."%" end
        local tr = bg:FindFirstChild("Track"); local fl = tr and tr:FindFirstChild("Fill")
        if fl then fl.Size = UDim2.new(f, 0, 1, 0); fl.BackgroundColor3 = col end
    end

    local function gens()
        local out = {}
        local map = workspace:FindFirstChild("Map")
        if not map then return out end
        local function collect(container)
            if not container then return end
            for _, c in ipairs(container:GetChildren()) do
                if c:IsA("Model") and c.Name == "Generator" then out[#out+1] = c end
            end
        end
        local ingame = map:FindFirstChild("Ingame")
        if ingame then collect(ingame:FindFirstChild("Map")) end
        -- lobby practice generators are intentionally excluded (no ESP in lobby)
        return out
    end

    -- read a generator's progress fraction (0..1); ~1 means completed / full
    local function genFraction(gen)
        local inst = gen:FindFirstChild("Instances")
        local g2 = inst and inst:FindFirstChild("Generator")
        local prog = g2 and g2:FindFirstChild("Progress")
        local barUI = prog and prog:FindFirstChild("BarUI")
        local bar = barUI and barUI:FindFirstChild("Bar")
        if bar and bar:IsA("GuiObject") then return bar.Size.X.Scale end
        return 0
    end

    -- collect world items (gears / medkits / bloxy colas) in the active round map
    local ITEM_NAMES = { BloxyCola="Bloxy", Medkit="Medkit", Gear="Gears" }
    local function scanItems(out)
        local map = workspace:FindFirstChild("Map")
        local ingame = map and map:FindFirstChild("Ingame")
        local root = ingame and ingame:FindFirstChild("Map")
        if not root then return end
        local function walk(node, depth)
            if depth > 5 then return end
            for _, c in ipairs(node:GetChildren()) do
                local flag = ITEM_NAMES[c.Name]
                if flag and (c:IsA("Tool") or c:IsA("Model") or c:IsA("BasePart")) then
                    out[#out+1] = { inst = c, kind = flag }
                    -- don't recurse into a matched item (skip its sub-parts)
                elseif c:IsA("Folder") or c:IsA("Model") then
                    walk(c, depth + 1)
                end
            end
        end
        walk(root, 0)
    end

    genv.__FosakenedESPGen = (genv.__FosakenedESPGen or 0) + 1
    local myGen = genv.__FosakenedESPGen
    clearAll()
    local acc, itemAcc, itemCache, conn = 0, 999, {}, nil
    conn = RunService.Heartbeat:Connect(function(dt)
        if genv.__FosakenedESPGen ~= myGen or not gui.Parent then conn:Disconnect(); clearAll(); return end
        acc += dt; if acc < 0.4 then return end; acc = 0

        local want = {}
        for _, p in ipairs(Players:GetPlayers()) do
            if p ~= LP and p.Character then
                local isK = false
                if okUtil and Util then pcall(function() if Util:IsPlayerKiller(p) then isK = true end end) end
                if isK and ESP.Killers then want[p.Character] = ESP.KillerColor
                elseif (not isK) and ESP.Survivors then want[p.Character] = ESP.SurvivorColor end
            end
        end
        local genShown = {}
        if ESP.Generators then
            for _, g in ipairs(gens()) do
                local fr = genFraction(g)
                if fr < 0.999 then      -- hide completed gens
                    want[g] = ESP.GenColor
                    genShown[g] = true
                    setGenLabel(g, fr)
                end
            end
        end
        -- remove labels for gens no longer shown (completed / toggled off / gone)
        for gen, b in pairs(genLabels) do
            if not genShown[gen] or not gen.Parent then pcall(function() b:Destroy() end); genLabels[gen] = nil end
        end
        -- items: rescan less often (cheaper), highlight each frame from cache
        if ESP.Gears or ESP.Medkits or ESP.Bloxy then
            itemAcc += 0.4
            if itemAcc >= 1.2 then itemAcc = 0; itemCache = {}; pcall(scanItems, itemCache) end
            for _, it in ipairs(itemCache) do
                if it.inst and it.inst.Parent then
                    if it.kind=="Gears" and ESP.Gears then want[it.inst] = ESP.GearColor
                    elseif it.kind=="Medkit" and ESP.Medkits then want[it.inst] = ESP.MedkitColor
                    elseif it.kind=="Bloxy" and ESP.Bloxy then want[it.inst] = ESP.BloxyColor end
                end
            end
        else
            itemAcc = 999; itemCache = {}
        end
        for inst, col in pairs(want) do setHL(inst, col) end
        for inst, h in pairs(hls) do
            if not want[inst] or not inst.Parent then pcall(function() h:Destroy() end); hls[inst] = nil end
        end
    end)
end

----------------------------------------------------------------------
-- PLAYER TAB (infinite stamina etc.)
----------------------------------------------------------------------
do
    local player = addTab(4, "Player", "⚡")
    genv.FosakenedMisc = genv.FosakenedMisc or { InfStamina = false }
    local M = genv.FosakenedMisc
    local function G(k) return function() return M[k] end end
    local function S(k) return function(v) M[k]=v end end

    local list = pageList(player)
    pageHeader(list, "Player", "client-side tweaks")

    groupLabel(list, "Stamina")
    toggle(list, "Infinite stamina", "Never run out of sprint stamina", G("InfStamina"), S("InfStamina"))

    -- stamina engine
    local okSpr, Spr = pcall(function() return require(RS.Systems.Character.Game.Sprinting) end)
    if okSpr and Spr then
        local savedLoss = (type(Spr.StaminaLoss)=="number" and Spr.StaminaLoss > 0) and Spr.StaminaLoss or 10
        genv.__FosakenedStamGen = (genv.__FosakenedStamGen or 0) + 1
        local myGen = genv.__FosakenedStamGen
        local conn
        conn = RunService.Heartbeat:Connect(function()
            if genv.__FosakenedStamGen ~= myGen or not gui.Parent then conn:Disconnect(); return end
            if M.InfStamina then
                Spr.StaminaLossDisabled = true
                Spr.StaminaLoss = 0
                if type(Spr.Stamina)=="number" and type(Spr.MaxStamina)=="number" and Spr.Stamina < Spr.MaxStamina then
                    Spr.Stamina = Spr.MaxStamina
                end
            else
                -- remember a real drain value, and restore it once when turned off
                if type(Spr.StaminaLoss)=="number" and Spr.StaminaLoss > 0 then
                    savedLoss = Spr.StaminaLoss
                elseif Spr.StaminaLoss == 0 then
                    Spr.StaminaLoss = savedLoss
                    Spr.StaminaLossDisabled = false
                end
            end
        end)
    end
end

----------------------------------------------------------------------
-- VEE TAB
----------------------------------------------------------------------
do
    local veeTab = addTab(5, "Vee", "🛹")
    genv.VeeAutoTrick = genv.VeeAutoTrick or { Enabled=false, Debug=false }
    genv.VeeSprayESP  = genv.VeeSprayESP  or { Mine=false, Others=false }
    local AT = genv.VeeAutoTrick
    local SE = genv.VeeSprayESP

    local list = pageList(veeTab)
    pageHeader(list, "Veeronica", "skateboard tools")

    groupLabel(list, "Skateboard")
    toggle(list, "Auto Sk8 trick", "Auto-performs a trick the moment she can while skating",
        function() return AT.Enabled end, function(v) AT.Enabled = v end)

    groupLabel(list, "Spray ESP")
    toggle(list, "Show your sprays", "Outline + distance label on your graffiti sprays",
        function() return SE.Mine end, function(v) SE.Mine = v end)
    toggle(list, "Show others' sprays", "Also reveal other Veeronicas' sprays",
        function() return SE.Others end, function(v) SE.Others = v end)
end

----------------------------------------------------------------------
-- GUEST TAB
----------------------------------------------------------------------
do
    local guestTab = addTab(6, "Guest", "🥊")
    genv.GuestAimbot = genv.GuestAimbot or { Enabled=false, Range=28, Smooth=0.35 }
    local GA = genv.GuestAimbot
    genv.AutoParry = genv.AutoParry or {}
    local AP = genv.AutoParry
    AP.Config = AP.Config or { Enabled=true, ShowHitbox=true, HideOwnHitbox=false, ShowRange=false, Range=18, HitboxLinger=0.5, Debug=false }
    local cfg = AP.Config
    local function G(k) return function() return cfg[k] end end
    local function S(k) return function(v) cfg[k]=v end end

    local list = pageList(guestTab)
    pageHeader(list, "Guest 1337", "block + combat tools")

    groupLabel(list, "Aimbot")
    toggle(list, "Punch aimbot", "Snaps aim onto the killer only while you punch, then releases",
        function() return GA.Enabled end, function(v) GA.Enabled = v end)
    slider(list, "Aim range", "Only lock on when a killer is within this many studs", 8, 60,
        function() return GA.Range end, function(v) GA.Range = math.floor(v + 0.5) end,
        function(v) return string.format("%d", v) end)
    slider(list, "Aim speed", "How fast the lock snaps onto the killer", 0.1, 1,
        function() return GA.Smooth end, function(v) GA.Smooth = v end,
        function(v) return string.format("%.2f", v) end)

    groupLabel(list, "Auto-Parry")
    toggle(list, "Auto-Parry", "Blocks the killer's M1 automatically (Q)", G("Enabled"), S("Enabled"))

    groupLabel(list, "Hitbox viewer")
    toggle(list, "Show hitboxes", "Draw the real hitbox the game spawns", G("ShowHitbox"), S("ShowHitbox"))
    toggle(list, "Hide own hitboxes", "Don't draw your own attack hitboxes", G("HideOwnHitbox"), S("HideOwnHitbox"))
    toggle(list, "Show parry range", "Draw the detection sphere around you", G("ShowRange"), S("ShowRange"))

    groupLabel(list, "Parry tuning")
    slider(list, "Parry range", "Studs the killer must be within", 6, 40, G("Range"), S("Range"), function(v) return tostring(math.floor(v)) end)
    slider(list, "Hitbox linger", "How long each hitbox box stays visible", 0.2, 2, G("HitboxLinger"), S("HitboxLinger"), function(v) return string.format("%.1fs", v) end)

    groupLabel(list, "Debug")
    toggle(list, "Debug prints", "Print detections to the console", G("Debug"), S("Debug"))
end

----------------------------------------------------------------------
-- MISC TAB
----------------------------------------------------------------------
do
    local miscTab = addTab(8, "Misc", "🧩")
    genv.FosakenedChat = genv.FosakenedChat or { Show=false }
    local CH = genv.FosakenedChat
    local TCS = game:GetService("TextChatService")

    local function setChat(v)
        local cwc = TCS:FindFirstChildOfClass("ChatWindowConfiguration")
        if cwc then cwc.Enabled = v end
    end

    local list = pageList(miscTab)
    pageHeader(list, "Misc", "extra toggles")

    groupLabel(list, "Chat")
    toggle(list, "Show chat in-game", "Reveal the chat window even while you're in a match",
        function() return CH.Show end,
        function(v) CH.Show = v; setChat(v) end)

    groupLabel(list, "Bloodhook")
    genv.BloodhookAuto = genv.BloodhookAuto or { Enabled=false }
    local BH = genv.BloodhookAuto
    toggle(list, "Auto Bloodhook QTE", "Auto-wins Nosferatu's hook tug-of-war so you escape",
        function() return BH.Enabled end, function(v) BH.Enabled = v end)

    -- the game hides chat on round start / respawn; re-assert it while the
    -- toggle is on (light 1s loop, single-instance via a generation guard)
    genv.__FosakenedChatGen = (genv.__FosakenedChatGen or 0) + 1
    local myGen = genv.__FosakenedChatGen
    task.spawn(function()
        while genv.__FosakenedChatGen == myGen and gui.Parent do
            if CH.Show then
                local cwc = TCS:FindFirstChildOfClass("ChatWindowConfiguration")
                if cwc and not cwc.Enabled then cwc.Enabled = true end
            end
            task.wait(1)
        end
    end)
end

----------------------------------------------------------------------
-- AUTO GENS TAB
----------------------------------------------------------------------
do
    local gensTab = addTab(7, "Gens", "🔧")
    genv.FosakenedGens = genv.FosakenedGens or { Enabled=false, MinDelay=3, MaxDelay=6, Debug=false }
    local Gn = genv.FosakenedGens
    if type(Gn.MinDelay)~="number" then Gn.MinDelay=3 end
    if type(Gn.MaxDelay)~="number" then Gn.MaxDelay=6 end
    local function G(k) return function() return Gn[k] end end
    local function S(k) return function(v) Gn[k]=v end end

    local list = pageList(gensTab)
    pageHeader(list, "Auto Gens", "⚠ instant-ban risk", C.Warn)

    groupLabel(list, "Automation")
    toggle(list, "Auto-complete gens", "Solves the puzzle the moment it opens on you", G("Enabled"), S("Enabled"))

    groupLabel(list, "Humanizer delay")
    slider(list, "Minimum delay", "Shortest wait before it solves", 0, 10, G("MinDelay"), S("MinDelay"), function(v) return string.format("%.1fs", v) end)
    slider(list, "Maximum delay", "Longest wait before it solves", 0, 12, G("MaxDelay"), S("MaxDelay"), function(v) return string.format("%.1fs", v) end)

    groupLabel(list, "Supported puzzles")
    local info = card(list, UDim2.new(1,0,0,92)); pad(16).Parent=info
    new("TextLabel", { Parent=info, BackgroundTransparency=1, Text="Wires  ·  Flow  ·  Pop the Lock", Font=Enum.Font.GothamSemibold, TextSize=15, TextColor3=C.Good, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,0,0,20) })
    new("TextLabel", { Parent=info, BackgroundTransparency=1, Text="solved automatically", Font=Enum.Font.Gotham, TextSize=12, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.new(0,0,0,22), Size=UDim2.new(1,0,0,16) })
    new("TextLabel", { Parent=info, BackgroundTransparency=1, Text="Gears — collect gears & solve by hand", Font=Enum.Font.GothamSemibold, TextSize=14, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.new(0,0,1,-22), Size=UDim2.new(1,0,0,18) })
end

----------------------------------------------------------------------
-- CONFIG TAB (save/load configs + open/close keybind)
----------------------------------------------------------------------
do
    local cfgTab = addTab(9, "Config", "⚙")
    local HttpService = game:GetService("HttpService")
    genv.FosakenedConfig = genv.FosakenedConfig or { ToggleKey = "RightShift" }
    local CFG = genv.FosakenedConfig
    if not CFG.ToggleKey then CFG.ToggleKey = "RightShift" end

    -- executor file-system detection
    local hasFS = (type(writefile)=="function" and type(readfile)=="function" and type(isfile)=="function") and true or false
    local FOLDER = "Fosakened"
    if hasFS and type(makefolder)=="function" and type(isfolder)=="function" and not isfolder(FOLDER) then pcall(makefolder, FOLDER) end
    local function pathFor(name) return FOLDER.."/"..name..".json" end

    -- (de)serialize Color3 so JSON can hold the ESP colors
    local function enc(v)
        if typeof(v)=="Color3" then return { __t="Color3", r=math.floor(v.R*255+.5), g=math.floor(v.G*255+.5), b=math.floor(v.B*255+.5) } end
        return v
    end
    local function dec(v)
        if type(v)=="table" and v.__t=="Color3" then return Color3.fromRGB(v.r or 0, v.g or 0, v.b or 0) end
        return v
    end
    local function snapshot()
        local function copy(tbl) local o={}; if type(tbl)=="table" then for k,val in pairs(tbl) do o[k]=enc(val) end end; return o end
        return {
            ESP   = copy(genv.FosakenedESP),
            Misc  = copy(genv.FosakenedMisc),
            Gens    = copy(genv.FosakenedGens),
            Vee     = copy(genv.VeeAutoTrick),
            VeeESP  = copy(genv.VeeSprayESP),
            Chat    = copy(genv.FosakenedChat),
            Guest   = copy(genv.GuestAimbot),
            Bloodhook = copy(genv.BloodhookAuto),
            Parry = copy(genv.AutoParry and genv.AutoParry.Config),
            ToggleKey = CFG.ToggleKey,
        }
    end
    local function applyInto(dst, src)  -- mutate live table in place so engines pick it up
        if type(dst)~="table" or type(src)~="table" then return end
        for k,val in pairs(src) do dst[k] = dec(val) end
    end

    local list = pageList(cfgTab)
    pageHeader(list, "Config", hasFS and "saves to workspace/Fosakened" or "no file access")
    local status = new("TextLabel", { Parent=list, BackgroundTransparency=1, Font=Enum.Font.Gotham, TextSize=13, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,0,0,18),
        Text = hasFS and "Save & load your settings. Set a key to open/close the menu." or "This executor has no file access — keybind works, saving is disabled.",
        TextColor3 = hasFS and C.Sub or C.Warn })
    local function say(t, warn) status.Text = t; status.TextColor3 = warn and C.Warn or C.Good end

    groupLabel(list, "Open / close key")
    ------------------------------------------------------------------
    -- keybind card
    ------------------------------------------------------------------
    local capturing = false
    local kb = card(list, UDim2.new(1,0,0,68)); pad(16).Parent=kb
    new("TextLabel", { Parent=kb, BackgroundTransparency=1, Text="Open / close menu key", Font=Enum.Font.GothamSemibold, TextSize=15, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Left, Size=UDim2.new(1,-130,0,20) })
    new("TextLabel", { Parent=kb, BackgroundTransparency=1, Text="Click, then press any key to rebind", Font=Enum.Font.Gotham, TextSize=12, TextColor3=C.Sub, TextXAlignment=Enum.TextXAlignment.Left, Position=UDim2.new(0,0,0,24), Size=UDim2.new(1,-130,0,16) })
    local keyBtn = new("TextButton", { Parent=kb, AutoButtonColor=false, Size=UDim2.fromOffset(110,34), Position=UDim2.new(1,-110,0.5,0), AnchorPoint=Vector2.new(0,0.5), BackgroundColor3=C.Card2, Text=CFG.ToggleKey, Font=Enum.Font.GothamBold, TextSize=14, TextColor3=C.Accent }, { corner(8), stroke(C.Stroke,1) })

    groupLabel(list, "Save & load")
    ------------------------------------------------------------------
    -- save row
    ------------------------------------------------------------------
    local sc = card(list, UDim2.new(1,0,0,64)); pad(12).Parent=sc
    local nameBox = new("TextBox", { Parent=sc, Size=UDim2.new(1,-150,1,0), BackgroundColor3=C.Rail, Text="", PlaceholderText="config name…", Font=Enum.Font.Gotham, TextSize=14, TextColor3=C.Text, PlaceholderColor3=C.Sub, ClearTextOnFocus=false, TextXAlignment=Enum.TextXAlignment.Left }, { corner(8), stroke(C.Stroke,1), pad(10) })
    local saveBtn = new("TextButton", { Parent=sc, AutoButtonColor=true, Size=UDim2.fromOffset(130,0), Position=UDim2.new(1,-130,0,0), BackgroundColor3=C.Accent, Text="Save config", Font=Enum.Font.GothamBold, TextSize=14, TextColor3=Color3.fromRGB(10,14,20) }, { corner(8) })
    saveBtn.Size = UDim2.new(0,130,1,0)

    local savedHolder = new("Frame", { Parent=list, BackgroundTransparency=1, Size=UDim2.new(1,0,0,0), AutomaticSize=Enum.AutomaticSize.Y }, { new("UIListLayout",{Padding=UDim.new(0,8), SortOrder=Enum.SortOrder.LayoutOrder}) })

    local refreshList
    local function loadConfig(name)
        if not hasFS then return end
        local ok, raw = pcall(readfile, pathFor(name))
        if not ok then say("Couldn't read "..name, true); return end
        local ok2, data = pcall(function() return HttpService:JSONDecode(raw) end)
        if not ok2 or type(data)~="table" then say("Corrupt config: "..name, true); return end
        applyInto(genv.FosakenedESP, data.ESP)
        applyInto(genv.FosakenedMisc, data.Misc)
        if genv.FosakenedGens and data.Gens then applyInto(genv.FosakenedGens, data.Gens) end
        if genv.VeeAutoTrick and data.Vee then applyInto(genv.VeeAutoTrick, data.Vee) end
        if genv.VeeSprayESP and data.VeeESP then applyInto(genv.VeeSprayESP, data.VeeESP) end
        if genv.FosakenedChat and data.Chat then applyInto(genv.FosakenedChat, data.Chat) end
        if genv.GuestAimbot and data.Guest then applyInto(genv.GuestAimbot, data.Guest) end
        if genv.BloodhookAuto and data.Bloodhook then applyInto(genv.BloodhookAuto, data.Bloodhook) end
        if genv.AutoParry and genv.AutoParry.Config then applyInto(genv.AutoParry.Config, data.Parry) end
        if type(data.ToggleKey)=="string" then CFG.ToggleKey = data.ToggleKey; keyBtn.Text = CFG.ToggleKey end
        for _, r in ipairs(renders) do pcall(r) end   -- refresh every switch/slider
        say("Loaded '"..name.."'")
    end
    local function saveConfig(name)
        if not hasFS then say("Saving not supported in this executor", true); return end
        if name == "" then say("Type a config name first", true); return end
        local ok, enc2 = pcall(function() return HttpService:JSONEncode(snapshot()) end)
        if not ok then say("Encode failed", true); return end
        local ok2 = pcall(writefile, pathFor(name), enc2)
        if not ok2 then say("Write failed (name has bad chars?)", true); return end
        pcall(writefile, pathFor("__last"), enc2)   -- autoload slot
        say("Saved '"..name.."'")
        refreshList()
    end

    refreshList = function()
        for _, c in ipairs(savedHolder:GetChildren()) do if not c:IsA("UIListLayout") then c:Destroy() end end
        if not (hasFS and type(listfiles)=="function") then return end
        local ok, files = pcall(listfiles, FOLDER)
        if not ok then return end
        for _, fp in ipairs(files) do
            local nm = tostring(fp):match("([^/\\]+)%.json$")
            if nm and nm ~= "__last" then
                local row = card(savedHolder, UDim2.new(1,0,0,44)); pad(8).Parent=row
                local lbtn = new("TextButton", { Parent=row, AutoButtonColor=true, BackgroundColor3=C.Card2, Size=UDim2.new(1,-44,1,0), Text="  "..nm, Font=Enum.Font.GothamSemibold, TextSize=14, TextColor3=C.Text, TextXAlignment=Enum.TextXAlignment.Left }, { corner(8) })
                local dbtn = new("TextButton", { Parent=row, AutoButtonColor=true, BackgroundColor3=Color3.fromRGB(60,32,38), Size=UDim2.fromOffset(36,0), Position=UDim2.new(1,-36,0,0), Text="✕", Font=Enum.Font.GothamBold, TextSize=14, TextColor3=Color3.fromRGB(255,120,120) }, { corner(8) })
                dbtn.Size = UDim2.new(0,36,1,0)
                lbtn.MouseButton1Click:Connect(function() loadConfig(nm) end)
                dbtn.MouseButton1Click:Connect(function() if type(delfile)=="function" then pcall(delfile, pathFor(nm)); say("Deleted '"..nm.."'"); refreshList() end end)
            end
        end
    end

    saveBtn.MouseButton1Click:Connect(function() saveConfig((nameBox.Text or ""):gsub("^%s+",""):gsub("%s+$","")) end)
    refreshList()

    ------------------------------------------------------------------
    -- keybind capture + global toggle hotkey
    ------------------------------------------------------------------
    keyBtn.MouseButton1Click:Connect(function()
        capturing = true; keyBtn.Text = "press a key…"; keyBtn.TextColor3 = C.Warn
    end)
    genv.__FosakenedKeyGen = (genv.__FosakenedKeyGen or 0) + 1
    local keyGen = genv.__FosakenedKeyGen
    UIS.InputBegan:Connect(function(input, gameProcessed)
        if genv.__FosakenedKeyGen ~= keyGen or not gui.Parent then return end
        if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
        if capturing then
            if input.KeyCode ~= Enum.KeyCode.Unknown then
                CFG.ToggleKey = input.KeyCode.Name
                keyBtn.Text = CFG.ToggleKey; keyBtn.TextColor3 = C.Accent
                capturing = false
                if hasFS then pcall(function() writefile(pathFor("__last"), HttpService:JSONEncode(snapshot())) end) end
            end
            return
        end
        if gameProcessed then return end
        if input.KeyCode.Name == CFG.ToggleKey then gui.Enabled = not gui.Enabled end
    end)

    -- autoload last-used settings on startup
    if hasFS and isfile(pathFor("__last")) then pcall(function() loadConfig("__last") end) end
end

----------------------------------------------------------------------
-- live loop
----------------------------------------------------------------------
do
    local okUtil, Util = pcall(function() return require(RS.Modules.Utilities.Util) end)
    local frames, low, acc = 0, 999, 0
    genv.__FosakenedGen = (genv.__FosakenedGen or 0) + 1
    local myGen = genv.__FosakenedGen
    local conn
    conn = RunService.Heartbeat:Connect(function(dt)
        frames += 1; acc += dt
        if genv.__FosakenedGen ~= myGen or not gui.Parent then conn:Disconnect(); return end
        if acc < 1 then return end
        local f = frames; frames = 0; acc = 0
        _G.__ap_fps = f
        if f > 0 and f < low then low = f end
        _G.__ap_fpslow = (low == 999) and f or low
        -- update the important stats first so nothing blocks them
        if refreshDash then pcall(refreshDash) end
        -- killer count last (uses the game's Util; isolated so a security error can't stop the rest)
        local surv, kill = 0, 0
        pcall(function()
            for _, p in ipairs(Players:GetPlayers()) do
                local isK = false
                if okUtil and Util then local ok, r = pcall(function() return Util:IsPlayerKiller(p) end); isK = ok and r == true end
                if isK then kill += 1 else surv += 1 end
            end
        end)
        _G.__ap_surv, _G.__ap_kill = surv, kill
    end)
end

----------------------------------------------------------------------
-- pearlescent shimmer driver (animates every pearl() gradient)
----------------------------------------------------------------------
do
    genv.__FosakenedPearlGen = (genv.__FosakenedPearlGen or 0) + 1
    local myGen = genv.__FosakenedPearlGen
    local t, conn = 0, nil
    conn = RunService.Heartbeat:Connect(function(dt)
        if genv.__FosakenedPearlGen ~= myGen or not gui.Parent then conn:Disconnect(); return end
        t += dt
        for i = #pearls, 1, -1 do
            local p = pearls[i]
            local ok = pcall(function()
                p.g.Rotation = (p.g.Rotation + dt * p.spin) % 360
                p.g.Offset = Vector2.new(math.sin(t * 0.7 + p.phase) * p.sway, 0)
            end)
            if not ok then table.remove(pearls, i) end   -- gradient was destroyed (e.g. intro ended)
        end
        for i = #flows, 1, -1 do
            local fl = flows[i]
            local ok = pcall(function()
                fl.g.Rotation = (fl.g.Rotation + dt * fl.spin) % 360
                fl.g.Offset = Vector2.new(math.sin(t * fl.drift + fl.phase) * 0.5,
                                          math.cos(t * fl.drift * 0.8 + fl.phase) * 0.5)
            end)
            if not ok then table.remove(flows, i) end
        end
    end)
end

genv.FosakenedSelect = selectTab
selectTab("Fosakened")
print("[FosakenedUI] loaded - drag the top bar; ✕ to hide.")

----------------------------------------------------------------------
-- INTRO SEQUENCE: loading bar -> welcome (random clip + sound) -> menu
--   * transcoded flipbook (60 JPG frames @15fps) + OGG audio per clip
--   * one of the two clips is chosen at random each run
--   * on first run the ~1.8MB asset pack is downloaded + unpacked into the
--     executor folder, so the intro works for anyone who runs the script
----------------------------------------------------------------------
do
    local FRAMES, FPS = 60, 15
    local pick = math.random(1, 2)
    local function fp(i) return ("Fosakened/intro/f%d/f_%03d.jpg"):format(pick, i) end
    local audioPath = ("Fosakened/intro/a%d.ogg"):format(pick)

    -- one-file asset pack location (override with getgenv().FosakenedIntroURL)
    local INTRO_URL = genv.FosakenedIntroURL or "https://files.catbox.moe/5382lf.fspack"

    local haveFuncs = (typeof(getcustomasset) == "function"
        and typeof(isfile) == "function" and typeof(writefile) == "function")

    if not haveFuncs then
        gui.Enabled = true                -- executor lacks file APIs: just show the menu
    else
        gui.Enabled = false               -- hide the menu while the intro plays

        -- top-level overlay (whole thing lives in one CanvasGroup so it fades out as one)
        local intro = new("ScreenGui", { Name="FosakenedIntro", ResetOnSpawn=false,
            IgnoreGuiInset=true, DisplayOrder=50000, Parent=parentGui })
        local back = new("CanvasGroup", { Parent=intro, Size=UDim2.fromScale(1,1),
            BackgroundColor3=Color3.fromRGB(6,7,10), BorderSizePixel=0, ClipsDescendants=true })
        flowGrad(back, Color3.fromRGB(24,32,52),  5, 0.34)
        flowGrad(back, Color3.fromRGB(32,22,50), -4, 0.27)
        flowGrad(back, Color3.fromRGB(16,36,44),  3, 0.46)

        -- failsafe: never leave the menu stuck behind the overlay
        task.delay(30, function()
            if intro and intro.Parent then pcall(function() intro:Destroy() end) end
            gui.Enabled = true
        end)

        ------------------------------------------------ loading group
        local loadG = new("CanvasGroup", { Parent=back, Size=UDim2.fromOffset(400,92),
            Position=UDim2.fromScale(0.5,0.5), AnchorPoint=Vector2.new(0.5,0.5), BackgroundTransparency=1 })
        local lLbl = new("TextLabel", { Parent=loadG, Text="LOADING", Font=Enum.Font.GothamBold,
            TextSize=22, TextColor3=Color3.fromRGB(255,255,255), BackgroundTransparency=1,
            Size=UDim2.new(1,-64,0,26), TextXAlignment=Enum.TextXAlignment.Left })
        pearl(lLbl, 8, 0.4)
        local pLbl = new("TextLabel", { Parent=loadG, Text="0%", Font=Enum.Font.GothamBold,
            TextSize=17, TextColor3=C.Sub, BackgroundTransparency=1,
            Size=UDim2.new(0,60,0,26), Position=UDim2.new(1,-60,0,0), TextXAlignment=Enum.TextXAlignment.Right })
        local track = new("Frame", { Parent=loadG, Size=UDim2.new(1,0,0,8), Position=UDim2.new(0,0,0,48),
            BackgroundColor3=Color3.fromRGB(26,30,40), BorderSizePixel=0 }, { corner(4) })
        local fill = new("Frame", { Parent=track, Size=UDim2.new(0,0,1,0),
            BackgroundColor3=C.Accent, BorderSizePixel=0 }, { corner(4) })
        pearl(fill, 16, 0.3)
        local subLbl = new("TextLabel", { Parent=loadG, Text="preparing menu...", Font=Enum.Font.Gotham,
            TextSize=13, TextColor3=C.Sub, BackgroundTransparency=1,
            Size=UDim2.new(1,0,0,18), Position=UDim2.new(0,0,0,66), TextXAlignment=Enum.TextXAlignment.Left })

        ------------------------------------------------ welcome group (hidden until loaded)
        local welG = new("CanvasGroup", { Parent=back, Size=UDim2.fromScale(1,1),
            BackgroundTransparency=1, GroupTransparency=1, Visible=false })
        local vidWrap = new("Frame", { Parent=welG, Size=UDim2.fromOffset(186,328),
            AnchorPoint=Vector2.new(0.5,1), Position=UDim2.fromScale(0.5,0.455),
            BackgroundColor3=Color3.fromRGB(0,0,0), BorderSizePixel=0, ClipsDescendants=true }, { corner(14) })
        local vStroke = new("UIStroke", { Parent=vidWrap, Thickness=1.6, Transparency=0.05,
            ApplyStrokeMode=Enum.ApplyStrokeMode.Border }); pearl(vStroke, 10, 0.2)
        local vid = new("ImageLabel", { Parent=vidWrap, Size=UDim2.fromScale(1,1),
            BackgroundTransparency=1, ScaleType=Enum.ScaleType.Crop }, { corner(14) })
        local title = new("TextLabel", { Parent=welG, Text="Welcome To Forsakened Menu",
            Font=Enum.Font.GothamBlack, TextSize=32, TextColor3=Color3.fromRGB(255,255,255),
            BackgroundTransparency=1, AnchorPoint=Vector2.new(0.5,0), Position=UDim2.fromScale(0.5,0.48),
            Size=UDim2.fromOffset(760,44), TextXAlignment=Enum.TextXAlignment.Center })
        pearl(title, 7, 0.5)

        ------------------------------------------------ helpers
        local CP = game:GetService("ContentProvider")
        local function setP(p)
            p = math.clamp(p, 0, 1)
            TweenSvc:Create(fill, TweenInfo.new(0.18), { Size=UDim2.new(p,0,1,0) }):Play()
            pLbl.Text = math.floor(p*100 + 0.5) .. "%"
        end
        -- HTTP GET across executor APIs (request() variants, then HttpGet)
        local function httpGet(url)
            local req = (syn and syn.request) or (http and http.request) or http_request or request
            -- prefer request() (fast + reliable on most executors); retry a few times
            for _ = 1, 3 do
                if typeof(req) == "function" then
                    local ok, res = pcall(req, { Url = url, Method = "GET" })
                    if ok and res then
                        local body = res.Body or res.body
                        local code = res.StatusCode or res.status_code or 200
                        if body and #body > 0 and code >= 200 and code < 300 then return body end
                    end
                end
                task.wait(0.6)
            end
            -- last resort: HttpGet (can stall on some hosts, so only once)
            local ok, body = pcall(function() return game:HttpGet(url, true) end)
            if ok and type(body) == "string" and #body > 0 then return body end
            return nil
        end
        -- create every parent folder of an asset path (a/b/c.jpg -> a, a/b)
        local function ensureDirs(name)
            local parts = {}
            for seg in name:gmatch("[^/]+") do parts[#parts+1] = seg end
            local cur = nil
            for i = 1, #parts - 1 do
                cur = cur and (cur .. "/" .. parts[i]) or parts[i]
                if typeof(makefolder) == "function"
                    and not (typeof(isfolder) == "function" and isfolder(cur)) then
                    pcall(makefolder, cur)
                end
            end
        end
        -- unpack the FSPACK1 container (manifest + concatenated bytes) to disk
        local function unpackPack(data)
            local marker = "\n--DATA--\n"
            local di = data:find(marker, 1, true)
            if not di then return false end
            local head = data:sub(1, di - 1)
            local body = data:sub(di + #marker)
            local lines = {}
            for ln in head:gmatch("[^\n]+") do lines[#lines+1] = ln end
            if lines[1] ~= "FSPACK1" then return false end
            local count = tonumber(lines[2]) or 0
            local offset = 1
            for k = 1, count do
                local line = lines[2 + k]
                if not line then return false end
                local tab = line:find("\t", 1, true)
                if not tab then return false end
                local fname = line:sub(1, tab - 1)
                local len = tonumber(line:sub(tab + 1)) or 0
                local chunk = body:sub(offset, offset + len - 1)
                if #chunk ~= len then return false end
                ensureDirs(fname)
                pcall(writefile, fname, chunk)
                offset = offset + len
            end
            return true
        end

        ------------------------------------------------ run the sequence
        task.spawn(function()
            local ids = {}
            local snd
            local reachedMenu = false
            pcall(function()
                -- 1) make sure the intro assets exist (download + unpack on first run)
                local have = isfile(fp(1)) and isfile(audioPath)
                if not have then
                    subLbl.Text = "downloading intro..."
                    setP(0.1)
                    if INTRO_URL ~= "__INTRO_URL__" and INTRO_URL ~= "" then
                        local data = httpGet(INTRO_URL)
                        setP(0.4)
                        if data then pcall(unpackPack, data) end
                    end
                    have = isfile(fp(1)) and isfile(audioPath)
                end

                -- 2) still no assets -> skip the intro, go straight to the menu
                if not have then
                    gui.Enabled = true
                    reachedMenu = true
                    TweenSvc:Create(back, TweenInfo.new(0.4), { GroupTransparency = 1 }):Play()
                    task.wait(0.42)
                    return
                end

                -- 3) assets ready: resolve content ids now the files are on disk
                subLbl.Text = "preparing menu..."
                for i = 1, FRAMES do ids[i] = getcustomasset(fp(i)) end
                snd = new("Sound", { Parent = intro, SoundId = getcustomasset(audioPath), Volume = 0 })

                -- preload frames (+audio) while the bar fills
                local hold = {}
                for i = 1, FRAMES do
                    local im = Instance.new("ImageLabel")
                    im.Image = ids[i]; im.Visible = false; im.Parent = intro
                    hold[i] = im
                end
                for b = 1, FRAMES, 6 do
                    local batch = {}
                    for i = b, math.min(b+5, FRAMES) do batch[#batch+1] = hold[i] end
                    pcall(function() CP:PreloadAsync(batch) end)
                    setP(0.45 + (math.min(b+5, FRAMES) / FRAMES) * 0.5)
                    task.wait(0.02)
                end
                pcall(function() CP:PreloadAsync({ snd }) end)
                setP(1); subLbl.Text = "ready"
                task.wait(0.45)
                for _, im in ipairs(hold) do im:Destroy() end

                -- crossfade loading -> welcome
                TweenSvc:Create(loadG, TweenInfo.new(0.35), { GroupTransparency = 1 }):Play()
                task.wait(0.32)
                loadG.Visible = false
                vid.Image = ids[1]
                welG.Visible = true
                TweenSvc:Create(welG, TweenInfo.new(0.5, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
                    { GroupTransparency = 0 }):Play()

                -- play audio + flipbook together (SOUND the moment it is shown)
                snd.Volume = 0; snd:Play()
                TweenSvc:Create(snd, TweenInfo.new(0.4), { Volume = 0.8 }):Play()
                task.spawn(function()
                    for f = 1, FRAMES do
                        if not vid.Parent then break end
                        vid.Image = ids[f]
                        task.wait(1/FPS)
                    end
                end)

                -- hold on the welcome (~4s clip) then hand off to the menu
                task.wait(4.1)
                gui.Enabled = true
                reachedMenu = true
                pcall(function()
                    win.Size = UDim2.fromOffset(1092, 702)
                    TweenSvc:Create(win, TweenInfo.new(0.55, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
                        { Size = UDim2.fromOffset(1120,720) }):Play()
                end)
                TweenSvc:Create(snd, TweenInfo.new(0.55), { Volume = 0 }):Play()
                TweenSvc:Create(back, TweenInfo.new(0.6, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
                    { GroupTransparency = 1 }):Play()
                task.wait(0.64)
            end)
            if snd then pcall(function() snd:Stop() end) end
            if not reachedMenu then gui.Enabled = true end
            pcall(function() intro:Destroy() end)
        end)
    end
end

end) if not ok then warn('[Fosakened] section error (forsaken_ui.lua): '..tostring(err)) end end

