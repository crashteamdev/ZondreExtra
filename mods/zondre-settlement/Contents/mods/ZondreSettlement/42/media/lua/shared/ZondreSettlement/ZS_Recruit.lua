-- The recruitment decision: a pure function of the NPC's situation, so it can be
-- unit tested and explained. The server gathers the inputs (ZS_Recruitment).
--
-- inputs = {
--   stance = "friendly"|"neutral"|"careful"|"hostile",   -- A-Life playerStance
--   reputation = "friendly"|"careful"|... or nil,          -- recorded faction reputation
--   regard = 0..,                                          -- what this player did for them
--   hpFrac = 0..1, hungry = bool, alone = bool, groupless = bool,
--   groupMatesNear = n, isLeader = bool, night = bool, badWeather = bool, zombiesNear = n,
--   traits = {...}, temperament = "fresh"|"seasoned"|"veteran"|"predator",
--   settlement = { beds = n, storage = bool, members = n, wealth = 0..20, awakeGuards = n, fame = 0..100 },
--   asksRecent = n, conditionMet = bool, noise = -8..8,
--   asking = bool,                                         -- came to our gate to ask (ZS_Visitors)
--   difficulty = 1|2|3, badActorLevel = 0..3, roll = 0..1,
-- }

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Recruit = {}
ZS.Recruit = Recruit

Recruit.ACCEPT = 60
Recruit.CONDITIONAL = 45

local STANCE = { friendly = 20, neutral = 0, careful = -20, hostile = -100 }
local REPUTATION = { friendly = 10, careful = -10, hostile = -30 }
local TEMPERAMENT = { fresh = 5, seasoned = 0, veteran = -5, predator = -10 }

function Recruit.need(inputs)
    local need = 0
    local hp = ZS.clamp(inputs.hpFrac or 1, 0, 1)
    need = need + 15 * (1 - hp)
    if inputs.alone then need = need + 10 end
    if inputs.groupless then need = need + 5 end
    if inputs.hungry then need = need + 10 end
    if inputs.night then need = need + 5 end
    if inputs.badWeather then need = need + 6 end
    need = need + math.min(10, tonumber(inputs.zombiesNear) or 0)
    return math.min(35, need)
end

-- Every term of the honest score, for tests and the admin "why" readout.
function Recruit.terms(inputs)
    local traits = inputs.traits or {}
    local settlement = inputs.settlement or {}
    local members = tonumber(settlement.members) or 0
    local terms = {
        base = 40,
        stance = STANCE[inputs.stance or "neutral"] or 0,
        reputation = REPUTATION[inputs.reputation or ""] or 0,
        regard = ZS.clamp(inputs.regard or 0, 0, 30),
        need = Recruit.need(inputs),
        sociability = ((tonumber(traits.sociability) or 50) - 50) * 0.4,
        temperament = TEMPERAMENT[inputs.temperament or "seasoned"] or 0,
        home = 0,
        asks = -10 * (tonumber(inputs.asksRecent) or 0),
        ties = 0,
        promise = inputs.conditionMet and 15 or 0,
        noise = ZS.clamp(inputs.noise or 0, -8, 8),
        -- people have heard of the place
        fame = math.floor(ZS.clamp(settlement.fame or 0, 0, 100) / 12),
        asking = inputs.asking and 15 or 0,
    }
    local home = 0
    if (tonumber(settlement.beds) or 0) > 0 then home = home + 3 end
    if settlement.storage then home = home + 3 end
    home = home + 2 * math.min(members, 3)
    if members > 6 then home = home - 3 * (members - 6) end
    terms.home = home
    if inputs.isLeader then
        terms.ties = -60
    elseif (tonumber(inputs.groupMatesNear) or 0) > 0 then
        terms.ties = -35
    end
    return terms
end

function Recruit.honestScore(inputs)
    local total = 0
    for _, value in pairs(Recruit.terms(inputs)) do total = total + value end
    return total
end

local function shift(inputs)
    local difficulty = tonumber(inputs.difficulty) or 2
    if difficulty <= 1 then return -10 end
    if difficulty >= 3 then return 10 end
    return 0
end

-- The biggest gap decides what a hesitant NPC asks for.
function Recruit.conditionFor(inputs, terms)
    if (terms.regard or 0) < 10 and (inputs.stance ~= "friendly") then return "trust" end
    local hp = ZS.clamp(inputs.hpFrac or 1, 0, 1)
    if inputs.hungry then return "gift_food" end
    if hp < 0.6 then return "gift_meds" end
    return "time"
end

-- The reason behind a refusal, from the most negative term.
function Recruit.refusalFor(inputs, terms)
    if inputs.isLeader then return "leader" end
    if (terms.ties or 0) < 0 then return "group" end
    if inputs.stance == "careful" or (terms.reputation or 0) < 0 then return "distrust" end
    if (terms.asks or 0) <= -20 then return "pestered" end
    local traits = inputs.traits or {}
    if (tonumber(traits.sociability) or 50) < 35 then return "loner" end
    if (terms.home or 0) < 0 then return "crowded" end
    return "not_now"
end

-- The selfish calculation of a bad person (only when bad actors are enabled).
function Recruit.selfishScore(inputs)
    local traits = inputs.traits or {}
    local settlement = inputs.settlement or {}
    local score = 30 + (tonumber(traits.greed) or 40) / 2 + ZS.clamp(settlement.wealth or 0, 0, 20)
    if (tonumber(settlement.members) or 0) >= 2 then score = score + 10 end
    score = score - 3 * (tonumber(settlement.awakeGuards) or 0)
    return score
end

function Recruit.badMotive(inputs)
    local traits = inputs.traits or {}
    local morality = tonumber(traits.morality) or 60
    local level = tonumber(inputs.badActorLevel) or 0
    if level <= 0 then return nil end
    -- the dial lifts the line between a decent person and a schemer
    local line = ({ 28, 35, 45 })[level] or 35
    if morality >= line then return nil end
    if morality < 15 and (tonumber(traits.volatility) or 0) >= 60 and inputs.violence ~= false then
        return "infiltrator"
    end
    return "thief"
end

-- returns { outcome = "accept"|"conditional"|"refuse", score, selfish, motive,
--           condition = kind or nil, reason = key or nil, need }
function Recruit.decide(inputs)
    local terms = Recruit.terms(inputs)
    local score = 0
    for _, value in pairs(terms) do score = score + value end
    local offset = shift(inputs)
    local result = { score = score, need = terms.need, terms = terms }

    if inputs.stance == "hostile" then
        result.outcome, result.reason = "refuse", "hostile"
        return result
    end

    local motive = Recruit.badMotive(inputs)
    local roll = tonumber(inputs.roll) or 0.5
    if motive ~= nil then
        local selfish = Recruit.selfishScore(inputs)
        result.selfish = selfish
        -- a bad person who sees an opportunity says yes whatever the honest score
        if selfish >= 55 and not inputs.isLeader then
            result.outcome, result.motive = "accept", motive
            return result
        end
        -- an honest yes from a bad person may still hide a plan
        local greed = tonumber((inputs.traits or {}).greed) or 40
        if score >= Recruit.ACCEPT + offset and roll < greed / 150 then
            result.outcome, result.motive = "accept", motive
            return result
        end
    end

    if score >= Recruit.ACCEPT + offset then
        result.outcome = "accept"
        -- they mostly came for the roof and the food
        local needShare = terms.need / math.max(1, score - 40)
        if terms.need >= 20 and needShare >= 0.6 and (terms.stance or 0) <= 0 then
            result.motive = "shelter"
        else
            result.motive = "genuine"
        end
        return result
    end
    if score >= Recruit.CONDITIONAL + offset and not inputs.isLeader then
        result.outcome = "conditional"
        result.condition = Recruit.conditionFor(inputs, terms)
        return result
    end
    result.outcome = "refuse"
    result.reason = Recruit.refusalFor(inputs, terms)
    return result
end

-- A whole group follows its leader only if the place can take them all: the
-- ties no longer hold anyone back (they all come), but the bar is higher, every
-- extra mouth counts against, and beds and fame matter more.
--   inputs: the leader's inputs (above) + groupSize = n, room = free member slots
Recruit.GROUP_BAR = 12

function Recruit.groupTerms(inputs)
    local terms = Recruit.terms(inputs)
    local settlement = inputs.settlement or {}
    local size = math.max(1, tonumber(inputs.groupSize) or 1)
    terms.ties = 0
    terms.group = -4 * (size - 1)
    -- will there be a bed for each of them?
    local beds = tonumber(settlement.beds) or 0
    local after = (tonumber(settlement.members) or 0) + size
    terms.beds = beds >= after and 6 or -8
    terms.fame = terms.fame * 2
    return terms
end

-- returns { outcome = "accept"|"conditional"|"refuse", score, condition, reason }
function Recruit.decideGroup(inputs)
    local result = { terms = Recruit.groupTerms(inputs) }
    local score = 0
    for _, value in pairs(result.terms) do score = score + value end
    result.score = score
    local size = math.max(1, tonumber(inputs.groupSize) or 1)
    if inputs.stance == "hostile" then
        result.outcome, result.reason = "refuse", "hostile"
        return result
    end
    if (tonumber(inputs.room) or 0) < size then
        result.outcome, result.reason = "refuse", "group_full"
        return result
    end
    local bar = Recruit.ACCEPT + Recruit.GROUP_BAR + shift(inputs)
    if score >= bar then
        result.outcome = "accept"
        return result
    end
    if score >= Recruit.CONDITIONAL + Recruit.GROUP_BAR + shift(inputs) then
        result.outcome = "conditional"
        result.condition = (result.terms.regard or 0) < 10 and inputs.stance ~= "friendly" and "trust" or "time"
        return result
    end
    result.outcome = "refuse"
    if inputs.stance == "careful" or (result.terms.reputation or 0) < 0 then
        result.reason = "distrust"
    else
        result.reason = "group_not_now"
    end
    return result
end

-- A stranger in a group carries a little more risk of hiding a plan: the dial
-- is one step higher for each of them.
function Recruit.groupMotive(traits, badActorLevel, violence)
    local level = math.min(3, (tonumber(badActorLevel) or 0) + ((tonumber(badActorLevel) or 0) > 0 and 1 or 0))
    return Recruit.badMotive({ traits = traits, badActorLevel = level, violence = violence })
end

return Recruit
