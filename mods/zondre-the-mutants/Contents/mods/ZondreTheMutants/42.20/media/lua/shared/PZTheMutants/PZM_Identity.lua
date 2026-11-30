--[[
    PZM_Identity.lua
    Author: SiaCatty

    Shared helpers for interpreting persistent Mutant identity.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/ZTM_ForeignActors"

PZTheMutants.Identity = PZTheMutants.Identity or {}

local Identity = PZTheMutants.Identity

local OUTFIT_PREFIX = PZTheMutants.PERSISTENT_OUTFIT_PREFIX
local VARIANT_COUNT = PZTheMutants.PERSISTENT_OUTFIT_VARIANT_COUNT
local VARIANT_MODULUS = 32768
local OUTFIT_INDEX_DIVISOR = 65536
local SIGNED_INT_BIT = 2147483648

local mutantTypeByOutfit = {
    [PZTheMutants.Outfits.PUKER] = PZTheMutants.MutantTypes.PUKER,
    [PZTheMutants.Outfits.HUSK] = PZTheMutants.MutantTypes.HUSK,
    [PZTheMutants.Outfits.SKITTER] = PZTheMutants.MutantTypes.SKITTER,
    [PZTheMutants.Outfits.WRECKER] = PZTheMutants.MutantTypes.WRECKER,
    [PZTheMutants.Outfits.LEAPER] = PZTheMutants.MutantTypes.LEAPER,
    [PZTheMutants.Outfits.WEEPER] = PZTheMutants.MutantTypes.WEEPER,
}

---@type table<string, integer>
local outfitIndexByLowerName = {}

---@type table<integer, string>
local outfitNameByIndex = {}

---@type table<integer, string>
local mutantTypeByOutfitIndex = {}

local outfitIndexLookupAttempted = false
local outfitIndexLookupReady = false

-- Lua cannot query PersistentOutfits.Data.useSeed directly.
-- Add known useSeed=false custom outfits here.
local nonSeededOutfits = {
    ReanimatedPlayer = true,
}


---@param outfits ArrayList<string>
---@param nextOutfitIndex integer
---@param newIndexByLowerName table<string, integer>
---@param newNameByIndex table<integer, string>
---@return integer nextOutfitIndex
local function PZM_appendUniqueOutfits(
    outfits,
    nextOutfitIndex,
    newIndexByLowerName,
    newNameByIndex
)
    for listIndex = 0, outfits:size() - 1 do
        local outfitName = outfits:get(listIndex)

        if type(outfitName) == "string" then
            local lowerName = string.lower(outfitName)

            -- PersistentOutfits uses a case-insensitive TreeMap. Female
            -- outfits are inserted first, followed by male-only outfits.
            if newIndexByLowerName[lowerName] == nil then
                newIndexByLowerName[lowerName] = nextOutfitIndex
                newNameByIndex[nextOutfitIndex] = outfitName
                nextOutfitIndex = nextOutfitIndex + 1
            end
        end
    end

    return nextOutfitIndex
end


---Reconstructs PersistentOutfits' indices from OutfitManager's sorted lists.
---@return boolean
function Identity.initializeOutfitIndexLookup()
    if outfitIndexLookupReady then
        return true
    end

    outfitIndexLookupAttempted = true

    local femaleSucceeded, femaleOutfits =
        pcall(getAllOutfits, true)
    local maleSucceeded, maleOutfits =
        pcall(getAllOutfits, false)

    if not femaleSucceeded
        or not maleSucceeded
        or femaleOutfits == nil
        or maleOutfits == nil then
        return false
    end

    local newIndexByLowerName = {}
    local newNameByIndex = {}
    local nextOutfitIndex = 0

    nextOutfitIndex = PZM_appendUniqueOutfits(
        femaleOutfits,
        nextOutfitIndex,
        newIndexByLowerName,
        newNameByIndex
    )

    PZM_appendUniqueOutfits(
        maleOutfits,
        nextOutfitIndex,
        newIndexByLowerName,
        newNameByIndex
    )

    local newMutantTypeByIndex = {}

    for outfitName, mutantType in pairs(mutantTypeByOutfit) do
        local outfitIndex =
            newIndexByLowerName[string.lower(outfitName)]

        -- An absent declared Mutant outfit means the reconstructed lookup cannot safely validate assignments.
        -- Keep the old state untouched.
        if outfitIndex == nil then
            return false
        end

        newMutantTypeByIndex[outfitIndex] = mutantType
    end

    outfitIndexByLowerName = newIndexByLowerName
    outfitNameByIndex = newNameByIndex
    mutantTypeByOutfitIndex = newMutantTypeByIndex
    outfitIndexLookupReady = true

    return true
end


---@return boolean
function Identity.ensureOutfitIndexLookup()
    if outfitIndexLookupReady then
        return true
    end

    if outfitIndexLookupAttempted then
        return false
    end

    return Identity.initializeOutfitIndexLookup()
end


---@return boolean
function Identity.isOutfitIndexLookupReady()
    return outfitIndexLookupReady
end


function Identity.isOwnedOutfitName(outfitName)
    if type(outfitName) ~= "string" then
        return false
    end

    return string.sub(outfitName, 1, #OUTFIT_PREFIX) == OUTFIT_PREFIX
end


function Identity.getMutantTypeForOutfit(outfitName)
    if type(outfitName) ~= "string" then
        return nil
    end

    return mutantTypeByOutfit[outfitName]
end


---Extracts the zero-based PersistentOutfits.Data index.
---
---The signed female bit is removed by adding 2^31 to a negative Java int.
---The fallen-hat bit lives below bit 16 and therefore does not affect the integer division.
---@param persistentOutfitID number
---@return integer|nil
function Identity.getPersistentOutfitIndex(persistentOutfitID)
    if type(persistentOutfitID) ~= "number"
        or persistentOutfitID ~= math.floor(persistentOutfitID)
        or persistentOutfitID == 0
        or persistentOutfitID < -2147483648
        or persistentOutfitID > 2147483647 then
        return nil
    end

    local normalizedID = persistentOutfitID

    if normalizedID < 0 then
        normalizedID = normalizedID + SIGNED_INT_BIT
    end

    return math.floor(normalizedID / OUTFIT_INDEX_DIVISOR)
end


---@param persistentOutfitID number
---@return string|nil
function Identity.getOutfitNameForPersistentOutfitID(persistentOutfitID)
    if not Identity.ensureOutfitIndexLookup() then
        return nil
    end

    local outfitIndex =
        Identity.getPersistentOutfitIndex(persistentOutfitID)

    if outfitIndex == nil then
        return nil
    end

    return outfitNameByIndex[outfitIndex]
end


---@param mutantType string
---@return integer|nil
function Identity.getOutfitIndexForMutantType(mutantType)
    if type(mutantType) ~= "string"
        or not Identity.ensureOutfitIndexLookup() then
        return nil
    end

    for outfitName, mappedMutantType in pairs(mutantTypeByOutfit) do
        if mappedMutantType == mutantType then
            return outfitIndexByLowerName[string.lower(outfitName)]
        end
    end

    return nil
end


---@param persistentOutfitID number
---@return string|nil mutantType
function Identity.getMutantTypeForPersistentOutfitID(persistentOutfitID)
    if not Identity.ensureOutfitIndexLookup() then
        return nil
    end

    local outfitIndex =
        Identity.getPersistentOutfitIndex(persistentOutfitID)

    if outfitIndex == nil then
        return nil
    end

    return mutantTypeByOutfitIndex[outfitIndex]
end

function Identity.getPersistentVariant(persistentOutfitID)
    if type(persistentOutfitID) ~= "number"
        or persistentOutfitID == 0 then
        return nil
    end

    -- Persistent outfit ID layout:
    -- - bit 31: gender
    -- - bits 30-16: outfit index
    -- - bit 15: fallen accessory flag (vanilla name: NO_HAT_BIT)
    -- - bits 14-0: variant
    local variant = persistentOutfitID % VARIANT_MODULUS

    -- PZ Lua may preserve the negative sign when applying modulo to a signed female persistent outfit ID.
    if variant < 0 then
        variant = variant + VARIANT_MODULUS
    end

    if variant < 1 or variant > VARIANT_COUNT then
        return nil
    end

    return variant
end


function Identity.isExcludedOutfitName(outfitName)
    if type(outfitName) ~= "string" then
        return false
    end

    return nonSeededOutfits[outfitName] == true
end


function Identity.matchesMutantType(zombie, expectedMutantType)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return false end
    if zombie == nil or expectedMutantType == nil then
        return false
    end

    local actualMutantType =
        Identity.getMutantTypeForPersistentOutfitID(
            zombie:getPersistentOutfitID()
        )

    return actualMutantType ~= nil and actualMutantType == expectedMutantType
end
