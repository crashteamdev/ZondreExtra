-- Hidden personality of an NPC, rolled deterministically from its identity so a
-- re-materialized or re-asked NPC keeps the same character.
--
-- Traits (0..100): morality, greed, courage, sociability, diligence, volatility, honesty.
-- Priors come from the A-Life dialogue register (who they were) and temperament.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Traits = {}
ZS.Traits = Traits

Traits.names = { "morality", "greed", "courage", "sociability", "diligence", "volatility", "honesty" }

local BASE = { morality = 65, greed = 40, courage = 45, sociability = 60, diligence = 55, volatility = 40, honesty = 65 }

Traits.priors = {
    family   = { morality = 72, greed = 35, courage = 40, sociability = 70, diligence = 60, volatility = 35, honesty = 70 },
    civilian = {},
    worker   = { morality = 62, diligence = 70 },
    rescue   = { morality = 80, courage = 60, diligence = 70, honesty = 75 },
    law      = { morality = 70, courage = 65, honesty = 70 },
    swat     = { morality = 62, courage = 75, diligence = 65 },
    military = { morality = 60, courage = 75, diligence = 70 },
    elite    = { morality = 40, greed = 70, courage = 70 },
    club     = { morality = 45, greed = 55, volatility = 55, sociability = 70 },
    outlaw   = { morality = 35, greed = 65, volatility = 55, honesty = 40 },
    crime    = { morality = 30, greed = 70, volatility = 50, honesty = 35 },
    gang     = { morality = 25, greed = 70, volatility = 70, honesty = 35 },
    raider   = { morality = 20, greed = 75, courage = 60, volatility = 65, honesty = 30 },
    prison   = { morality = 30, greed = 60, volatility = 60, honesty = 40 },
}

Traits.temperament = {
    fresh    = { courage = -10, sociability = 10 },
    seasoned = {},
    veteran  = { courage = 10, sociability = -5 },
    predator = { morality = -20, volatility = 15, sociability = -10 },
}

function Traits.prior(register, name)
    local prior = Traits.priors[tostring(register or "civilian")] or Traits.priors.civilian
    local value = prior[name]
    if value == nil then value = BASE[name] end
    return value
end

-- seed: identity seed or uid; register / temperament from A-Life DialogueRoles
function Traits.roll(seed, register, temperament)
    local rand = ZS.rng(ZS.hash("zs-traits:" .. tostring(seed)))
    local shift = Traits.temperament[tostring(temperament or "seasoned")] or {}
    local result = {}
    for _, name in ipairs(Traits.names) do
        -- sum of three uniforms: a soft bell around the prior
        local noise = (rand() + rand() + rand() - 1.5) * 32
        result[name] = ZS.round(ZS.clamp(Traits.prior(register, name) + (shift[name] or 0) + noise, 0, 100))
    end
    return result
end

-- A short, honest-ish description for the panel (only coarse buckets).
function Traits.describe(traits)
    local words = {}
    if traits.sociability >= 70 then words[#words + 1] = "sociable" end
    if traits.sociability <= 30 then words[#words + 1] = "loner" end
    if traits.courage >= 70 then words[#words + 1] = "brave" end
    if traits.courage <= 30 then words[#words + 1] = "timid" end
    if traits.diligence >= 70 then words[#words + 1] = "hardworking" end
    if traits.diligence <= 30 then words[#words + 1] = "lazy" end
    if traits.volatility >= 70 then words[#words + 1] = "hot-headed" end
    return words
end

return Traits
