-- Someone thinks they should be in charge. A bold, outspoken, hot-headed settler
-- who is unhappy here starts grumbling about the owners' decisions; others who
-- like them or are unhappy themselves take their side. After a day it is in the
-- open: they argue with orders (and so may their supporters).
--
-- The owners can talk it out (may work, may make it worse), give them a say
-- (deputy: they calm down and stay proud, the rest grumble a little), or send
-- them away - then their supporters may go too. Left alone, it ends with them
-- walking out and taking their people along.
--
--   settlement.challenge = { uid, name, stage = grumbling|open, startedHours, openAtHours,
--       deadlineHours, support = {uid = true}, talks, lastTalkHours }
--   member.deputy = true

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Memories"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Members = ZS.Members
local Memories = ZS.Memories
local Challenge = ZS.Challenge or { adapters = {},
    metrics = { started = 0, backedDown = 0, deputies = 0, walkouts = 0, splits = 0, refusals = 0 } }
ZS.Challenge = Challenge

Challenge.settings = {
    minMembers = 3, minHoursHere = 72,
    perHour = 0.02,
    openAfterHours = 24, deadlineMin = 48, deadlineMax = 72,
    cooldownHours = 24 * 5,
    talkGapHours = 12,
    refuseChallenger = 0.5, refuseSupporter = 0.2,
}

local function roll()
    if type(Challenge.adapters.roll) == "function" then return Challenge.adapters.roll() end
    return ZS.chance()
end

local function trait(member, name)
    return tonumber((member.traits or {})[name]) or 50
end

local function addLoyalty(member, delta)
    member.loyalty = ZS.clamp((tonumber(member.loyalty) or 50) + delta, 0, 100)
end

local function say(member, key, vars, opts)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, key, vars, opts) end
end

function Challenge.enabled() return ZS.get("LeaderChallenges") ~= false end

-- bold and outspoken
function Challenge.charisma(member)
    return (trait(member, "sociability") + trait(member, "courage")) / 2
end

function Challenge.could(member)
    if member.status ~= "active" or member.deputy then return false end
    if member.motive ~= "genuine" and member.motive ~= "shelter" then return false end
    if ZS.Infection ~= nil and ZS.Infection.known(member) then return false end
    if ZS.hours() - (tonumber(member.joinedAtHours) or ZS.hours()) < Challenge.settings.minHoursHere then return false end
    -- someone who used to lead their own group does not take orders easily (ZS_Recruitment.askGroup)
    if member.formerLeader then
        if Challenge.charisma(member) < 50 or trait(member, "volatility") < 40 then return false end
        return (tonumber(member.morale) or 60) < 60 or (tonumber(member.loyalty) or 50) < 55
    end
    if Challenge.charisma(member) < 60 or trait(member, "volatility") < 55 then return false end
    return (tonumber(member.morale) or 60) < 50 or (tonumber(member.loyalty) or 50) < 45
end

function Challenge.of(settlement, uid)
    local challenge = settlement and settlement.challenge
    if challenge == nil then return nil end
    if challenge.uid == uid then return "challenger" end
    if challenge.support ~= nil and challenge.support[uid] then return "supporter" end
    return nil
end

function Challenge.supporters(challenge)
    local result = {}
    for _, uid in ipairs(ZS.keys(challenge.support or {})) do
        local member = Ledger.member(uid)
        if member ~= nil then result[#result + 1] = member end
    end
    return result
end

local function close(settlement)
    settlement.challenge = nil
    settlement.nextChallengeHours = ZS.hours() + Challenge.settings.cooldownHours
    Ledger.touchTerritory(settlement.sid)
end

function Challenge.start(settlement, member)
    local now = ZS.hours()
    local s = Challenge.settings
    settlement.challenge = { uid = member.uid, name = member.name, stage = "grumbling", startedHours = now,
        openAtHours = now + s.openAfterHours,
        deadlineHours = now + s.deadlineMin + roll() * (s.deadlineMax - s.deadlineMin),
        support = {}, talks = 0 }
    Challenge.metrics.started = Challenge.metrics.started + 1
    Ledger.journal(settlement.sid, "j_challenge_grumble", { name = member.name })
    Ledger.touchTerritory(settlement.sid)
end

-- does a settler argue with the new orders? (ZS_Service setRole)
function Challenge.refuses(member)
    if not Challenge.enabled() then return false end
    local settlement = Ledger.settlement(member.sid)
    local challenge = settlement and settlement.challenge
    if challenge == nil or challenge.stage ~= "open" then return false end
    local side = Challenge.of(settlement, member.uid)
    local p = side == "challenger" and Challenge.settings.refuseChallenger
        or side == "supporter" and Challenge.settings.refuseSupporter or 0
    if p > 0 and roll() < p then
        Challenge.metrics.refusals = Challenge.metrics.refusals + 1
        return true
    end
    return false
end

-- leaving with their people
function Challenge.walkout(settlement, challenge, key)
    local challenger = Ledger.member(challenge.uid)
    close(settlement)
    local followers = {}
    for _, supporter in ipairs(Challenge.supporters(challenge)) do
        if (tonumber(supporter.loyalty) or 50) < 60 and roll() < 0.7 then followers[#followers + 1] = supporter end
    end
    Ledger.journal(settlement.sid, key, { name = challenge.name, n = #followers })
    if challenger ~= nil then
        say(challenger, "challenge_walkout")
        Members.leave(challenger, "left", nil)
    end
    for _, follower in ipairs(followers) do
        if Ledger.member(follower.uid) ~= nil then Members.leave(follower, "left", nil) end
    end
    return #followers
end

function Challenge.settlementHour(settlement)
    local challenge = settlement.challenge
    local now = ZS.hours()
    if challenge == nil then
        if not Challenge.enabled() or now < (tonumber(settlement.nextChallengeHours) or 0) then return end
        if settlement.economy ~= nil and settlement.economy.frozen then return end
        local members = Ledger.membersOf(settlement.sid)
        local present = 0
        for _, member in ipairs(members) do if member.status == "active" then present = present + 1 end end
        if present < Challenge.settings.minMembers then return end
        local best, bestC
        for _, member in ipairs(members) do
            if Challenge.could(member) and (bestC == nil or Challenge.charisma(member) > bestC) then
                best, bestC = member, Challenge.charisma(member)
            end
        end
        if best ~= nil and roll() < Challenge.settings.perHour then Challenge.start(settlement, best) end
        return
    end
    local challenger = Ledger.member(challenge.uid)
    if challenger == nil then
        close(settlement)
        return
    end
    -- others take sides
    for _, other in ipairs(Ledger.membersOf(settlement.sid)) do
        if other.uid ~= challenger.uid and other.status == "active" and not challenge.support[other.uid]
                and not other.deputy then
            local kind = ZS.Bonds ~= nil and ZS.Bonds.kindOf(challenger, other) or nil
            local p = 0.01
            if kind == "friends" or kind == "couple" or kind == "family" then p = 0.12
            elseif kind == "rivals" then p = 0
            elseif (tonumber(other.loyalty) or 50) < 45 then p = 0.06 end
            if p > 0 and roll() < p then
                challenge.support[other.uid] = true
                Ledger.journal(settlement.sid, "j_challenge_support", { name = other.name, leader = challenger.name })
            end
        end
    end
    if challenge.stage == "grumbling" and now >= challenge.openAtHours then
        challenge.stage = "open"
        Ledger.journal(settlement.sid, "j_challenge_open", { name = challenger.name,
            n = #Challenge.supporters(challenge) })
        say(challenger, "challenge_open")
        Memories.addAll(settlement.sid, "unrest", nil, challenger.uid, function(member)
            return not challenge.support[member.uid]
        end)
        Ledger.touchTerritory(settlement.sid)
    end
    if now >= challenge.deadlineHours then
        if #Challenge.supporters(challenge) == 0 and roll() < 0.5 then
            -- nobody followed: they let it go
            Ledger.journal(settlement.sid, "j_challenge_fizzled", { name = challenger.name })
            close(settlement)
            return
        end
        Challenge.metrics.walkouts = Challenge.metrics.walkouts + 1
        Challenge.walkout(settlement, challenge, "j_challenge_walkout")
    end
end

-- the owners' answers -----------------------------------------------------------------------------

local function ownedChallenger(player, member)
    local settlement = Ledger.settlement(member.sid)
    local challenge = settlement and settlement.challenge
    if challenge == nil or challenge.uid ~= member.uid then return nil end
    return settlement, challenge
end

-- talk it out: works best with respect earned and a settlement doing well
function Challenge.talk(player, member)
    local settlement, challenge = ownedChallenger(player, member)
    if challenge == nil then return false, "no_challenge" end
    local now = ZS.hours()
    if now - (tonumber(challenge.lastTalkHours) or -1000) < Challenge.settings.talkGapHours then
        return false, "talked_recently"
    end
    challenge.lastTalkHours = now
    challenge.talks = (challenge.talks or 0) + 1
    local key = ZS.ownerKey(player)
    local regard = (member.regard or {})[key] or 0
    local fame = settlement.fame and tonumber(settlement.fame.value) or 0
    local p = 0.3 + regard / 200 + fame / 300 + ((tonumber(member.loyalty) or 50) - 50) / 200
        - 0.05 * #Challenge.supporters(challenge)
    p = ZS.clamp(p, 0.1, 0.8)
    local vars = { name = member.name }
    if roll() < p then
        Challenge.metrics.backedDown = Challenge.metrics.backedDown + 1
        addLoyalty(member, 8)
        for _, supporter in ipairs(Challenge.supporters(challenge)) do addLoyalty(supporter, 3) end
        Ledger.journal(settlement.sid, "j_challenge_backed", vars)
        say(member, "challenge_backed", nil, { face = player })
        close(settlement)
        return true, "challenge_backed", vars
    end
    -- it did not go well: it comes to a head sooner
    challenge.deadlineHours = math.max(now + 6, challenge.deadlineHours - 12)
    Ledger.journal(settlement.sid, "j_challenge_talk_failed", vars)
    say(member, "challenge_refuse", nil, { face = player })
    return true, "challenge_talk_failed", vars
end

-- give them a say: they stay and are proud of it; the loyal grumble a little
function Challenge.deputy(player, member)
    local settlement, challenge = ownedChallenger(player, member)
    if challenge == nil then return false, "no_challenge" end
    Challenge.metrics.deputies = Challenge.metrics.deputies + 1
    member.deputy = true
    addLoyalty(member, 10)
    Memories.add(member, "respected")
    for _, supporter in ipairs(Challenge.supporters(challenge)) do addLoyalty(supporter, 3) end
    Memories.addAll(settlement.sid, "unrest", nil, member.uid, function(other)
        return not challenge.support[other.uid] and (tonumber(other.loyalty) or 50) >= 60
    end)
    local vars = { name = member.name }
    Ledger.journal(settlement.sid, "j_challenge_deputy", vars)
    say(member, "challenge_deputy", nil, { face = player })
    close(settlement)
    Ledger.touchMember(member.uid)
    return true, "challenge_deputy", vars
end

-- called by Members.leave after the member left the ledger
function Challenge.onGone(member, status)
    local settlement = Ledger.settlement(member.sid)
    local challenge = settlement and settlement.challenge
    if challenge == nil then return end
    if challenge.uid ~= member.uid then
        challenge.support[member.uid] = nil
        return
    end
    if status == "dismissed" then
        -- sent away: their people decide whether to go with them
        Challenge.metrics.splits = Challenge.metrics.splits + 1
        close(settlement)
        local gone = 0
        for _, supporter in ipairs(Challenge.supporters(challenge)) do
            local p = (tonumber(supporter.loyalty) or 50) < 55 and 0.6 or 0.2
            if Ledger.member(supporter.uid) ~= nil and roll() < p then
                gone = gone + 1
                Members.leave(supporter, "left", nil)
            end
        end
        if gone > 0 then Ledger.journal(member.sid, "j_challenge_split", { name = member.name, n = gone }) end
        return
    end
    close(settlement)
end

function Challenge.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Challenge.settlementHour, settlement)
            if not ok then ZS.log("challenge", sid, err) end
        end
    end
end

return Challenge
