-- Traitors 2.0: misleading clues, two schemers in it together, the inside man on
-- raid night, and a cornered traitor's bargain. Builds on ZS_Loyalty (evidence,
-- the scheme, confrontation).
--
-- misleading clues (FalseHints): an honest settler up at night is seen near the
--   storage (clue.misread); a schemer frames someone else - a rival, or the guard
--   in their way - more eagerly once they are under suspicion themselves
--   (clue.framer). Confronting the wrongly accused points at the framer.
-- collusion (TraitorCollusion): two schemers find each other (plan.partner): one
--   plan for both and faster, the other vouches when a witness talks (an alibi in
--   the journal, the clue counts less), they whisper by the fire (a clue on both),
--   and when one strikes the other goes too. A confession names the partner.
-- inside man (RaidInsiders): while a raid is coming a schemer may sell the base
--   out (raid.insider, never public). At night they try the doors (clues). When the
--   raid starts they unlock and open the doors on the raiders' side, then turn on
--   the owner or rob the storage in the chaos; when nobody is home they weaken the
--   defence and leave with the raiders. One who confesses gives the raid away.
-- the bargain (TraitorDeals): a confronted schemer who does not confess may offer
--   where their crew hides (a gang den rumor; a liar names an empty place) for
--   their freedom (member.deal). An inside man gives the raid away too. Refused,
--   or no answer within the hour: they run or fight.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Spawner"
require "ZondreSettlement/ZS_Loyalty"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members
local Memories = ZS.Memories
local Spawner = ZS.Spawner
local Loyalty = ZS.Loyalty
local Plots = ZS.Plots or { adapters = {},
    metrics = { misread = 0, framed = 0, pacts = 0, joint = 0, insiders = 0, doors = 0, deals = 0, dealsKept = 0 } }
ZS.Plots = Plots

Plots.settings = {
    misreadPerHour = 0.012,     -- per settlement: an honest settler looks guilty
    framePerHour = 0.03,        -- per schemer, scaled by dishonesty
    frameMinProgress = 20,
    pactPerHour = 0.08,         -- two free schemers find each other
    pactPush = 1.4,
    whisperPerHour = 0.03,
    alibiChance = 0.5,
    insiderPerHour = 0.25,      -- while a raid is coming
    doorHintPerHour = 0.15,     -- the inside man trying the doors at night
    doorsOpened = 2,
    insiderDefense = 3,         -- what an inside man takes off a far fight
    insiderLoss = 2,            -- extra items gone when the raid is lost
    dealChance = 0.6,           -- a cornered schemer bargains rather than runs
    dealHours = 1,
}

local function roll()
    if type(Plots.adapters.roll) == "function" then return Plots.adapters.roll() end
    return ZS.chance()
end

local bad = Loyalty.bad

local function trait(member, name)
    return tonumber((member.traits or {})[name]) or 50
end

local function say(member, key, vars, face)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, key, vars, { face = face }) end
end

-- active settlers with nothing to hide, guards first
local function honest(settlement, except)
    local result = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.status == "active" and not bad(member) and member.uid ~= except then
            result[#result + 1] = member
        end
    end
    table.sort(result, function(a, b)
        local ga = ZS.Roles.onDuty(a.role, true) and 1 or 0
        local gb = ZS.Roles.onDuty(b.role, true) and 1 or 0
        if ga ~= gb then return ga > gb end
        return a.uid < b.uid
    end)
    return result
end
Plots.honest = honest

-- schemers who are past their probation and still at it
local function schemers(settlement)
    local result = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local plan = member.plan
        if member.status == "active" and (member.motive == "thief" or member.motive == "infiltrator")
                and plan ~= nil and plan.phase == "scheming" then
            result[#result + 1] = member
        end
    end
    table.sort(result, function(a, b) return a.uid < b.uid end)
    return result
end
Plots.schemers = schemers

-- misleading clues -----------------------------------------------------------------------------

function Plots.falseHintsOn() return ZS.get("FalseHints") ~= false end

-- somebody innocent was up at night, asked one question too many
function Plots.misread(settlement)
    if not Plots.falseHintsOn() or roll() >= Plots.settings.misreadPerHour then return nil end
    local people = honest(settlement)
    if #people < 2 then return nil end
    local subject = people[ZS.randInt(1, #people)]
    local witness
    for _, other in ipairs(people) do
        if other.uid ~= subject.uid then witness = other break end
    end
    local key = (ZS.isNight() and #(settlement.storage or {}) > 0) and "j_hint_seen" or "j_hint_guards"
    Loyalty.clue(subject, key, { witness = witness.name }, { misread = true })
    Plots.metrics.misread = Plots.metrics.misread + 1
    return subject
end

-- a schemer points the finger: a rival first, else whoever guards the place
function Plots.frameTarget(member, settlement)
    local people = honest(settlement, member.uid)
    if #people == 0 then return nil end
    if ZS.Bonds ~= nil then
        for _, uid in ipairs(ZS.Bonds.rivalsOf(member) or {}) do
            for _, other in ipairs(people) do
                if other.uid == uid then return other end
            end
        end
    end
    return people[1]
end

function Plots.frame(member, settlement)
    if not Plots.falseHintsOn() then return nil end
    local plan = member.plan
    if (tonumber(plan.progress) or 0) < Plots.settings.frameMinProgress then return nil end
    local honesty = trait(member, "honesty")
    local p = Plots.settings.framePerHour * (1 - honesty / 100)
    -- under suspicion: time to give them someone else to look at
    if Loyalty.evidence(member) > 0 then p = p * 2 end
    if roll() >= p then return nil end
    local target = Plots.frameTarget(member, settlement)
    if target == nil then return nil end
    Loyalty.clue(target, "j_hint_seen", { witness = member.name }, { framer = member.uid })
    Plots.metrics.framed = Plots.metrics.framed + 1
    return target
end

-- collusion ------------------------------------------------------------------------------------

function Plots.collusionOn() return ZS.get("TraitorCollusion") ~= false end

-- the partner, as long as they are still here and still at it
function Plots.partner(member)
    local plan = member and member.plan
    if plan == nil or plan.partner == nil then return nil end
    local other = Ledger.member(plan.partner)
    if other == nil or other.status ~= "active" or not bad(other) or other.sid ~= member.sid then
        plan.partner = nil
        return nil
    end
    return other
end

function Plots.pactHour(settlement)
    if not Plots.collusionOn() then return nil end
    local free = {}
    for _, member in ipairs(schemers(settlement)) do
        if Plots.partner(member) == nil then free[#free + 1] = member end
    end
    if #free < 2 or roll() >= Plots.settings.pactPerHour then return nil end
    local a, b = free[1], free[2]
    a.plan.partner, b.plan.partner = b.uid, a.uid
    Plots.metrics.pacts = Plots.metrics.pacts + 1
    ZS.debug("plots", settlement.sid, "pact", a.uid, b.uid)
    return a, b
end

-- one plan for both of them, and it moves faster
function Plots.boost(member, push)
    if Plots.partner(member) == nil then return push end
    return push * Plots.settings.pactPush
end

local function share(member)
    local partner = Plots.partner(member)
    if partner == nil then return end
    local progress = math.max(tonumber(member.plan.progress) or 0, tonumber(partner.plan.progress) or 0)
    member.plan.progress, partner.plan.progress = progress, progress
end

-- the partner vouches for them when a witness talks: the clue counts for less
function Plots.alibi(member, key, weight)
    if key ~= "j_hint_seen" and key ~= "j_hint_door" then return weight end
    local partner = bad(member) and Plots.partner(member) or nil
    if partner == nil or roll() >= Plots.settings.alibiChance then return weight end
    Ledger.journal(member.sid, "j_alibi", { name = member.name, other = partner.name })
    return math.max(1, weight - 1)
end

function Plots.whisper(member, settlement)
    local partner = Plots.partner(member)
    -- once per pair and hour
    if partner == nil or member.uid > partner.uid or roll() >= Plots.settings.whisperPerHour then return false end
    local witness = honest(settlement)[1]
    if witness == nil then return false end
    Loyalty.clue(member, "j_hint_whisper", { other = partner.name, witness = witness.name })
    Loyalty.clue(partner, "j_hint_whisper", {}, { silent = true })
    return true
end

-- one of them struck: the other does not stay behind
function Plots.onStrike(member, settlement, victimKey)
    local partner = Plots.partner(member)
    if partner == nil or partner.plan.phase ~= "scheming" then return false end
    Plots.metrics.joint = Plots.metrics.joint + 1
    if partner.motive == "infiltrator" and ZS.get("TraitorViolence") == true and victimKey ~= nil then
        return Loyalty.strike(partner, victimKey, "partner")
    end
    if Loyalty.steal(partner, settlement) then return true end
    Loyalty.flee(partner, settlement)
    return true
end

-- a confession names the other one; they may bolt
function Plots.onConfessed(member, partnerUid)
    local partner = partnerUid ~= nil and Ledger.member(partnerUid) or nil
    if partner == nil or partner.status ~= "active" or not bad(partner) then return nil end
    partner.plan = partner.plan or {}
    partner.plan.partner = nil
    partner.plan.confrontedAt = ZS.hours()
    Loyalty.clue(partner, "j_hint_named", { witness = member.name })
    if roll() < 0.5 then
        local settlement = Ledger.settlement(partner.sid)
        if settlement ~= nil then
            Ledger.journal(partner.sid, "j_partner_ran", { name = partner.name })
            Loyalty.flee(partner, settlement)
        end
    end
    return partner
end

-- the inside man ----------------------------------------------------------------------------------

function Plots.insidersOn() return ZS.get("RaidInsiders") ~= false end

function Plots.insider(settlement, raid)
    raid = raid or settlement.raid
    if raid == nil or raid.insider == nil then return nil end
    local member = Ledger.member(raid.insider)
    if member == nil or member.status ~= "active" or not bad(member) then
        raid.insider = nil
        return nil
    end
    return member
end

function Plots.insiderHour(settlement)
    local raid = settlement.raid
    if raid == nil or raid.stage == "active" or not Plots.insidersOn() then return nil end
    local insider = Plots.insider(settlement, raid)
    if insider == nil then
        local candidates = schemers(settlement)
        if #candidates == 0 or roll() >= Plots.settings.insiderPerHour then return nil end
        insider = candidates[ZS.randInt(1, #candidates)]
        raid.insider = insider.uid
        raid.informed = true
        Plots.metrics.insiders = Plots.metrics.insiders + 1
        ZS.debug("plots", settlement.sid, "insider", insider.uid, raid.id)
        return insider
    end
    -- trying the doors at night
    if ZS.isNight() and roll() < Plots.settings.doorHintPerHour then
        local witness = honest(settlement)[1]
        if witness ~= nil then
            Loyalty.clue(insider, "j_hint_door", { witness = witness.name, dir = Spawner.compass(raid.angle or 0) })
        end
    end
    return insider
end

local function isDoor(object)
    local door = false
    pcall(function()
        if instanceof(object, "IsoDoor") then
            door = true
        elseif instanceof(object, "IsoThumpable") and object:isDoor() then
            door = true
        end
    end)
    return door
end

-- every door on the ground floor of the territory
function Plots.doors(settlement)
    if type(Plots.adapters.doors) == "function" then return Plots.adapters.doors(settlement) end
    local result = {}
    local cell = getCell and getCell() or nil
    if cell == nil then return result end
    for _, rect in ipairs(settlement.rects or {}) do
        local box = T.normalize(rect)
        for x = box and box.x1 or 1, box and box.x2 or 0 do
            for y = box.y1, box.y2 do
                local square = cell:getGridSquare(x, y, 0)
                local objects = square and square:getObjects()
                if objects ~= nil then
                    for i = 0, objects:size() - 1 do
                        local object = objects:get(i)
                        if isDoor(object) then
                            local exterior = false
                            pcall(function() exterior = object:isExterior() == true end)
                            result[#result + 1] = { object = object, x = x, y = y, exterior = exterior }
                        end
                    end
                end
            end
        end
    end
    return result
end

-- unlocks and opens one door, the way A-Life's builders do
function Plots.openDoor(door)
    if type(Plots.adapters.openDoor) == "function" then return Plots.adapters.openDoor(door) end
    local barricaded = false
    pcall(function() barricaded = door:isBarricaded() == true end)
    if barricaded then return false end
    pcall(function() door:setLockedByKey(false) end)
    pcall(function() door:setIsLocked(false) end)
    local open = false
    pcall(function() open = door:IsOpen() == true end)
    if open then return false end
    local traversal = ProjectALife and ProjectALife.ObstacleTraversal
    local grouped = traversal ~= nil and type(traversal.toggleGroup) == "function" and traversal.toggleGroup(door) == true
    if not grouped then
        if type(door.ToggleDoorSilent) ~= "function" or not pcall(door.ToggleDoorSilent, door) then return false end
        if traversal ~= nil and type(traversal.settleLeaf) == "function" then pcall(traversal.settleLeaf, door) end
    end
    pcall(function() open = door:IsOpen() == true end)
    return open
end

-- the doors facing the raiders, outside ones first
function Plots.openDoors(settlement, angle)
    local gate = Spawner.gate(settlement, angle or 0, 0) or T.center(settlement.rects or {})
    if gate == nil then return 0 end
    local doors = Plots.doors(settlement)
    table.sort(doors, function(a, b)
        if a.exterior ~= b.exterior then return a.exterior == true end
        return ZS.dist2(a.x, a.y, gate.x, gate.y) < ZS.dist2(b.x, b.y, gate.x, gate.y)
    end)
    local opened = 0
    for _, row in ipairs(doors) do
        if opened >= Plots.settings.doorsOpened then break end
        if Plots.openDoor(row.object) then opened = opened + 1 end
    end
    return opened
end

-- the raid is at the gate (ZS_Raids.launch): doors open, then the inside man's move
function Plots.onRaidLaunch(settlement, raid, owner)
    local insider = Plots.insider(settlement, raid)
    if insider == nil then return nil end
    local dir = Spawner.compass(raid.angle or 0)
    local opened = Plots.openDoors(settlement, raid.angle)
    Plots.metrics.doors = Plots.metrics.doors + opened
    if opened > 0 then Ledger.journal(settlement.sid, "j_raid_doors", { dir = dir, count = opened }) end
    raid.insiderActed = insider.uid
    local victimKey = owner ~= nil and ZS.ownerKey(owner) or raid.target
    if insider.motive == "infiltrator" and ZS.get("TraitorViolence") == true and victimKey ~= nil then
        Loyalty.strike(insider, victimKey, "raid")
    elseif not Loyalty.steal(insider, settlement) then
        Loyalty.flee(insider, settlement)
    end
    return insider
end

-- the fight nobody saw (ZS_Raids.balance)
function Plots.raidDefense(settlement, raid)
    if Plots.insider(settlement, raid) == nil then return 0 end
    return -Plots.settings.insiderDefense
end

-- ...and after it they are gone with the raiders, whoever won
function Plots.afterFarRaid(settlement, raid, held)
    local insider = Plots.insider(settlement, raid)
    if insider == nil then return nil end
    if not held then
        settlement.raidLoss = (tonumber(settlement.raidLoss) or 0) + Plots.settings.insiderLoss
    end
    local sid = insider.sid
    Members.leave(insider, "fled", "j_raid_insider_left")
    Memories.addAll(sid, "betrayed", { name = insider.name })
    return insider
end

-- someone who knew gives the raid away: it is spotted and loses its edge
function Plots.exposeRaid(settlement, member)
    local raid = settlement.raid
    if raid == nil or raid.stage == "active" or raid.insider ~= member.uid then return false end
    raid.insider, raid.informed = nil, nil
    Ledger.journal(settlement.sid, "j_raid_exposed", { name = member.name, dir = Spawner.compass(raid.angle or 0) })
    if not raid.spotted and ZS.Raids ~= nil then ZS.Raids.spot(settlement, raid, member.name) end
    Ledger.touchTerritory(settlement.sid)
    return true
end

function Plots.onRedeemed(member)
    local settlement = Ledger.settlement(member.sid)
    if settlement ~= nil then Plots.exposeRaid(settlement, member) end
end

-- the bargain ----------------------------------------------------------------------------------------

function Plots.dealsOn() return ZS.get("TraitorDeals") ~= false end

function Plots.offerDeal(member, player)
    if not Plots.dealsOn() or member.motive == "spy" or roll() >= Plots.settings.dealChance then return false end
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return false end
    member.deal = { owner = ZS.ownerKey(player), untilHours = ZS.hours() + Plots.settings.dealHours }
    member.plan.phase = "bargaining"
    if member.directive ~= nil then Members.direct(member, nil) end
    Plots.metrics.deals = Plots.metrics.deals + 1
    Ledger.journal(member.sid, "j_deal_offer", { name = member.name })
    Ledger.touchMember(member.uid)
    return true
end

-- the den they name is real unless they lie; an inside man gives up the raid too
function Plots.acceptDeal(player, member)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return false, "invalid" end
    local truthful = roll() < 0.45 + trait(member, "honesty") / 200
    local rumor
    if ZS.Stories ~= nil and type(ZS.Stories.hearDen) == "function" then
        rumor = ZS.Stories.hearDen(settlement, member.name, truthful)
    end
    Plots.exposeRaid(settlement, member)
    member.deal = nil
    Plots.metrics.dealsKept = Plots.metrics.dealsKept + 1
    say(member, rumor ~= nil and "deal_kept" or "deal_kept_nothing", rumor and { town = rumor.town } or nil, player)
    local sid, uid, name = member.sid, member.uid, member.name
    Members.leave(member, "left", nil)
    Ledger.journal(sid, rumor ~= nil and "j_deal_accepted" or "j_deal_accepted_nothing", { name = name })
    -- not everyone likes a traitor walking free
    Memories.addAll(sid, "traitor_let_go", nil, uid, function(other) return trait(other, "morality") >= 55 end)
    return true, "deal_accepted", { name = name }
end

function Plots.refuseDeal(member, player)
    local owner = member.deal and member.deal.owner
    -- nobody to turn on while the owner is away
    if player == nil and ZS.get("TraitorStrikesOnlyWhileOnline") ~= false then owner = nil end
    member.deal = nil
    member.plan = member.plan or {}
    Ledger.journal(member.sid, "j_deal_refused", { name = member.name })
    local outcome = Loyalty.cornered(member, owner, player, "refused")
    Ledger.touchMember(member.uid)
    return true, outcome == "attacked" and "deal_attacked" or "deal_refused", { name = member.name }
end

function Plots.answerDeal(player, member, accept)
    if member.deal == nil then return false, "no_deal" end
    if accept then return Plots.acceptDeal(player, member) end
    return Plots.refuseDeal(member, player)
end

-- ticks ------------------------------------------------------------------------------------------------

-- ZS_Loyalty.hourMember, for every schemer past probation
function Plots.schemerHour(member, settlement)
    share(member)
    Plots.frame(member, settlement)
    Plots.whisper(member, settlement)
end

function Plots.settlementHour(settlement)
    Plots.misread(settlement)
    Plots.pactHour(settlement)
    Plots.insiderHour(settlement)
end

function Plots.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Plots.settlementHour, settlement)
            if not ok then ZS.log("plots", sid, err) end
        end
    end
end

-- nobody answered the offer: they take that as a no
function Plots.tenMinutes()
    local now = ZS.hours()
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.member(uid)
        if member ~= nil and member.deal ~= nil and now >= (tonumber(member.deal.untilHours) or now) then
            local owner = ZS.playerByKey(member.deal.owner)
            Plots.refuseDeal(member, owner)
        end
    end
end

return Plots
