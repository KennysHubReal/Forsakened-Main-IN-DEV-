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
