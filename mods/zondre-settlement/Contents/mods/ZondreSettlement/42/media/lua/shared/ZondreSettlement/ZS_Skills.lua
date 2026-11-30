-- What a settler is good at. Skills (0..100) start from who they were before
-- (the A-Life dialogue register: a soldier knows how to keep watch, a rescuer how
-- to treat a wound) and grow with the work they do here. A skill makes the same
-- role work better: more loot, more care per bandage, fewer gaps in the watch.
-- A tired settler works worse whatever they know (member.needs.rest).
--
--   member.skills = { guard, medic, cook, build, radio, farm, scav, clean }
-- Pure: the server keeps the numbers, the panel shows them (they are no secret).

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Skills = ZS.Skills or {}
ZS.Skills = Skills

-- new skills go at the end: the rolls of the older ones stay what they were
Skills.names = { "guard", "medic", "cook", "build", "radio", "farm", "scav", "clean" }
Skills.BASE = 10

Skills.priors = {
    family   = { cook = 40, farm = 25, medic = 20, clean = 25 },
    civilian = { cook = 25, farm = 20, clean = 20 },
    worker   = { build = 45, farm = 30, radio = 15, clean = 20 },
    rescue   = { medic = 50, guard = 20, radio = 25 },
    law      = { guard = 40, radio = 30 },
    swat     = { guard = 45, medic = 25 },
    military = { guard = 45, scav = 30, radio = 30, medic = 20 },
    elite    = { guard = 35, scav = 30 },
    club     = { scav = 25, cook = 20 },
    outlaw   = { scav = 40, guard = 20 },
    crime    = { scav = 40, build = 15 },
    gang     = { scav = 35, guard = 25 },
    raider   = { scav = 40, guard = 30 },
    prison   = { build = 25, cook = 20, clean = 30 },
}

Skills.temperament = {
    fresh    = { all = -4 },
    seasoned = {},
    veteran  = { guard = 8, scav = 6, medic = 4 },
    predator = { guard = 6, scav = 8, cook = -6 },
}

-- level thresholds: novice < 25 <= capable < 50 <= skilled < 75 <= expert
Skills.levels = { { 75, "expert" }, { 50, "skilled" }, { 25, "capable" }, { 0, "novice" } }

function Skills.level(value)
    value = tonumber(value) or 0
    for _, row in ipairs(Skills.levels) do
        if value >= row[1] then return row[2] end
    end
    return "novice"
end

-- Deterministic from the identity, like the traits (ZS_Traits).
function Skills.roll(seed, register, temperament)
    local rand = ZS.rng(ZS.hash("zs-skills:" .. tostring(seed)))
    local prior = Skills.priors[tostring(register or "civilian")] or Skills.priors.civilian
    local shift = Skills.temperament[tostring(temperament or "seasoned")] or {}
    local result = {}
    for _, name in ipairs(Skills.names) do
        local noise = (rand() + rand() - 1) * 12
        local value = (prior[name] or Skills.BASE) + (shift[name] or 0) + (shift.all or 0) + noise
        result[name] = ZS.round(ZS.clamp(value, 0, 100))
    end
    return result
end

function Skills.of(member, name)
    local skills = member and member.skills
    return tonumber(skills and skills[name]) or Skills.BASE
end

-- 0.6 for a beginner, 1.0 at 40, 1.6 for a master
function Skills.factor(value)
    return 0.6 + ZS.clamp(tonumber(value) or 0, 0, 100) / 100
end

-- how tired they are: 1 rested, 0.8 tired, 0.6 exhausted
function Skills.restFactor(member)
    if ZS.get("Fatigue") == false then return 1 end
    local rest = tonumber(member and member.needs and member.needs.rest) or 80
    if rest < 15 then return 0.6 end
    if rest < 30 then return 0.8 end
    return 1
end

-- how well this settler does this kind of work right now
function Skills.efficiency(member, name)
    local factor = ZS.get("Skills") == false and 1 or Skills.factor(Skills.of(member, name))
    return factor * Skills.restFactor(member)
end

-- Learning by doing: fast at first, slower near the top; diligent people learn
-- faster. Returns the new level name when they reach the next one.
function Skills.practice(member, name, hours, rate)
    if member == nil or name == nil or ZS.get("Skills") == false then return nil end
    member.skills = member.skills or {}
    local before = Skills.of(member, name)
    local diligence = tonumber((member.traits or {}).diligence) or 50
    local gain = (tonumber(hours) or 1) * (rate or 0.5) * (1 - before / 100) * (0.5 + diligence / 100)
    local after = ZS.clamp(before + gain, 0, 100)
    member.skills[name] = math.floor(after * 100 + 0.5) / 100
    local was, now = Skills.level(before), Skills.level(after)
    if was ~= now then return now end
    return nil
end

-- the best thing they know (for the panel): name, value
function Skills.best(member)
    local bestName, bestValue
    for _, name in ipairs(Skills.names) do
        local value = Skills.of(member, name)
        if bestValue == nil or value > bestValue then bestName, bestValue = name, value end
    end
    return bestName, bestValue
end

-- rounded copy for the client: { {name, value, level}, ... } best first
function Skills.list(member)
    local rows = {}
    for _, name in ipairs(Skills.names) do
        local value = ZS.round(Skills.of(member, name))
        rows[#rows + 1] = { name = name, v = value, level = Skills.level(value) }
    end
    table.sort(rows, function(a, b)
        if a.v ~= b.v then return a.v > b.v end
        return a.name < b.name
    end)
    return rows
end

return Skills
