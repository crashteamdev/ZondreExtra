--[[
    PZM_OutfitPriority.lua
    Author: SiaCatty

    Server-side compatibility policy for persistent outfits owned by other mods.
]]

require "PZTheMutants/PZM_Logger"

PZTheMutants.OutfitPriority = PZTheMutants.OutfitPriority or {}

local OutfitPriority = PZTheMutants.OutfitPriority
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "OutfitPriority"
local MOD_ID = "ZondreTheMutants" -- Zondre: fork's activated Mod ID.
local CLOTHING_XML_PATH = "media/clothing/clothing.xml"

---@class PZMOutfitSource
---@field modId string
---@field order integer

---@type table<string, PZMOutfitSource>
local maleSourceByLowerName = {}

---@type table<string, PZMOutfitSource>
local femaleSourceByLowerName = {}

local initialized = false
local pzmOrder = nil


---@param value string
---@return string
local function PZM_trim(value)
    return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end


---@param reader BufferedReader
---@return string|nil
local function PZM_readAll(reader)
    local chunks = {}

    while true do
        local succeeded, line = pcall(function()
            return reader:readLine()
        end)

        if not succeeded then
            return nil
        end

        if line == nil then
            break
        end

        chunks[#chunks + 1] = tostring(line)
    end

    return table.concat(chunks, "\n")
end


---@param xml string
---@param blockTag string
---@param target table<string, PZMOutfitSource>
---@param modId string
---@param order integer
---@return integer count
local function PZM_collectOutfitSources(
    xml,
    blockTag,
    target,
    modId,
    order
)
    local count = 0
    local blockPattern =
        "<" .. blockTag .. "[^>]*>(.-)</" .. blockTag .. ">"

    for block in string.gmatch(xml, blockPattern) do
        local outfitName =
            string.match(block, "<m_Name[^>]*>%s*(.-)%s*</m_Name>")

        if outfitName ~= nil then
            outfitName = PZM_trim(outfitName)

            if outfitName ~= "" then
                -- OutfitManager processes mods in resolved load order and
                -- replaces an existing gender-specific outfit with the later
                -- definition. Assigning unconditionally mirrors that policy.
                target[string.lower(outfitName)] = {
                    modId = modId,
                    order = order,
                }

                count = count + 1
            end
        end
    end

    return count
end


---@param modId string
---@param order integer
---@return integer maleCount
---@return integer femaleCount
local function PZM_scanModClothing(modId, order)
    local opened, reader = pcall(
        getModFileReader,
        modId,
        CLOTHING_XML_PATH,
        false
    )

    if not opened or reader == nil then
        return 0, 0
    end

    local xml = PZM_readAll(reader)
    pcall(function()
        reader:close()
    end)

    if xml == nil then
        Logger.warn(
            LOG_SOURCE,
            "Failed reading clothing.xml; outfit source scan skipped: modId=%s",
            tostring(modId)
        )
        return 0, 0
    end

    -- Keep malformed/non-outfit files from producing accidental ownership.
    if not string.find(xml, "<outfitManager", 1, true)
        or not string.find(xml, "</outfitManager>", 1, true) then
        return 0, 0
    end

    local maleCount = PZM_collectOutfitSources(
        xml,
        "m_MaleOutfits",
        maleSourceByLowerName,
        modId,
        order
    )

    local femaleCount = PZM_collectOutfitSources(
        xml,
        "m_FemaleOutfits",
        femaleSourceByLowerName,
        modId,
        order
    )

    return maleCount, femaleCount
end


---Builds the effective mod source table once from the same resolved mod order used by OutfitManager. 
---A missing source entry therefore means the effective outfit definition is vanilla/game-owned for this compatibility policy.
---@return boolean
---@return string|nil reason
function OutfitPriority.start()
    if initialized then
        return true
    end

    local succeeded, activeMods = pcall(getActivatedMods)

    if not succeeded or activeMods == nil then
        return false, "activated-mod-list-unavailable"
    end

    maleSourceByLowerName = {}
    femaleSourceByLowerName = {}
    pzmOrder = nil

    local scannedMods = 0
    local scannedMaleOutfits = 0
    local scannedFemaleOutfits = 0

    for listIndex = 0, activeMods:size() - 1 do
        local modId = activeMods:get(listIndex)
        local order = listIndex + 1

        Logger.trace(
            LOG_SOURCE,
            "Resolved mod order: order=%s modId=%s",
            tostring(order),
            tostring(modId)
        )

        if modId == MOD_ID then
            pzmOrder = order
        end

        local maleCount, femaleCount =
            PZM_scanModClothing(modId, order)

        scannedMaleOutfits = scannedMaleOutfits + maleCount
        scannedFemaleOutfits = scannedFemaleOutfits + femaleCount
        scannedMods = scannedMods + 1
    end

    if pzmOrder == nil then
        maleSourceByLowerName = {}
        femaleSourceByLowerName = {}
        return false, "pzm-not-in-activated-mod-order"
    end

    initialized = true

    Logger.debug(
        LOG_SOURCE,
        "Outfit priority ready: pzmOrder=%s activeMods=%s maleDefinitions=%s femaleDefinitions=%s",
        tostring(pzmOrder),
        tostring(scannedMods),
        tostring(scannedMaleOutfits),
        tostring(scannedFemaleOutfits)
    )

    return true
end


---@return boolean
function OutfitPriority.isReady()
    return initialized and pzmOrder ~= nil
end


---Returns the effective source mod recorded for an outfit and gender.
---nil means no activated mod supplied that gender-specific definition, so the effective source is treated as vanilla/game-owned.
---@param outfitName string
---@param female boolean
---@return PZMOutfitSource|nil
function OutfitPriority.getSource(outfitName, female)
    if type(outfitName) ~= "string" or not OutfitPriority.isReady() then
        return nil
    end

    local sources = female and femaleSourceByLowerName
        or maleSourceByLowerName

    return sources[string.lower(outfitName)]
end


---Load-order replacement policy:
---  vanilla/game outfit                  -> allow
---  mod outfit before PZTheMutants       -> allow
---  PZTheMutants-owned definition         -> allow
---  mod outfit after PZTheMutants        -> protect
---
---if startup source reconstruction is unavailable, preserve the previous PZM behavior rather than disabling classification globally.
---@param outfitName string|nil
---@param female boolean
---@return boolean allowClassification
---@return PZMOutfitSource|nil source
function OutfitPriority.shouldAllowClassification(outfitName, female)
    if type(outfitName) ~= "string" or not OutfitPriority.isReady() then
        return true, nil
    end

    local source = OutfitPriority.getSource(outfitName, female)

    if source == nil then
        return true, nil
    end

    return source.order <= pzmOrder, source
end
