-- Settlers and each other. How much two people like each other grows out of their
-- characters and the time they spend together (the same work, a fight survived
-- side by side), and turns into friendship, love or a feud.
--
--   friends / couple / family   lift each other's spirits, grieve hard when one dies,
--                               and may leave together (a partner rarely stays behind)
--   rivals                      quarrel (journal), now and then it comes to blows, and
--                               one of them may put it to the owners: "either they go
--                               or I do" (24 hours). Owners can try to make peace.
--
--   settlement.bonds["uidA|uidB"] = { v = -100..100, kind = nil|friends|couple|family|rivals,
--       since, quarrelHours, mediatedDay }
--   settlement.ultimatum = { from, against, fromName, againstName, untilHours }

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Memories"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Members = ZS.Members
local Memories = ZS.Memories
local Bonds = ZS.Bonds or { adapters = {}, depth = 0,
    metrics = { quarrels = 0, fights = 0, ultimatums = 0, mediated = 0, followed = 0 } }
ZS.Bonds = Bonds

Bonds.settings = {
    friends = 35, friendsDrop = 25,
    couple = 60, coupleDrop = 20,
    rivals = -30, rivalsDrop = -15,
    driftPerHour = 0.015,     -- how fast time together pulls a bond toward what their characters make of it
    workBonus = 15,           -- working the same job
    quarrelGapHours = 6,
    ultimatumAt = -55, ultimatumHours = 24, ultimatumCooldownHours = 72, ultimatumChance = 0.06,
}

local function roll()
    if type(Bonds.adapters.roll) == "function" then return Bonds.adapters.roll() end
    return ZS.chance()
end

local function trait(member, name)
    return tonumber((member.traits or {})[name]) or 50
end

local function addLoyalty(member, delta)
    member.loyalty = ZS.clamp((tonumber(member.loyalty) or 50) + delta, 0, 100)
end

local function say(member, key, vars)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, key, vars) end
end

function Bonds.enabled() return ZS.get("Relationships") ~= false end

function Bonds.key(a, b)
    a, b = tostring(a), tostring(b)
    if a < b then return a .. "|" .. b end
    return b .. "|" .. a
end

local function split(key)
    return string.match(key, "^(.-)|(.*)$")
end

function Bonds.close(kind) return kind == "friends" or kind == "couple" or kind == "family" end

-- at home and not out on a run
function Bonds.present(member)
    if member.status ~= "active" then return false end
    local run = member.run
    return not (run ~= nil and (run.state == "outbound" or run.state == "offline" or run.state == "missing"))
end

-- What two characters make of each other (-50..50): the sociable warm up, people
-- with different values do not, two hotheads clash, and some of it is just chemistry.
function Bonds.affinity(a, b)
    local s = 10 + (trait(a, "sociability") + trait(b, "sociability") - 100) / 5
        - math.abs(trait(a, "morality") - trait(b, "morality")) / 3
        - math.max(0, trait(a, "volatility") + trait(b, "volatility") - 100) / 3
        - math.abs(trait(a, "diligence") - trait(b, "diligence")) / 6
        + (ZS.hash("zs-bond:" .. Bonds.key(a.uid, b.uid)) % 21) - 10
    return ZS.clamp(s, -50, 50)
end

-- love needs a spark nobody controls, and two people open to it
function Bonds.spark(a, b)
    if type(Bonds.adapters.spark) == "function" then return Bonds.adapters.spark(a, b) end
    if trait(a, "sociability") < 40 or trait(b, "sociability") < 40 then return false end
    return ZS.hash("zs-spark:" .. Bonds.key(a.uid, b.uid)) % 100 < 35
end

local WORK = { guard = "watch", patrol = "watch", watch = "watch", farmer = "farm", scavenger = "runs",
    medic = "care", cook = "kitchen", builder = "build", cleaner = "build", radio = "radio" }

function Bonds.sameWork(a, b)
    local wa, wb = WORK[a.role or ""], WORK[b.role or ""]
    return wa ~= nil and wa == wb
end

function Bonds.get(settlement, a, b, create)
    settlement.bonds = settlement.bonds or {}
    local key = Bonds.key(a.uid, b.uid)
    local bond = settlement.bonds[key]
    if bond == nil and create then
        -- a first impression
        bond = { v = ZS.round(Bonds.affinity(a, b) * 0.3), since = ZS.hours() }
        settlement.bonds[key] = bond
    end
    return bond
end

-- { { other = member, bond = bond }, ... } for everyone the member has a bond with
function Bonds.of(member)
    local result = {}
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil or settlement.bonds == nil then return result end
    for _, other in ipairs(Ledger.membersOf(member.sid)) do
        if other.uid ~= member.uid then
            local bond = settlement.bonds[Bonds.key(member.uid, other.uid)]
            if bond ~= nil then result[#result + 1] = { other = other, bond = bond } end
        end
    end
    return result
end

function Bonds.kindOf(a, b)
    local settlement = Ledger.settlement(a.sid)
    local bond = settlement and settlement.bonds and settlement.bonds[Bonds.key(a.uid, b.uid)]
    return bond and bond.kind or nil
end

-- uids this member is feuding with (public view: the owners may try to make peace)
function Bonds.rivalsOf(member)
    local result = {}
    for _, row in ipairs(Bonds.of(member)) do
        if row.bond.kind == "rivals" then result[#result + 1] = row.other.uid end
    end
    table.sort(result)
    return #result > 0 and result or nil
end

local ORDER = { couple = 1, family = 2, friends = 3, warm = 4, tense = 5, rivals = 6 }

-- for the panel: who they are close to / at odds with
function Bonds.list(member)
    local rows = {}
    for _, row in ipairs(Bonds.of(member)) do
        local kind = row.bond.kind
        if kind == nil then
            if row.bond.v >= 15 then kind = "warm" elseif row.bond.v <= -15 then kind = "tense" end
        end
        if kind ~= nil then rows[#rows + 1] = { uid = row.other.uid, name = row.other.name, kind = kind } end
    end
    table.sort(rows, function(a, b)
        if ORDER[a.kind] ~= ORDER[b.kind] then return ORDER[a.kind] < ORDER[b.kind] end
        return tostring(a.name) < tostring(b.name)
    end)
    return rows
end

local function inCouple(member, except)
    for _, row in ipairs(Bonds.of(member)) do
        if row.bond.kind == "couple" and row.other.uid ~= except then return true end
    end
    return false
end

-- friends -> couple -> ... with a little hysteresis so a bond does not flicker
function Bonds.classify(settlement, a, b, bond)
    local s = Bonds.settings
    local before = bond.kind
    local kind = before
    if before == "family" then
        -- blood stays blood
    elseif before == "couple" then
        if bond.v < s.coupleDrop then kind = bond.v <= s.rivals and "rivals" or nil end
    elseif before == "friends" then
        if bond.v >= s.couple and Bonds.spark(a, b) and not inCouple(a, b.uid) and not inCouple(b, a.uid) then
            kind = "couple"
        elseif bond.v < s.friendsDrop then
            kind = nil
        end
    elseif before == "rivals" then
        if bond.v > s.rivalsDrop then kind = nil end
    else
        if bond.v >= s.friends then kind = "friends" elseif bond.v <= s.rivals then kind = "rivals" end
    end
    if kind == before then return false end
    bond.kind = kind
    bond.since = ZS.hours()
    local vars = { a = a.name, b = b.name }
    if kind == "friends" then
        Ledger.journal(settlement.sid, "j_bond_friends", vars)
        Memories.add(a, "new_friend", { name = b.name })
        Memories.add(b, "new_friend", { name = a.name })
    elseif kind == "couple" then
        Ledger.journal(settlement.sid, "j_bond_couple", vars)
        Memories.add(a, "new_love", { name = b.name })
        Memories.add(b, "new_love", { name = a.name })
    elseif kind == "rivals" then
        Ledger.journal(settlement.sid, "j_bond_rivals", vars)
    elseif before == "couple" then
        Ledger.journal(settlement.sid, "j_bond_breakup", vars)
    elseif before == "rivals" then
        Ledger.journal(settlement.sid, "j_bond_reconciled", vars)
    end
    -- friends drifting apart happens quietly
    Ledger.touchMember(a.uid)
    Ledger.touchMember(b.uid)
    return true
end

function Bonds.change(settlement, a, b, delta)
    local bond = Bonds.get(settlement, a, b, true)
    bond.v = ZS.clamp(bond.v + delta, -100, 100)
    Bonds.classify(settlement, a, b, bond)
    return bond
end

-- blood relatives (a rescued sister, ZS_Requests)
function Bonds.family(settlement, a, b)
    local bond = Bonds.get(settlement, a, b, true)
    bond.v = math.max(bond.v, 80)
    bond.kind = "family"
    bond.since = ZS.hours()
    Ledger.touchMember(a.uid)
    Ledger.touchMember(b.uid)
end

-- something they went through together (a raid held off): everyone at home grows closer
function Bonds.together(sid, amount)
    if not Bonds.enabled() then return end
    local settlement = Ledger.settlement(sid)
    if settlement == nil then return end
    local here = {}
    for _, member in ipairs(Ledger.membersOf(sid)) do
        if Bonds.present(member) then here[#here + 1] = member end
    end
    for i = 1, #here do
        for j = i + 1, #here do Bonds.change(settlement, here[i], here[j], amount) end
    end
end

-- How the people around them change their need for company (ZS_Economy).
function Bonds.socialShift(member)
    if not Bonds.enabled() then return 0 end
    local shift = 0
    for _, row in ipairs(Bonds.of(member)) do
        if Bonds.present(row.other) then
            local kind = row.bond.kind
            if kind == "couple" or kind == "family" then shift = shift + 12
            elseif kind == "friends" then shift = shift + 8
            elseif kind == "rivals" then shift = shift - 8 end
        end
    end
    return ZS.clamp(shift, -20, 25)
end

-- quarrels and fights -----------------------------------------------------------------------

function Bonds.friction(settlement, a, b, bond)
    local now = ZS.hours()
    if now - (tonumber(bond.quarrelHours) or -1000) < Bonds.settings.quarrelGapHours then return false end
    local va, vb = trait(a, "volatility"), trait(b, "volatility")
    local p = 0.03 * (0.5 + (va + vb) / 200) * ZS.clamp(-bond.v / 50, 0.5, 2)
    if roll() >= p then return false end
    bond.quarrelHours = now
    bond.v = ZS.clamp(bond.v - 2, -100, 100)
    Bonds.metrics.quarrels = Bonds.metrics.quarrels + 1
    local hothead, other = a, b
    if vb > va then hothead, other = b, a end
    if math.max(va, vb) >= 65 and roll() < 0.3 then
        -- it comes to blows
        Bonds.metrics.fights = Bonds.metrics.fights + 1
        Ledger.journal(settlement.sid, "j_fight", { a = hothead.name, b = other.name })
        Memories.add(other, "beaten", { name = hothead.name })
        if type(other.shellState) == "table" and tonumber(other.shellState.health) then
            other.shellState.health = other.shellState.health * 0.85
        end
        addLoyalty(hothead, -3)
        say(hothead, "fight")
    else
        Ledger.journal(settlement.sid, "j_quarrel", { a = a.name, b = b.name })
        say(hothead, "quarrel")
    end
    Memories.add(a, "quarrel", { name = b.name })
    Memories.add(b, "quarrel", { name = a.name })
    return true
end

-- "either they go or I do" -----------------------------------------------------------------

local function clearUltimatum(settlement)
    settlement.ultimatum = nil
    Ledger.touchTerritory(settlement.sid)
end

function Bonds.ultimatumHour(settlement)
    local s = Bonds.settings
    local now = ZS.hours()
    local current = settlement.ultimatum
    if current ~= nil then
        local from, against = Ledger.member(current.from), Ledger.member(current.against)
        if from == nil or from.sid ~= settlement.sid then
            clearUltimatum(settlement)
        elseif against == nil or against.sid ~= settlement.sid then
            -- got their way
            Memories.add(from, "ultimatum_won", { name = current.againstName })
            Ledger.journal(settlement.sid, "j_ultimatum_met", { name = from.name, other = current.againstName })
            clearUltimatum(settlement)
        elseif now >= (tonumber(current.untilHours) or now) then
            clearUltimatum(settlement)
            Ledger.journal(settlement.sid, "j_ultimatum_left", { name = from.name, other = against.name })
            say(from, "leave")
            Members.leave(from, "left", nil)
        end
        return
    end
    if now < (tonumber(settlement.nextUltimatumHours) or 0) then return end
    -- the worst feud in the house
    local worst, worstV
    for key, bond in pairs(settlement.bonds or {}) do
        if bond.kind == "rivals" and bond.v <= s.ultimatumAt and (worstV == nil or bond.v < worstV) then
            local ua, ub = split(key)
            local a, b = Ledger.member(ua), Ledger.member(ub)
            if a ~= nil and b ~= nil and Bonds.present(a) and Bonds.present(b) then
                worst, worstV = { a = a, b = b }, bond.v
            end
        end
    end
    if worst == nil then return end
    local from, against = worst.a, worst.b
    if trait(against, "volatility") > trait(from, "volatility") then from, against = against, from end
    if trait(from, "volatility") < 50 and (tonumber(from.morale) or 60) >= 40 then return end
    if roll() >= s.ultimatumChance then return end
    Bonds.metrics.ultimatums = Bonds.metrics.ultimatums + 1
    settlement.ultimatum = { from = from.uid, against = against.uid, fromName = from.name, againstName = against.name,
        untilHours = now + s.ultimatumHours }
    settlement.nextUltimatumHours = now + s.ultimatumHours + s.ultimatumCooldownHours
    Ledger.journal(settlement.sid, "j_ultimatum", { name = from.name, other = against.name })
    say(from, "ultimatum", { other = against.name })
    Ledger.touchTerritory(settlement.sid)
end

-- an owner tries to make peace between two settlers (once a day per pair)
function Bonds.mediate(player, uid, otherUid)
    if not Bonds.enabled() then return false, "unavailable" end
    local a, b = Ledger.member(uid), Ledger.member(otherUid)
    if a == nil or b == nil or a.sid ~= b.sid or a.uid == b.uid then return false, "unavailable" end
    local settlement = Ledger.settlement(a.sid)
    if not Ledger.isOwner(settlement, player) then return false, "not_owner" end
    local shell = ZS.shellFor(a.uid)
    local px, py = ZS.position(player)
    local sx, sy = ZS.position(shell)
    if px == nil or sx == nil or ZS.dist2(px, py, sx, sy) > ZS.tuning.interactReach ^ 2 then return false, "too_far" end
    local bond = Bonds.get(settlement, a, b, true)
    if bond.mediatedDay == ZS.day() then return false, "mediated_today" end
    bond.mediatedDay = ZS.day()
    local key = ZS.ownerKey(player)
    local regard = ((a.regard or {})[key] or 0) + ((b.regard or {})[key] or 0)
    local p = 0.35 + regard / 200 + ((tonumber(a.loyalty) or 50) + (tonumber(b.loyalty) or 50) - 100) / 400
        - (trait(a, "volatility") + trait(b, "volatility") - 100) / 400
    p = ZS.clamp(p, 0.1, 0.85)
    local vars = { a = a.name, b = b.name }
    if roll() < p then
        Bonds.metrics.mediated = Bonds.metrics.mediated + 1
        bond.v = ZS.clamp(math.max(bond.v + 25, Bonds.settings.rivalsDrop + 1), -100, 100)
        Bonds.classify(settlement, a, b, bond)
        Memories.add(a, "made_peace", { name = b.name })
        Memories.add(b, "made_peace", { name = a.name })
        Ledger.journal(settlement.sid, "j_mediated", vars)
        local u = settlement.ultimatum
        if u ~= nil and Bonds.key(u.from, u.against) == Bonds.key(a.uid, b.uid) then clearUltimatum(settlement) end
        if shell ~= nil then ZS.Sync.say(shell, "made_peace", { other = b.name }, { face = player }) end
        return true, "mediated", vars
    end
    bond.v = ZS.clamp(bond.v - 3, -100, 100)
    Ledger.journal(settlement.sid, "j_mediate_failed", vars)
    if shell ~= nil then ZS.Sync.say(shell, "mediate_failed", { other = b.name }, { face = player }) end
    return true, "mediate_failed", vars
end

-- someone is gone -------------------------------------------------------------------------------

-- called by Members.leave after the member left the ledger
function Bonds.onGone(member, status)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil or settlement.bonds == nil then return end
    local ties = {}
    for _, key in ipairs(ZS.keys(settlement.bonds)) do
        local a, b = split(key)
        local otherUid = (a == member.uid and b) or (b == member.uid and a) or nil
        if otherUid ~= nil then
            local bond = settlement.bonds[key]
            settlement.bonds[key] = nil
            local other = Ledger.member(otherUid)
            if other ~= nil and bond.kind ~= nil then ties[#ties + 1] = { other = other, kind = bond.kind } end
        end
    end
    for _, other in ipairs(Ledger.membersOf(member.sid)) do Ledger.touchMember(other.uid) end
    if not Bonds.enabled() then return end
    local dead = status == "dead" or status == "lost"
    local walking = status == "left" or status == "dismissed"
    Bonds.depth = Bonds.depth + 1
    for _, tie in ipairs(ties) do
        local other = Ledger.member(tie.other.uid)
        if other ~= nil then
            if dead then
                if tie.kind == "couple" or tie.kind == "family" then
                    Memories.add(other, "partner_died", { name = member.name })
                    addLoyalty(other, -5)
                elseif tie.kind == "friends" then
                    Memories.add(other, "friend_died", { name = member.name })
                end
            elseif Bonds.close(tie.kind) then
                local follow = 0
                -- only the first one walking out pulls others along (no chains)
                if walking and Bonds.depth == 1 then
                    local loyalty = tonumber(other.loyalty) or 50
                    if tie.kind == "couple" then follow = loyalty < 80 and 0.75 or 0.25
                    elseif tie.kind == "family" then follow = 0.6
                    elseif loyalty < 45 then follow = 0.2 end
                end
                if follow > 0 and roll() < follow then
                    Bonds.metrics.followed = Bonds.metrics.followed + 1
                    Ledger.journal(member.sid, "j_left_with", { name = other.name, other = member.name })
                    say(other, "leave_with", { other = member.name })
                    Members.leave(other, "left", nil)
                else
                    Memories.add(other, "friend_left", { name = member.name })
                end
            end
        end
    end
    Bonds.depth = Bonds.depth - 1
end

-- hourly ----------------------------------------------------------------------------------------

function Bonds.settlementHour(settlement)
    if not Bonds.enabled() then return end
    if settlement.economy ~= nil and settlement.economy.frozen then return end
    local here = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if Bonds.present(member) then here[#here + 1] = member end
    end
    local s = Bonds.settings
    for i = 1, #here do
        for j = i + 1, #here do
            local a, b = here[i], here[j]
            if Ledger.member(a.uid) ~= nil and Ledger.member(b.uid) ~= nil then
                local bond = Bonds.get(settlement, a, b, true)
                local target = Bonds.affinity(a, b)
                if Bonds.sameWork(a, b) then target = target + s.workBonus end
                bond.v = ZS.clamp(bond.v + (target - bond.v) * s.driftPerHour, -100, 100)
                Bonds.classify(settlement, a, b, bond)
                if bond.kind == "rivals" then Bonds.friction(settlement, a, b, bond) end
            end
        end
    end
    Bonds.ultimatumHour(settlement)
end

function Bonds.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Bonds.settlementHour, settlement)
            if not ok then ZS.log("bonds", sid, err) end
        end
    end
end

return Bonds
