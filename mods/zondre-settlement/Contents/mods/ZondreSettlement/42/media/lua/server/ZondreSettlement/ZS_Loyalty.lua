-- Loyalty, and the people who did not come for the company.
--
-- Everyone: loyalty drifts with morale and reacts to events (gifts, being healed or
-- saved, being hit by an owner, comrades dying, owners gone for days).
--
-- motive "thief" / "infiltrator" (hidden):
--   probation (24h) -> scheming: the plan grows with greed and opportunity (night,
--   owners away, storage unguarded, a full storage), deterrence slows it (guards,
--   an owner awake at home, a recent confrontation).
--   While scheming they "case" the storage at night; a guard or player nearby sees
--   it (journal hint with a name), otherwise the journal only notes someone was up.
--   Infiltrators also drop hints (where you sleep, guard rotation, a knife at dinner).
--   Every day they may change their mind (loyalty, morale, morality; being saved
--   or healed by an owner helps a lot) and become genuine.
--   strike: a thief empties the best of the storage into memory.stolenLoot (it
--   drops if they die) and runs; an infiltrator turns on the victim while that
--   player is online and at the base (strike window), settlers defend.
--   confront: only with enough evidence (clues in the journal, see below). A schemer
--   may confess and stay, bargain (ZS_Plots), or run / attack; an innocent is hurt.
--
-- evidence: every journal line that names someone is a clue against them (a witness
--   counts double), kept in member.evidence = { points, clues = { {k, h, w, misread,
--   framer} } } and fading after ~6 days. Clues can be wrong (ZS_Plots): misread
--   innocents, framings. Confronting clears them either way.
--
-- on the road: a schemer told to follow an owner waits until the two of them are
--   alone, far from the base (no other settler near), best at night or with the
--   owner hurt. An infiltrator turns on them there; a thief (already on probation:
--   they never wanted a home) or a non-violent infiltrator slips away into the night.
--   Nothing is taken from the base from afar: stealing and casing need them there.
--
-- motive "spy" (a guest at the gate sent by raiders, ZS_Visitors): looks around,
--   counts guards, asks about the walls (journal hints from whoever noticed), and
--   after a day or two slips away; the raid it reported comes soon after (ZS_Raids).
--   May change their mind like the others and confess who sent them.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Storage"
require "ZondreSettlement/ZS_Memories"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members
local Storage = ZS.Storage
local Memories = ZS.Memories
local Loyalty = ZS.Loyalty or { adapters = {}, metrics = { cased = 0, hints = 0, redeemed = 0, thefts = 0, strikes = 0,
    confessions = 0 } }
ZS.Loyalty = Loyalty

Loyalty.events = { gift = 5, gift_food = 6, gift_meds = 7, healed = 6, saved = 8, run_done = 1, attack = -6, kill = -30 }

local function bad(member)
    return member ~= nil and (member.motive == "thief" or member.motive == "infiltrator" or member.motive == "spy")
end
Loyalty.bad = bad

local function addLoyalty(member, delta)
    member.loyalty = ZS.clamp((tonumber(member.loyalty) or 50) + delta, 0, 100)
end
Loyalty.add = addLoyalty

function Loyalty.event(member, kind, player, data)
    if member == nil then return end
    local key = kind
    if kind == "gift" and data and (data.kind == "food" or data.kind == "meds") then key = "gift_" .. data.kind end
    addLoyalty(member, Loyalty.events[key] or 0)
    if kind == "gift" then Memories.add(member, "gift")
    elseif kind == "saved" or kind == "healed" then Memories.add(member, "saved")
    elseif kind == "attack" then Memories.add(member, "harmed") end
    if (kind == "saved" or kind == "healed" or key == "gift_meds") and bad(member) then
        member.plan = member.plan or {}
        member.plan.boost = 0.25
    end
    if player ~= nil and kind ~= "attack" then
        member.regard = member.regard or {}
        local owner = ZS.ownerKey(player)
        if owner ~= nil then member.regard[owner] = ZS.clamp((member.regard[owner] or 0) + 3, -50, 100) end
    end
end

-- an owner hurt one of their settlers (from the reputation hook)
function Loyalty.onHarm(uid, player, kind)
    local member = Ledger.member(uid)
    if member == nil then return end
    -- everyone knows they were bitten: putting them down is no betrayal
    if ZS.Infection ~= nil and ZS.Infection.known(member) then return end
    Loyalty.event(member, kind == "kill" and "kill" or "attack", player)
    if ZS.Economy ~= nil and type(ZS.Economy.noteAttack) == "function" then ZS.Economy.noteAttack(member.sid) end
    -- a volatile schemer who gets hit may snap
    local traits = member.traits or {}
    if member.motive == "infiltrator" and (tonumber(traits.volatility) or 0) >= 60 and ZS.chance() < 0.35 then
        Loyalty.strike(member, ZS.ownerKey(player), "provoked")
    end
end

function Loyalty.onComradeDied(dead)
    for _, member in ipairs(Ledger.membersOf(dead.sid)) do
        if member.uid ~= dead.uid then
            addLoyalty(member, -5 * (tonumber((member.traits or {}).sociability) or 50) / 50)
        end
    end
end

-- evidence ------------------------------------------------------------------------------------

-- weight of a clue by its journal line; anything else that names someone is 1
Loyalty.clueWeights = { j_hint_seen = 2, j_hint_door = 2, j_hint_spy_radio = 2, j_hint_framer = 3, j_hint_named = 4 }
Loyalty.clueHours = 144
Loyalty.cluesKept = 8

-- drops faded clues, returns the points left
function Loyalty.recount(member, now)
    local evidence = member.evidence
    if type(evidence) ~= "table" then return 0 end
    now = now or ZS.hours()
    local points = 0
    evidence.clues = evidence.clues or {}
    for i = #evidence.clues, 1, -1 do
        local clue = evidence.clues[i]
        if now - (tonumber(clue.h) or now) > Loyalty.clueHours then
            table.remove(evidence.clues, i)
        else
            points = points + (tonumber(clue.w) or 1)
        end
    end
    evidence.points = points
    if #evidence.clues == 0 then member.evidence = nil end
    return points
end

function Loyalty.evidence(member)
    return member ~= nil and type(member.evidence) == "table" and (tonumber(member.evidence.points) or 0) or 0
end

-- a journal line that points at `member`. meta: weight, misread (an honest mistake),
-- framer (uid of whoever made it up), silent (no journal line: it was already written)
function Loyalty.clue(member, key, vars, meta)
    vars, meta = vars or {}, meta or {}
    vars.name = vars.name or member.name
    if not meta.silent then Ledger.journal(member.sid, key, vars) end
    local weight = meta.weight or Loyalty.clueWeights[key] or 1
    -- a partner in crime vouches for them (ZS_Plots)
    if ZS.Plots ~= nil and not meta.misread and meta.framer == nil then
        weight = ZS.Plots.alibi(member, key, weight)
    end
    local evidence = type(member.evidence) == "table" and member.evidence or { clues = {} }
    member.evidence = evidence
    evidence.clues = evidence.clues or {}
    table.insert(evidence.clues, { k = key, h = ZS.hours(), w = weight, misread = meta.misread, framer = meta.framer })
    while #evidence.clues > Loyalty.cluesKept do table.remove(evidence.clues, 1) end
    Loyalty.recount(member)
    if bad(member) then
        member.plan = member.plan or {}
        member.plan.hints = (member.plan.hints or 0) + 1
        member.plan.hintsSeen = (member.plan.hintsSeen or 0) + 1
    end
    Loyalty.metrics.hints = Loyalty.metrics.hints + 1
    Ledger.touchMember(member.uid)
end

function Loyalty.canConfront(member)
    local need = ZS.getNumber("ConfrontEvidence")
    return need <= 0 or Loyalty.evidence(member) >= need
end

-- schemers dodge "how are you holding up"
function Loyalty.evasive(member)
    if not bad(member) then return false end
    local honesty = tonumber((member.traits or {}).honesty) or 50
    local chance = 0.2 + 0.6 * (1 - honesty / 100)
    return (ZS.hash(member.uid .. ":" .. math.floor(ZS.hours())) % 100) / 100 < chance
end

-- opportunity / deterrence ---------------------------------------------------------------------

local function ownerNearBase(settlement)
    for _, player in ipairs(ZS.onlinePlayers()) do
        if Ledger.isOwner(settlement, player) then
            local x, y = ZS.position(player)
            if x ~= nil and T.distance(settlement.rects, x, y) <= 30 then return player end
        end
    end
    return nil
end
Loyalty.ownerNearBase = ownerNearBase

-- standing on the territory (a thief only takes what they can reach)
function Loyalty.atBase(member, settlement)
    local x, y = ZS.position(ZS.shellFor(member.uid))
    if x == nil and member.lastPos ~= nil then x, y = member.lastPos.x, member.lastPos.y end
    return x ~= nil and T.contains(settlement.rects, x, y, ZS.tuning.homeMargin)
end

function Loyalty.guards(settlement, except)
    local count = 0
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.uid ~= except and member.status == "active" and ZS.Roles.watching(member)
                and not bad(member) then
            count = count + 1
        end
    end
    return count
end

function Loyalty.opportunity(member, settlement)
    local o = 0
    if ZS.isNight() then o = o + 30 end
    local owner = ownerNearBase(settlement)
    if owner == nil then o = o + 25 end
    if Loyalty.guards(settlement, member.uid) == 0 then o = o + 20 end
    local economy = settlement.economy or {}
    o = o + math.min(15, (tonumber(economy.wealth) or 0))
    if ZS.hours() - (tonumber(economy.lastAttackHours) or -1000) < 6 then o = o + 10 end
    return o, owner
end

function Loyalty.deterrence(member, settlement, owner)
    local d = 0
    if Loyalty.guards(settlement, member.uid) >= 2 then d = d + 20 end
    if owner ~= nil and not ZS.isNight() then d = d + 25 end
    local plan = member.plan or {}
    if ZS.hours() - (tonumber(plan.confrontedAt) or -1000) < 48 then d = d + 40 end
    return d
end

-- the scheme ----------------------------------------------------------------------------------

function Loyalty.redemptionChance(member)
    local traits = member.traits or {}
    local p = ((tonumber(member.loyalty) or 50) - 55) / 100 + ((tonumber(member.morale) or 60) - 60) / 200
        + (tonumber(traits.morality) or 30) / 300 - (tonumber(traits.greed) or 50) / 400
    p = ZS.clamp(p, 0, 0.35)
    local plan = member.plan or {}
    if plan.boost then p = p + plan.boost end
    return ZS.clamp(p, 0, 0.6)
end

function Loyalty.redeem(member, how)
    local wasSpy = member.motive == "spy"
    member.motive = "genuine"
    member.plan = { progress = 0, phase = "redeemed", hints = 0, hintsSeen = 0, redeemedHow = how }
    addLoyalty(member, 10)
    Loyalty.metrics.redeemed = Loyalty.metrics.redeemed + 1
    local key = how == "confessed" and "j_confessed" or "j_redeemed"
    if wasSpy then key = "j_spy_confessed" end
    Ledger.journal(member.sid, key, { name = member.name })
    if how == "confessed" or wasSpy then Memories.addAll(member.sid, "traitor_caught", nil, member.uid) end
    member.raidFaction = nil
    if ZS.Plots ~= nil then ZS.Plots.onRedeemed(member) end
    Ledger.touchMember(member.uid)
end

-- the spy -------------------------------------------------------------------------------------

local SPY_HINTS = { "j_hint_spy_walls", "j_hint_spy_count", "j_hint_spy_radio" }

function Loyalty.spyHour(member, settlement)
    local plan = member.plan
    local now = ZS.hours()
    plan.leaveAfterHours = plan.leaveAfterHours or (24 + ZS.hash(member.uid) % 24)
    if plan.phase == "probation" then
        if now - (member.joinedAtHours or now) >= ZS.tuning.probationHours / 2 then plan.phase = "scouting" end
        return
    end
    if plan.phase ~= "scouting" then return end
    if math.floor(ZS.hourOfDay()) == 12 and plan.lastRollDay ~= ZS.day() then
        plan.lastRollDay = ZS.day()
        if ZS.chance() < Loyalty.redemptionChance(member) then
            Loyalty.redeem(member, "settled")
            return
        end
        plan.boost = nil
    end
    -- someone notices them sizing the place up
    if ZS.chance() < 0.08 then
        local witness
        for _, other in ipairs(Ledger.membersOf(member.sid)) do
            if other.uid ~= member.uid and other.status == "active" and not bad(other) then
                witness = other.name
                if ZS.Roles.watching(other) then break end
            end
        end
        if witness ~= nil then
            Loyalty.clue(member, SPY_HINTS[ZS.randInt(1, #SPY_HINTS)], { witness = witness })
        end
    end
    if now - (member.joinedAtHours or now) >= plan.leaveAfterHours then Loyalty.spyLeaves(member, settlement) end
end

-- off to tell the crew what they saw
function Loyalty.spyLeaves(member, settlement)
    local factionId = member.raidFaction
    Members.leave(member, "fled", "j_spy_gone")
    if ZS.Raids ~= nil and type(ZS.Raids.schedule) == "function" then
        ZS.Raids.schedule(settlement, { factionId = factionId })
    end
end

local HINT_KEYS = { "j_hint_sleep", "j_hint_guards", "j_hint_knife" }

function Loyalty.hourMember(member, settlement)
    local now = ZS.hours()
    -- loyalty drift for everyone
    local drift = 0.15 * ((tonumber(member.morale) or 60) - 50)
    if bad(member) then drift = drift - 2 end
    local economy = settlement.economy or {}
    if now - (tonumber(economy.ownersSeenHours) or now) > 72 then drift = drift - 1 end
    addLoyalty(member, drift / 24)
    if member.evidence ~= nil then
        local before = Loyalty.evidence(member)
        if Loyalty.recount(member, now) ~= before then Ledger.touchMember(member.uid) end
    end

    if not bad(member) or member.status ~= "active" then return end
    local plan = member.plan or {}
    member.plan = plan
    plan.phase = plan.phase or "probation"
    if member.motive == "spy" then return Loyalty.spyHour(member, settlement) end
    if member.role == "follow" and Loyalty.roadHour(member, settlement) then return end
    if plan.phase == "probation" then
        if now - (member.joinedAtHours or now) >= ZS.tuning.probationHours then plan.phase = "scheming" end
        return
    end
    if plan.phase ~= "scheming" then return end

    -- a change of heart, once a day around noon
    if math.floor(ZS.hourOfDay()) == 12 and plan.lastRollDay ~= ZS.day() then
        plan.lastRollDay = ZS.day()
        if ZS.chance() < Loyalty.redemptionChance(member) then
            Loyalty.redeem(member, "settled")
            return
        end
        plan.boost = nil
    end

    local traits = member.traits or {}
    local opportunity, owner = Loyalty.opportunity(member, settlement)
    local deterrence = Loyalty.deterrence(member, settlement, owner)
    local push = (tonumber(traits.greed) or 50) / 40 * math.max(0, opportunity - deterrence) / 100
        * (0.5 + (tonumber(traits.diligence) or 50) / 100)
    -- two of them in it together (ZS_Plots): one plan, faster
    if ZS.Plots ~= nil then push = ZS.Plots.boost(member, push) end
    plan.progress = ZS.clamp((plan.progress or 0) + push, 0, 150)
    plan.lastOpportunity = opportunity
    if ZS.Plots ~= nil then ZS.Plots.schemerHour(member, settlement) end
    if plan.phase ~= "scheming" then return end

    -- infiltrators talk too much now and then
    if member.motive == "infiltrator" and ZS.chance() < 0.04 * (1 - (tonumber(traits.honesty) or 50) / 200) then
        Loyalty.clue(member, HINT_KEYS[ZS.randInt(1, #HINT_KEYS)], {})
    end

    -- casing the storage at night
    if ZS.isNight() and #(settlement.storage or {}) > 0 and now >= (tonumber(plan.nextCaseHours) or 0)
            and member.directive == nil and Loyalty.atBase(member, settlement) then
        plan.nextCaseHours = now + 12 + ZS.chance() * 12
        local box = settlement.storage[ZS.randInt(1, #settlement.storage)]
        Members.direct(member, { kind = "case", x = box.x + 0.5, y = box.y + 0.5, z = box.z or 0, reach = 1.5,
            pose = "search_low", poseMs = 6000 })
    end

    -- the strike (at home; out with an owner it is the road, see roadHour)
    if plan.progress >= 100 and opportunity >= 60 and Loyalty.atBase(member, settlement) then
        local victim = owner or ownerNearBase(settlement)
        local struck = false
        if member.motive == "thief" then
            struck = Loyalty.steal(member, settlement)
        else
            local onlineOnly = ZS.get("TraitorStrikesOnlyWhileOnline") ~= false
            if ZS.get("TraitorViolence") ~= true then
                struck = Loyalty.steal(member, settlement)
            elseif victim ~= nil or not onlineOnly then
                if victim ~= nil then struck = Loyalty.strike(member, ZS.ownerKey(victim), "planned") end
            end
        end
        -- the partner goes too
        if struck and ZS.Plots ~= nil then ZS.Plots.onStrike(member, settlement, victim and ZS.ownerKey(victim)) end
    end
end

-- casing done: was anyone watching?
function Loyalty.onCased(member, directive, shell)
    Loyalty.metrics.cased = Loyalty.metrics.cased + 1
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return end
    local plan = member.plan or {}
    member.plan = plan
    plan.lastCaseHours = ZS.hours()
    local x, y = directive.x, directive.y
    local witness
    for _, other in ipairs(Ledger.membersOf(member.sid)) do
        if other.uid ~= member.uid and other.status == "active" and not bad(other) and other.lastPos ~= nil
                and ZS.Roles.watching(other)
                and ZS.dist2(other.lastPos.x, other.lastPos.y, x, y) <= 15 * 15 then
            witness = other.name
            break
        end
    end
    if witness == nil then
        for _, player in ipairs(ZS.onlinePlayers()) do
            local px, py = ZS.position(player)
            if px ~= nil and ZS.dist2(px, py, x, y) <= 15 * 15 then witness = ZS.username(player) end
        end
    end
    if witness ~= nil then
        Loyalty.clue(member, "j_hint_seen", { witness = witness })
    else
        plan.hints = (plan.hints or 0) + 1
        Loyalty.metrics.hints = Loyalty.metrics.hints + 1
        -- nobody saw who it was: no clue against anyone
        if ZS.chance() < 0.5 then
            local hour = math.floor(ZS.hourOfDay())
            Ledger.journal(member.sid, "j_hint_night", { time = string.format("%02d:00", hour) })
        end
        Ledger.touchMember(member.uid)
    end
end

-- items a thief goes for first
function Loyalty.value(item)
    local fullType = string.lower(tostring(ZS.call(item, "getFullType") or ""))
    local category = string.lower(tostring(ZS.call(item, "getDisplayCategory") or ZS.call(item, "getCategory") or ""))
    if string.find(category, "weapon", 1, true) or string.find(fullType, "pistol", 1, true)
            or string.find(fullType, "rifle", 1, true) or string.find(fullType, "shotgun", 1, true) then return 100 end
    if string.find(fullType, "box", 1, true) and (string.find(fullType, "bullet", 1, true)
            or string.find(fullType, "shell", 1, true)) then return 90 end
    if string.find(category, "ammo", 1, true) then return 85 end
    if string.find(category, "firstaid", 1, true) or string.find(category, "medical", 1, true)
            or string.find(fullType, "antibiotic", 1, true) or string.find(fullType, "pills", 1, true) then return 80 end
    if string.find(category, "food", 1, true) then return 50 end
    if string.find(category, "tool", 1, true) then return 45 end
    return 10
end

function Loyalty.steal(member, settlement)
    local shell = ZS.shellFor(member.uid)
    if shell == nil or not ZS.shellAlive(shell) or not Storage.loaded(settlement) then return false end
    if not Loyalty.atBase(member, settlement) then return false end
    local candidates = {}
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            candidates[#candidates + 1] = { item = item, container = container, value = Loyalty.value(item) }
        end
    end
    table.sort(candidates, function(a, b) return a.value > b.value end)
    local take = 4 + math.floor((tonumber((member.traits or {}).greed) or 50) / 15)
    local snapshots = {}
    local shellState = ProjectALife and ProjectALife.ShellState
    for i = 1, math.min(take, #candidates) do
        local row = candidates[i]
        local snapshot
        if shellState ~= nil and type(shellState.captureItem) == "function" then
            local ok, value = pcall(shellState.captureItem, row.item)
            if ok then snapshot = value end
        end
        snapshot = snapshot or { type = ZS.call(row.item, "getFullType") }
        if snapshot.type ~= nil and Storage.remove(row.container, row.item) then
            snapshots[#snapshots + 1] = snapshot
        end
    end
    Loyalty.metrics.thefts = Loyalty.metrics.thefts + 1
    Members.updateRecord(member.uid, function(record)
        record.memory = type(record.memory) == "table" and record.memory or {}
        record.memory.stolenLoot = type(record.memory.stolenLoot) == "table" and record.memory.stolenLoot or {}
        for _, snapshot in ipairs(snapshots) do table.insert(record.memory.stolenLoot, snapshot) end
    end)
    member.stole = #snapshots
    Loyalty.flee(member, settlement)
    return true
end

-- leave in a hurry, away from the base (or from `from`), then gone for good
function Loyalty.flee(member, settlement, from)
    local c = from or T.center(settlement.rects) or Members.anchorOf(settlement)
    local sx, sy = ZS.position(ZS.shellFor(member.uid))
    sx, sy = sx or (member.lastPos and member.lastPos.x) or c.x, sy or (member.lastPos and member.lastPos.y) or c.y
    local dx, dy = sx - c.x, sy - c.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 1 then dx, dy, d = 1, 0, 1 end
    local target = { x = c.x + dx / d * 80, y = c.y + dy / d * 80, z = 0 }
    member.plan = member.plan or {}
    member.plan.phase = "fleeing"
    member.fleeStartedHours = ZS.hours()
    Members.direct(member, { kind = "flee", x = target.x, y = target.y, z = 0, reach = 6, pace = "run" })
end

function Loyalty.onFled(member)
    if member.motive == "spy" then
        local settlement = Ledger.settlement(member.sid)
        if settlement ~= nil then return Loyalty.spyLeaves(member, settlement) end
    end
    local key = member.stole and member.stole > 0 and "j_theft" or "j_left"
    local road = member.plan ~= nil and member.plan.road == true
    if road then key = "j_road_deserted" end
    local sid = member.sid
    Members.leave(member, "fled", key)
    if (member.stole and member.stole > 0) or road then Memories.addAll(sid, "betrayed", { name = member.name }) end
end

function Loyalty.strike(member, victimKey, why)
    if victimKey == nil or ZS.get("TraitorViolence") ~= true then return false end
    member.strike = { victim = victimKey, untilMs = ZS.nowMs() + ZS.tuning.strikeWindowMs, violent = true, why = why }
    member.plan = member.plan or {}
    member.plan.phase = "striking"
    member.directive = nil
    Loyalty.metrics.strikes = Loyalty.metrics.strikes + 1
    Members.sync(member)
    Ledger.touchMember(member.uid)
    Ledger.journal(member.sid, "j_attack", { name = member.name })
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, "strike") end
    if ZS.Economy ~= nil and type(ZS.Economy.noteAttack) == "function" then ZS.Economy.noteAttack(member.sid) end
    return true
end

-- on the road -------------------------------------------------------------------------------------

Loyalty.road = {
    perHour = 0.2,      -- base chance an hour when everything fits
    minTiles = 60,      -- the owner this far from the territory
    nearTiles = 30,     -- the schemer this close to the owner
    witnessTiles = 25,  -- another settler this close to the owner: not now
    hurtBelow = 60,     -- the owner's overall health under this: a better moment
}

function Loyalty.playerHealth(player)
    local health = 100
    pcall(function() health = tonumber(player:getBodyDamage():getOverallBodyHealth()) or 100 end)
    return health
end

-- Alone with an owner far from home: the moment a schemer was waiting for.
function Loyalty.roadHour(member, settlement)
    if ZS.get("TraitorRoadBetrayal") == false then return false end
    if member.role ~= "follow" or member.status ~= "active" or member.directive ~= nil or member.strike ~= nil then
        return false
    end
    if member.motive ~= "thief" and member.motive ~= "infiltrator" then return false end
    local plan = member.plan or {}
    local scheming = plan.phase == "scheming"
    -- an infiltrator wants inside first; a thief never wanted a home at all
    if not scheming and not (plan.phase == "probation" and member.motive == "thief") then return false end
    if ZS.hours() - (tonumber(plan.confrontedAt) or -1000) < 48 then return false end
    local leader = ZS.playerByKey(member.leader)
    local shell = ZS.shellFor(member.uid)
    if leader == nil or shell == nil or not ZS.shellAlive(shell) then return false end
    local lx, ly = ZS.position(leader)
    local sx, sy = ZS.position(shell)
    if lx == nil or sx == nil then return false end
    local r = Loyalty.road
    if ZS.dist2(lx, ly, sx, sy) > r.nearTiles * r.nearTiles then return false end
    if (T.distance(settlement.rects, lx, ly) or 0) < r.minTiles then return false end
    for _, other in ipairs(Ledger.membersOf(member.sid)) do
        if other.uid ~= member.uid and other.status == "active" and other.lastPos ~= nil and not bad(other)
                and ZS.dist2(other.lastPos.x, other.lastPos.y, lx, ly) <= r.witnessTiles * r.witnessTiles then
            return false
        end
    end
    local traits = member.traits or {}
    local hurt = Loyalty.playerHealth(leader) < r.hurtBelow
    local chance = r.perHour * (ZS.isNight() and 1 or 0.35) * (hurt and 1.6 or 1)
        * (0.5 + (tonumber(traits.greed) or 50) / 100)
        * (scheming and ZS.clamp((tonumber(plan.progress) or 0) / 100, 0.3, 1.5) or 0.5)
    if ZS.chance() >= chance then return false end
    member.plan = plan
    plan.road = true
    Loyalty.metrics.road = (Loyalty.metrics.road or 0) + 1
    if member.motive == "infiltrator" and ZS.get("TraitorViolence") == true then
        return Loyalty.strike(member, ZS.ownerKey(leader), "road")
    end
    Loyalty.flee(member, settlement, { x = lx, y = ly })
    Ledger.touchMember(member.uid)
    return true
end

-- the strike window ran out and they are still alive: they are an enemy now
function Loyalty.endStrike(member)
    member.strikeOver = true
    Members.leave(member, "fled", nil)
end

-- confrontation ------------------------------------------------------------------------------------

-- the wrong person: hurt, and they may know who started the talk
function Loyalty.wronged(member, player, clues, shell)
    local framer, misread
    for _, clue in ipairs(clues or {}) do
        if clue.framer ~= nil then framer = clue.framer end
        if clue.misread then misread = true end
    end
    -- an honest mistake is easier to forgive than a smear
    local hurt = (misread and framer == nil) and 5 or 10
    addLoyalty(member, -hurt)
    Memories.add(member, "accused")
    member.morale = ZS.clamp((tonumber(member.morale) or 60) - hurt, 0, 100)
    local accuser = framer ~= nil and Ledger.member(framer) or nil
    if accuser ~= nil and accuser.status == "active" and accuser.uid ~= member.uid then
        if shell ~= nil then ZS.Sync.say(shell, "confront_framed", { name = accuser.name }, { face = player }) end
        Loyalty.clue(accuser, "j_hint_framer", { witness = member.name })
        Ledger.touchMember(member.uid)
        return true, "framed", { other = accuser.name }
    end
    if shell ~= nil then
        ZS.Sync.say(shell, misread and "confront_misread" or "confront_innocent", nil, { face = player })
    end
    Ledger.touchMember(member.uid)
    return true, "innocent"
end

function Loyalty.confront(member, player)
    if not Loyalty.canConfront(member) then return false, "no_evidence" end
    local shell = ZS.shellFor(member.uid)
    member.plan = member.plan or {}
    local points = Loyalty.evidence(member)
    local clues = member.evidence and member.evidence.clues or {}
    -- it is out in the open now, whatever comes of it
    member.evidence = nil
    if not bad(member) then return Loyalty.wronged(member, player, clues, shell) end
    member.plan.confrontedAt = ZS.hours()
    local key = ZS.ownerKey(player)
    local regard = member.regard and member.regard[key] or 0
    local need = math.max(1, ZS.getNumber("ConfrontEvidence"))
    -- more evidence than needed leaves less room to lie
    local p = ZS.clamp(((tonumber(member.loyalty) or 50) + regard) / 200 + 0.05 * (points - need), 0.3, 0.75)
    if ZS.chance() < p then
        local partner = member.plan.partner
        if shell ~= nil then ZS.Sync.say(shell, "confront_confess", nil, { face = player }) end
        Loyalty.metrics.confessions = Loyalty.metrics.confessions + 1
        Loyalty.redeem(member, "confessed")
        if ZS.Plots ~= nil then ZS.Plots.onConfessed(member, partner) end
        return true, "confess"
    end
    -- a way out: what they know for their freedom
    if ZS.Plots ~= nil and ZS.Plots.offerDeal(member, player) then
        if shell ~= nil then ZS.Sync.say(shell, "confront_deal", nil, { face = player }) end
        return true, "deal"
    end
    Loyalty.cornered(member, key, player, "confronted")
    return true, member.strike ~= nil and "attacked" or "fled"
end

-- no confession, no deal: run, or fight if they have it in them
function Loyalty.cornered(member, victimKey, player, why)
    local shell = ZS.shellFor(member.uid)
    local courage = tonumber((member.traits or {}).courage) or 50
    if member.motive == "infiltrator" and ZS.get("TraitorViolence") == true and victimKey ~= nil
            and (courage >= 60 or ZS.chance() < 0.5) then
        if shell ~= nil then ZS.Sync.say(shell, "confront_attack", nil, { face = player }) end
        Loyalty.strike(member, victimKey, why)
        return "attacked"
    end
    if shell ~= nil then ZS.Sync.say(shell, "confront_flee", nil, { face = player }) end
    local settlement = Ledger.settlement(member.sid)
    if settlement ~= nil then Loyalty.flee(member, settlement) end
    return "fled"
end

-- ticks ---------------------------------------------------------------------------------------------

function Loyalty.hourly()
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.member(uid)
        local settlement = member and Ledger.settlement(member.sid)
        if settlement ~= nil then
            local ok, err = pcall(Loyalty.hourMember, member, settlement)
            if not ok then ZS.log("loyalty", uid, err) end
        end
    end
end

-- strike windows and runaways
function Loyalty.tenMinutes()
    local now = ZS.nowMs()
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.member(uid)
        if member ~= nil then
            if member.strike ~= nil and (tonumber(member.strike.untilMs) or 0) < now then
                Loyalty.endStrike(member)
            elseif member.plan ~= nil and member.plan.phase == "fleeing" then
                local record = ProjectALife.ActorRegistry.peek(uid)
                -- out of sight (dormant) or taking too long: gone
                if record == nil or record.lifecycle ~= "active"
                        or ZS.hours() - (member.fleeStartedHours or ZS.hours()) > 2 then
                    Loyalty.onFled(member)
                end
            end
        end
    end
end

if ZS.Service ~= nil then
    ZS.Service.directiveDone.case = Loyalty.onCased
    ZS.Service.directiveDone.flee = function(member) Loyalty.onFled(member) end
end

return Loyalty
