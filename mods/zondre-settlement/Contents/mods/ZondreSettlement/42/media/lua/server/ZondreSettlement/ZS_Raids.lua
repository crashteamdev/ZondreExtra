-- Raids on the settlement, in stages:
--
--   watch    a hostile faction has heard about the place (fame) and sends a couple of
--            watchers who hold a spot ~45 tiles out. Guards on duty (and owners at
--            home) may spot them: the journal says from which side. Kill the
--            watchers and the raid is usually called off.
--   strike   at night after 8-20 hours. Needs an owner within reach of the base;
--            if nobody comes home for a day, the fight happens without them.
--   active   one or two waves of A-Life raiders (assault/manhunt, the same spawn
--            path A-Life's RaidDirector uses) come at the base. Settlers fight
--            them (raiders carry hostileOverride, see ZS_Hooks relations).
--   result   repelled (fame, morale) or lost (settlers dead, the owner down, part
--            of the storage looted when it is next loaded).
--
--   settlement.raid = { id, stage, angle, factionId, startedHours, strikeAtHours,
--       spotted, informed, watchers = {state, uids}, size, waves, wave, uids,
--       pending, spawned, target, activeSinceHours, deaths }

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Storage"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Fame"
require "ZondreSettlement/ZS_Spawner"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Skills"
require "ZondreSettlement/ZS_Work"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members
local Storage = ZS.Storage
local Memories = ZS.Memories
local Fame = ZS.Fame
local Spawner = ZS.Spawner
local Raids = ZS.Raids or { lastTickMs = 0, adapters = {},
    metrics = { started = 0, spotted = 0, calledOff = 0, launched = 0, repelled = 0, lost = 0, far = 0 } }
ZS.Raids = Raids

Raids.settings = {
    minFame = 20,
    watchHoursMin = 8, watchHoursMax = 20,
    informedHoursMin = 6, informedHoursMax = 12,
    watcherDistance = 45, waveDistance = 38,
    ownerReach = 150,
    strikeWaitHours = 24,
    activeTimeoutHours = 3,
    waveGapHours = 0.15,
    spawnTimeoutHours = 0.5,
    callOffChance = 0.7,
}

-- sandbox Raids: 1 off, 2 rare, 3 normal, 4 often
Raids.frequency = {
    [2] = { perHour = 1 / 240, cooldownDays = 10 },
    [3] = { perHour = 1 / 120, cooldownDays = 6 },
    [4] = { perHour = 1 / 60, cooldownDays = 3 },
}

local function roll()
    if type(Raids.adapters.roll) == "function" then return Raids.adapters.roll() end
    return ZS.chance()
end

local function level() return math.floor(ZS.getNumber("Raids")) end
function Raids.enabled() return level() >= 2 and ZS.enabled() end

local function center(settlement) return T.center(settlement.rects or {}) or Members.anchorOf(settlement) end

-- pushes a time (world hours) into the next night (22:00-01:00) unless it is night already
function Raids.nightAfter(at)
    local now = ZS.hours()
    local hod = (ZS.hourOfDay() + (at - now)) % 24
    if hod >= 21 or hod < 4 then return at end
    return at + (22 - hod) + roll() * 3
end

local function activeMembers(settlement)
    local result = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.status == "active" then result[#result + 1] = member end
    end
    return result
end

local function bad(member) return ZS.Loyalty ~= nil and ZS.Loyalty.bad(member) end

function Raids.size(settlement, raid)
    local fame = Fame.value(settlement)
    local n = 3 + math.floor(fame / 20) + math.floor(#activeMembers(settlement) / 3)
    if raid ~= nil and raid.informed then n = n + 2 end
    return ZS.clamp(n, 3, 8)
end

-- start ---------------------------------------------------------------------------------------

function Raids.begin(settlement, opts)
    opts = opts or {}
    local now = ZS.hours()
    local c = center(settlement)
    local raid = {
        id = Ledger.nextId("r"), stage = "watch", startedHours = now,
        angle = Spawner.bearing(settlement, settlement.sid .. ":" .. tostring(now)),
        informed = opts.informed == true or nil,
    }
    raid.factionId = opts.factionId or Spawner.faction("hostile", c)
    local low, high = Raids.settings.watchHoursMin, Raids.settings.watchHoursMax
    if raid.informed then low, high = Raids.settings.informedHoursMin, Raids.settings.informedHoursMax end
    raid.strikeAtHours = Raids.nightAfter(now + low + roll() * (high - low))
    if raid.informed then raid.watchers = { state = "none" } end
    settlement.raid = raid
    Raids.metrics.started = Raids.metrics.started + 1
    ZS.debug("raid", settlement.sid, "begins", raid.factionId, "strike at", raid.strikeAtHours)
    return raid
end

-- a raid someone told the raiders about (a spy who got away)
function Raids.schedule(settlement, opts)
    if not Raids.enabled() or settlement.raid ~= nil then return nil end
    opts = opts or {}
    opts.informed = true
    return Raids.begin(settlement, opts)
end

function Raids.maybeStart(settlement)
    local frequency = Raids.frequency[level()]
    if frequency == nil then return false end
    if ZS.day() < ZS.getNumber("RaidMinDay") then return false end
    local fame = Fame.value(settlement)
    if fame < Raids.settings.minFame then return false end
    if ZS.hours() - (tonumber(settlement.lastRaidHours) or -1e9) < frequency.cooldownDays * 24 then return false end
    if #Ledger.membersOf(settlement.sid) == 0 then return false end
    local director = ProjectALife and ProjectALife.RaidDirector
    if director ~= nil and director.state ~= nil then return false end
    local p = frequency.perHour * (fame / 50) ^ 1.3
    if roll() >= p then return false end
    Raids.begin(settlement)
    return true
end

-- watch -----------------------------------------------------------------------------------------

function Raids.spot(settlement, raid, witness)
    raid.spotted = true
    Raids.metrics.spotted = Raids.metrics.spotted + 1
    local dir = Spawner.compass(raid.angle)
    if witness ~= nil then
        Ledger.journal(settlement.sid, "j_raid_watchers", { witness = witness, dir = dir })
    else
        Ledger.journal(settlement.sid, "j_raid_watchers_anon", { dir = dir })
    end
    Memories.addAll(settlement.sid, "watchers")
    Ledger.touchTerritory(settlement.sid)
end

function Raids.watchHour(settlement, raid)
    if raid.spotted then return end
    -- whoever keeps watch right now (the watchman only at night), the sharper the better
    local guard = ZS.Work.lookout(settlement, ZS.isNight())
    local owner = Spawner.ownerNear(settlement, 30)
    local p = 0.08 + ZS.Work.spotBonus(settlement) + (owner ~= nil and 0.1 or 0)
    if raid.watchers ~= nil and raid.watchers.state == "up" then p = p + 0.1 end
    if roll() < math.min(0.75, p) then
        local witness = guard and guard.name or (owner and ZS.username(owner)) or nil
        Raids.spot(settlement, raid, witness)
    end
end

function Raids.spawnWatchers(settlement, raid)
    local owner = Spawner.ownerNear(settlement, Raids.settings.ownerReach)
    if owner == nil then return end
    raid.watchers = { state = "spawning", requestedHours = ZS.hours() }
    local point = Spawner.ring(settlement, raid.angle, Raids.settings.watcherDistance)
    local ids = Spawner.profiles(2, raid.factionId, false)
    if point == nil or ids == nil then raid.watchers.state = "none" return end
    local sid, raidId = settlement.sid, raid.id
    Spawner.group(owner, {
        requestId = "zs:watch:" .. sid .. ":" .. raidId,
        mode = "guard", stance = "guard", profile = "patrol",
        profileIds = ids, factionId = raid.factionId, count = #ids,
        x = point.x, y = point.y, z = 0, distance = 0, separation = 2, radius = 10,
        atomicGroup = true, playerKeepOut = 25,
    }, function(uids)
        local current = Ledger.settlement(sid)
        local r = current and current.raid
        if r == nil or r.id ~= raidId or r.watchers == nil then return end
        if uids ~= nil then
            r.watchers.state, r.watchers.uids = "up", uids
        else
            r.watchers.state = "none"
        end
    end)
end

-- the watchers are dead (or gone): usually the raid is off
function Raids.watchersGone(settlement, raid)
    raid.watchers.state = "gone"
    if roll() < Raids.settings.callOffChance then
        Raids.metrics.calledOff = Raids.metrics.calledOff + 1
        Ledger.journal(settlement.sid, "j_raid_called_off", {})
        Fame.add(settlement.sid, "watchers_driven_off")
        Memories.addAll(settlement.sid, "raid_repelled", { v = 5 })
        Raids.close(settlement, nil)
        return
    end
    Ledger.journal(settlement.sid, "j_raid_enraged", {})
    raid.strikeAtHours = math.min(raid.strikeAtHours, ZS.hours() + 1)
end

-- strike ------------------------------------------------------------------------------------------

function Raids.launch(settlement, raid, owner)
    raid.stage = "active"
    raid.activeSinceHours = ZS.hours()
    raid.target = ZS.username(owner)
    raid.size = raid.size or Raids.size(settlement, raid)
    raid.waves = Fame.value(settlement) >= 60 and 2 or 1
    raid.wave, raid.uids, raid.pending, raid.deaths = 0, {}, 0, 0
    Raids.metrics.launched = Raids.metrics.launched + 1
    Ledger.journal(settlement.sid, "j_raid_start", { dir = Spawner.compass(raid.angle) })
    if ZS.Economy ~= nil and type(ZS.Economy.noteAttack) == "function" then ZS.Economy.noteAttack(settlement.sid) end
    Ledger.touchTerritory(settlement.sid)
    Raids.sendWave(settlement, raid, owner)
    -- the lookout raises the alarm (ZS_Work)
    pcall(ZS.Work.onRaidLaunch, settlement, raid)
    -- someone inside was waiting for this (ZS_Plots)
    if ZS.Plots ~= nil then
        local ok, err = pcall(ZS.Plots.onRaidLaunch, settlement, raid, owner)
        if not ok then ZS.log("raid insider", err) end
    end
end

function Raids.sendWave(settlement, raid, owner)
    raid.wave = raid.wave + 1
    raid.waveAtHours = ZS.hours()
    local count = raid.wave == 1 and raid.size or math.max(2, math.ceil(raid.size * 0.6))
    local point = Spawner.ring(settlement, raid.angle + (raid.wave - 1) * 0.6, Raids.settings.waveDistance)
    local objective = Spawner.gate(settlement, raid.angle, 0) or center(settlement)
    local ids = Spawner.profiles(count, raid.factionId, false)
    if point == nil or ids == nil then return false end
    raid.pending = raid.pending + 1
    local sid, raidId = settlement.sid, raid.id
    Spawner.group(owner, {
        requestId = "zs:raid:" .. sid .. ":" .. raidId .. ":" .. raid.wave,
        encounterId = "raid", mode = "assault", profile = "manhunt",
        profileIds = ids, factionId = raid.factionId, count = #ids,
        x = point.x, y = point.y, z = 0, distance = 0, separation = 2, radius = 24,
        conducts = { "leader" }, objectiveX = objective.x, objectiveY = objective.y,
        targetUsername = raid.target, atomicGroup = true, supportPolicy = "disabled",
        hostileOverride = true, playerKeepOut = 0,
    }, function(uids)
        local current = Ledger.settlement(sid)
        local r = current and current.raid
        if r == nil or r.id ~= raidId then return end
        r.pending = math.max(0, (r.pending or 1) - 1)
        if uids ~= nil then
            r.spawned = true
            for _, uid in ipairs(uids) do table.insert(r.uids, uid) end
        end
    end)
    return true
end

-- what stands between the raiders and the storage when nobody is home
function Raids.balance(settlement, raid)
    local defense = 0.5 * #(settlement.posts or {})
    for _, member in ipairs(activeMembers(settlement)) do
        if not bad(member) then
            local courage = tonumber((member.traits or {}).courage) or 50
            if ZS.Roles.onDuty(member.role, true) and not member.exhausted then
                defense = defense + (2 + courage / 50) * ZS.Skills.efficiency(member, "guard")
            elseif member.role ~= "scavenger" then
                defense = defense + 0.6 + courage / 100
            end
        end
    end
    defense = defense + (tonumber(Fame.state(settlement).heat) or 0) / 10
    -- walls, boarded windows, an alarm raised in time (ZS_Buildings, ZS_Work)
    defense = defense + ZS.Work.raidDefense(settlement, raid)
    if ZS.Plots ~= nil then defense = math.max(0, defense + ZS.Plots.raidDefense(settlement, raid)) end
    local attack = (raid.size or Raids.size(settlement, raid)) * 1.3
    return defense, attack
end

local function casualty(settlement)
    local registry = ProjectALife and ProjectALife.ActorRegistry
    local candidates = {}
    for _, member in ipairs(activeMembers(settlement)) do
        local record = registry and registry.peek(member.uid)
        if record == nil or record.lifecycle ~= "active" then candidates[#candidates + 1] = { member, record } end
    end
    if #candidates == 0 then return nil end
    local pick = candidates[ZS.randInt(1, #candidates)]
    local member, record = pick[1], pick[2]
    if record ~= nil then pcall(registry.remove, member.uid, record.revision, "zs_raid") end
    Members.leave(member, "dead", "j_died_raid")
    return member
end

-- the fight nobody saw
function Raids.resolveFar(settlement, raid)
    Raids.metrics.far = Raids.metrics.far + 1
    raid.size = raid.size or Raids.size(settlement, raid)
    if raid.alarm == nil then pcall(ZS.Work.onRaidLaunch, settlement, raid) end
    local defense, attack = Raids.balance(settlement, raid)
    local held = roll() < defense / math.max(0.1, defense + attack)
    -- the inside man leaves with the raiders either way (ZS_Plots)
    if ZS.Plots ~= nil then ZS.Plots.afterFarRaid(settlement, raid, held) end
    if held then
        Raids.metrics.repelled = Raids.metrics.repelled + 1
        Ledger.journal(settlement.sid, "j_raid_far_repelled", {})
        Fame.add(settlement.sid, "raid_far_repelled")
        Memories.addAll(settlement.sid, "raid_repelled")
        Raids.aftermath(settlement, "raid_held", 6)
        for _, member in ipairs(activeMembers(settlement)) do
            if ZS.Roles.onDuty(member.role, true) and type(member.shellState) == "table"
                    and tonumber(member.shellState.health) then
                member.shellState.health = member.shellState.health * 0.6
                Ledger.journal(settlement.sid, "j_raid_wounded", { name = member.name })
                break
            end
        end
    else
        Raids.metrics.lost = Raids.metrics.lost + 1
        Ledger.journal(settlement.sid, "j_raid_far_lost", {})
        settlement.raidLoss = (tonumber(settlement.raidLoss) or 0) + 3 + math.floor(raid.size / 2)
        if roll() < 0.35 then casualty(settlement) end
        Memories.addAll(settlement.sid, "raid_lost")
        Raids.aftermath(settlement, "raid_lost", 3)
    end
    Raids.close(settlement, nil)
end

-- what a fight at the gate leaves behind: people closer to each other, and maybe a bite
function Raids.aftermath(settlement, source, together)
    if ZS.Bonds ~= nil then ZS.Bonds.together(settlement.sid, together) end
    if ZS.Infection ~= nil then ZS.Infection.exposeDefenders(settlement.sid, source) end
end

function Raids.finish(settlement, raid, outcome)
    local members = #Ledger.membersOf(settlement.sid) + (raid.deaths or 0)
    if (raid.deaths or 0) >= math.max(2, math.ceil(members / 2)) or raid.targetDied then outcome = "lost" end
    if outcome == "lost" then
        Raids.metrics.lost = Raids.metrics.lost + 1
        Ledger.journal(settlement.sid, "j_raid_lost", {})
        settlement.raidLoss = (tonumber(settlement.raidLoss) or 0) + 3 + math.floor((raid.size or 4) / 2)
        Memories.addAll(settlement.sid, "raid_lost")
        Raids.aftermath(settlement, "raid_lost", 3)
    else
        Raids.metrics.repelled = Raids.metrics.repelled + 1
        Ledger.journal(settlement.sid, outcome == "withdrew" and "j_raid_withdrew" or "j_raid_repelled",
            { dead = raid.deaths or 0 })
        Fame.add(settlement.sid, "raid_repelled")
        Memories.addAll(settlement.sid, "raid_repelled")
        Raids.aftermath(settlement, "raid_held", 6)
    end
    Raids.close(settlement, raid.target)
end

-- the raid is over: cooldown, and A-Life's own raids give the base a few quiet days
function Raids.close(settlement, targetName)
    settlement.raid = nil
    settlement.lastRaidHours = ZS.hours()
    local heat = ProjectALife and ProjectALife.BaseHeat
    if heat ~= nil and type(heat.markRaid) == "function" then
        for _, player in ipairs(ZS.onlinePlayers()) do
            if Ledger.isOwner(settlement, player) and (targetName == nil or ZS.username(player) == targetName) then
                pcall(heat.markRaid, player)
            end
        end
    end
    Ledger.touchTerritory(settlement.sid)
end

-- a settler died while the raid was on
function Raids.onMemberGone(member, status)
    local settlement = Ledger.settlement(member.sid)
    local raid = settlement and settlement.raid
    if raid ~= nil and raid.stage == "active" and status == "dead" then raid.deaths = (raid.deaths or 0) + 1 end
end

-- raiders who won help themselves to the storage the next time it is loaded
function Raids.applyLoss(settlement)
    local loss = tonumber(settlement.raidLoss) or 0
    if loss <= 0 or not Storage.loaded(settlement) then return end
    local value = ZS.Loyalty and ZS.Loyalty.value or function() return 1 end
    local rows = {}
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            rows[#rows + 1] = { item = item, container = container, value = value(item) }
        end
    end
    table.sort(rows, function(a, b) return a.value > b.value end)
    local taken = 0
    for i = 1, math.min(loss, #rows) do
        if Storage.remove(rows[i].container, rows[i].item) then taken = taken + 1 end
    end
    settlement.raidLoss = nil
    if taken > 0 then Ledger.journal(settlement.sid, "j_raid_looted", { count = taken }) end
end

-- per settlement ------------------------------------------------------------------------------

function Raids.settlementHour(settlement)
    if not Raids.enabled() then return end
    local raid = settlement.raid
    local economy = settlement.economy or {}
    if economy.frozen then
        -- life is on hold: so are the raiders
        if raid ~= nil and raid.stage ~= "active" then raid.strikeAtHours = raid.strikeAtHours + 1 end
        return
    end
    if raid == nil then
        Raids.maybeStart(settlement)
    elseif raid.stage == "watch" then
        Raids.watchHour(settlement, raid)
    end
end

function Raids.step(settlement)
    Raids.applyLoss(settlement)
    local raid = settlement.raid
    if raid == nil then return end
    local now = ZS.hours()
    if raid.stage == "watch" then
        local watchers = raid.watchers
        if watchers == nil then
            Raids.spawnWatchers(settlement, raid)
        elseif watchers.state == "spawning" and now - (watchers.requestedHours or now) > Raids.settings.spawnTimeoutHours then
            watchers.state = "none"
        elseif watchers.state == "up" and Spawner.alive(watchers.uids) == 0 then
            Raids.watchersGone(settlement, raid)
            if settlement.raid == nil then return end
        end
        if now >= raid.strikeAtHours then raid.stage = "strike" end
    end
    if raid.stage == "strike" then
        local director = ProjectALife and ProjectALife.RaidDirector
        local owner = Spawner.ownerNear(settlement, Raids.settings.ownerReach)
        if owner ~= nil and (director == nil or director.state == nil) then
            Raids.launch(settlement, raid, owner)
        elseif now - raid.strikeAtHours >= Raids.settings.strikeWaitHours then
            Raids.resolveFar(settlement, raid)
        end
        return
    end
    if raid.stage == "active" then
        local target = raid.target and ZS.playerByKey(raid.target) or nil
        if target ~= nil then
            local dead = false
            pcall(function() dead = target:isDead() == true end)
            if dead then raid.targetDied = true end
        end
        if (raid.pending or 0) > 0 and now - (raid.waveAtHours or now) < Raids.settings.spawnTimeoutHours then return end
        if not raid.spawned then
            -- A-Life would not place them: the raid happens out of sight
            Raids.resolveFar(settlement, raid)
            return
        end
        if raid.wave < raid.waves and now - raid.waveAtHours >= Raids.settings.waveGapHours then
            local owner = target or Spawner.ownerNear(settlement, Raids.settings.ownerReach)
            if owner ~= nil and Raids.sendWave(settlement, raid, owner) then return end
            raid.waves = raid.wave
        end
        local alive = Spawner.alive(raid.uids)
        if raid.targetDied then
            Raids.finish(settlement, raid, "lost")
        elseif alive == 0 and raid.wave >= raid.waves then
            Raids.finish(settlement, raid, "repelled")
        elseif now - raid.activeSinceHours >= Raids.settings.activeTimeoutHours then
            Raids.finish(settlement, raid, "withdrew")
        end
    end
end

function Raids.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Raids.settlementHour, settlement)
            if not ok then ZS.log("raids", sid, err) end
        end
    end
end

function Raids.tick(force)
    local now = ZS.nowMs()
    if not force and now - Raids.lastTickMs < 5000 then return end
    Raids.lastTickMs = now
    if not Raids.enabled() then return end
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Raids.step, settlement)
            if not ok then ZS.log("raid step", sid, err) end
        end
    end
end

return Raids
