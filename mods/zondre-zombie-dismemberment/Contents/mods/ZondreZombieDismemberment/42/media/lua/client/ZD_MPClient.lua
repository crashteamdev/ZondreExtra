-- Zondre: client side of the fork's protocol (see shared/ZD_Network.lua).
-- Replaces the original's polling (every client asked the server about every
-- zombie it saw). The client only listens: "State" and "Roster" entries are
-- matched to its own zombie objects by online id, outfit and position, and
-- shown through ZD.View. Entries for zombies the client has not created yet
-- wait in `pending` until OnZombieUpdate sees that id.
require "ZD_Network"
require "ZD_Runtime"
if not isClient() or isServer() then return end

local N = ZD_Network
local ZD = ZombieDismemberment
local View = ZD.View

local PENDING_MS = 10000

local byID = {}     -- online id -> zombie object last seen with it
local pending = {}  -- online id -> { e = entry, t = ms, f = impact }
local misses = {}   -- zombie -> rosters in a row that did not list it
N.client = { byID = byID, pending = pending, misses = misses, applied = 0 }

local function localPlayer()
    return getPlayer()
end

local function matches(zombie, e)
    if N.onlineID(zombie) ~= e.i then return false end
    if zombie:isDead() then return false end
    local key = ZD.outfitKey(zombie)
    if e.o ~= nil and key ~= nil and key ~= e.o then return false end
    local dx, dy = zombie:getX() - e.x, zombie:getY() - e.y
    return dx * dx + dy * dy <= N.MATCH_TILES * N.MATCH_TILES and math.abs(zombie:getZ() - e.z) < 2
end

local function apply(zombie, e, impact)
    local state = ZD.decode(e.c)
    local s = View.shown[zombie]
    if s and s.sig == ZD.stateSignature(ZD.copyState(state)) and not impact then
        misses[zombie] = nil
        return
    end
    View.set(zombie, state, impact)
    misses[zombie] = nil
    N.client.applied = N.client.applied + 1
end

local function offer(e, impact)
    if not N.validEntry(e) then return nil end
    local zombie = byID[e.i]
    if zombie and matches(zombie, e) then
        apply(zombie, e, impact)
        pending[e.i] = nil
        return zombie
    end
    pending[e.i] = { e = e, t = getTimestampMs(), f = impact }
    return nil
end

-- Called by the runtime for every zombie update on this client.
function N.clientSeen(zombie)
    local id = zombie:getOnlineID()
    if id == nil or id == -1 then return end
    if byID[id] ~= zombie then
        byID[id] = zombie
        local p = pending[id]
        if p then
            if getTimestampMs() - p.t > PENDING_MS then
                pending[id] = nil
            elseif matches(zombie, p.e) then
                pending[id] = nil
                apply(zombie, p.e, p.f)
            end
        end
    end
end

-- Zombies shown as dismembered near the player that the roster did not list.
local function sweep(listed)
    local player = localPlayer()
    if not player then return end
    local px, py = player:getX(), player:getY()
    local radius = N.RANGE * 0.7
    for zombie in pairs(View.shown) do
        local id = N.onlineID(zombie)
        local dx, dy = zombie:getX() - px, zombie:getY() - py
        if id and not listed[zombie] and dx * dx + dy * dy <= radius * radius and not zombie:isDead() then
            misses[zombie] = (misses[zombie] or 0) + 1
            if misses[zombie] >= N.MISSES_TO_CLEAR then
                misses[zombie] = nil
                View.clear(zombie)
            end
        end
    end
end

local function onServerCommand(module, command, args)
    if module ~= ZD.MODKEY or type(args) ~= "table" or args.v ~= N.PROTOCOL then return end
    if command == "State" then
        local impact = N.number(args.f, 1, 5) and args.f or nil
        offer(args, impact)
    elseif command == "Roster" and type(args.e) == "table" then
        local listed = {}
        for i = 1, math.min(#args.e, N.MAX_ENTRIES) do
            local zombie = offer(args.e[i], nil)
            if zombie then listed[zombie] = true end
        end
        sweep(listed)
        local now = getTimestampMs()
        for id, p in pairs(pending) do
            if now - p.t > PENDING_MS then pending[id] = nil end
        end
    end
end

local function reset()
    for k in pairs(byID) do byID[k] = nil end
    for k in pairs(pending) do pending[k] = nil end
    for k in pairs(misses) do misses[k] = nil end
end

Events.OnServerCommand.Add(onServerCommand)
Events.OnGameStart.Add(reset)
Events.OnDisconnect.Add(reset)
