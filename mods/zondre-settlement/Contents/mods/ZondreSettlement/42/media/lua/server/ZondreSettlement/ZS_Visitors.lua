-- Strangers at the gate. Word about the settlement (fame) brings people who come
-- on their own, walk up to the edge of the territory and wait there a while:
--
--   refugee   asks to be taken in (one, sometimes two); much easier to recruit
--   wounded   hurt and on the run: easy to take in, but whoever was chasing them
--             shows up within the hour
--   trader    three one-off swaps (their goods for some of yours); never joins
--   spy       looks like a refugee and says yes at once. A raiding crew sent them:
--             after a day or two they slip away and the raid comes, better
--             prepared. They give themselves away (ZS_Loyalty) and may confess.
--
-- Guests only come while an owner is near the base, so someone sees them arrive.
--
--   settlement.visit = { id, kind, state = spawning|coming|waiting|done, startedHours,
--       arrivedHours, untilHours, angle, gate, uids, offers, raidFaction,
--       pursuit = { state = pending|spawning|up, atHours, name, uids } }
--   data.visitors[uid] = { uid, sid, kind, visitId, name, arrived, offers, hurt }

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

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Sync = ZS.Sync
local Members = ZS.Members
local Memories = ZS.Memories
local Fame = ZS.Fame
local Spawner = ZS.Spawner
local Visitors = ZS.Visitors or { lastTickMs = 0, adapters = {},
    metrics = { visits = 0, arrived = 0, recruited = 0, trades = 0, pursuers = 0 } }
ZS.Visitors = Visitors

Visitors.settings = {
    reach = 120,              -- an owner must be this close to the base
    gateMargin = 3,
    approachDistance = 35,
    arriveRadius = 6,
    waitHours = 5, traderWaitHours = 3,
    comeTimeoutHours = 4,
    spawnTimeoutHours = 0.5,
    pursuitMin = 0.5, pursuitMax = 1.3, pursuitDistance = 40, pursuitTimeoutHours = 3,
    cooldownMin = 18, cooldownMax = 40,
}

-- sandbox Visitors: 1 off, 2 rare, 3 normal, 4 often (chance per hour at fame 24)
Visitors.frequency = { [2] = 1 / 72, [3] = 1 / 36, [4] = 1 / 18 }

-- what a trader thinks things are worth
Visitors.values = { food = 1, water = 1, materials = 1, tools = 2, medical = 2, ammo = 3, weapons = 3 }

local function roll()
    if type(Visitors.adapters.roll) == "function" then return Visitors.adapters.roll() end
    return ZS.chance()
end

local function level() return math.floor(ZS.getNumber("Visitors")) end

local function data() return Ledger.data() end

function Visitors.visitorOf(uid)
    if uid == nil then return nil end
    return data().visitors[tostring(uid)]
end

-- choosing who comes -------------------------------------------------------------------------

function Visitors.weights(settlement)
    local fame = Fame.value(settlement)
    local full = #Ledger.membersOf(settlement.sid) >= ZS.getNumber("MaxMembers")
    local raids = ZS.Raids ~= nil and ZS.Raids.enabled()
    local spy = 0
    if raids and ZS.badActorLevel() > 0 and fame >= 20 and settlement.raid == nil and not full then
        spy = 5 * ZS.badActorLevel()
    end
    return {
        { "refugee", full and 0 or 50 },
        { "wounded", (full or ZS.day() < 2) and 0 or 20 },
        { "trader", fame >= 10 and 25 or 8 },
        { "spy", spy },
    }
end

function Visitors.pickKind(settlement, r)
    local rows = Visitors.weights(settlement)
    local total = 0
    for _, row in ipairs(rows) do total = total + row[2] end
    if total <= 0 then return nil end
    local target = (r or roll()) * total
    for _, row in ipairs(rows) do
        target = target - row[2]
        if target < 0 and row[2] > 0 then return row[1] end
    end
    return nil
end

function Visitors.offers()
    local kinds = { "medical", "ammo", "tools", "materials", "weapons", "food", "water" }
    for i = #kinds, 2, -1 do
        local j = ZS.randInt(1, i)
        kinds[i], kinds[j] = kinds[j], kinds[i]
    end
    local offers = {}
    for i = 1, 3 do
        local give = kinds[i]
        local want
        repeat want = kinds[ZS.randInt(4, #kinds)] until want ~= give
        local n = ZS.randInt(1, 3)
        local m = math.max(1, math.ceil(n * Visitors.values[give] / Visitors.values[want] * (1.2 + roll() * 0.4)))
        offers[i] = { give = give, n = n, items = ZS.Loot.roll(give, n), want = want, m = m }
    end
    return offers
end

-- arrival ------------------------------------------------------------------------------------

function Visitors.maybeStart(settlement)
    local perHour = Visitors.frequency[level()]
    if perHour == nil or settlement.visit ~= nil then return false end
    if ZS.hours() < (tonumber(settlement.nextVisitHours) or 0) then return false end
    if settlement.raid ~= nil and settlement.raid.stage == "active" then return false end
    local owner = Spawner.ownerNear(settlement, Visitors.settings.reach)
    if owner == nil then return false end
    local p = perHour * (0.6 + Fame.value(settlement) / 60)
    if roll() >= p then return false end
    local kind = Visitors.pickKind(settlement)
    if kind == nil then return false end
    return Visitors.start(settlement, kind, owner)
end

function Visitors.start(settlement, kind, owner)
    local now = ZS.hours()
    local sid = settlement.sid
    local angle = Spawner.bearing(settlement, sid .. ":" .. kind .. ":" .. tostring(now))
    local gate = Spawner.gate(settlement, angle, Visitors.settings.gateMargin)
    if gate == nil then return false end
    local factionId = Spawner.faction("friendly", gate)
    local count = (kind == "refugee" and roll() < 0.2) and 2 or 1
    local ids = Spawner.profiles(count, factionId, true)
    if ids == nil then
        settlement.nextVisitHours = now + 6
        return false
    end
    local visit = { id = Ledger.nextId("v"), kind = kind, state = "spawning", startedHours = now,
        angle = angle, gate = gate, uids = {} }
    if kind == "trader" then visit.offers = Visitors.offers() end
    if kind == "spy" then visit.raidFaction = Spawner.faction("hostile", gate) end
    settlement.visit = visit
    Visitors.metrics.visits = Visitors.metrics.visits + 1
    local visitId = visit.id
    Spawner.group(owner, {
        requestId = "zs:visit:" .. sid .. ":" .. visitId,
        mode = "guard", stance = "guard", profile = "patrol",
        profileIds = ids, factionId = factionId, count = #ids,
        x = gate.x, y = gate.y, z = 0, distance = Visitors.settings.approachDistance, separation = 2, radius = 8,
        playerStance = "friendly", atomicGroup = true, playerKeepOut = 20,
    }, function(uids) Visitors.onSpawned(sid, visitId, uids) end)
    return true
end

function Visitors.onSpawned(sid, visitId, uids)
    local settlement = Ledger.settlement(sid)
    local visit = settlement and settlement.visit
    if visit == nil or visit.id ~= visitId then
        -- the visit was called off meanwhile: let them go
        for _, uid in ipairs(uids or {}) do Spawner.release(uid, settlement, 0) end
        return
    end
    if uids == nil then
        settlement.visit = nil
        settlement.nextVisitHours = ZS.hours() + 6
        return
    end
    visit.state = "coming"
    visit.uids = uids
    for index, uid in ipairs(uids) do
        data().visitors[uid] = { uid = uid, sid = sid, kind = visit.kind, visitId = visitId,
            name = Members.nameOf(uid), hurt = visit.kind == "wounded" or nil,
            offers = index == 1 and visit.offers or nil }
        Ledger.touchVisitor(uid)
    end
end

function Visitors.forget(uid)
    uid = tostring(uid)
    if data().visitors[uid] == nil then return end
    data().visitors[uid] = nil
    Ledger.touchVisitor(uid)
end

local function remaining(visit)
    local result = {}
    for _, uid in ipairs(visit.uids or {}) do
        local visitor = data().visitors[uid]
        if visitor ~= nil and visitor.visitId == visit.id then result[#result + 1] = visitor end
    end
    return result
end

-- the visit is over (the guests left or joined); a pursuit may still be coming
function Visitors.close(settlement, visit)
    for _, visitor in ipairs(remaining(visit)) do Visitors.forget(visitor.uid) end
    visit.state = "done"
    local pursuit = visit.pursuit
    if pursuit ~= nil and pursuit.state ~= "over" then return end
    settlement.visit = nil
    local s = Visitors.settings
    settlement.nextVisitHours = ZS.hours() + s.cooldownMin + roll() * (s.cooldownMax - s.cooldownMin)
end

-- the guests go their way
function Visitors.leave(settlement, visit, reason)
    for _, visitor in ipairs(remaining(visit)) do
        local shell = ZS.shellFor(visitor.uid)
        if shell ~= nil then Sync.say(shell, reason == "sent_away" and "visit_sent_away" or "visit_leave") end
        Spawner.release(visitor.uid, settlement, visit.angle)
        Visitors.forget(visitor.uid)
    end
    if visit.kind == "wounded" and visit.pursuit == nil and roll() < 0.5 then
        Ledger.journal(settlement.sid, "j_pursuers_passed", {})
    end
    Visitors.close(settlement, visit)
end

function Visitors.greet(settlement, visit, visitor, shell)
    visitor.arrived = true
    Visitors.metrics.arrived = Visitors.metrics.arrived + 1
    if visit.state ~= "waiting" then
        visit.state = "waiting"
        visit.arrivedHours = ZS.hours()
        visit.untilHours = ZS.hours() + (visit.kind == "trader" and Visitors.settings.traderWaitHours
            or Visitors.settings.waitHours)
        local key = visit.kind == "spy" and "refugee" or visit.kind
        Ledger.journal(settlement.sid, "j_visit_" .. key, { name = visitor.name,
            dir = Spawner.compass(visit.angle) })
        if shell ~= nil then
            local line = visit.kind == "spy" and (roll() < 0.35 and "visit_spy" or "visit_refugee") or "visit_" .. visit.kind
            Sync.say(shell, line)
        end
        -- guests bring word of places (ZS_Stories)
        if ZS.Stories ~= nil then ZS.Stories.onGuest(settlement, visit.kind, visitor.name) end
    end
    Ledger.touchVisitor(visitor.uid)
end

-- recruitment hooks ---------------------------------------------------------------------------

-- someone at the gate was taken in (called by ZS_Recruitment.finalize)
function Visitors.onRecruited(member)
    local visitor = Visitors.visitorOf(member.uid)
    if visitor == nil then return end
    local settlement = Ledger.settlement(visitor.sid)
    local visit = settlement and settlement.visit
    Visitors.forget(member.uid)
    Visitors.metrics.recruited = Visitors.metrics.recruited + 1
    if visitor.kind == "kin" then
        -- a settler's relative found out there (ZS_Requests)
        if ZS.Requests ~= nil then ZS.Requests.onKinJoined(member, visitor) end
        return
    end
    if visitor.kind == "saved" then
        -- a survivor from out there (ZS_Stories)
        if ZS.Stories ~= nil then ZS.Stories.onSavedJoined(member, visitor) end
        return
    end
    Fame.add(member.sid, "guest_taken_in")
    if visitor.kind == "spy" then
        member.motive = "spy"
        member.raidFaction = visit and visit.raidFaction or nil
    end
    if visit == nil or visit.id ~= visitor.visitId then return end
    if visitor.kind == "wounded" then
        local s = Visitors.settings
        visit.pursuit = { state = "pending", name = member.name,
            atHours = ZS.hours() + s.pursuitMin + roll() * (s.pursuitMax - s.pursuitMin) }
    end
    if #remaining(visit) == 0 then Visitors.close(settlement, visit) end
end

-- the owner sends the guests off
function Visitors.sendAway(player, uid)
    local visitor = Visitors.visitorOf(uid)
    if visitor == nil then return false, "unavailable" end
    local settlement = Ledger.settlement(visitor.sid)
    if settlement == nil or not Ledger.isOwner(settlement, player) then return false, "not_owner" end
    local visit = settlement.visit
    if visit == nil or visit.id ~= visitor.visitId then
        Visitors.forget(uid)
        return true, "sent_away"
    end
    if visit.kind == "refugee" or visit.kind == "wounded" or visit.kind == "spy" then
        -- the kind-hearted do not like it
        Memories.addAll(settlement.sid, "turned_away", nil, nil, function(member)
            return (tonumber((member.traits or {}).morality) or 50) >= 60
        end)
    end
    Visitors.leave(settlement, visit, "sent_away")
    return true, "sent_away"
end

-- trading -------------------------------------------------------------------------------------

local function inventoryItems(player)
    local result = {}
    pcall(function()
        local items = player:getInventory():getItems()
        for i = 0, items:size() - 1 do
            local item = items:get(i)
            local equipped = false
            pcall(function() equipped = item:isEquipped() == true or item:isFavorite() == true end)
            if not equipped then result[#result + 1] = item end
        end
    end)
    return result
end

function Visitors.kindOf(item)
    if type(Visitors.adapters.kindOf) == "function" then return Visitors.adapters.kindOf(item) end
    return ZS.Loot.kindOf(ZS.call(item, "getFullType"), ZS.call(item, "getDisplayCategory") or ZS.call(item, "getCategory"),
        ZS.call(item, "getHungChange"))
end

function Visitors.trade(player, uid, index)
    local visitor = Visitors.visitorOf(uid)
    if visitor == nil or visitor.kind ~= "trader" or not visitor.arrived then return false, "unavailable" end
    local settlement = Ledger.settlement(visitor.sid)
    if settlement == nil or not Ledger.isOwner(settlement, player) then return false, "not_owner" end
    local shell = ZS.shellFor(uid)
    local px, py = ZS.position(player)
    local sx, sy = ZS.position(shell)
    if px == nil or sx == nil or ZS.dist2(px, py, sx, sy) > ZS.tuning.interactReach ^ 2 then return false, "too_far" end
    local offer = (visitor.offers or {})[tonumber(index) or 0]
    if offer == nil or offer.done then return false, "offer_gone" end
    local payment = {}
    for _, item in ipairs(inventoryItems(player)) do
        if #payment >= offer.m then break end
        if Visitors.kindOf(item) == offer.want then payment[#payment + 1] = item end
    end
    if #payment < offer.m then
        Sync.say(shell, "trade_short", nil, { face = player })
        return false, "cant_afford"
    end
    local inventory = player:getInventory()
    for _, item in ipairs(payment) do
        pcall(function()
            local container = item:getContainer() or inventory
            container:Remove(item)
            if ZS.isMPServer() and type(sendRemoveItemFromContainer) == "function" then
                sendRemoveItemFromContainer(container, item)
            end
        end)
    end
    for _, fullType in ipairs(offer.items or {}) do
        pcall(function()
            local item = inventory:AddItem(fullType)
            if item ~= nil and ZS.isMPServer() and type(sendAddItemToContainer) == "function" then
                sendAddItemToContainer(inventory, item)
            end
        end)
    end
    offer.done = true
    Visitors.metrics.trades = Visitors.metrics.trades + 1
    Ledger.touchVisitor(uid)
    Fame.add(settlement.sid, "trade")
    Sync.say(shell, "trade_done", nil, { face = player })
    Ledger.journal(settlement.sid, "j_trade", { name = visitor.name, n = #(offer.items or {}), give = offer.give,
        m = offer.m, want = offer.want })
    return true, "traded"
end

-- pursuers of the wounded --------------------------------------------------------------------

function Visitors.pursue(settlement, visit)
    local pursuit = visit.pursuit
    local owner = Spawner.ownerNear(settlement, Visitors.settings.reach)
    local factionId = Spawner.faction("hostile", visit.gate)
    local ids = owner and Spawner.profiles(ZS.randInt(2, 4), factionId, false) or nil
    local point = Spawner.ring(settlement, visit.angle, Visitors.settings.pursuitDistance)
    if owner == nil or ids == nil or point == nil then
        pursuit.state = "over"
        Ledger.journal(settlement.sid, "j_pursuers_lost", { name = pursuit.name })
        Visitors.close(settlement, visit)
        return
    end
    pursuit.state = "spawning"
    pursuit.requestedHours = ZS.hours()
    Visitors.metrics.pursuers = Visitors.metrics.pursuers + 1
    local sid, visitId = settlement.sid, visit.id
    local gate = visit.gate
    Spawner.group(owner, {
        requestId = "zs:pursuit:" .. sid .. ":" .. visitId,
        encounterId = "raid", mode = "assault", profile = "seek_destroy",
        profileIds = ids, factionId = factionId, count = #ids,
        x = point.x, y = point.y, z = 0, distance = 0, separation = 2, radius = 16,
        objectiveX = gate.x, objectiveY = gate.y, targetUsername = ZS.username(owner),
        atomicGroup = true, supportPolicy = "disabled", hostileOverride = true, playerKeepOut = 0,
    }, function(uids)
        local current = Ledger.settlement(sid)
        local v = current and current.visit
        if v == nil or v.id ~= visitId or v.pursuit == nil then return end
        if uids == nil then
            v.pursuit.state = "over"
            Visitors.close(current, v)
            return
        end
        v.pursuit.state, v.pursuit.uids, v.pursuit.sinceHours = "up", uids, ZS.hours()
        Ledger.journal(sid, "j_pursuers", { name = v.pursuit.name, dir = Spawner.compass(v.angle) })
        if ZS.Economy ~= nil and type(ZS.Economy.noteAttack) == "function" then ZS.Economy.noteAttack(sid) end
    end)
end

function Visitors.stepPursuit(settlement, visit)
    local pursuit = visit.pursuit
    local now = ZS.hours()
    if pursuit.state == "pending" and now >= pursuit.atHours then
        Visitors.pursue(settlement, visit)
    elseif pursuit.state == "spawning" and now - (pursuit.requestedHours or now) > Visitors.settings.spawnTimeoutHours then
        pursuit.state = "over"
        Visitors.close(settlement, visit)
    elseif pursuit.state == "up" then
        if Spawner.alive(pursuit.uids) == 0 then
            pursuit.state = "over"
            Ledger.journal(settlement.sid, "j_pursuers_beaten", { name = pursuit.name })
            if ZS.Infection ~= nil then ZS.Infection.exposeDefenders(settlement.sid, "pursuers") end
            Fame.add(settlement.sid, "attackers_beaten")
            Memories.addAll(settlement.sid, "raid_repelled", { v = 4 })
            Visitors.close(settlement, visit)
        elseif now - (pursuit.sinceHours or now) > Visitors.settings.pursuitTimeoutHours then
            pursuit.state = "over"
            Visitors.close(settlement, visit)
        end
    end
end

-- ticks ---------------------------------------------------------------------------------------

function Visitors.step(settlement)
    local visit = settlement.visit
    if visit == nil then return end
    local now = ZS.hours()
    if visit.state == "spawning" then
        if now - visit.startedHours > Visitors.settings.spawnTimeoutHours then
            settlement.visit = nil
            settlement.nextVisitHours = now + 6
        end
        return
    end
    if visit.state == "coming" or visit.state == "waiting" then
        local registry = ProjectALife and ProjectALife.ActorRegistry
        for _, visitor in ipairs(remaining(visit)) do
            local record = registry and registry.peek(visitor.uid)
            if record == nil or record.lifecycle == "dead" then
                Visitors.forget(visitor.uid)
            elseif not visitor.arrived then
                local shell = ZS.shellFor(visitor.uid)
                local x, y = ZS.position(shell)
                if x == nil and record.worldPosition ~= nil then x, y = record.worldPosition.x, record.worldPosition.y end
                if string.find(tostring(visitor.name), "#", 1, true) and shell ~= nil then
                    visitor.name = Members.nameOf(visitor.uid, shell, record)
                end
                local r = Visitors.settings.arriveRadius
                if x ~= nil and ZS.dist2(x, y, visit.gate.x, visit.gate.y) <= r * r then
                    Visitors.greet(settlement, visit, visitor, shell)
                end
            end
        end
        if #remaining(visit) == 0 then
            Visitors.close(settlement, visit)
        elseif visit.state == "coming" and now - visit.startedHours > Visitors.settings.comeTimeoutHours then
            Visitors.leave(settlement, visit, "timeout")
        elseif visit.state == "waiting" and now >= (visit.untilHours or now) then
            Visitors.leave(settlement, visit, "timeout")
        end
    end
    if settlement.visit == visit and visit.pursuit ~= nil and visit.pursuit.state ~= "over" then
        Visitors.stepPursuit(settlement, visit)
    end
end

function Visitors.hourly()
    if level() <= 1 or not ZS.enabled() then return end
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil and not (settlement.economy and settlement.economy.frozen) then
            local ok, err = pcall(Visitors.maybeStart, settlement)
            if not ok then ZS.log("visitors", sid, err) end
        end
    end
end

function Visitors.tick(force)
    local now = ZS.nowMs()
    if not force and now - Visitors.lastTickMs < 3000 then return end
    Visitors.lastTickMs = now
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil and settlement.visit ~= nil then
            local ok, err = pcall(Visitors.step, settlement)
            if not ok then ZS.log("visit step", sid, err) end
        end
    end
end

return Visitors
