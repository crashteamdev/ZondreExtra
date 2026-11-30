-- Zondre: what a cut takes with it, and weapon rules.
-- Weapon kind and decapitation chance are the original's. Gear handling is new:
-- gear on a lost part is matched once (gearOnPart) and then, by the
-- RemovedGear sandbox option, goes into the corpse's inventory, is destroyed,
-- or stays on the body. Long-sleeved clothes are no longer destroyed on death
-- (stump masks hide the sleeve now), hoods are no longer taken by a
-- decapitation, and items stuck in the head (a player's knife in the jaw) are
-- never destroyed.
require "ZD_Shared"

ZD_Impact = ZD_Impact or {}
local I = ZD_Impact
local ZD = ZombieDismemberment

local function norm(value)
    local s = string.lower(tostring(value or ""))
    s = s:match("([^.:/]+)$") or s
    return (s:gsub("[^%w]", ""))
end

local function contains(text, needle)
    return text ~= nil and string.find(text, needle, 1, true) ~= nil
end

local function ours(itemType)
    return string.find(tostring(itemType or ""), "ZombieDismemberment.", 1, true) == 1
end

-- predicates (itemType, bodyLocationName) ----------------------------------------

function I.isFootwear(itemType, location)
    if ours(itemType) then return false end
    local loc = norm(location)
    if loc == "shoes" or loc == "boots" or loc == "footwear" then return true end
    local t = norm(itemType)
    return t:find("^shoe") ~= nil or t:find("^boot") ~= nil
end

-- Zondre: JacketHat / JacketHat_Bulky / SweaterHat removed: they are the whole
-- jacket or hoodie (hood up), not a head accessory.
local HEAD_LOCS = {
    hat = true, fullhat = true, mask = true, maskeyes = true, maskfull = true,
    eyes = true, lefteye = true, righteye = true, ears = true, eartop = true, nose = true,
    lefteyebrow = true, righteyebrow = true, lip = true, tongue = true,
    neck = true, necktexture = true, necklace = true, necklacelong = true,
    makeupfullface = true, makeupeyes = true, makeupeyesshadow = true, makeuplips = true,
}

local function isHeadDamage(t)
    if not t:find("^zeddmg") then return false end
    local damage = t:sub(7)
    return damage:find("^head") ~= nil or damage:find("^skull") ~= nil
        or damage:find("^faceskull") ~= nil or damage:find("^shotgunface") ~= nil
        or damage:find("^bulletforehead") ~= nil or damage:find("^bulletface") ~= nil
        or damage == "bulletlefttemple" or damage == "bulletrighttemple"
        or damage:find("^mouth") ~= nil or damage:find("^neck") ~= nil
        or damage == "nochin" or damage == "nonose" or damage:find("^noear") ~= nil
end

function I.isHeadAccessory(itemType, location)
    if ours(itemType) then return false end
    if HEAD_LOCS[norm(location)] then return true end
    local t = norm(itemType)
    return isHeadDamage(t) or t:find("^nosestud") ~= nil
        or t:find("^hat") ~= nil or t:find("^helmet") ~= nil
        or t:find("^glasses") ~= nil or t:find("^earring") ~= nil
        or t:find("^mask") ~= nil or t:find("^bandagehead") ~= nil
        or t:find("^bandageneck") ~= nil or t:find("^woundhead") ~= nil
        or t:find("^woundneck") ~= nil
end

local ARM_LOCS = {
    L = {
        ForeArm = {
            LeftWrist = true, Left_MiddleFinger = true, Left_RingFinger = true,
            HandsLeft = true, Hands = true, ForeArm_Left = true,
        },
        UpperArm = {
            LeftWrist = true, Left_MiddleFinger = true, Left_RingFinger = true,
            HandsLeft = true, Hands = true, ForeArm_Left = true,
            Elbow_Left = true, LeftArm = true, ShoulderpadLeft = true,
        },
    },
    R = {
        ForeArm = {
            RightWrist = true, Right_MiddleFinger = true, Right_RingFinger = true,
            HandsRight = true, Hands = true, ForeArm_Right = true,
        },
        UpperArm = {
            RightWrist = true, Right_MiddleFinger = true, Right_RingFinger = true,
            HandsRight = true, Hands = true, ForeArm_Right = true,
            Elbow_Right = true, RightArm = true, ShoulderpadRight = true,
        },
    },
}

local LEG_LOCS = {
    L = {
        Thigh_Left = true, Knee_Left = true, Calf_Left = true, Calf_Left_Texture = true,
        Gaiter_Left = true, Shoes = true, Socks = true, AnkleHolster = true,
    },
    R = {
        Thigh_Right = true, Knee_Right = true, Calf_Right = true, Calf_Right_Texture = true,
        Gaiter_Right = true, Shoes = true, Socks = true, AnkleHolster = true,
    },
}

local function bandageOrWoundOnArm(itemType, side, cut)
    local low = string.lower(tostring(itemType or ""))
    local prefix = side == "L" and "left" or "right"
    if contains(low, "bandage_") then
        if contains(low, "bandage_" .. prefix .. "hand") or contains(low, "bandage_" .. prefix .. "lowerarm") then
            return true
        end
        return cut == "UpperArm" and contains(low, "bandage_" .. prefix .. "upperarm")
    end
    if contains(low, "wound_") then
        local s = side == "L" and "l" or "r"
        if contains(low, "wound_" .. s .. "hand_") or contains(low, "wound_" .. s .. "forearm_") then
            return true
        end
        return cut == "UpperArm" and contains(low, "wound_" .. s .. "uarm_")
    end
    return false
end

local function bandageOnLeg(itemType, side)
    local low = string.lower(tostring(itemType or ""))
    if not contains(low, "bandage_") then return false end
    local prefix = side == "L" and "left" or "right"
    return contains(low, "bandage_" .. prefix .. "upperleg")
        or contains(low, "bandage_" .. prefix .. "lowerleg")
        or contains(low, "bandage_" .. prefix .. "foot")
end

-- True when the item sits on a part this state has lost.
function I.onLostPart(state, itemType, location)
    if not itemType or ours(itemType) then return false end
    if ZD.validHead(state.Head) and I.isHeadAccessory(itemType, location) then return true end
    for _, side in ipairs({ "L", "R" }) do
        local cut = state[side]
        if ZD.validCut(cut) then
            local locs = ARM_LOCS[side][cut]
            if (location and locs[location]) or bandageOrWoundOnArm(itemType, side, cut) then return true end
        end
        if ZD.validLeg(state["Leg" .. side]) then
            if I.isFootwear(itemType, location) then return true end
            if location == "Skirt" or contains(string.lower(itemType), "skirt") then return true end
            if (location and LEG_LOCS[side][location]) or bandageOnLeg(itemType, side) then return true end
        end
    end
    return false
end

-- Bandages, wounds and zombie damage overlays: not gear, never looted.
function I.isOverlay(itemType, location)
    if location == "Bandage" or location == "Wound" or location == "ZedDmg" then return true end
    local low = string.lower(tostring(itemType or ""))
    return contains(low, "bandage_") or contains(low, "wound_") or contains(low, ".zeddmg")
end

local function locationName(location)
    if location == nil then return nil end
    local ok, name = pcall(function() return location:getTranslationName() end)
    if ok then return name end
end

function I.visualLocation(itemVisual)
    local ok, name = pcall(function()
        local si = itemVisual:getScriptItem()
        return si and locationName(si:getBodyLocation())
    end)
    if ok then return name end
end

-- Live zombie (client / singleplayer): takes the gear of lost parts off the
-- model. Returns the item types of real gear taken off (for corpse loot in
-- singleplayer). Overlays (wounds, bandages) always go.
function I.stripVisuals(zombie, state, policy)
    local removed = {}
    local function scan(list, isBody)
        if not list then return end
        for i = list:size() - 1, 0, -1 do
            local iv = list:get(i)
            local itemType = iv and iv:getItemType()
            local loc = iv and I.visualLocation(iv)
            if itemType and I.onLostPart(state, itemType, loc) then
                local overlay = isBody or I.isOverlay(itemType, loc)
                if overlay or policy ~= ZD.GEAR_KEEP then
                    list:remove(iv)
                    if not overlay then table.insert(removed, itemType) end
                end
            end
        end
    end
    pcall(function() scan(zombie:getItemVisuals(), false) end)
    pcall(function()
        local hv = zombie:getHumanVisual()
        scan(hv and hv:getBodyVisuals(), true)
    end)
    return removed
end

-- Dying zombie (server / singleplayer): gear of lost parts is taken off.
-- CORPSE: it stays in the inventory (looted from the corpse); DESTROY: gone;
-- KEEP: left on. Items stuck in the head are taken off a decapitated body but
-- never destroyed. `wornOnly` (a client's copy of a live zombie that renders
-- worn items): only the local worn list changes.
function I.stripWorn(character, state, policy, wornOnly)
    local changed = 0
    if wornOnly then
        local worn = character:getWornItems()
        if not worn or policy == ZD.GEAR_KEEP then return 0 end
        for i = worn:size() - 1, 0, -1 do
            local wi = worn:get(i)
            local item = wi and wi:getItem()
            local itemType = item and item:getFullType()
            if itemType and I.onLostPart(state, itemType, locationName(wi:getLocation())) then
                worn:remove(item)
                changed = changed + 1
            end
        end
        return changed
    end
    local inv = character:getInventory()
    local worn = character:getWornItems()
    if worn and policy ~= ZD.GEAR_KEEP then
        for i = worn:size() - 1, 0, -1 do
            local wi = worn:get(i)
            local item = wi and wi:getItem()
            local itemType = item and item:getFullType()
            if itemType and I.onLostPart(state, itemType, locationName(wi:getLocation())) then
                worn:remove(item)
                if policy == ZD.GEAR_DESTROY or I.isOverlay(itemType, locationName(wi:getLocation())) then
                    if inv then inv:Remove(item) end
                elseif inv and not inv:contains(item) then
                    inv:AddItem(item)
                end
                changed = changed + 1
            end
        end
    end
    if ZD.validHead(state.Head) then
        local attached = character:getAttachedItems()
        if attached then
            for i = attached:size() - 1, 0, -1 do
                local ai = attached:get(i)
                local where = string.lower(tostring(ai:getLocation() or ""))
                if contains(where, "head") or contains(where, "jaw") or contains(where, "mouth") then
                    local item = ai:getItem()
                    attached:remove(item)
                    if inv and item and not inv:contains(item) then inv:AddItem(item) end
                    changed = changed + 1
                end
            end
        end
        pcall(function() character:setJawStabAttach(false) end)
    end
    return changed
end

-- weapons ---------------------------------------------------------------------------

function I.weaponKind(weapon)
    if not weapon or not instanceof(weapon, "HandWeapon") then return nil end
    local kind
    if weapon:isRanged() then
        local ammo = weapon:getAmmoType()
        if ammo and norm(ammo:getTranslationName()) == "shotgunshells" then kind = "Shotgun" end
    else
        local si = weapon:getScriptItem()
        if si and si:containsWeaponCategory(WeaponCategory.LONG_BLADE) then kind = "LongBlade"
        elseif si and si:containsWeaponCategory(WeaponCategory.AXE) then kind = "Axe" end
    end
    return kind
end

function I.decapitationChance(attacker, kind, baseChance, useStrength)
    local chance = math.max(0, math.min(100, tonumber(baseChance) or 5))
    if chance == 0 or chance == 100 then return chance end
    if useStrength and kind ~= "Shotgun" then
        local strength = attacker and tonumber(attacker:getPerkLevel(Perks.Strength)) or 5
        strength = math.max(0, math.min(10, strength))
        chance = chance * (0.5 + 0.1 * strength)
    end
    return math.max(0, math.min(100, chance))
end

return I
