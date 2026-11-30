-- Bringing strangers to the settlement: guests at the gate, raiders, watchers.
-- Everything goes through A-Life's own spawn service (ProjectALife.DebugService
-- .spawnEncounter, the same path its RaidDirector uses), so the NPCs are ordinary
-- A-Life actors with A-Life behaviour. This file also knows where "the gate" is.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Territory"

local ZS = ZondreSettlement
local T = ZS.Territory
local Spawner = ZS.Spawner or { adapters = {}, metrics = { requested = 0, spawned = 0, failed = 0 } }
ZS.Spawner = Spawner

local function catalog()
    local c = ProjectALife and ProjectALife.Catalog
    if c == nil then return nil end
    local current = c.current
    if current == nil and type(c.load) == "function" then
        local ok, value = pcall(c.load)
        if ok then current = value end
    end
    return current
end

-- geometry ------------------------------------------------------------------------------

-- Walks from the territory centre along `angle` until it is outside every area,
-- then `margin` tiles further: where a stranger stops and waits.
function Spawner.gate(settlement, angle, margin)
    local c = T.center(settlement.rects or {})
    if c == nil then return nil end
    local dx, dy = math.cos(angle), math.sin(angle)
    local step = 0
    while step < 300 and T.contains(settlement.rects, c.x + dx * step, c.y + dy * step, 0) do step = step + 1 end
    step = step + (margin or 3)
    return { x = math.floor(c.x + dx * step), y = math.floor(c.y + dy * step), z = 0 }
end

-- a point `distance` tiles beyond the gate on the same bearing
function Spawner.ring(settlement, angle, distance)
    local gate = Spawner.gate(settlement, angle, 0)
    if gate == nil then return nil end
    return { x = math.floor(gate.x + math.cos(angle) * distance), y = math.floor(gate.y + math.sin(angle) * distance),
        z = 0 }
end

-- "n", "ne", ... (PZ: y grows to the south)
function Spawner.compass(angle)
    local names = { "e", "se", "s", "sw", "w", "nw", "n", "ne" }
    local a = angle % (2 * math.pi)
    local index = math.floor((a + math.pi / 8) / (math.pi / 4)) % 8
    return names[index + 1]
end

-- the bearing that points away from the owners standing near the base (so a
-- stranger walks in from out there rather than spawning next to someone)
function Spawner.bearing(settlement, seed)
    return (ZS.hash(tostring(seed)) % 360) * math.pi / 180
end

-- factions and profiles --------------------------------------------------------------------

local function factionRules() return ProjectALife and ProjectALife.FactionSpawnRules end

-- kind: "friendly" (guests) or "hostile" (raiders, watchers, pursuers)
function Spawner.faction(kind, position)
    if type(Spawner.adapters.faction) == "function" then return Spawner.adapters.faction(kind, position) end
    local rules, current = factionRules(), catalog()
    if rules == nil or current == nil then return nil end
    local roll = ZS.chance()
    local picked
    if kind == "hostile" then
        pcall(function()
            picked = rules.pick(current, position, "raid", roll, true, nil, nil, "fullscale_raid")
                or rules.pick(current, position, "raid", roll, true)
        end)
    else
        pcall(function()
            picked = rules.pick(current, nil, nil, roll, false, nil, nil, nil,
                function(faction) return not rules.hostile(faction) end)
            if picked == nil then
                picked = rules.pick(current, nil, nil, roll, false, nil, nil, nil,
                    function(faction) return not rules.outlaw(faction) end)
            end
        end)
    end
    return picked and picked.id or nil
end

function Spawner.profiles(count, factionId, friendly)
    if type(Spawner.adapters.profiles) == "function" then return Spawner.adapters.profiles(count, factionId, friendly) end
    local service = ProjectALife and ProjectALife.DebugService
    if service == nil or type(service.hostileProfileIds) ~= "function" then return nil end
    local ok, ids = pcall(service.hostileProfileIds, count, ZS.nowMs() + ZS.randInt(0, 9999), factionId, true)
    if ok and type(ids) == "table" and #ids > 0 then return ids end
    if friendly then return nil end
    ok, ids = pcall(service.hostileProfileIds, count, ZS.nowMs(), nil, false)
    if ok and type(ids) == "table" and #ids > 0 then return ids end
    return nil
end

-- spawning ---------------------------------------------------------------------------------

-- Asks A-Life for a group. `done(uids or nil, reason)` runs once the group is in
-- the world (that may be a few seconds later). Returns false if refused at once.
function Spawner.group(player, args, done)
    done = done or function() end
    Spawner.metrics.requested = Spawner.metrics.requested + 1
    local function finish(uids, reason)
        if uids ~= nil and #uids > 0 then
            Spawner.metrics.spawned = Spawner.metrics.spawned + #uids
        else
            uids = nil
            Spawner.metrics.failed = Spawner.metrics.failed + 1
            ZS.debug("spawn failed", args.requestId, reason)
        end
        local ok, err = pcall(done, uids, reason)
        if not ok then ZS.log("spawn callback failed", args.requestId, err) end
    end
    if type(Spawner.adapters.spawn) == "function" then
        return Spawner.adapters.spawn(player, args, finish)
    end
    local service = ProjectALife and ProjectALife.DebugService
    if player == nil or service == nil or type(service.spawnEncounter) ~= "function" then
        finish(nil, "spawn_service_unavailable")
        return false
    end
    local ok, accepted, reason = pcall(service.spawnEncounter, player, args)
    if not ok or not accepted then
        finish(nil, ok and reason or tostring(accepted))
        return false
    end
    local watching = false
    if type(service.watchGroup) == "function" then
        local okWatch, watched = pcall(service.watchGroup, args.requestId, function(outcome)
            local uids = type(outcome) == "table" and type(outcome.actorUids) == "table" and outcome.actorUids or nil
            finish(uids and ZS.copy(uids) or nil, type(outcome) == "table" and outcome.reason or nil)
        end)
        watching = okWatch and watched == true
    end
    if not watching then finish(nil, "group_outcome_unavailable") end
    return watching
end

-- how many of these actors are still in the world and alive
function Spawner.alive(uids)
    local registry = ProjectALife and ProjectALife.ActorRegistry
    local count = 0
    for _, uid in ipairs(uids or {}) do
        local record = registry and registry.peek(uid)
        if record ~= nil and record.lifecycle ~= "dead" then count = count + 1 end
    end
    return count
end

-- turns a stranger loose: forget the gate, wander off away from the base
function Spawner.release(uid, settlement, angle)
    local registry = ProjectALife and ProjectALife.ActorRegistry
    if registry == nil or registry.peek(uid) == nil then return false end
    local far = settlement and Spawner.ring(settlement, angle or 0, 90) or nil
    for _ = 1, 2 do
        local current = registry.peek(uid)
        if current == nil then return false end
        local updated, err = registry.update(uid, current.revision, function(record)
            local memory = type(record.memory) == "table" and record.memory or {}
            record.memory = memory
            memory.stance, memory.stanceAnchor, memory.holdPost = nil, nil, nil
            memory.behaviorProfile = "patrol"
            if far ~= nil then memory.home, memory.spawnOrigin = far, far end
        end)
        if updated ~= nil then return true end
        if err ~= "actor_revision_conflict" then return false end
    end
    return false
end

-- an owner of the settlement who is online and within `reach` tiles of it
function Spawner.ownerNear(settlement, reach)
    local best, bestD
    for _, player in ipairs(ZS.onlinePlayers()) do
        if ZS.Ledger.isOwner(settlement, player) then
            local x, y = ZS.position(player)
            local dead = false
            pcall(function() dead = player:isDead() == true end)
            if x ~= nil and not dead then
                local d = T.distance(settlement.rects, x, y) or math.huge
                if d <= reach and (bestD == nil or d < bestD) then best, bestD = player, d end
            end
        end
    end
    return best, bestD
end

return Spawner
