if isClient() then return end

-- Zondre fork: server-side horde brain.
--
-- Runs on the dedicated server (and in singleplayer). It looks at every zombie
-- the server knows, whichever client simulates it, and forms, grows, merges and
-- leads hordes. Orders go to the owning client (see shared/ZWZ_HordeOrders.lua);
-- zombies nobody owns, and every zombie in singleplayer, are pathed directly.
--
-- Lone zombies stay with the client-side Wandering Zombies logic; a zombie is
-- taken over only while it is in a horde or held for one.
--
-- State lives in memory only: after a restart hordes form again within seconds
-- (onlineIDs do not survive a restart anyway).

require "ZWZ_Config"
require "ZWZ_HordeOrders"
require "RYUKU_WanderingZombies_Vector"
require "RYUKU_WanderingZombies_Utility"
require "RYUKU_WanderingZombies_SandboxVars"

local C = ZWZConfig.server

local Brain = {
    entries = {},      -- zombie -> entry
    byId = {},         -- onlineID -> entry (multiplayer)
    hordes = {},       -- array of hordes
    hordeCursor = 1,
    nextSeq = 0,       -- creation order of entries, a stable tiebreak
    cursor = 0,        -- scan position in the cell zombie list
    lap = 0,           -- number of finished scan laps
    lapStartMs = nil,
    lapMs = 0,         -- duration of the last scan lap
    timeActive = false, -- horde time window, evaluated once per tick
    grid = {},         -- cell key -> array of loner entries, rebuilt every scan lap
    gridSize = 20,
    seedQueue = {},
    seedCursor = 1,
    dirty = {},        -- entry -> true, orders waiting for the next flush
    nextFlushMs = 0,
    nextKeepAliveMs = 0,
    nextStatsMs = 0,
    nextGridMs = 0,
    stats = { scanned = 0, visited = 0, orders = 0, sent = 0, sendErrors = 0, busyReports = 0,
        rejected = { missing = 0, remote = 0, dead = 0, unloaded = 0, foreign = 0, special = 0, external = 0 } },
}
ZWZBrain = Brain

-- helpers ---------------------------------------------------------------------

local function nowMs() return getTimestampMs() end

local function sandbox() return SandboxVars.WanderingZombies end
local function rally(key) return SandboxVars.ZombieConfig[key] end

local function floorZ(z) return math.floor(z or 0) end

local function pos(e) return WZVector:new(e.zed) end

local function dist(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function hordeSize(h) return 1 + #h.followers end

local function hasRoom(h, extra)
    if not zwzGrowthEnabled() then
        local limit = rally("RallyGroupSize")
        return limit <= 0 or #h.followers + (extra or 1) <= limit
    end
    local maxSize = zwzGet("MaxHordeSize")
    return maxSize <= 0 or hordeSize(h) + (extra or 1) <= maxSize
end

local function recruitRadius()
    if not zwzGrowthEnabled() then return rally("RallyTravelDistance") end
    return math.min(zwzGet("RecruitRadius"), rally("RallyTravelDistance"))
end

local function matchingSpeed(a, b)
    return not sandbox().GroupBySpeed or a.speed == b.speed
end

local function speedAllowed(e) return wzIsSpeedTypeAllowed(e.speed) end

local function ownerOf(zombie)
    if not isServer() then return nil end
    local ok, owner = pcall(zombie.getOwnerPlayer, zombie)
    if ok then return owner end
    return nil
end

-- Calm Before The Storm, as in client/RYUKU_WanderingZombies.lua
local function inCooldownPhase()
    if SandboxVars.CBTS == nil or not getActivatedMods():contains("CBTS") then return true end
    local data = ModData.exists("CBTS_Data") and ModData.get("CBTS_Data") or nil
    if data == nil then return true end
    local phaseTime = (SandboxVars.CBTS.RandomDurationFlag and data.RandomCooldownPhaseDuration) or
        (SandboxVars.CBTS.CooldownPhaseDuration * 60)
    return data.Counter < phaseTime
end

local function hordeTimeActive()
    return inCooldownPhase() and (wzIsTimeNow("StartHour", true) or wzIsTimeNow("HomingStartHour", true) or
        wzIsTimeNow("FleeStartHour", true))
end

-- orders ------------------------------------------------------------------------

-- the latest order of a zombie replaces any order not sent yet
local function queue(e, kind, x, y, z)
    e.pending = { k = kind, x = x, y = y, z = z }
    -- a zombie needs time to receive a path and start walking: it counts as
    -- moving for a while, so it is neither taken for stuck nor re-pathed at once
    if kind == "p" then e.movedAt = nowMs() end
    if kind == "r" then
        e.managed = false
    else
        e.managed = true
    end
    Brain.dirty[e] = true
end

local function pathOrder(e, target, z)
    queue(e, "p", math.floor(target.x), math.floor(target.y), z)
end

local function release(e)
    if e.managed then queue(e, "r") end
end

-- a player who just left may still be the owner the scan knows; the rest of the
-- batches must go out anyway (the next scan picks the new owner and resends)
local function send(owner, chunk)
    local ok, err = pcall(sendServerCommand, owner, ZWZ_MODULE, "orders", { o = chunk })
    if ok then
        Brain.stats.sent = Brain.stats.sent + 1
    else
        Brain.stats.sendErrors = Brain.stats.sendErrors + 1
        if Brain.stats.sendErrors <= 3 then print("[ZondreHordes] send failed: " .. tostring(err)) end
    end
end

local function flush(now)
    local batches = {}
    for e in pairs(Brain.dirty) do
        local order = e.pending
        e.pending = nil
        if order ~= nil then
            Brain.stats.orders = Brain.stats.orders + 1
            if isServer() and e.owner ~= nil then
                if e.id ~= nil then
                    local batch = batches[e.owner]
                    if batch == nil then
                        batch = {}
                        batches[e.owner] = batch
                    end
                    order.i = e.id
                    table.insert(batch, order)
                end
            elseif order.k == "r" or not e.gone then
                zwzApplyOrder(e.zed, order)
            end
        end
    end
    Brain.dirty = {}

    for owner, batch in pairs(batches) do
        local chunk = {}
        for _, order in ipairs(batch) do
            table.insert(chunk, order)
            if #chunk >= C.MaxOrdersPerMessage then
                send(owner, chunk)
                chunk = {}
            end
        end
        if #chunk > 0 then send(owner, chunk) end
    end
end

local function keepAlive(now)
    -- marks of zombies this VM applied orders to directly (SP, unowned)
    local expired = {}
    for zombie, untilMs in pairs(ZWZOrders.managed) do
        if now >= untilMs then table.insert(expired, zombie) end
    end
    for _, zombie in ipairs(expired) do ZWZOrders.managed[zombie] = nil end

    for _, e in pairs(Brain.entries) do
        if e.managed and e.pending == nil then
            e.pending = { k = "m" }
            Brain.dirty[e] = true
        end
    end
end

-- the zombie got a new owner: tell it what the zombie is doing
local function resend(e)
    local h = e.horde
    if h ~= nil then
        if h.leader == e then
            if h.target ~= nil then pathOrder(e, h.target, h.targetZ) else queue(e, "h") end
        else
            local target = h.target or pos(h.leader)
            pathOrder(e, WZVector:copy(target):addRandNoZero(rally("RallyGroupRadius")), h.targetZ or floorZ(h.leader.z))
        end
    elseif e.heldBy ~= nil then
        pathOrder(e, pos(e), floorZ(e.z))
    end
end

-- hordes ------------------------------------------------------------------------

local function dissolve(h)
    h.dead = true
    local leader = h.leader
    leader.role, leader.horde = nil, nil
    release(leader)
    for _, f in ipairs(h.followers) do
        f.role, f.horde = nil, nil
        release(f)
    end
    h.followers = {}
end

local function removeFollower(h, e)
    for i = #h.followers, 1, -1 do
        if h.followers[i] == e then table.remove(h.followers, i) end
    end
end

-- takes a zombie out of its horde; a leader hands over to its closest follower
local function leave(e)
    local h = e.horde
    if h == nil then return end
    e.role, e.horde = nil, nil

    if h.leader == e then
        local best, bestDist = nil, nil
        local from = { x = e.x, y = e.y }
        for _, f in ipairs(h.followers) do
            local d = dist(f, from)
            if best == nil or d < bestDist then best, bestDist = f, d end
        end
        if best == nil then
            h.dead = true
        else
            removeFollower(h, best)
            h.leader = best
            best.role = "leader"
            if #h.followers == 0 then dissolve(h) end
        end
    else
        removeFollower(h, e)
        if #h.followers == 0 then dissolve(h) end
    end
    release(e)
end

local function addFollower(h, e, now)
    e.heldBy = nil
    e.role, e.horde = "follower", h
    e.nextCatchUpMs = now + zwzGet("CatchUpIntervalMs")
    table.insert(h.followers, e)
    local target = h.target or pos(h.leader)
    pathOrder(e, WZVector:copy(target):addRandNoZero(rally("RallyGroupRadius")), h.targetZ or floorZ(h.leader.z))
end

local function newHorde(leader, now)
    local h = {
        leader = leader, followers = {},
        nextMoveTick = 0, nextRecruitMs = now + zwzGet("RecruitIntervalMs"),
    }
    leader.heldBy = nil
    leader.role, leader.horde = "leader", h
    pathOrder(leader, leader, floorZ(leader.z)) -- stop a loner wander, the horde gathers here
    table.insert(Brain.hordes, h)
    return h
end

local function markBusy(e, now)
    e.busyUntil = now + C.BusyMs
    if e.horde ~= nil then
        leave(e)
    elseif e.heldBy ~= nil then
        e.heldBy = nil
        release(e)
    end
end

local function forget(e)
    leave(e)
    if e.heldBy ~= nil then
        e.heldBy = nil
        release(e)
    end
    e.gone = true
    Brain.entries[e.zed] = nil
    if e.id ~= nil and Brain.byId[e.id] == e then Brain.byId[e.id] = nil end
end

-- grid of loners ----------------------------------------------------------------

-- numeric keys: no string garbage per lookup (map coordinates stay far below 100000)
local function key(gx, gy) return gx * 100000 + gy end

local function cellKey(x, y)
    return key(math.floor(x / Brain.gridSize), math.floor(y / Brain.gridSize))
end

-- loners walk a little between scans: positions are refreshed only for those
-- that could be in range, the rest are skipped by their scanned position
local REFRESH_MARGIN = 6

-- free loners within radius of p on level z, closest first
local function lonersNear(p, z, radius, accept)
    local found = {}
    local cx, cy = math.floor(p.x / Brain.gridSize), math.floor(p.y / Brain.gridSize)
    local reach = math.ceil((radius + REFRESH_MARGIN) / Brain.gridSize)
    for gx = cx - reach, cx + reach do
        for gy = cy - reach, cy + reach do
            local cell = Brain.grid[key(gx, gy)]
            if cell ~= nil then
                for _, e in ipairs(cell) do
                    if not e.gone and e.role == nil and e.eligible and floorZ(e.z) == z and
                        dist(e, p) <= radius + REFRESH_MARGIN
                    then
                        e.x, e.y = e.zed:getX(), e.zed:getY()
                        local d = dist(e, p)
                        if d <= radius and (accept == nil or accept(e)) then
                            table.insert(found, { e = e, d = d })
                        end
                    end
                end
            end
        end
    end
    table.sort(found, function(a, b)
        if a.d ~= b.d then return a.d < b.d end
        return a.e.seq < b.e.seq
    end)
    return found
end

-- Loners around each seed candidate, for ordering only: counts in a fine grid
-- of cells `size` wide, summed over the 3x3 cells around a loner. Linear in the
-- number of loners; comparing every pair of a crowded city spiked the tick.
local function setDensities(list, size)
    local counts = {}
    for _, e in ipairs(list) do
        local k = key(math.floor(e.x / size), math.floor(e.y / size))
        counts[k] = (counts[k] or 0) + 1
    end
    for _, e in ipairs(list) do
        local cx, cy = math.floor(e.x / size), math.floor(e.y / size)
        local n = -1 -- itself
        for gx = cx - 1, cx + 1 do
            for gy = cy - 1, cy + 1 do
                n = n + (counts[key(gx, gy)] or 0)
            end
        end
        e.density = n
    end
end

-- a live horde with room whose leader is within recruit radius of the loner
local function recruitingHordeNear(e)
    if not zwzGrowthEnabled() then return nil end
    local radius = recruitRadius()
    for _, h in ipairs(Brain.hordes) do
        if not h.dead and dist(h.leader, e) <= radius and floorZ(h.leader.z) == floorZ(e.z) and
            matchingSpeed(h.leader, e) and hasRoom(h)
        then
            return h
        end
    end
    return nil
end

-- scan --------------------------------------------------------------------------

local function observe(zombie, now)
    local e = Brain.entries[zombie]
    Brain.stats.visited = Brain.stats.visited + 1
    -- This object came directly from the current cell zombie list.
    local valid, reason = wzIsValidZombie(zombie, true)
    if not valid then
        local rejected = Brain.stats.rejected
        if reason == nil or rejected[reason] == nil then reason = "external" end
        rejected[reason] = rejected[reason] + 1
        if e ~= nil then forget(e) end
        return
    end

    if e == nil then
        Brain.nextSeq = Brain.nextSeq + 1
        e = { zed = zombie, movedAt = now, seq = Brain.nextSeq }
        Brain.entries[zombie] = e
    end
    Brain.stats.scanned = Brain.stats.scanned + 1
    e.seen = now
    e.lap = Brain.lap
    e.x, e.y, e.z = zombie:getX(), zombie:getY(), zombie:getZ()
    e.speed = wzGetZombieSpeed(zombie)

    local id = zwzOnlineId(zombie)
    if id ~= e.id then
        if e.id ~= nil and Brain.byId[e.id] == e then Brain.byId[e.id] = nil end
        e.id = id
        if id ~= nil then Brain.byId[id] = e end
        if e.managed then resend(e) end
    end

    local owner = ownerOf(zombie)
    if owner ~= e.owner then
        e.owner = owner
        if e.managed then resend(e) end
    end

    if zwzIsBusy(zombie) then markBusy(e, now) end
    local busy = e.busyUntil ~= nil and now < e.busyUntil
    e.eligible = not busy and zombie:isOutside() and wzIsSpeedAllowed(zombie)
end

local function finishLap(now)
    -- forgotten: missed by two whole laps (one may skip a zombie when the list
    -- shifts) and not seen for Entry TTL. Time alone dissolved every horde when
    -- a lap took longer than the TTL (many zombies, a slow server tick).
    local stale = {}
    for _, e in pairs(Brain.entries) do
        if e.lap < Brain.lap - 1 and now - e.seen > C.EntryTtlMs then table.insert(stale, e) end
    end
    table.sort(stale, function(a, b) return a.seq < b.seq end)
    for _, e in ipairs(stale) do forget(e) end

    Brain.lap = Brain.lap + 1
    if Brain.lapStartMs ~= nil then Brain.lapMs = now - Brain.lapStartMs end
    Brain.lapStartMs = now

    local alive = {}
    for _, h in ipairs(Brain.hordes) do
        if not h.dead then table.insert(alive, h) end
    end
    Brain.hordes = alive
    if Brain.hordeCursor > #alive then Brain.hordeCursor = 1 end

    if now < Brain.nextGridMs then return end
    Brain.nextGridMs = now + C.GridIntervalMs

    Brain.gridSize = math.max(1, rally("RallyTravelDistance"))
    Brain.grid = {}
    Brain.seedQueue = {}
    Brain.seedCursor = 1
    local radius = recruitRadius()
    for _, e in pairs(Brain.entries) do
        if e.heldBy ~= nil then
            local h = e.heldBy
            if h.dead or not e.eligible or not hasRoom(h) or dist(h.leader, e) > radius + 2 then
                e.heldBy = nil
                release(e)
            end
        end
        if e.role == nil and e.eligible then
            local key = cellKey(e.x, e.y)
            local cell = Brain.grid[key]
            if cell == nil then
                cell = {}
                Brain.grid[key] = cell
            end
            table.insert(cell, e)
            if e.heldBy == nil then table.insert(Brain.seedQueue, e) end
        end
    end

    -- hordes are seeded from the densest spots first: the middle of a pack leads
    -- it, and outliers are recruited later instead of starting hordes of their own
    setDensities(Brain.seedQueue, math.max(3, rally("RallyGroupRadius") * 2))
    table.sort(Brain.seedQueue, function(a, b)
        if a.density ~= b.density then return a.density > b.density end
        return a.seq < b.seq
    end)
end

local function scanStep(now)
    local ok, list = pcall(function() return getCell():getZombieList() end)
    if not ok or list == nil then return end
    local size = list:size()
    if Brain.cursor >= size then
        Brain.cursor = 0
        finishLap(now)
        if size == 0 then return end
    end
    local stop = math.min(size, Brain.cursor + C.ScanPerTick)
    for i = Brain.cursor, stop - 1 do
        local zombie = list:get(i)
        if zombie ~= nil then observe(zombie, now) end
    end
    Brain.cursor = stop
end

-- seeding: loners close together start a horde -----------------------------------

local function seedLimit()
    local groupSize = rally("RallyGroupSize")
    local limit = (groupSize > 0 and groupSize + 1) or math.huge
    if zwzGrowthEnabled() then
        if zwzGet("SeedSize") > 0 then limit = zwzGet("SeedSize") end
        local maxSize = zwzGet("MaxHordeSize")
        if maxSize > 0 then limit = math.min(limit, maxSize) end
    end
    -- a horde has at least one follower: a lone leader would never dissolve
    return math.max(2, limit)
end

local function seed(e, now)
    if e.gone or e.role ~= nil or e.heldBy ~= nil or not e.eligible then return end
    e.x, e.y, e.z = e.zed:getX(), e.zed:getY(), e.zed:getZ()
    if recruitingHordeNear(e) ~= nil then return end -- it will be held and recruited

    local z = floorZ(e.z)
    local mates = lonersNear(e, z, rally("RallyTravelDistance"), function(other)
        return other ~= e and other.heldBy == nil and matchingSpeed(e, other)
    end)
    if #mates == 0 then return end

    local h = newHorde(e, now)
    local limit = seedLimit()
    for _, mate in ipairs(mates) do
        if hordeSize(h) >= limit then break end
        addFollower(h, mate.e, now)
    end
end

-- leading a horde -------------------------------------------------------------------

local function updateTicks(h)
    h.nextMoveTick = WZHordeCurrentTick + WZSandboxVars.HordeNumTicks + ZombRand(0, WZSandboxVars.HordeRandTicks + 1) +
        math.floor(#h.followers * sandbox().FollowerTicks)
end

local function readyToMove(h)
    return wzGetSandboxVar("Counter", true) == 1 or WZHordeCurrentTick - h.nextMoveTick >= 0
end

-- tracks real movement from positions (the server does not see client paths)
local function progress(e, now)
    e.x, e.y, e.z = e.zed:getX(), e.zed:getY(), e.zed:getZ()
    if e.px == nil or math.abs(e.x - e.px) + math.abs(e.y - e.py) > 0.3 then
        e.px, e.py, e.movedAt = e.x, e.y, now
    end
end

local function isMoving(e, now, window)
    return now - (e.movedAt or 0) < (window or C.MovingWindowMs)
end

local function closestPlayers(p)
    local result = {}
    local players = zwzAllPlayers()
    if players == nil then return result end
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        if player ~= nil and not player:isDead() then
            local pp = WZVector:new(player)
            local diff = pp:sub(p)
            local d = diff:mag()
            if d <= 150 then
                table.insert(result, { pos = pp, zpos = player:getZ(), age = player:getHoursSurvived(), dist = d, diff = diff })
            end
        end
    end
    table.sort(result, function(a, b) return a.dist < b.dist end)
    return result
end

local function wanderTarget(h, p, maxTravel)
    if not zwzCohesionEnabled() then return WZVector:copy(p):addRand(maxTravel) end
    local jitter = math.max(0, math.floor(zwzGet("HeadingJitter")))
    local heading = h.heading
    if heading == nil then heading = ZombRand(0, 360) else heading = heading + ZombRand(-jitter, jitter + 1) end
    heading = heading % 360
    h.heading = heading
    local d = ZombRand(math.floor(maxTravel / 2), maxTravel + 1)
    local rad = math.rad(heading)
    return WZVector:copy({ x = p.x + math.cos(rad) * d, y = p.y + math.sin(rad) * d })
end

-- flee / homing / wander, as the client logic picks for a horde leader
local function chooseTarget(h, p, players)
    local maxTravel = wzGetSandboxVar("MaxTravel", true)
    local aged = nil
    for _, v in ipairs(players) do
        if v.age >= sandbox().HoursSurvived then
            aged = v
            break
        end
    end

    h.homing = false
    local target, z
    if #players > 0 and players[1].dist < wzGetSandboxVar("FleeRadius", true) and wzIsTimeNow("FleeStartHour", true) and
        ZombRand(100) < wzGetSandboxVar("FleePlayers", true)
    then
        target = WZVector:copy(p):moveTo(WZVector:copy(p):sub(players[1].pos):normal(), ZombRand(0, maxTravel))
        z = ZombRand(0, 4)
    elseif aged ~= nil and aged.dist > wzGetSandboxVar("Radius", true) and wzIsTimeNow("HomingStartHour", true) and
        ZombRand(100) < wzGetSandboxVar("ToPlayers", true)
    then
        target = WZVector:copy(p):moveTo(aged.diff:addRand(20):normal(), ZombRand(0, math.min(maxTravel, math.floor(aged.dist))))
        h.homing = true
        z = ZombRand(0, math.floor(aged.zpos))
    elseif wzIsTimeNow("StartHour", true) and ZombRand(100) < wzGetSandboxVar("WanderChance", true) then
        target = wanderTarget(h, p, maxTravel)
        z = ZombRand(0, 4)
    end
    if target == nil then return nil end

    -- Try Stop Virtual: keep hordes inside the loaded area around the nearest player
    if sandbox().TryStopVirtual and #players > 0 then
        local diff = players[1].pos:sub(target)
        local d = diff:mag()
        if d >= 95 then target:moveTo(diff:normal(), (d - 95) + ZombRand(0, maxTravel)) end
    end

    if z > 0 then
        local square = getCell():getGridSquare(math.floor(target.x), math.floor(target.y), z)
        if not square or not square:isSolidFloor() then z = 0 end
    end
    return target, z
end

local function moveHorde(h, target, z)
    h.target, h.targetZ = target, z
    pathOrder(h.leader, target, z)
    for _, f in ipairs(h.followers) do
        pathOrder(f, WZVector:copy(target):addRandNoZero(rally("RallyGroupRadius")), z)
    end
end

-- gathers loners near the leader: holds them, recruits one per interval
local function grow(h, now, leaderPos)
    if not hasRoom(h) then return false end
    local z = floorZ(h.leader.z)
    local loners = lonersNear(leaderPos, z, recruitRadius(), function(other)
        return matchingSpeed(h.leader, other) and (other.heldBy == nil or other.heldBy == h or other.heldBy.dead)
    end)
    if #loners == 0 then return false end

    if not zwzGrowthEnabled() then
        for _, l in ipairs(loners) do
            if not hasRoom(h) then break end
            addFollower(h, l.e, now)
        end
        return false
    end

    -- held loners stop where they are (a path to their own square, as the client
    -- logic interrupts a zombie) and wait to be recruited
    for _, l in ipairs(loners) do
        if l.e.heldBy ~= h then
            l.e.heldBy = h
            pathOrder(l.e, l.e, floorZ(l.e.z))
        end
    end
    if now >= h.nextRecruitMs then
        addFollower(h, loners[1].e, now)
        h.nextRecruitMs = now + zwzGet("RecruitIntervalMs")
    end
    return true
end

local function mergeInto(target, from, now)
    local destination = target.target or pos(target.leader)
    local z = target.targetZ or floorZ(target.leader.z)
    local members = { from.leader }
    for _, f in ipairs(from.followers) do table.insert(members, f) end
    from.dead = true
    from.followers = {}
    for _, m in ipairs(members) do
        m.role, m.horde = "follower", target
        table.insert(target.followers, m)
        pathOrder(m, WZVector:copy(destination):addRandNoZero(rally("RallyGroupRadius")), z)
    end
    target.mergeTime = now + #target.followers * sandbox().MergeCooldown
end

local function tryMerge(h, now)
    if not sandbox().Merge or (h.mergeTime ~= nil and now < h.mergeTime) then return end
    local reach = rally("RallyTravelDistance")
    for _, other in ipairs(Brain.hordes) do
        if other ~= h and not other.dead and dist(h.leader, other.leader) <= reach and
            (other.mergeTime == nil or now >= other.mergeTime) and
            floorZ(other.leader.z) == floorZ(h.leader.z) and matchingSpeed(h.leader, other.leader) and
            (not zwzGrowthEnabled() or hasRoom(h, hordeSize(other)))
        then
            if #h.followers >= #other.followers then mergeInto(h, other, now) else mergeInto(other, h, now) end
            return
        end
    end
end

local function stragglersWait(h, now, leaderPos)
    if not zwzCohesionEnabled() or #h.followers == 0 then return false end
    local radius, far = zwzGet("CohesionRadius"), 0
    for _, f in ipairs(h.followers) do
        if dist(f, leaderPos) > radius then far = far + 1 end
    end
    if far * 100 <= #h.followers * zwzGet("StragglerShare") then
        h.waitSince = nil
        return false
    end
    if h.waitSince == nil then h.waitSince = now end
    if now - h.waitSince >= zwzGet("StragglerWaitMs") then
        h.waitSince = nil
        return false
    end
    return true
end

local function catchUp(h, now, leaderPos)
    if not zwzCohesionEnabled() then return end
    local radius = zwzGet("CohesionRadius")
    for _, f in ipairs(h.followers) do
        if dist(f, leaderPos) > radius and not isMoving(f, now) and now >= (f.nextCatchUpMs or 0) then
            f.nextCatchUpMs = now + zwzGet("CatchUpIntervalMs")
            pathOrder(f, WZVector:copy(leaderPos):addRandNoZero(rally("RallyGroupRadius")), floorZ(h.leader.z))
        end
    end
end

local function upkeep(h, now)
    local leader = h.leader
    progress(leader, now)
    if not speedAllowed(leader) then
        leave(leader)
        return
    end

    -- followers that strayed too far or changed speed drop out
    local leaderPos = { x = leader.x, y = leader.y }
    local reach = rally("RallyTravelDistance")
    for i = #h.followers, 1, -1 do
        local f = h.followers[i]
        if f ~= nil then
            progress(f, now)
            if dist(f, leaderPos) > reach or not matchingSpeed(leader, f) or not speedAllowed(f) then
                leave(f)
            end
        end
    end
    if h.dead or h.leader ~= leader then return end

    if not Brain.timeActive then return end

    local gathering = grow(h, now, leaderPos)
    if h.dead then return end
    tryMerge(h, now)
    if h.dead or h.leader ~= leader then return end
    catchUp(h, now, leaderPos)

    -- still travelling: leave it alone (or stop a homing horde close to a player)
    if h.target ~= nil and dist(leaderPos, h.target) > C.ArriveRadius and isMoving(leader, now, C.StuckMs) then
        if h.homing and wzGetSandboxVar("RadiusInterrupt", true) then
            local players = closestPlayers(leaderPos)
            if #players > 0 and players[1].dist <= wzGetSandboxVar("Radius", true) then
                moveHorde(h, WZVector:copy(leaderPos), floorZ(leader.z))
                h.target = nil
            end
        end
        return
    end

    if not readyToMove(h) then return end

    -- gather loners and wait for stragglers before moving on
    if gathering and zwzGrowthEnabled() then
        if h.gatherSince == nil then h.gatherSince = now end
        if now - h.gatherSince < zwzGet("GatherWaitMs") then return end
    else
        h.gatherSince = nil
    end
    if stragglersWait(h, now, leaderPos) then return end

    local target, z = chooseTarget(h, WZVector:copy(leaderPos), closestPlayers(leaderPos))
    updateTicks(h)
    if target ~= nil then moveHorde(h, target, z) end
end

-- tick ----------------------------------------------------------------------------

local function printStats(now)
    local hordes, members, held, busy, managed = 0, 0, 0, 0, 0
    for _, h in ipairs(Brain.hordes) do
        if not h.dead then
            hordes = hordes + 1
            members = members + hordeSize(h)
        end
    end
    local tracked = 0
    for _, e in pairs(Brain.entries) do
        tracked = tracked + 1
        if e.heldBy ~= nil then held = held + 1 end
        if e.busyUntil ~= nil and now < e.busyUntil then busy = busy + 1 end
        if e.managed then managed = managed + 1 end
    end
    print("[ZondreHordes] tracked=" .. tracked .. " hordes=" .. hordes .. " members=" .. members ..
        " held=" .. held .. " busy=" .. busy .. " managed=" .. managed ..
        " orders=" .. Brain.stats.orders .. " messages=" .. Brain.stats.sent .. " sendErrors=" .. Brain.stats.sendErrors ..
        " busyReports=" .. Brain.stats.busyReports .. " lapMs=" .. Brain.lapMs ..
        " visited=" .. Brain.stats.visited .. " accepted=" .. Brain.stats.scanned ..
        " rejectDead=" .. Brain.stats.rejected.dead .. " rejectUnloaded=" .. Brain.stats.rejected.unloaded ..
        " rejectForeign=" .. Brain.stats.rejected.foreign .. " rejectSpecial=" .. Brain.stats.rejected.special ..
        " rejectRemote=" .. Brain.stats.rejected.remote .. " rejectMissing=" .. Brain.stats.rejected.missing ..
        " rejectExternal=" .. Brain.stats.rejected.external)
end

local function onTick()
    if not zwzServerHordes() or WZSandboxVars.HordeCounter == nil then return end
    local now = nowMs()
    Brain.timeActive = hordeTimeActive()

    scanStep(now)

    local startMs = nowMs()
    local total = #Brain.hordes
    for _ = 1, total do
        if nowMs() - startMs > C.BudgetMs then break end
        if Brain.hordeCursor > #Brain.hordes then Brain.hordeCursor = 1 end
        local h = Brain.hordes[Brain.hordeCursor]
        Brain.hordeCursor = Brain.hordeCursor + 1
        if h ~= nil and not h.dead and now >= (h.nextUpkeepMs or 0) then
            h.nextUpkeepMs = now + C.UpkeepIntervalMs
            upkeep(h, now)
        end
    end

    if Brain.timeActive then
        while Brain.seedCursor <= #Brain.seedQueue and nowMs() - startMs <= C.BudgetMs do
            seed(Brain.seedQueue[Brain.seedCursor], now)
            Brain.seedCursor = Brain.seedCursor + 1
        end
    end

    if now >= Brain.nextKeepAliveMs then
        Brain.nextKeepAliveMs = now + C.KeepAliveMs
        keepAlive(now)
    end
    if now >= Brain.nextFlushMs then
        Brain.nextFlushMs = now + C.FlushIntervalMs
        flush(now)
    end
    if now >= Brain.nextStatsMs then
        if Brain.nextStatsMs > 0 then printStats(now) end
        Brain.nextStatsMs = now + C.StatsIntervalMs
    end
end

Events.OnTick.Add(onTick)

-- the owning client reports zombies that got a target, were alerted or became NPCs
local function onClientCommand(module, command, player, args)
    if module ~= ZWZ_MODULE or command ~= "busy" or type(args) ~= "table" or type(args.ids) ~= "table" then return end
    local now = nowMs()
    for _, id in pairs(args.ids) do
        local e = Brain.byId[tonumber(id)]
        -- the owner may have changed since the scan last looked
        if e ~= nil and e.owner ~= player and ownerOf(e.zed) == player then e.owner = player end
        if e ~= nil and e.owner == player then
            Brain.stats.busyReports = Brain.stats.busyReports + 1
            markBusy(e, now)
            e.eligible = false
        end
    end
end

Events.OnClientCommand.Add(onClientCommand)

-- debug / tests -------------------------------------------------------------------

-- { { leader = zombie, followers = { zombie, ... } }, ... }
function zwzBrainHordes()
    local result = {}
    for _, h in ipairs(Brain.hordes) do
        if not h.dead then
            local entry = { leader = h.leader.zed, followers = {} }
            for _, f in ipairs(h.followers) do table.insert(entry.followers, f.zed) end
            table.insert(result, entry)
        end
    end
    return result
end

function zwzBrainEntry(zombie)
    return Brain.entries[zombie]
end
