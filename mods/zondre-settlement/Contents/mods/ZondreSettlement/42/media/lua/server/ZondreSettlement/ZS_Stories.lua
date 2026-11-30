-- Supply runs as stories.
--
--   forks      while a runner is away (the simulated part of a run) something happens
--              on the road: a survivor in hiding, a locked store, a horde, a gang
--              asking for a toll, a trader. The owners get word and choose (Settlement
--              menu > Supply runs); if nobody answers within two hours, or no owner is
--              online, the runner decides by character. The choice changes the haul,
--              the risk and the time out there, and may bring a survivor home.
--   trapped    a run gone wrong may leave the runner trapped instead of dead: the
--              A-Life NPC really waits at that spot for a day or so, holding it. An
--              owner who comes near finds zombies around them; reaching them brings
--              them home. Another settler can be sent instead. Nobody comes - they may
--              limp home alone, or die out there.
--   rumors     runners and guests bring word of places: an untouched stash, a gang den
--              (A-Life's own robber dens, ProjectALife.Rumors), someone signalling for
--              help. The owners send a runner there or go themselves. Some are false.
--   report     back home the runner tells what happened: where they went, the forks,
--              what they carried, what they heard. The last reports are public.
--
--   member.run += { log, simulated, forkAtHours, forkKind, forked, fork, lootMul, riskMul,
--       hurt, bonus, swap, guest, rumor, rescueOf, rescueName, spot, dir, dist, untilHours, zeds }
--   member.roleParams += { rumor, rescue, back = { role, params, leader } }   (one-off runs)
--   settlement.rumors = { { id, kind, x, y, z, dir, dist, town, cat, untilHours, from,
--       real (hidden), state, uid } }
--   settlement.reports = { { id, h, uid, name, lines = { { k, v } } } }
--   settlement.guests = { { id, from, fromUid, angle, untilHours, state, uid } }

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Loot"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Fame"
require "ZondreSettlement/ZS_Spawner"
require "ZondreSettlement/ZS_Requests"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members
local Memories = ZS.Memories
local Fame = ZS.Fame
local Spawner = ZS.Spawner
local Stories = ZS.Stories or { lastTickMs = 0, adapters = {},
    metrics = { forks = 0, answered = 0, trapped = 0, rescued = 0, rumors = 0, reports = 0, saved = 0 } }
ZS.Stories = Stories

Stories.settings = {
    forkChance = 0.5,                 -- a simulated run meets something on the road
    forkWaitHours = 2,                -- then the runner decides alone
    trappedMin = 24, trappedMax = 36, -- how long a trapped runner holds out
    zedReach = 55,                    -- an owner this close: the dead gather around them
    zedRadiusMin = 9, zedRadiusMax = 15,
    rescueReach = 3.5,
    rumorMax = 4,
    rumorHoursMin = 72, rumorHoursMax = 120,
    rumorFromRun = 0.3,
    rumorFromGuest = { trader = 0.5, refugee = 0.25, wounded = 0.25, spy = 0.25 },
    rumorFalse = 0.25,
    rumorMin = 150, rumorMax = 450,
    findReach = 8, denReach = 30, spawnReach = 70,
    guestReach = 120, guestHours = 48, guestWaitHours = 12,
    spawnTimeoutHours = 0.5,
    reportsKept = 5, logLines = 8,
}

Stories.forkWeights = { { "survivor", 20 }, { "cache", 25 }, { "horde", 20 }, { "bandits", 20 }, { "trader", 15 } }
Stories.rumorWeights = { { "cache", 45 }, { "den", 30 }, { "survivor", 25 } }
-- a locked building and what it holds
Stories.places = { { "pharmacy", "medical" }, { "gunstore", "ammo" }, { "hardware", "tools" }, { "grocery", "food" } }
Stories.cacheCats = { "medical", "ammo", "weapons", "tools", "food" }
Stories.tradeCats = { "medical", "ammo", "tools", "food", "water" }
-- plain clothes for the dead around a trapped runner
Stories.outfits = { "Generic01", "Generic02", "Generic03", "Generic04", "Generic05" }

local function roll()
    if type(Stories.adapters.roll) == "function" then return Stories.adapters.roll() end
    return ZS.chance()
end

local function pick(rows)
    local total = 0
    for _, row in ipairs(rows) do total = total + row[2] end
    local target = roll() * total
    for _, row in ipairs(rows) do
        target = target - row[2]
        if target < 0 then return row[1] end
    end
    return rows[#rows][1]
end

local function trait(member, name) return tonumber((member.traits or {})[name]) or 50 end

local function addLoyalty(member, delta)
    member.loyalty = ZS.clamp((tonumber(member.loyalty) or 50) + delta, 0, 100)
end

local function say(member, key, vars, opts)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, key, vars, opts) end
end

local function ownersNear(settlement, x, y, reach)
    local result = {}
    for _, player in ipairs(ZS.onlinePlayers()) do
        if Ledger.isOwner(settlement, player) then
            local px, py = ZS.position(player)
            if px ~= nil and ZS.dist2(px, py, x, y) <= reach * reach then result[#result + 1] = player end
        end
    end
    return result
end

local function moveRecord(uid, position)
    Members.updateRecord(uid, function(record)
        record.worldPosition = { x = position.x, y = position.y, z = position.z or 0 }
    end)
end

function Stories.events() return ZS.get("RunEvents") ~= false end
function Stories.rescues() return ZS.get("RunRescues") ~= false end
function Stories.rumorsOn() return ZS.get("RunRumors") ~= false end

-- where a point lies from home: "ne", 240 tiles, near Riverside
function Stories.bearing(settlement, x, y)
    local base = Members.anchorOf(settlement)
    if base == nil then return nil, 0 end
    local dx, dy = x - base.x, y - base.y
    return Spawner.compass(ZS.Requests.angle(dx, dy)), ZS.round(math.sqrt(dx * dx + dy * dy))
end

function Stories.townNear(x, y)
    if type(Stories.adapters.town) == "function" then return Stories.adapters.town(x, y) end
    local town
    pcall(function() town = ProjectALife.Speech.nearestTown(x, y) end)
    return town or "?"
end

-- the story so far: lines of the report, rendered by the reader ({k, v} like the journal)
function Stories.note(member, key, vars)
    local run = member.run
    if run == nil then return end
    run.log = run.log or {}
    if #run.log < Stories.settings.logLines then run.log[#run.log + 1] = { k = key, v = vars or {} } end
end

local function wound(member)
    local run = member.run
    run.hurt = true
    if type(member.shellState) == "table" and tonumber(member.shellState.health) then
        member.shellState.health = member.shellState.health * (0.6 + ZS.chance() * 0.2)
    end
    -- some wounds are bites (ZS_Infection)
    if ZS.Infection ~= nil then ZS.Infection.expose(member, "run_wounded") end
end

-- run start / one-off runs ------------------------------------------------------------------

-- Run.start calls this once member.run exists
function Stories.onRunStart(member, settlement)
    local run = member.run
    if ZS.Smart and ZS.Smart.enabled then
        local economy = settlement.economy or {}
        run.mindStock = { foodDays = economy.foodDays, waterDays = economy.waterDays }
    end
    local params = member.roleParams or {}
    if params.rescue ~= nil then
        local target = Ledger.member(params.rescue)
        run.rescueOf, run.rescueName = params.rescue, target and target.name or "?"
    end
    if type(params.rumor) == "table" then
        local rumor = params.rumor
        run.rumor = { id = rumor.id, kind = rumor.kind, cat = rumor.cat, real = rumor.real, town = rumor.town }
        run.riskMul = ({ den = 2.2, cache = 1.2, survivor = 1.1 })[rumor.kind] or 1
        if rumor.kind == "den" then run.forkKind = "bandits" end
        if rumor.kind == "survivor" and rumor.real then run.forkKind = "survivor" end
    end
end

-- a member who may be sent somewhere right now
function Stories.available(member)
    if member.status ~= "active" then return false, "busy" end
    if member.role == "quarantine" or member.strike ~= nil then return false, "busy" end
    if ZS.Infection ~= nil and ZS.Infection.known(member) then return false, "busy" end
    local run = member.run
    if run ~= nil and run.state ~= "idle" and run.state ~= "cooldown" then return false, "busy" end
    if ZS.Challenge ~= nil and ZS.Challenge.refuses(member) then return false, "refused" end
    return true
end

-- one run somewhere, then back to what they were doing
local function sendOut(member, settlement, params)
    params.back = params.back or { role = member.role, params = ZS.copy(member.roleParams or {}), leader = member.leader }
    if params.back.role == "scavenger" then params.supply = params.supply or (params.back.params or {}).supply end
    params.repeatRuns = false
    member.run = nil
    Members.setRole(member, "scavenger", params, nil)
    return member.run ~= nil
end

-- the one-off run is over: their old orders again
function Stories.sendOneOff(member, settlement, params)
    if not Stories.available(member) or not settlement or member.sid ~= settlement.sid then return false end
    if settlement.depot == nil and #(settlement.storage or {}) == 0 then return false end
    return sendOut(member, settlement, params)
end

function Stories.restoreRole(member)
    local back = member.roleParams and member.roleParams.back
    if back == nil then return end
    if back.role == "scavenger" then
        member.roleParams = back.params or {}
        Members.sync(member)
        Ledger.touchMember(member.uid)
        return
    end
    if member.run and member.run.mindOwned and ZS.Mind then
        ZS.Mind.orders(function() return Members.setRole(member, back.role or "idle", back.params, back.leader) end)
    else Members.setRole(member, back.role or "idle", back.params, back.leader) end
end

-- forks on the road -----------------------------------------------------------------------

-- Run.goOffline: maybe something happens out there, some time before they head back
function Stories.planFork(member, travelHours, searchHours)
    local run = member.run
    if run == nil or run.forked or run.forkAtHours ~= nil or run.rescueOf ~= nil then return end
    if run.forkKind == nil and (not Stories.events() or roll() >= Stories.settings.forkChance) then return end
    run.forkAtHours = ZS.hours() + travelHours * (0.5 + roll() * 0.5) + searchHours * roll()
end

function Stories.pickFork(member)
    return pick(Stories.forkWeights)
end

-- what the runner would do on their own
function Stories.lean(member, kind)
    if kind == "survivor" then
        return (trait(member, "morality") >= 45 or trait(member, "sociability") >= 65) and "a" or "b"
    elseif kind == "cache" then
        return (trait(member, "courage") >= 55 or trait(member, "greed") >= 60) and "a" or "b"
    elseif kind == "horde" then
        return trait(member, "courage") >= 70 and "b" or "a"
    elseif kind == "bandits" then
        return (trait(member, "courage") >= 65 or trait(member, "volatility") >= 70) and "b" or "a"
    elseif kind == "trader" then
        return trait(member, "diligence") >= 50 and "a" or "b"
    end
    return "a"
end

function Stories.open(member, settlement, kind)
    local run = member.run
    run.forked = true
    kind = kind or run.forkKind or Stories.pickFork(member)
    local now = ZS.hours()
    local vars = { name = member.name }
    local fork = { id = Ledger.nextId("f"), kind = kind, vars = vars, openedHours = now,
        untilHours = now + Stories.settings.forkWaitHours }
    if kind == "cache" then
        local place = Stories.places[ZS.randInt(1, #Stories.places)]
        vars.place, fork.cat = place[1], place[2]
    elseif kind == "trader" then
        local wants = {}
        for _, cat in ipairs(Stories.tradeCats) do if cat ~= run.cat then wants[#wants + 1] = cat end end
        vars.want = wants[ZS.randInt(1, #wants)]
    end
    run.fork = fork
    Stories.metrics.forks = Stories.metrics.forks + 1
    if not Stories.events() or #ZS.Sync.ownersOnline(member.sid) == 0 then
        -- nobody to ask
        Stories.choose(member, nil, nil)
        return
    end
    Ledger.journal(member.sid, "j_fork_" .. kind, vars)
    Ledger.touchMember(member.uid)
end

-- choice "a" (bold / kind) or "b" (careful); returns the outcome suffix of the report line
function Stories.apply(member, settlement, fork, choice)
    local run = member.run
    run.lootMul = run.lootMul or 1
    local kind = fork.kind
    if kind == "survivor" then
        if choice == "a" then
            run.guest = true
            run.lootMul = run.lootMul * 0.75
        elseif trait(member, "morality") >= 60 then
            Memories.add(member, "left_behind")
        end
    elseif kind == "cache" then
        if choice == "a" then
            if roll() < 0.3 then
                wound(member)
                run.bonus = { cat = fork.cat, n = 2 }
                return "_hurt"
            end
            run.bonus = { cat = fork.cat, n = 3 + ZS.randInt(0, 2) }
        end
    elseif kind == "horde" then
        if choice == "a" then
            run.returnAtHours = (run.returnAtHours or ZS.hours()) + 6 + roll() * 4
        else
            local r = roll()
            if r < 0.08 and Stories.trap(member, settlement) then return "_trapped" end
            if r < 0.4 then
                wound(member)
                return "_hurt"
            end
            run.returnAtHours = (run.returnAtHours or ZS.hours()) - 1
        end
    elseif kind == "bandits" then
        if choice == "a" then
            run.lootMul = run.lootMul * 0.5
        else
            local p = ZS.clamp(0.3 + trait(member, "courage") / 200 - (run.hurt and 0.15 or 0), 0.15, 0.8)
            if roll() < p then
                run.bonus = { cat = "weapons", n = 2 }
                Fame.add(member.sid, "attackers_beaten")
                return "_won"
            end
            wound(member)
            run.lootMul = run.lootMul * 0.3
            if roll() < 0.25 and Stories.trap(member, settlement) then return "_trapped" end
            return "_lost"
        end
    elseif kind == "trader" then
        if choice == "a" then run.swap = fork.vars.want end
    end
    return ""
end

-- the owners answered (player), or the runner decides (player nil)
function Stories.choose(member, choice, player, force)
    local run = member.run
    local fork = run and run.fork
    if fork == nil then return false, "no_fork" end
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return false, "invalid" end
    if player ~= nil and ZS.Mind then ZS.Mind.cancel(member) end
    if player == nil and choice ~= "a" and choice ~= "b" and not force and ZS.Mind
            and ZS.Mind.requestFork(member) then return true, "thinking" end
    local own = Stories.lean(member, fork.kind)
    choice = (choice == "a" or choice == "b") and choice or own
    run.fork = nil
    local now = ZS.hours()
    -- waiting for word did not count as searching
    run.returnAtHours = (tonumber(run.returnAtHours) or now) + math.max(0, now - (fork.openedHours or now))
    if player ~= nil then
        Stories.metrics.answered = Stories.metrics.answered + 1
    elseif Stories.events() then
        Stories.note(member, "rp_self_call")
    end
    local outcome = Stories.apply(member, settlement, fork, choice)
    if player ~= nil and choice ~= own and (outcome == "_hurt" or outcome == "_trapped" or outcome == "_lost") then
        -- sent into it against their own judgement, and it went badly
        Memories.add(member, "sent_into_danger")
        addLoyalty(member, -3)
    end
    Stories.note(member, "rp_" .. fork.kind .. "_" .. choice .. outcome, fork.vars)
    Ledger.touchMember(member.uid)
    return true, "fork_chosen"
end

-- Run.step while offline: true holds the run (a fork is open, or it went elsewhere)
function Stories.stepOffline(member, settlement)
    local run = member.run
    local now = ZS.hours()
    if run.fork ~= nil then
        if now >= (tonumber(run.fork.untilHours) or now) then Stories.choose(member, nil, nil) end
        return run.fork ~= nil or run.state ~= "offline"
    end
    if run.forkAtHours ~= nil and not run.forked and now >= run.forkAtHours then
        Stories.open(member, settlement)
        return run.fork ~= nil or run.state ~= "offline"
    end
    return false
end

-- a fork still open when the run leaves the simulation: the runner decides
function Stories.settle(member)
    if member.run ~= nil and member.run.fork ~= nil then
        if ZS.Mind then ZS.Mind.cancel(member) end
        Stories.choose(member, nil, nil, true)
    end
end

-- at the destination: rumors turn out true or not; rescuers find who they came for
function Stories.atDestination(member, settlement)
    local run = member.run
    local rumor = run.rumor
    if rumor == nil then return end
    if ZS.Knowledge then ZS.Knowledge.observe(member, rumor.id, rumor.real == true) end
    if rumor.kind == "den" and rumor.real == false then
        Stories.note(member, "rp_rumor_den_false", { town = rumor.town })
        run.lootMul = (run.lootMul or 1) * 0.6
    elseif rumor.kind == "den" then
        Stories.note(member, "rp_rumor_den", { town = rumor.town })
        Fame.add(member.sid, "den_raided")
        run.lootMul = (run.lootMul or 1) * 1.8
    elseif rumor.kind == "cache" then
        if rumor.real then
            Stories.note(member, "rp_rumor_cache", { cat = rumor.cat })
            run.bonus2 = { cat = rumor.cat, n = 4 + ZS.randInt(0, 2) }
        else
            Stories.note(member, "rp_rumor_cache_false")
            run.lootMul = (run.lootMul or 1) * 0.6
        end
    elseif rumor.kind == "survivor" and not rumor.real then
        Stories.note(member, "rp_rumor_survivor_false")
    end
end

-- the haul after the forks: multipliers, extra finds, half swapped with a trader
function Stories.adjustLoot(member, count)
    local run = member.run
    local loot = ZS.Loot.roll(run.cat, math.max(0, ZS.round(count * (run.lootMul or 1))))
    for _, extra in pairs({ a = run.bonus, b = run.bonus2 }) do
        for _, fullType in ipairs(ZS.Loot.roll(extra.cat, extra.n)) do loot[#loot + 1] = fullType end
    end
    if run.swap ~= nil and #loot >= 2 then
        local half = math.floor(#loot / 2)
        for _ = 1, half do table.remove(loot, 1) end
        for _, fullType in ipairs(ZS.Loot.roll(run.swap, half)) do loot[#loot + 1] = fullType end
    end
    return loot
end

-- trapped out there -----------------------------------------------------------------------

function Stories.trap(member, settlement)
    if not Stories.rescues() then return false end
    local run = member.run
    if run == nil or run.dest == nil then return false end
    local now = ZS.hours()
    local s = Stories.settings
    local spot = { x = math.floor(run.dest.x), y = math.floor(run.dest.y), z = 0 }
    run.state, run.offline, run.fork = "trapped", false, nil
    run.spot = spot
    run.hurt = true
    run.pendingLoot = nil
    run.trappedHours = now
    run.untilHours = now + s.trappedMin + roll() * (s.trappedMax - s.trappedMin)
    run.zeds = nil
    run.dir, run.dist = Stories.bearing(settlement, spot.x, spot.y)
    member.status = "away"
    member.directive = nil
    Stories.metrics.trapped = Stories.metrics.trapped + 1
    moveRecord(member.uid, spot)
    Members.sync(member)
    Ledger.journal(member.sid, "j_trapped", { name = member.name, dir = run.dir, dist = run.dist,
        h = ZS.round(run.untilHours - now) })
    Ledger.touchMember(member.uid)
    return true
end

-- the dead gather around a trapped runner once help comes near
function Stories.horde(spot)
    local count = math.floor(ZS.getNumber("RescueZombies"))
    if count <= 0 then return 0 end
    if type(Stories.adapters.zombies) == "function" then return Stories.adapters.zombies(spot, count) end
    local s = Stories.settings
    local spawned = 0
    for _ = 1, count do
        local angle = ZS.chance() * 2 * math.pi
        local r = s.zedRadiusMin + ZS.chance() * (s.zedRadiusMax - s.zedRadiusMin)
        local x, y = math.floor(spot.x + math.cos(angle) * r), math.floor(spot.y + math.sin(angle) * r)
        local ok = false
        local outfit = Stories.outfits[ZS.randInt(1, #Stories.outfits)]
        if type(addZombiesInOutfit) == "function" then ok = pcall(addZombiesInOutfit, x, y, 0, 1, outfit, 50) end
        if not ok and type(createZombie) == "function" then
            ok = pcall(function() createZombie(x, y, 0, nil, 0, IsoDirections.S):dressInRandomOutfit() end)
        end
        if ok then spawned = spawned + 1 end
    end
    return spawned
end

function Stories.rescued(member, settlement, player)
    local key = ZS.ownerKey(player)
    local by = ZS.username(player)
    member.run = nil
    member.status = "active"
    member.role, member.roleParams, member.leader = "follow", {}, key
    member.arriving = true
    member.directive = nil
    addLoyalty(member, 15)
    if key ~= nil then
        member.regard = member.regard or {}
        member.regard[key] = ZS.clamp((member.regard[key] or 0) + 12, -50, 100)
    end
    Memories.add(member, "rescued", { name = by })
    Memories.addAll(member.sid, "rescue_news", { name = member.name }, member.uid)
    Fame.add(member.sid, "rescue")
    Stories.metrics.rescued = Stories.metrics.rescued + 1
    Members.sync(member)
    Ledger.journal(member.sid, "j_rescued", { name = member.name, by = by })
    say(member, "rescued", nil, { face = player })
    Ledger.touchMember(member.uid)
    return true
end

-- nobody came
function Stories.giveUp(member, settlement)
    local run = member.run
    local p = ZS.clamp(0.35 + (trait(member, "courage") - 50) / 250, 0.15, 0.6)
    if roll() < p then
        run.pendingLoot = {}
        run.wounded = true
        addLoyalty(member, -12)
        Memories.add(member, "abandoned")
        Stories.note(member, "rp_trapped_alone")
        Ledger.journal(member.sid, "j_trapped_back", { name = member.name })
        ZS.Scavenge.beginReturn(member, settlement)
        return "back"
    end
    ZS.Scavenge.lose(member, "j_trapped_died")
    return "lost"
end

-- Run.step for a trapped runner
function Stories.stepTrapped(member, settlement)
    local run = member.run
    local s = Stories.settings
    local now = ZS.hours()
    local spot = run.spot or run.dest
    local x, y = spot.x, spot.y
    -- where they really are once A-Life has them in the world (they may have moved a bit)
    local registry = ProjectALife and ProjectALife.ActorRegistry
    local record = registry and registry.peek(member.uid)
    if record ~= nil and record.lifecycle == "active" then
        local sx, sy = ZS.position(ZS.shellFor(member.uid))
        if sx ~= nil then x, y = sx, sy end
    end
    local near = ownersNear(settlement, x, y, s.zedReach)
    if #near > 0 and not run.zeds then
        run.zeds = true
        Stories.horde(spot)
        say(member, "trapped_call")
    end
    for _, player in ipairs(near) do
        local px, py = ZS.position(player)
        if ZS.dist2(px, py, x, y) <= s.rescueReach * s.rescueReach then
            return Stories.rescued(member, settlement, player)
        end
    end
    if now >= (tonumber(run.untilHours) or now) then
        -- help is right there: they hold on
        if #near > 0 then
            run.untilHours = now + 1
            return
        end
        Stories.giveUp(member, settlement)
    end
end

-- someone else goes
function Stories.sendRescue(player, rescuer, target)
    if target.run == nil or target.run.state ~= "trapped" then return false, "not_trapped" end
    if rescuer.uid == target.uid or rescuer.sid ~= target.sid then return false, "invalid" end
    local settlement = Ledger.settlement(target.sid)
    for _, other in ipairs(Ledger.membersOf(target.sid)) do
        if other.run ~= nil and other.run.rescueOf == target.uid then return false, "already_sent" end
    end
    local ok, err = Stories.available(rescuer)
    if not ok then return false, err, { name = rescuer.name } end
    local spot = target.run.spot
    if not sendOut(rescuer, settlement, { supply = "medical", dest = { x = spot.x, y = spot.y, z = 0 },
            rescue = target.uid }) then
        return false, "invalid"
    end
    Ledger.journal(target.sid, "j_rescue_sent", { name = rescuer.name, other = target.name })
    return true, "rescue_sent", { name = rescuer.name }
end

-- the rescuer's run out there: instead of looting, they look for the trapped one
function Stories.resolveRescue(member, settlement)
    local run = member.run
    local target = Ledger.member(run.rescueOf)
    run.pendingLoot = {}
    if target == nil or target.run == nil or target.run.state ~= "trapped" then
        Stories.note(member, "rp_rescue_none", { other = run.rescueName })
        ZS.Scavenge.beginReturn(member, settlement)
        return "none"
    end
    local p = 0.45 + (trait(member, "courage") - 50) / 150 - (run.hurt and 0.15 or 0)
    if ZS.Bonds ~= nil then
        local kind = ZS.Bonds.kindOf(member, target)
        if kind == "friends" or kind == "couple" or kind == "family" then p = p + 0.1 end
    end
    if roll() < ZS.clamp(p, 0.15, 0.85) then
        local trun = target.run
        trun.pendingLoot, trun.wounded = {}, true
        Stories.note(target, "rp_rescued_by", { other = member.name })
        addLoyalty(target, 10)
        Memories.add(target, "rescued", { name = member.name })
        Memories.add(member, "brought_home", { name = target.name })
        if ZS.Bonds ~= nil and ZS.Bonds.enabled() then ZS.Bonds.change(settlement, member, target, 15) end
        Fame.add(member.sid, "rescue")
        Stories.metrics.rescued = Stories.metrics.rescued + 1
        Stories.note(member, "rp_rescue_done", { other = target.name })
        Ledger.journal(member.sid, "j_rescue_done", { name = member.name, other = target.name })
        ZS.Scavenge.beginReturn(target, settlement)
    else
        wound(member)
        Stories.note(member, "rp_rescue_failed", { other = target.name })
        Ledger.journal(member.sid, "j_rescue_failed", { name = member.name, other = target.name })
    end
    ZS.Scavenge.beginReturn(member, settlement)
    return "done"
end

-- rumors ---------------------------------------------------------------------------------------

-- a robber den A-Life knows of (or names now), out from the base
function Stories.den(settlement, base)
    if type(Stories.adapters.den) == "function" then return Stories.adapters.den(settlement, base) end
    local rumors = ProjectALife and ProjectALife.Rumors
    if rumors == nil or type(rumors.den) ~= "function" then return nil end
    local angle = (ZS.hash(settlement.sid .. ":" .. ZS.day()) % 360) * math.pi / 180
    local ok, den = pcall(rumors.den, base.x + math.cos(angle) * 250, base.y + math.sin(angle) * 250)
    if ok and type(den) == "table" and tonumber(den.x) and tonumber(den.y) then return den end
    return nil
end

-- somewhere out there, toward a town if A-Life knows one
function Stories.place(settlement, id)
    if type(Stories.adapters.place) == "function" then return Stories.adapters.place(settlement, id) end
    local base = Members.anchorOf(settlement)
    if base == nil then return nil end
    local s = Stories.settings
    local seed = ZS.hash(settlement.sid .. ":" .. tostring(id))
    local angle = (seed % 360) * math.pi / 180
    local distance = s.rumorMin + (seed % (s.rumorMax - s.rumorMin))
    local x, y = base.x + math.cos(angle) * distance, base.y + math.sin(angle) * distance
    pcall(function()
        local graph = ProjectALife.RoadGraph
        local townId = graph.nearest(x, y, "town")
        local node = townId ~= nil and graph.nodes and graph.nodes[townId] or nil
        if node ~= nil and ZS.dist2(node.x, node.y, x, y) <= 150 * 150 then x, y = node.x, node.y end
    end)
    return { x = math.floor(x), y = math.floor(y), z = 0 }
end

function Stories.makeRumor(settlement, kind)
    local base = Members.anchorOf(settlement)
    if base == nil then return nil end
    local s = Stories.settings
    local id = Ledger.nextId("r")
    local rumor = { id = id, kind = kind, untilHours = ZS.hours() + s.rumorHoursMin
        + roll() * (s.rumorHoursMax - s.rumorHoursMin) }
    if kind == "den" then
        local den = Stories.den(settlement, base)
        if den == nil then return nil end
        rumor.x, rumor.y, rumor.z, rumor.denId, rumor.town = math.floor(den.x), math.floor(den.y), 0, den.id, den.town
        rumor.real = true
    else
        local point = Stories.place(settlement, id)
        if point == nil then return nil end
        rumor.x, rumor.y, rumor.z = point.x, point.y, 0
        rumor.real = roll() >= s.rumorFalse
        if kind == "cache" then rumor.cat = Stories.cacheCats[ZS.randInt(1, #Stories.cacheCats)] end
    end
    rumor.dir, rumor.dist = Stories.bearing(settlement, rumor.x, rumor.y)
    if rumor.dist < 60 then return nil end
    rumor.town = rumor.town or Stories.townNear(rumor.x, rumor.y)
    return rumor
end

local function prune(settlement)
    local now = ZS.hours()
    local rumors = settlement.rumors or {}
    for i = #rumors, 1, -1 do
        local rumor = rumors[i]
        if now >= (tonumber(rumor.untilHours) or now) then
            if rumor.uid ~= nil and ZS.Visitors ~= nil and ZS.Visitors.visitorOf(rumor.uid) ~= nil then
                Spawner.release(rumor.uid, settlement, 0)
                ZS.Visitors.forget(rumor.uid)
            end
            table.remove(rumors, i)
        end
    end
    settlement.rumors = rumors
end

local function publish(settlement, rumor, source, from)
    rumor.from, rumor.source = from, source
    table.insert(settlement.rumors, rumor)
    if ZS.Knowledge then ZS.Knowledge.publish(settlement, rumor, source, from) end
    Stories.metrics.rumors = Stories.metrics.rumors + 1
    Ledger.journal(settlement.sid, "j_rumor_" .. rumor.kind, { name = from or "?", dir = rumor.dir, dist = rumor.dist,
        town = rumor.town, cat = rumor.cat })
    Ledger.touchTerritory(settlement.sid)
    return rumor
end

-- word of a place: source "run" | "guest"; real = false forces a lie
function Stories.hear(settlement, source, from, real)
    if not Stories.rumorsOn() then return nil end
    prune(settlement)
    if #settlement.rumors >= Stories.settings.rumorMax then return nil end
    local kind = pick(Stories.rumorWeights)
    local rumor = Stories.makeRumor(settlement, kind)
    if rumor == nil and kind ~= "cache" then rumor = Stories.makeRumor(settlement, "cache") end
    if rumor == nil then return nil end
    if real == false then rumor.real = false end
    return publish(settlement, rumor, source, from)
end

-- a cornered traitor's bargain (ZS_Plots): where their crew hides - or a lie,
-- an empty place out there. Makes room by forgetting the oldest rumor.
function Stories.hearDen(settlement, from, truthful)
    if not Stories.rumorsOn() then return nil end
    prune(settlement)
    local rumor = Stories.makeRumor(settlement, "den")
    if rumor == nil then return nil end
    if not truthful then
        local point = Stories.place(settlement, rumor.id)
        if point == nil then return nil end
        rumor.x, rumor.y, rumor.denId, rumor.real = point.x, point.y, nil, false
        rumor.dir, rumor.dist = Stories.bearing(settlement, rumor.x, rumor.y)
        rumor.town = Stories.townNear(rumor.x, rumor.y)
    end
    for i = 1, #settlement.rumors do
        if #settlement.rumors < Stories.settings.rumorMax then break end
        -- the oldest that nobody is acting on
        if settlement.rumors[i] ~= nil and settlement.rumors[i].state == nil then table.remove(settlement.rumors, i) end
    end
    return publish(settlement, rumor, "deal", from)
end

-- a guest at the gate talks (ZS_Visitors.greet); a spy's rumor is bait
function Stories.onGuest(settlement, kind, name)
    local p = Stories.settings.rumorFromGuest[kind]
    if p == nil or roll() >= p then return nil end
    return Stories.hear(settlement, "guest", name, kind ~= "spy" and nil or false)
end

function Stories.rumor(settlement, id)
    for index, rumor in ipairs(settlement.rumors or {}) do
        if rumor.id == id then return rumor, index end
    end
    return nil
end

local function dropRumor(settlement, id)
    local _, index = Stories.rumor(settlement, id)
    if index ~= nil then
        table.remove(settlement.rumors, index)
        Ledger.touchTerritory(settlement.sid)
    end
end

-- an owner sends a settler after a rumor
Stories.forgetRumor = dropRumor
function Stories.sendToRumor(player, member, id)
    local settlement = Ledger.settlement(member.sid)
    local rumor = settlement and Stories.rumor(settlement, id)
    if rumor == nil then return false, "no_rumor" end
    if settlement.depot == nil and #(settlement.storage or {}) == 0 then return false, "no_depot" end
    local ok, err = Stories.available(member)
    if not ok then return false, err, { name = member.name } end
    if rumor.state ~= nil or rumor.mindClaim then return false, "no_rumor" end
    local params = { dest = { x = rumor.x, y = rumor.y, z = 0 }, rumor = ZS.copy(rumor) }
    if rumor.kind == "cache" then params.supply = rumor.cat end
    if not sendOut(member, settlement, params) then return false, "invalid" end
    dropRumor(settlement, id)
    return true, "rumor_sent", { name = member.name }
end

-- an owner reached a cache themselves
function Stories.findCache(settlement, rumor, player)
    local by = ZS.username(player)
    if not rumor.real then
        Ledger.journal(settlement.sid, "j_rumor_cache_empty", { by = by })
        return 0
    end
    local items = ZS.Loot.roll(rumor.cat, 4 + ZS.randInt(0, 2))
    local given = 0
    if type(Stories.adapters.give) == "function" then
        given = Stories.adapters.give(player, items)
    else
        local inventory = player:getInventory()
        for _, fullType in ipairs(items) do
            pcall(function()
                local item = inventory:AddItem(fullType)
                if item ~= nil then
                    given = given + 1
                    if ZS.isMPServer() and type(sendAddItemToContainer) == "function" then
                        sendAddItemToContainer(inventory, item)
                    end
                end
            end)
        end
    end
    Ledger.journal(settlement.sid, "j_rumor_cache_found", { by = by, n = given, cat = rumor.cat })
    return given
end

-- survivors who really wait somewhere (a rumor) or at the gate (brought home by a runner)
function Stories.spawnSaved(settlement, owner, point, tag, ready)
    local factionId = Spawner.faction("friendly", point)
    local ids = Spawner.profiles(1, factionId, true)
    if ids == nil then return false end
    return Spawner.group(owner, {
        requestId = "zs:saved:" .. settlement.sid .. ":" .. tag,
        mode = "guard", stance = "guard", profile = "patrol",
        profileIds = ids, factionId = factionId, count = 1,
        x = point.x, y = point.y, z = 0, distance = 0, separation = 2, radius = 6,
        playerStance = "friendly", atomicGroup = true, playerKeepOut = 0,
    }, ready) ~= false
end

local function addSaved(settlement, uid, tag, of, ofUid)
    local name = Members.nameOf(uid)
    Ledger.data().visitors[uid] = { uid = uid, sid = settlement.sid, kind = "saved", visitId = tag,
        name = name, of = of, ofUid = ofUid, arrived = true, hurt = true }
    Ledger.touchVisitor(uid)
    local shell = ZS.shellFor(uid)
    if shell ~= nil then ZS.Sync.say(shell, "saved_hello") end
    return name
end

local function releaseSaved(settlement, uid)
    if uid == nil then return end
    if ZS.Visitors ~= nil and ZS.Visitors.visitorOf(uid) ~= nil then
        Spawner.release(uid, settlement, 0)
        ZS.Visitors.forget(uid)
    end
end

local function deadOrGone(uid)
    local registry = ProjectALife and ProjectALife.ActorRegistry
    local record = registry and registry.peek(uid)
    return record == nil or record.lifecycle == "dead"
end

function Stories.stepRumors(settlement)
    prune(settlement)
    local s = Stories.settings
    local now = ZS.hours()
    for i = #settlement.rumors, 1, -1 do
        local rumor = settlement.rumors[i]
        if rumor.kind == "cache" then
            local finder = ownersNear(settlement, rumor.x, rumor.y, s.findReach)[1]
            if finder ~= nil then
                Stories.findCache(settlement, rumor, finder)
                dropRumor(settlement, rumor.id)
            end
        elseif rumor.kind == "den" then
            local finder = ownersNear(settlement, rumor.x, rumor.y, rumor.real == false and s.findReach or s.denReach)[1]
            if finder ~= nil then
                Ledger.journal(settlement.sid, rumor.real == false and "j_rumor_den_empty" or "j_rumor_den_found",
                    { by = ZS.username(finder), town = rumor.town })
                dropRumor(settlement, rumor.id)
            end
        elseif rumor.kind == "survivor" then
            if not rumor.real then
                local finder = ownersNear(settlement, rumor.x, rumor.y, s.findReach)[1]
                if finder ~= nil then
                    Ledger.journal(settlement.sid, "j_rumor_survivor_empty", { by = ZS.username(finder) })
                    dropRumor(settlement, rumor.id)
                end
            elseif rumor.state == nil then
                local finder = ownersNear(settlement, rumor.x, rumor.y, s.spawnReach)[1]
                if finder ~= nil and now >= (tonumber(rumor.retryHours) or 0) then
                    rumor.state, rumor.requestedHours = "spawning", now
                    local sid, id = settlement.sid, rumor.id
                    local ok = Stories.spawnSaved(settlement, finder, rumor, id, function(uids)
                        local current = Ledger.settlement(sid)
                        local r = current and Stories.rumor(current, id)
                        if r == nil or r.state ~= "spawning" then
                            for _, uid in ipairs(uids or {}) do Spawner.release(uid, current, 0) end
                            return
                        end
                        if uids == nil then
                            r.state, r.retryHours = nil, ZS.hours() + 1
                            return
                        end
                        r.state, r.uid = "waiting", uids[1]
                        r.untilHours = math.max(r.untilHours, ZS.hours() + s.guestWaitHours)
                        local name = addSaved(current, uids[1], id, nil, nil)
                        Ledger.journal(sid, "j_rumor_survivor_found", { by = ZS.username(finder), other = name })
                        Ledger.touchTerritory(sid)
                    end)
                    if not ok and rumor.state == "spawning" then rumor.state, rumor.retryHours = nil, now + 1 end
                end
            elseif rumor.state == "spawning" then
                if now - (rumor.requestedHours or now) > s.spawnTimeoutHours then rumor.state = nil end
            elseif rumor.state == "waiting" and deadOrGone(rumor.uid) then
                if ZS.Visitors ~= nil then ZS.Visitors.forget(rumor.uid) end
                dropRumor(settlement, rumor.id)
            end
        end
    end
end

-- a survivor a runner brought home waits at the gate
function Stories.stepGuests(settlement)
    local guests = settlement.guests or {}
    local s = Stories.settings
    local now = ZS.hours()
    for i = #guests, 1, -1 do
        local guest = guests[i]
        if guest.state == "pending" then
            if now >= guest.untilHours then
                table.remove(guests, i)
                Ledger.journal(settlement.sid, "j_guest_moved_on", { name = guest.from })
            elseif now >= (tonumber(guest.retryHours) or 0) then
                local owner = Spawner.ownerNear(settlement, s.guestReach)
                local gate = owner and Spawner.gate(settlement, guest.angle or 0, 3)
                if gate ~= nil then
                    guest.state, guest.requestedHours = "spawning", now
                    local sid, id = settlement.sid, guest.id
                    local ok = Stories.spawnSaved(settlement, owner, gate, id, function(uids)
                        local current = Ledger.settlement(sid)
                        local g
                        for _, row in ipairs(current and current.guests or {}) do if row.id == id then g = row end end
                        if g == nil or g.state ~= "spawning" then
                            for _, uid in ipairs(uids or {}) do Spawner.release(uid, current, 0) end
                            return
                        end
                        if uids == nil then
                            g.state, g.retryHours = "pending", ZS.hours() + 1
                            return
                        end
                        g.state, g.uid = "waiting", uids[1]
                        g.untilHours = ZS.hours() + s.guestWaitHours
                        local name = addSaved(current, uids[1], id, g.from, g.fromUid)
                        Ledger.journal(sid, "j_guest_brought", { name = g.from, other = name })
                    end)
                    if not ok and guest.state == "spawning" then guest.state, guest.retryHours = "pending", now + 1 end
                end
            end
        elseif guest.state == "spawning" then
            if now - (guest.requestedHours or now) > s.spawnTimeoutHours then guest.state = "pending" end
        elseif guest.state == "waiting" then
            if deadOrGone(guest.uid) then
                if ZS.Visitors ~= nil then ZS.Visitors.forget(guest.uid) end
                table.remove(guests, i)
            elseif now >= guest.untilHours then
                releaseSaved(settlement, guest.uid)
                table.remove(guests, i)
                Ledger.journal(settlement.sid, "j_guest_moved_on", { name = guest.from })
            end
        end
    end
    settlement.guests = guests
end

-- a saved survivor said yes (ZS_Visitors.onRecruited)
function Stories.onSavedJoined(member, visitor)
    local settlement = Ledger.settlement(member.sid)
    Stories.metrics.saved = Stories.metrics.saved + 1
    Fame.add(member.sid, "survivor_saved")
    member.loyalty = math.max(tonumber(member.loyalty) or 50, 65)
    Memories.add(member, "rescued", { name = visitor.of })
    local runner = visitor.ofUid and Ledger.member(visitor.ofUid)
    if runner ~= nil then
        Memories.add(runner, "brought_home", { name = member.name })
        if settlement ~= nil and ZS.Bonds ~= nil and ZS.Bonds.enabled() then ZS.Bonds.change(settlement, runner, member, 25) end
        Ledger.touchMember(runner.uid)
    end
    if settlement == nil then return end
    for i = #(settlement.guests or {}), 1, -1 do
        if settlement.guests[i].uid == member.uid then table.remove(settlement.guests, i) end
    end
    for _, rumor in ipairs(settlement.rumors or {}) do
        if rumor.uid == member.uid then dropRumor(settlement, rumor.id) break end
    end
end

-- the report ------------------------------------------------------------------------------------

local function mainCat(loot)
    local counts, best, bestN = {}, nil, 0
    for _, fullType in ipairs(loot) do
        local kind = ZS.Loot.kindOf(fullType) or "any"
        counts[kind] = (counts[kind] or 0) + 1
        if counts[kind] > bestN then best, bestN = kind, counts[kind] end
    end
    return best or "any"
end

-- Run.deliver: back home, they tell how it went
function Stories.report(member, settlement)
    local run = member.run
    if run == nil then return nil end
    local lines = {}
    if run.dest ~= nil then
        local dir, dist = Stories.bearing(settlement, run.dest.x, run.dest.y)
        lines[#lines + 1] = { k = "rp_went", v = { dir = dir, dist = dist, town = Stories.townNear(run.dest.x, run.dest.y) } }
    end
    for _, line in ipairs(run.log or {}) do lines[#lines + 1] = line end
    local loot = run.pendingLoot or {}
    if #loot > 0 then
        lines[#lines + 1] = { k = "rp_loot", v = { count = #loot, cat = mainCat(loot) } }
    elseif run.rescueOf == nil then
        lines[#lines + 1] = { k = run.simulated and "rp_loot_none" or "rp_loot_live" }
    end
    if run.wounded or run.hurt then lines[#lines + 1] = { k = "rp_hurt" } end
    if roll() < Stories.settings.rumorFromRun then
        local rumor = Stories.hear(settlement, "run", member.name)
        if rumor ~= nil then
            lines[#lines + 1] = { k = "rp_heard_" .. rumor.kind, v = { dir = rumor.dir, dist = rumor.dist,
                town = rumor.town, cat = rumor.cat } }
        end
    end
    local report = { id = Ledger.nextId("rp"), h = ZS.hours(), uid = member.uid, name = member.name, lines = lines }
    settlement.reports = settlement.reports or {}
    table.insert(settlement.reports, report)
    while #settlement.reports > Stories.settings.reportsKept do table.remove(settlement.reports, 1) end
    Stories.metrics.reports = Stories.metrics.reports + 1
    Ledger.touchTerritory(settlement.sid)
    local mood = (run.wounded or run.hurt) and "report_rough" or (#loot >= 6 and "report_good" or "report_quiet")
    say(member, mood)
    return report
end

-- Run.deliver, after the haul is in: a survivor came along; one-off runs end here
function Stories.afterRun(member, settlement)
    local run = member.run
    if ZS.Mind then ZS.Mind.afterRun(member, settlement) end
    if run ~= nil and run.guest then
        settlement.guests = settlement.guests or {}
        local angle = 0
        local c = T.center(settlement.rects or {})
        if c ~= nil and run.dest ~= nil then angle = ZS.Requests.angle(run.dest.x - c.x, run.dest.y - c.y) end
        table.insert(settlement.guests, { id = Ledger.nextId("g"), from = member.name, fromUid = member.uid, angle = angle,
            state = "pending", untilHours = ZS.hours() + Stories.settings.guestHours })
        run.guest = nil
    end
    if member.roleParams ~= nil and member.roleParams.back ~= nil then Stories.restoreRole(member) end
end

-- public views ---------------------------------------------------------------------------------

function Stories.publicRumors(settlement)
    local result = {}
    for _, rumor in ipairs(settlement.rumors or {}) do
        -- whether it is true is nobody's business until someone goes there
        result[#result + 1] = { id = rumor.id, kind = rumor.kind, x = rumor.x, y = rumor.y, dir = rumor.dir,
            dist = rumor.dist, town = rumor.town, cat = rumor.cat, untilHours = rumor.untilHours, from = rumor.from,
            waiting = rumor.state == "waiting" or nil }
    end
    return result
end

function Stories.publicRun(run)
    if run == nil then return nil end
    local view = { state = run.state, cat = run.cat, rumor = run.rumor and run.rumor.kind or nil,
        rescue = run.rescueName }
    -- where they went (the owners' own choice or the nearest town): for the map
    if type(run.dest) == "table" and run.state ~= "idle" and run.state ~= "cooldown" then
        view.dest = { x = math.floor(run.dest.x or 0), y = math.floor(run.dest.y or 0) }
    end
    if run.fork ~= nil then
        view.fork = { kind = run.fork.kind, vars = ZS.copy(run.fork.vars), untilHours = run.fork.untilHours }
    end
    if run.state == "trapped" and run.spot ~= nil then
        view.x, view.y, view.dir, view.dist, view.untilHours = run.spot.x, run.spot.y, run.dir, run.dist, run.untilHours
    end
    return view
end

-- ticks -----------------------------------------------------------------------------------------

function Stories.tick(force)
    local now = ZS.nowMs()
    if not force and now - Stories.lastTickMs < 3000 then return end
    Stories.lastTickMs = now
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Stories.stepRumors, settlement)
            if not ok then ZS.log("rumors", sid, err) end
            ok, err = pcall(Stories.stepGuests, settlement)
            if not ok then ZS.log("guests", sid, err) end
        end
    end
end

function Stories.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil and #(settlement.rumors or {}) > 0 then
            local before = #settlement.rumors
            prune(settlement)
            if #settlement.rumors ~= before then Ledger.touchTerritory(sid) end
        end
    end
end

return Stories
