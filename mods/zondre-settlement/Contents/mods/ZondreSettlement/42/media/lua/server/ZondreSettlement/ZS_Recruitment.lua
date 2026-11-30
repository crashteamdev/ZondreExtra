-- Recruitment on the server: who may be asked, what the NPC weighs (ZS_Recruit),
-- the "yes, if..." conditions, gifts, and turning a yes into a settler.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Traits"
require "ZondreSettlement/ZS_Skills"
require "ZondreSettlement/ZS_Recruit"
require "ZondreSettlement/ZS_Lines"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Memories"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Sync = ZS.Sync
local Members = ZS.Members
local R = ZS.Recruitment or { adapters = {}, metrics = { asked = 0, accepted = 0, conditional = 0, refused = 0 } }
ZS.Recruitment = R

local function registry() return ProjectALife and ProjectALife.ActorRegistry end

local function candidateKey(player, uid) return tostring(ZS.ownerKey(player)) .. "|" .. tostring(uid) end

function R.candidate(player, uid, create)
    local data = Ledger.data()
    local key = candidateKey(player, uid)
    local entry = data.candidates[key]
    if entry == nil and create then
        entry = { asks = {}, regard = 0 }
        data.candidates[key] = entry
    end
    return entry, key
end

function R.pruneCandidates()
    local data = Ledger.data()
    local now = ZS.hours()
    for key, entry in pairs(data.candidates) do
        if now - (tonumber(entry.lastAskHours) or tonumber(entry.touchedHours) or 0) > ZS.tuning.candidatePruneHours then
            data.candidates[key] = nil
        end
    end
end

-- facts about the NPC -----------------------------------------------------------------

function R.describe(record)
    local roles = ProjectALife and ProjectALife.DialogueRoles
    local who
    if roles ~= nil and type(roles.describe) == "function" then
        local ok, value = pcall(roles.describe, record, ZS.day())
        if ok then who = value end
    end
    who = who or {}
    return who.register or "civilian", who.temperament or "seasoned", who.role
end

function R.healthFraction(shell)
    local sim = ProjectALife and ProjectALife.ShellSimulation
    local fraction = 1
    pcall(function()
        local health = sim.trueHealth(shell)
        local maximum = sim.maximumFor(shell)
        if tonumber(health) and tonumber(maximum) and maximum > 0 then fraction = health / maximum end
    end)
    return ZS.clamp(fraction, 0, 1)
end

-- Hungry: nothing to eat in their pockets (food worth less than a third of a
-- meal). Without a body to look at, a seeded "rough day" stands in for it.
R.hungryBelow = 30

function R.hungry(uid, shell)
    if type(R.adapters.hungry) == "function" then return R.adapters.hungry(uid, shell) end
    if shell ~= nil and ZS.Economy ~= nil then
        local food, known = 0, false
        pcall(function()
            local items = shell:getInventory():getItems()
            known = true
            for i = 0, items:size() - 1 do food = food + ZS.Economy.foodValue(items:get(i)) end
        end)
        if known then return food < R.hungryBelow end
    end
    local day = ZS.day()
    local chance = 25 + math.min(30, day)
    return ZS.hash("zs-hunger:" .. tostring(uid) .. ":" .. day) % 100 < chance
end

function R.badWeather()
    if type(R.adapters.badWeather) == "function" then return R.adapters.badWeather() end
    local bad = false
    pcall(function()
        local climate = getClimateManager()
        if (tonumber(climate:getRainIntensity()) or 0) > 0.3 then bad = true end
        if (tonumber(climate:getTemperature()) or 10) < 0 then bad = true end
    end)
    return bad
end

function R.zombiesNear(x, y, radius)
    if type(R.adapters.zombiesNear) == "function" then return R.adapters.zombiesNear(x, y, radius) end
    local count = 0
    pcall(function()
        local list = getCell():getZombieList()
        local reach = radius * radius
        for i = 0, list:size() - 1 do
            local zombie = list:get(i)
            if zombie ~= nil and ZS.uidOfShell(zombie) == nil and not zombie:isDead() then
                if ZS.dist2(zombie:getX(), zombie:getY(), x, y) <= reach then count = count + 1 end
            end
        end
    end)
    return count
end

function R.groupMatesNear(record, radius)
    local memory = type(record.memory) == "table" and record.memory or {}
    local group = memory.groupId
    if group == nil then return 0 end
    local here = record.worldPosition or {}
    local count, reach = 0, radius * radius
    registry().each(function(other)
        local om = type(other.memory) == "table" and other.memory or {}
        if other.uid ~= record.uid and om.groupId == group and other.lifecycle ~= "dead" then
            local p = other.worldPosition or {}
            if ZS.dist2(p.x, p.y, here.x, here.y) <= reach then count = count + 1 end
        end
    end)
    return count
end

local function settlementFacts(settlement)
    local members = Ledger.membersOf(settlement.sid)
    local guards = 0
    for _, member in ipairs(members) do
        if member.status == "active" and ZS.Roles.watching(member) then guards = guards + 1 end
    end
    local economy = settlement.economy or {}
    return {
        fame = settlement.fame and tonumber(settlement.fame.value) or 0,
        beds = tonumber(settlement.beds) or 0,
        storage = #(settlement.storage or {}) > 0,
        members = #members,
        wealth = ZS.clamp(economy.wealth or (#(settlement.storage or {}) * 3), 0, 20),
        awakeGuards = guards,
    }
end

function R.inputs(player, record, shell, settlement)
    local candidate = R.candidate(player, record.uid, true)
    local register, temperament = R.describe(record)
    local seed = (record.memory and record.memory.identitySeed) or record.uid
    local traits = ZS.Traits.roll(seed, register, temperament)
    local relations = ProjectALife.Relations
    local stance = "neutral"
    local ok, value = pcall(relations.playerStance, record, player)
    if ok and value ~= nil then stance = value end
    local reputation
    pcall(function() reputation = ProjectALife.Reputation.recordedStatus(player, record) end)
    local x, y = ZS.position(shell)
    if x == nil and record.worldPosition then x, y = record.worldPosition.x, record.worldPosition.y end
    local memory = type(record.memory) == "table" and record.memory or {}
    -- a guest at the gate came to ask: whoever came along is no tie to stay
    local visitor = ZS.Visitors ~= nil and ZS.Visitors.visitorOf(record.uid) or nil
    local mates = visitor ~= nil and 0 or R.groupMatesNear(record, 40)
    local now = ZS.hours()
    local asks = 0
    for _, at in ipairs(candidate.asks or {}) do
        if now - at <= ZS.tuning.askPenaltyWindowHours then asks = asks + 1 end
    end
    local condition = candidate.condition
    local met = false
    if condition ~= nil then
        if condition.kind == "time" and now >= (tonumber(condition.untilHours) or 0) then met = true end
        if condition.met == true then met = true end
    end
    local hpFrac = shell ~= nil and R.healthFraction(shell) or 1
    if visitor ~= nil and visitor.hurt then hpFrac = math.min(hpFrac, 0.45) end
    return {
        stance = stance,
        reputation = reputation,
        regard = tonumber(candidate.regard) or 0,
        hpFrac = hpFrac,
        asking = visitor ~= nil and (visitor.kind == "refugee" or visitor.kind == "wounded" or visitor.kind == "kin"
            or visitor.kind == "saved") or nil,
        visitor = visitor and visitor.kind or nil,
        hungry = R.hungry(record.uid, shell),
        alone = mates == 0,
        groupless = memory.groupId == nil or memory.squadId == nil and memory.outpostId == nil and mates == 0,
        groupMatesNear = mates,
        isLeader = memory.groupRole == "leader" and mates > 0,
        night = ZS.isNight(),
        badWeather = R.badWeather(),
        zombiesNear = x ~= nil and R.zombiesNear(x, y, 20) or 0,
        traits = traits,
        temperament = temperament,
        register = register,
        settlement = settlementFacts(settlement),
        asksRecent = asks,
        conditionMet = met,
        noise = (ZS.hash(record.uid .. "|" .. tostring(ZS.ownerKey(player)) .. "|" .. ZS.day()) % 17) - 8,
        difficulty = ZS.getNumber("RecruitDifficulty"),
        badActorLevel = ZS.badActorLevel(),
        violence = ZS.get("TraitorViolence") == true,
        roll = ZS.chance(),
    }
end

-- eligibility --------------------------------------------------------------------------

-- returns nil when the NPC may be asked, else a line key
function R.ineligible(player, record, settlement)
    if not ZS.enabled() then return "recruit_refuse_not_now" end
    if record == nil or record.lifecycle ~= "active" then return "recruit_busy" end
    local talk = ProjectALife.Talk
    if talk ~= nil and type(talk.inCombat) == "function" and talk.inCombat(record) then return "recruit_busy" end
    if ZS.State.member(record.uid) ~= nil then
        local view = ZS.State.member(record.uid)
        if settlement ~= nil and view.sid == settlement.sid then return "recruit_already" end
        return "recruit_refuse_group"
    end
    local memory = type(record.memory) == "table" and record.memory or {}
    if type(memory.robbery) == "table" then return "recruit_busy" end
    local visitor = ZS.Visitors ~= nil and ZS.Visitors.visitorOf(record.uid) or nil
    if visitor ~= nil then
        -- guests at our gate were brought by A-Life's spawner, but they came for us
        if visitor.kind == "trader" then return "recruit_refuse_trader" end
        if settlement == nil then return "recruit_no_base" end
        if settlement.sid ~= visitor.sid then return "recruit_refuse_not_now" end
        if #Ledger.membersOf(settlement.sid) >= ZS.getNumber("MaxMembers") then return "recruit_full" end
        return nil
    end
    if memory.support ~= nil or memory.supportForGroupId ~= nil then return "recruit_refuse_group" end
    if memory.outpostId ~= nil and ZS.get("AllowRecruitOutposts") ~= true then return "recruit_refuse_group" end
    if (memory.encounter ~= nil or memory.debugSpawn ~= nil or type(memory.admin) == "table")
            and memory.squadId == nil and ZS.get("AllowRecruitScripted") ~= true then
        return "recruit_refuse_not_now"
    end
    if memory.squadId ~= nil and ZS.get("AllowRecruitFromGroups") ~= true then return "recruit_refuse_group" end
    if settlement == nil then return "recruit_no_base" end
    if #Ledger.membersOf(settlement.sid) >= ZS.getNumber("MaxMembers") then return "recruit_full" end
    return nil
end

-- the ask ------------------------------------------------------------------------------

local function speak(player, shell, key, vars)
    local seed = ZS.randInt(0, 1000)
    Sync.say(shell, key, vars, { face = player, seed = seed })
    return Sync.lineFor(player, key, vars, seed)
end

-- returns the decision (or nil) and the text spoken
function R.ask(player, record, shell)
    R.metrics.asked = R.metrics.asked + 1
    local settlement = Ledger.settlementOf(player)
    local blocked = R.ineligible(player, record, settlement)
    if blocked ~= nil then
        return { outcome = "refuse", reason = blocked }, speak(player, shell, blocked)
    end
    local inputs = R.inputs(player, record, shell, settlement)
    local decision = ZS.Recruit.decide(inputs)
    if inputs.visitor == "spy" then
        -- sent to get inside: always yes
        decision = { outcome = "accept", motive = "spy", score = decision.score, terms = decision.terms }
    elseif inputs.visitor == "kin" or inputs.visitor == "saved" then
        -- family of one of ours, or someone we got out of there: of course
        decision = { outcome = "accept", motive = "genuine", score = decision.score, terms = decision.terms }
    end
    local candidate = R.candidate(player, record.uid, true)
    candidate.lastAskHours = ZS.hours()
    candidate.asks = candidate.asks or {}
    table.insert(candidate.asks, ZS.hours())
    while #candidate.asks > 6 do table.remove(candidate.asks, 1) end
    decision.inputs = inputs
    ZS.debug("recruit", record.uid, "score", decision.score, "outcome", decision.outcome, "motive", tostring(decision.motive))

    if decision.outcome == "accept" then
        R.metrics.accepted = R.metrics.accepted + 1
        local key = "recruit_accept"
        if decision.motive == "shelter" then key = "recruit_accept_shelter" end
        if (decision.motive == "thief" or decision.motive == "infiltrator" or decision.motive == "spy")
                and ZS.chance() < 0.3 then
            key = "recruit_accept_tell"
        end
        local text = speak(player, shell, key)
        R.finalize(player, record, shell, settlement, decision)
        return decision, text
    end
    if decision.outcome == "conditional" then
        R.metrics.conditional = R.metrics.conditional + 1
        local condition = decision.condition
        local kind = condition
        if condition == "gift_food" or condition == "gift_meds" then kind = condition end
        candidate.condition = { kind = kind, setHours = ZS.hours(), untilHours = ZS.hours() + 20 }
        return decision, speak(player, shell, "recruit_cond_" .. condition)
    end
    R.metrics.refused = R.metrics.refused + 1
    return decision, speak(player, shell, "recruit_refuse_" .. tostring(decision.reason or "not_now"))
end

-- A yes becomes a settler: ledger entry, A-Life memory, squad detach.
function R.finalize(player, record, shell, settlement, decision)
    local inputs = decision.inputs or {}
    local memory = type(record.memory) == "table" and record.memory or {}
    if memory.squadId ~= nil and not Members.detachFromSquad(record.uid, memory.squadId) then
        ZS.log("recruit: could not detach", record.uid, "from squad", memory.squadId)
    end
    local leaderKey = ZS.ownerKey(player)
    local member = {
        uid = record.uid, sid = settlement.sid,
        profileId = record.profileId, factionId = record.factionId,
        identitySeed = memory.identitySeed, dialogueRole = memory.dialogueRole,
        name = Members.nameOf(record.uid, shell, record),
        register = inputs.register, temperament = inputs.temperament,
        joinedAtHours = ZS.hours(), recruitedBy = leaderKey,
        status = "active",
        role = "follow", roleParams = {}, leader = leaderKey, arriving = true,
        traits = inputs.traits or ZS.Traits.roll(memory.identitySeed or record.uid, inputs.register, inputs.temperament),
        motive = decision.motive or "genuine",
        plan = { progress = 0, phase = "probation", hints = 0, hintsSeen = 0 },
        loyalty = 50 + math.floor((tonumber(inputs.regard) or 0) / 2),
        morale = 60,
        needs = { food = 80, water = 80, rest = 80, safety = 60, comfort = 50, social = 60 },
        regard = { [leaderKey] = tonumber(inputs.regard) or 0 },
        skills = ZS.Skills.roll(memory.identitySeed or record.uid, inputs.register, inputs.temperament),
        lastPos = record.worldPosition and ZS.copy(record.worldPosition) or nil,
    }
    if member.motive == "shelter" then member.shelterNeed = inputs.hpFrac or 1 end
    Ledger.data().members[record.uid] = member
    Ledger.data().former[record.uid] = nil
    local key = candidateKey(player, record.uid)
    Ledger.data().candidates[key] = nil
    if ZS.Visitors ~= nil then ZS.Visitors.onRecruited(member) end
    Members.sync(member)
    Ledger.touchMember(record.uid)
    Ledger.journal(settlement.sid, "j_joined", { name = member.name })
    ZS.Memories.addAll(settlement.sid, "newcomer", { name = member.name }, member.uid)
    return member
end

-- Talk window entry (ZS_* intents, via the Talk.respond hook) --------------------------------

function R.talk(player, listener, intent, now)
    local record, shell = listener.record, listener.shell
    if intent == "ZS_RECRUIT" then
        local decision, text = R.ask(player, record, shell)
        return text, decision and decision.outcome or "answered"
    end
    if intent == "ZS_RECRUIT_GROUP" then
        local outcome, text = R.askGroup(player, record, shell)
        return text, outcome or "answered"
    end
    if intent == "ZS_ASK_MOOD" then
        return R.mood(player, record, shell), "answered"
    end
    return nil, "unknown"
end

-- Context-menu fallback when Talk is off: same checks Talk would do.
function R.invite(player, uid)
    local record = registry() and registry().peek(uid)
    local shell = ZS.shellFor(uid)
    if record == nil or shell == nil then return false, "unavailable" end
    local px, py, pz = ZS.position(player)
    local sx, sy, sz = ZS.position(shell)
    if px == nil or sx == nil or ZS.dist2(px, py, sx, sy) > ZS.tuning.interactReach ^ 2
            or math.floor(pz or 0) ~= math.floor(sz or 0) then
        return false, "too_far"
    end
    local decision = R.ask(player, record, shell)
    return true, decision and decision.outcome or "answered"
end

-- whole groups -------------------------------------------------------------------------------

-- the others of the NPC's group around it (active, not settlers, not guests)
function R.groupOf(record, radius)
    local memory = type(record.memory) == "table" and record.memory or {}
    local group = memory.groupId
    local mates = {}
    if group == nil or string.sub(tostring(group), 1, 3) == "zs:" then return mates end
    local here = record.worldPosition or {}
    local reach = (radius or 40) ^ 2
    registry().each(function(other)
        local om = type(other.memory) == "table" and other.memory or {}
        if other.uid ~= record.uid and om.groupId == group and other.lifecycle == "active"
                and ZS.State.member(other.uid) == nil and Ledger.member(other.uid) == nil then
            local p = other.worldPosition or {}
            if ZS.dist2(p.x, p.y, here.x, here.y) <= reach then mates[#mates + 1] = other end
        end
    end)
    table.sort(mates, function(a, b) return tostring(a.uid) < tostring(b.uid) end)
    return mates
end

local function leaderAmong(mates)
    for _, other in ipairs(mates) do
        local memory = type(other.memory) == "table" and other.memory or {}
        if memory.groupRole == "leader" then return other end
    end
    return nil
end

-- one of the group as a settler: their own character, their own hidden plans
local function mateDecision(record, settlement)
    local register, temperament = R.describe(record)
    local memory = type(record.memory) == "table" and record.memory or {}
    local traits = ZS.Traits.roll(memory.identitySeed or record.uid, register, temperament)
    local motive = ZS.Recruit.groupMotive(traits, ZS.badActorLevel(), ZS.get("TraitorViolence") == true) or "genuine"
    local shell = ZS.shellFor(record.uid)
    return { outcome = "accept", motive = motive, inputs = { register = register, temperament = temperament,
        traits = traits, regard = 0, hpFrac = shell ~= nil and R.healthFraction(shell) or 1 } }
end

-- returns outcome, spoken text
function R.askGroup(player, record, shell)
    R.metrics.asked = R.metrics.asked + 1
    local settlement = Ledger.settlementOf(player)
    if ZS.get("GroupRecruitment") == false or ZS.get("AllowRecruitFromGroups") == false then
        return "refuse", speak(player, shell, "recruit_refuse_group")
    end
    local blocked = R.ineligible(player, record, settlement)
    -- being in a group is the point here; being someone else's settler is not
    if blocked == "recruit_refuse_group" and ZS.State.member(record.uid) ~= nil then return "refuse", speak(player, shell, blocked) end
    if blocked ~= nil and blocked ~= "recruit_refuse_group" then return "refuse", speak(player, shell, blocked) end
    local memory = type(record.memory) == "table" and record.memory or {}
    if memory.outpostId ~= nil and ZS.get("AllowRecruitOutposts") ~= true then
        return "refuse", speak(player, shell, "recruit_refuse_group")
    end
    local mates = R.groupOf(record, 40)
    if #mates == 0 then return "no_group", speak(player, shell, "recruit_group_alone") end
    local leader = leaderAmong(mates)
    if leader ~= nil and memory.groupRole ~= "leader" then
        local name = Members.nameOf(leader.uid, ZS.shellFor(leader.uid), leader)
        return "not_leader", speak(player, shell, "recruit_group_ask_leader", { name = name })
    end
    local inputs = R.inputs(player, record, shell, settlement)
    inputs.groupSize = 1 + #mates
    inputs.room = ZS.getNumber("MaxMembers") - #Ledger.membersOf(settlement.sid)
    local decision = ZS.Recruit.decideGroup(inputs)
    local candidate = R.candidate(player, record.uid, true)
    candidate.lastAskHours = ZS.hours()
    candidate.asks = candidate.asks or {}
    table.insert(candidate.asks, ZS.hours())
    while #candidate.asks > 6 do table.remove(candidate.asks, 1) end
    if decision.outcome == "conditional" and candidate.groupCondition ~= nil then
        local c = candidate.groupCondition
        if (c.kind == "time" and ZS.hours() >= (tonumber(c.untilHours) or 0))
                or (c.kind == "trust" and (tonumber(candidate.regard) or 0) >= 10) then
            decision.outcome = "accept"
        end
    end
    ZS.debug("recruit group", record.uid, "size", inputs.groupSize, "score", decision.score, decision.outcome)
    if decision.outcome == "accept" then
        R.metrics.accepted = R.metrics.accepted + 1
        candidate.groupCondition = nil
        local text = speak(player, shell, "recruit_group_accept", { count = #mates })
        R.finalizeGroup(player, record, shell, settlement, inputs, mates)
        return "accept", text
    end
    if decision.outcome == "conditional" then
        R.metrics.conditional = R.metrics.conditional + 1
        candidate.groupCondition = { kind = decision.condition, untilHours = ZS.hours() + 20 }
        return "conditional", speak(player, shell, "recruit_group_cond_" .. decision.condition)
    end
    R.metrics.refused = R.metrics.refused + 1
    return "refuse", speak(player, shell, "recruit_group_refuse_" .. tostring(decision.reason))
end

function R.finalizeGroup(player, record, shell, settlement, inputs, mates)
    -- the leader: their own motive (a leader's honest yes may still hide a plan)
    local motive = ZS.Recruit.badMotive(inputs)
    if motive ~= nil and ZS.chance() >= (tonumber(inputs.traits and inputs.traits.greed) or 40) / 150 then motive = nil end
    local leader = R.finalize(player, record, shell, settlement,
        { outcome = "accept", motive = motive or "genuine", inputs = inputs })
    leader.formerLeader = true
    local joined = { leader }
    for _, mate in ipairs(mates) do
        local member = R.finalize(player, mate, ZS.shellFor(mate.uid), settlement, mateDecision(mate, settlement))
        joined[#joined + 1] = member
    end
    -- they came as friends; the old pecking order comes with them
    if ZS.Bonds ~= nil and ZS.Bonds.enabled() then
        for i = 1, #joined do
            for j = i + 1, #joined do
                local bond = ZS.Bonds.get(settlement, joined[i], joined[j], true)
                bond.v = math.max(bond.v, ZS.Bonds.settings.friends + 5)
                bond.kind = bond.kind or "friends"
            end
        end
    end
    for _, member in ipairs(joined) do
        ZS.Memories.add(member, "joined_together")
        Ledger.touchMember(member.uid)
    end
    Ledger.journal(settlement.sid, "j_group_joined", { name = leader.name, count = #mates })
    return joined
end

function R.inviteGroup(player, uid)
    local record = registry() and registry().peek(uid)
    local shell = ZS.shellFor(uid)
    if record == nil or shell == nil then return false, "unavailable" end
    local px, py, pz = ZS.position(player)
    local sx, sy, sz = ZS.position(shell)
    if px == nil or sx == nil or ZS.dist2(px, py, sx, sy) > ZS.tuning.interactReach ^ 2
            or math.floor(pz or 0) ~= math.floor(sz or 0) then
        return false, "too_far"
    end
    local outcome = R.askGroup(player, record, shell)
    return true, outcome
end

function R.mood(player, record, shell)
    local member = Ledger.member(record.uid)
    if member == nil then return speak(player, shell, "mood_ok") end
    if ZS.Requests ~= nil and ZS.Requests.onTalk(member, player) then return end
    if ZS.Loyalty ~= nil and type(ZS.Loyalty.evasive) == "function" and ZS.Loyalty.evasive(member) then
        return speak(player, shell, "mood_evasive")
    end
    local needs = member.needs or {}
    if (tonumber(needs.food) or 100) < 25 then return speak(player, shell, "mood_hungry") end
    if (tonumber(needs.water) or 100) < 25 then return speak(player, shell, "mood_thirsty") end
    local mood = Ledger.moodOf(member)
    return speak(player, shell, "mood_" .. mood)
end

-- regard: helping in a fight, gifts ------------------------------------------------------------

function R.addRegard(player, uid, amount)
    local member = Ledger.member(uid)
    if member ~= nil then
        local key = ZS.ownerKey(player)
        member.regard = member.regard or {}
        member.regard[key] = ZS.clamp((member.regard[key] or 0) + amount, -50, 100)
        return
    end
    local candidate = R.candidate(player, uid, true)
    candidate.regard = ZS.clamp((tonumber(candidate.regard) or 0) + amount, -50, 60)
    candidate.touchedHours = ZS.hours()
    if candidate.condition ~= nil and candidate.condition.kind == "trust" and candidate.regard >= 10 then
        candidate.condition.met = true
    end
end

-- Talk.onHelped: the player fought next to NPCs near (x, y). Only those who were
-- in the fight owe them anything, and one fight counts once a minute.
R.helpedAt = R.helpedAt or {}
R.helpCooldownMs = 60000

local function fighting(record)
    local talk = ProjectALife and ProjectALife.Talk
    if talk == nil then return true end
    if type(talk.inFight) == "function" then
        local ok, value = pcall(talk.inFight, record)
        if ok then return value == true end
    end
    if type(talk.inCombat) == "function" then
        local ok, value = pcall(talk.inCombat, record)
        if ok then return value == true end
    end
    return true
end
R.fighting = fighting

function R.onHelped(player, x, y)
    if player == nil or x == nil then return end
    local reach = 15 * 15
    local key = tostring(ZS.ownerKey(player))
    local now = ZS.nowMs()
    registry().each(function(record)
        if record.lifecycle ~= "active" or not fighting(record) then return end
        local p = record.worldPosition or {}
        local shell = ZS.shellFor(record.uid)
        local sx, sy = ZS.position(shell)
        if sx ~= nil then p = { x = sx, y = sy } end
        local stamp = key .. "|" .. record.uid
        if now < (R.helpedAt[stamp] or 0) then return end
        if ZS.dist2(p.x, p.y, x, y) <= reach then
            R.helpedAt[stamp] = now + R.helpCooldownMs
            R.addRegard(player, record.uid, 8)
            local member = Ledger.member(record.uid)
            if member ~= nil and ZS.Loyalty ~= nil and type(ZS.Loyalty.event) == "function" then
                ZS.Loyalty.event(member, "saved", player)
            end
        end
    end)
end

-- Item kinds a gift may satisfy.
function R.giftKind(item)
    local kind = "other"
    pcall(function()
        local category = tostring(item:getDisplayCategory() or item:getCategory() or "")
        local fullType = tostring(item:getFullType() or "")
        local hunger = 0
        pcall(function() hunger = tonumber(item:getHungChange()) or 0 end)
        if category == "Food" or hunger < 0 then kind = "food" end
        if category == "FirstAid" or category == "Medical" or string.find(fullType, "Bandage", 1, true)
                or string.find(fullType, "Pills", 1, true) or string.find(fullType, "Disinfectant", 1, true) then
            kind = "meds"
        end
        if category == "Water" or string.find(fullType, "Water", 1, true) then kind = "water" end
    end)
    return kind
end

local function findItem(player, itemId)
    local found
    pcall(function()
        local inventory = player:getInventory()
        found = inventory:getItemWithID(itemId)
        if found == nil then
            local items = inventory:getItems()
            for i = 0, items:size() - 1 do
                local item = items:get(i)
                if item:getID() == itemId then found = item; return end
            end
        end
    end)
    return found
end

-- Hands an item from the player's inventory to an NPC (member or candidate).
function R.gift(player, uid, itemId)
    local shell = ZS.shellFor(uid)
    if shell == nil then return false, "unavailable" end
    local px, py = ZS.position(player)
    local sx, sy = ZS.position(shell)
    if px == nil or sx == nil or ZS.dist2(px, py, sx, sy) > ZS.tuning.interactReach ^ 2 then return false, "too_far" end
    local item = findItem(player, itemId)
    if item == nil then return false, "no_item" end
    local equipment = ZS.EquipmentState and ZS.EquipmentState.kind(item)
    if equipment == 'weapon' or equipment == 'ammo' then
        local record = ProjectALife.ActorRegistry.peek(uid)
        return ZS.Equipment.give(player, uid, itemId, record and record.generation)
    end
    local kind = R.giftKind(item)
    local moved = pcall(function()
        local container = item:getContainer()
        container:Remove(item)
        if type(sendRemoveItemFromContainer) == "function" and ZS.isMPServer() then
            sendRemoveItemFromContainer(container, item)
        end
        shell:getInventory():AddItem(item)
    end)
    if not moved then return false, "no_item" end
    local member = Ledger.member(uid)
    if member ~= nil then
        if ZS.Loyalty ~= nil and type(ZS.Loyalty.event) == "function" then
            ZS.Loyalty.event(member, "gift", player, { kind = kind })
        end
        local fulfilled = ZS.Requests ~= nil and ZS.Requests.onGift(member, player, item)
        if kind == "food" and member.needs then member.needs.food = math.min(100, (member.needs.food or 0) + 30) end
        if kind == "water" and member.needs then member.needs.water = math.min(100, (member.needs.water or 0) + 30) end
        if kind == "meds" and ProjectALife.Health and type(ProjectALife.Health.heal) == "function" then
            pcall(ProjectALife.Health.heal, shell)
        end
        Ledger.touchMember(uid)
        -- a request answered says its own thanks (ZS_Requests)
        if fulfilled then return true, "request_done" end
        Sync.say(shell, "gift_thanks", nil, { face = player })
        return true, "gift_member"
    end
    local candidate = R.candidate(player, uid, true)
    R.addRegard(player, uid, kind == "other" and 4 or 8)
    local condition = candidate.condition
    if condition ~= nil and ((condition.kind == "gift_food" and (kind == "food" or kind == "water"))
            or (condition.kind == "gift_meds" and kind == "meds")) then
        condition.met = true
        if kind == "meds" and ProjectALife.Health and type(ProjectALife.Health.heal) == "function" then
            pcall(ProjectALife.Health.heal, shell)
        end
        Sync.say(shell, "condition_met", nil, { face = player })
        return true, "condition_met"
    end
    Sync.say(shell, "gift_thanks", nil, { face = player })
    return true, "gift_candidate"
end

return R
