--[[
    PZM_Classification.lua
    Author: SiaCatty

    Deterministic Mutant classification by persistent outfit variant.
]]

require "PZTheMutants/PZM_Definitions"

PZTheMutants.Classification = PZTheMutants.Classification or {}

local Classification = PZTheMutants.Classification

--500
local VARIANT_COUNT = PZTheMutants.PERSISTENT_OUTFIT_VARIANT_COUNT

assert(
    type(VARIANT_COUNT) == "number"
        and VARIANT_COUNT >= 1,
    "PZM_Classification.lua: invalid persistent variant count"
)

local classificationOrder = {
    PZTheMutants.MutantTypes.PUKER,
    PZTheMutants.MutantTypes.HUSK,
    PZTheMutants.MutantTypes.SKITTER,
    PZTheMutants.MutantTypes.WRECKER,
    PZTheMutants.MutantTypes.LEAPER,
    PZTheMutants.MutantTypes.WEEPER,
}

local classificationTable = {}
local configured = false


local function sanitizeSlotCount(slotCount)
    if type(slotCount) ~= "number"
        or slotCount ~= slotCount
        or slotCount <= 0 then
        return 0
    end

    if slotCount >= VARIANT_COUNT then
        return VARIANT_COUNT
    end

    return math.floor(slotCount + 0.5)
end


local function getVariantForSlotIndex(slotIndex)
    -- useSeed=false persistent outfits always use variant 1.
    -- Keep variant 1 outside the Mutant range unless all 500 are occupied. 
    if slotIndex == VARIANT_COUNT then
        return 1
    end

    return slotIndex + 1
end


function Classification.rebuild(normalizedSlotCounts)
    if type(normalizedSlotCounts) ~= "table" then
        normalizedSlotCounts = {}
    end

    local newClassificationTable = {}
    local assignedSlotCount = 0

    for _, mutantType in ipairs(classificationOrder) do
        local requestedSlotCount =
            sanitizeSlotCount(
                normalizedSlotCounts[mutantType]
            )

        local remainingSlotCount =
            VARIANT_COUNT - assignedSlotCount

        local allocatedSlotCount =
            math.min(
                requestedSlotCount,
                remainingSlotCount
            )

        for _ = 1, allocatedSlotCount do
            local slotIndex = assignedSlotCount + 1
            local variant =
                getVariantForSlotIndex(slotIndex)

            newClassificationTable[variant] = mutantType
            assignedSlotCount = assignedSlotCount + 1
        end
    end

    classificationTable = newClassificationTable
    configured = true

    return assignedSlotCount
end


function Classification.getTypeForVariant(variant)
    if configured ~= true then
        return nil
    end

    if type(variant) ~= "number"
        or variant ~= math.floor(variant)
        or variant < 1
        or variant > VARIANT_COUNT then
        return nil
    end

    return classificationTable[variant]
end


function Classification.isConfigured()
    return configured
end