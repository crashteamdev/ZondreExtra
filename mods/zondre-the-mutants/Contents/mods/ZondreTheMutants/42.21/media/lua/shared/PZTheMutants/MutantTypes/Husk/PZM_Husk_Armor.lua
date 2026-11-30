--[[
    PZM_Husk_Armor.lua
    Author: SiaCatty

    Shared Husk runtime armor presentation helper.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.HuskArmor = PZTheMutants.HuskArmor or {}

local HuskArmor = PZTheMutants.HuskArmor

local HEAD_ARMOR_ITEM_TYPE = "PZTheMutants.HuskHeadArmor"

HuskArmor.HeadArmorItemType = HEAD_ARMOR_ITEM_TYPE

---@param itemVisuals ItemVisuals
---@param itemType string
---@return integer|nil
local function PZM_findItemVisualIndex(itemVisuals, itemType)
    for i = 0, itemVisuals:size() - 1 do
        local itemVisual = itemVisuals:get(i)

        if itemVisual ~= nil
            and itemVisual:getItemType() == itemType then
            return i
        end
    end

    return nil
end

---@param zombie IsoZombie
---@return boolean
function HuskArmor.hasHeadArmor(zombie)
    if zombie == nil then
        return false
    end

    local itemVisuals = zombie:getItemVisuals()

    if itemVisuals == nil then
        return false
    end

    return PZM_findItemVisualIndex(
        itemVisuals,
        HEAD_ARMOR_ITEM_TYPE
    ) ~= nil
end

---Ensures that the Husk head armor ItemVisual exists.
---Safe to call repeatedly.
---@param zombie IsoZombie
---@return boolean success
---@return string|nil reason
function HuskArmor.ensureHeadArmor(zombie)
    if zombie == nil then
        return false, "zombie is nil"
    end

    local itemVisuals = zombie:getItemVisuals()

    if itemVisuals == nil then
        return false, "item visuals are unavailable"
    end

    if PZM_findItemVisualIndex(
        itemVisuals,
        HEAD_ARMOR_ITEM_TYPE
    ) ~= nil then
        return true, nil
    end

    local scriptItem =
        ScriptManager.instance:FindItem(
            HEAD_ARMOR_ITEM_TYPE
        )

    if scriptItem == nil then
        return false,
            "head armor script item is unavailable: "
                .. HEAD_ARMOR_ITEM_TYPE
    end

    local humanVisual = zombie:getHumanVisual()

    if humanVisual == nil then
        return false, "human visual is unavailable"
    end

    local itemVisual =
        humanVisual:addClothingItem(
            itemVisuals,
            scriptItem
        )

    if itemVisual == nil then
        return false,
            "failed to add Husk head armor ItemVisual"
    end

    -- zombie:resetModelNextFrame()

    return true, nil
end

---Removes all Husk head armor ItemVisual instances.
---Safe to call when no armor is present.
---@param zombie IsoZombie
---@return boolean success
function HuskArmor.removeHeadArmor(zombie)
    if zombie == nil then
        return false
    end

    local itemVisuals = zombie:getItemVisuals()

    if itemVisuals == nil then
        return false
    end

    local removed = false

    for i = itemVisuals:size() - 1, 0, -1 do
        local itemVisual = itemVisuals:get(i)

        if itemVisual ~= nil
            and itemVisual:getItemType()
                == HEAD_ARMOR_ITEM_TYPE then
            itemVisuals:remove(i)
            removed = true
        end
    end

    --if removed then
    --    zombie:resetModelNextFrame()
    --end

    return true
end