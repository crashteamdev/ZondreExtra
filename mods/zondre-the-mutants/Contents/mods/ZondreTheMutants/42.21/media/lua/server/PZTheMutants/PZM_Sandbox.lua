--[[
    PZM_Sandbox.lua
    Author: SiaCatty

    Server-side normalization of Mutant sandbox settings.
]]

require "PZTheMutants/PZM_Definitions"

PZTheMutants.Sandbox = PZTheMutants.Sandbox or {}

local Sandbox = PZTheMutants.Sandbox

local VARIANT_COUNT = PZTheMutants.PERSISTENT_OUTFIT_VARIANT_COUNT

local MAX_TOTAL_PERCENTAGE = 100
local DEFAULT_PUKER_PERCENTAGE = 0.0
local DEFAULT_HUSK_PERCENTAGE = 0.0
local DEFAULT_SKITTER_PERCENTAGE = 0.0
local DEFAULT_WRECKER_PERCENTAGE = 0.0
local DEFAULT_LEAPER_PERCENTAGE = 0.0
local DEFAULT_WEEPER_PERCENTAGE = 0.0
local FLOAT_EPSILON = 0.000001

assert(
    type(VARIANT_COUNT) == "number"
        and VARIANT_COUNT >= 1,
    "PZM_Sandbox.lua: invalid persistent variant count"
)

local spawnOptions = {
    {
        mutantType = PZTheMutants.MutantTypes.PUKER,
        sandboxKey = "PukerSpawnPercentage",
        defaultPercentage = DEFAULT_PUKER_PERCENTAGE,
    },
    {
        mutantType = PZTheMutants.MutantTypes.HUSK,
        sandboxKey = "HuskSpawnPercentage",
        defaultPercentage = DEFAULT_HUSK_PERCENTAGE,
    },
    {
        mutantType = PZTheMutants.MutantTypes.SKITTER,
        sandboxKey = "SkitterSpawnPercentage",
        defaultPercentage = DEFAULT_SKITTER_PERCENTAGE,
    },
    {
        mutantType = PZTheMutants.MutantTypes.WRECKER,
        sandboxKey = "WreckerSpawnPercentage",
        defaultPercentage = DEFAULT_WRECKER_PERCENTAGE,
    },
    {
        mutantType = PZTheMutants.MutantTypes.LEAPER,
        sandboxKey = "LeaperSpawnPercentage",
        defaultPercentage = DEFAULT_LEAPER_PERCENTAGE,
    },
    {
        mutantType = PZTheMutants.MutantTypes.WEEPER,
        sandboxKey = "WeeperSpawnPercentage",
        defaultPercentage = DEFAULT_WEEPER_PERCENTAGE,
    },
}


local function clampPercentage(percentage)
    if type(percentage) ~= "number"
        or percentage ~= percentage then
        return 0
    end

    if percentage < 0 then
        return 0
    end

    if percentage > MAX_TOTAL_PERCENTAGE then
        return MAX_TOTAL_PERCENTAGE
    end

    return percentage
end


local function getRawSpawnPercentages()
    local rawPercentages = {}
    local sandboxValues =
        SandboxVars and SandboxVars.PZTheMutants

    for _, option in ipairs(spawnOptions) do
        local percentage = option.defaultPercentage

        if sandboxValues ~= nil
            and sandboxValues[option.sandboxKey] ~= nil then
            percentage = sandboxValues[option.sandboxKey]
        end

        rawPercentages[option.mutantType] = percentage
    end

    return rawPercentages
end


function Sandbox.normalizeSpawnPercentages(rawPercentages)
    if type(rawPercentages) ~= "table" then
        rawPercentages = {}
    end

    local entries = {}
    local totalPercentage = 0

    for index, option in ipairs(spawnOptions) do
        local percentage =
            clampPercentage(
                rawPercentages[option.mutantType]
            )

        local entry = {
            mutantType = option.mutantType,
            order = index,
            percentage = percentage,
            baseSlotCount = 0,
            remainder = 0,
        }

        entries[#entries + 1] = entry
        totalPercentage = totalPercentage + percentage
    end

    local scale = 1

    if totalPercentage > MAX_TOTAL_PERCENTAGE then
        scale =
            MAX_TOTAL_PERCENTAGE / totalPercentage
    end

    local slotCounts = {}
    local totalExactSlots = 0
    local totalBaseSlots = 0

    for _, entry in ipairs(entries) do
        local scaledPercentage =
            entry.percentage * scale

        local exactSlotCount =
            scaledPercentage
            * VARIANT_COUNT
            / MAX_TOTAL_PERCENTAGE

        entry.baseSlotCount =
            math.floor(exactSlotCount)

        entry.remainder =
            exactSlotCount - entry.baseSlotCount

        slotCounts[entry.mutantType] =
            entry.baseSlotCount

        totalExactSlots =
            totalExactSlots + exactSlotCount

        totalBaseSlots =
            totalBaseSlots + entry.baseSlotCount
    end

    local targetSlotCount =
        math.floor(totalExactSlots + 0.5)

    targetSlotCount =
        math.min(targetSlotCount, VARIANT_COUNT)

    local remainingSlots =
        targetSlotCount - totalBaseSlots

    -- Largest-remainder allocation preserves the requested proportions while producing an exact integer slot total.
    table.sort(entries, function(a, b)
        if math.abs(a.remainder - b.remainder)
            <= FLOAT_EPSILON then
            return a.order < b.order
        end

        return a.remainder > b.remainder
    end)

    for index = 1, remainingSlots do
        local entry = entries[index]

        slotCounts[entry.mutantType] =
            slotCounts[entry.mutantType] + 1
    end

    return slotCounts
end


function Sandbox.getClassificationSlotCounts()
    return Sandbox.normalizeSpawnPercentages(
        getRawSpawnPercentages()
    )
end