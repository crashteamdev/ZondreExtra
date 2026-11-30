-- Loot rolled for abstract (off-screen) supply runs and the abstract farm.
-- Item types are checked against the script manager before use, so a type that
-- does not exist in this build is skipped instead of breaking the run.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Loot = {}
ZS.Loot = Loot

-- { fullType, weight }
Loot.tables = {
    food = {
        { "Base.TinnedBeans", 10 }, { "Base.CannedCorn", 8 }, { "Base.CannedPeas", 8 }, { "Base.TinnedSoup", 8 },
        { "Base.CannedChili", 6 }, { "Base.CannedTomato", 6 }, { "Base.CannedCarrots2", 6 }, { "Base.Crisps", 5 },
        { "Base.Cereal", 5 }, { "Base.Rice", 5 }, { "Base.Pasta", 5 }, { "Base.PeanutButter", 4 },
        { "Base.Crackers", 5 }, { "Base.Chocolate", 4 }, { "Base.TunaTin", 6 }, { "Base.CannedSardines", 5 },
        { "Base.DriedBlackBeans", 3 }, { "Base.Honey", 2 }, { "Base.Apple", 4 }, { "Base.Potato", 4 },
    },
    water = {
        { "Base.WaterBottle", 10 }, { "Base.PopBottle", 4 }, { "Base.Pop", 4 }, { "Base.JuiceBox", 4 },
        { "Base.WaterPurificationTablets", 2 },
    },
    medical = {
        { "Base.Bandage", 10 }, { "Base.AlcoholWipes", 6 }, { "Base.Disinfectant", 5 }, { "Base.Pills", 5 },
        { "Base.PillsBeta", 3 }, { "Base.PillsAntiDep", 2 }, { "Base.Antibiotics", 2 }, { "Base.SutureNeedle", 3 },
        { "Base.Splint", 3 }, { "Base.Tweezers", 2 }, { "Base.AdhesiveBandageBox", 2 },
    },
    ammo = {
        { "Base.Bullets9mmBox", 8 }, { "Base.ShotgunShellsBox", 7 }, { "Base.Bullets38Box", 5 },
        { "Base.Bullets45Box", 4 }, { "Base.Bullets44Box", 3 }, { "Base.223Box", 3 }, { "Base.308Box", 3 },
        { "Base.556Box", 2 }, { "Base.Bullets9mm", 10 }, { "Base.ShotgunShells", 8 },
    },
    weapons = {
        { "Base.BaseballBat", 8 }, { "Base.Crowbar", 6 }, { "Base.KitchenKnife", 8 }, { "Base.HuntingKnife", 5 },
        { "Base.Machete", 3 }, { "Base.Axe", 3 }, { "Base.Hammer", 6 }, { "Base.Pistol", 2 },
        { "Base.Shotgun", 1 }, { "Base.Revolver", 1 }, { "Base.Pipe", 5 }, { "Base.Shovel", 4 },
    },
    tools = {
        { "Base.Hammer", 8 }, { "Base.Screwdriver", 8 }, { "Base.Saw", 6 }, { "Base.Wrench", 5 },
        { "Base.PipeWrench", 3 }, { "Base.HandShovel", 4 }, { "Base.GardenSaw", 3 }, { "Base.Sledgehammer", 1 },
        { "Base.Rope", 5 }, { "Base.Flashlight", 6 }, { "Base.Battery", 8 }, { "Base.Lighter", 6 },
        { "Base.Matches", 6 }, { "Base.Needle", 4 }, { "Base.Thread", 5 },
    },
    materials = {
        { "Base.Plank", 12 }, { "Base.Nails", 10 }, { "Base.Screws", 6 }, { "Base.SheetMetal", 3 },
        { "Base.Wire", 4 }, { "Base.DuctTape", 6 }, { "Base.Glue", 4 }, { "Base.ScrapMetal", 5 },
        { "Base.Log", 3 }, { "Base.Garbagebag", 4 },
    },
    -- produce of the abstract farm
    farm = {
        { "Base.Potato", 10 }, { "Base.Carrots", 8 }, { "Base.Cabbage", 6 }, { "Base.Tomato", 6 },
        { "Base.Lettuce", 5 }, { "Base.Corn", 4 }, { "Base.Strewberrie", 3 }, { "Base.RedRadish", 5 },
    },
}

Loot.share = { food = 0.3, water = 0.15, medical = 0.15, ammo = 0.1, weapons = 0.1, tools = 0.1, materials = 0.1 }

local valid = {}

function Loot.exists(fullType)
    if valid[fullType] ~= nil then return valid[fullType] end
    local ok, found = pcall(function() return getScriptManager():FindItem(fullType) end)
    local answer
    if not ok then
        answer = true -- no script manager (tests): trust the table
    else
        answer = found ~= nil
    end
    valid[fullType] = answer
    return answer
end

function Loot.pickFrom(list, roll)
    local total = 0
    for _, row in ipairs(list) do
        if Loot.exists(row[1]) then total = total + row[2] end
    end
    if total <= 0 then return nil end
    local target = (roll or ZS.chance()) * total
    for _, row in ipairs(list) do
        if Loot.exists(row[1]) then
            target = target - row[2]
            if target < 0 then return row[1] end
        end
    end
    return nil
end

function Loot.categoryFor(cat, roll)
    if cat ~= "any" and Loot.tables[cat] ~= nil then return cat end
    local target = roll or ZS.chance()
    for _, name in ipairs({ "food", "water", "medical", "ammo", "weapons", "tools", "materials" }) do
        target = target - Loot.share[name]
        if target < 0 then return name end
    end
    return "food"
end

local KIND_ORDER = { "food", "water", "medical", "ammo", "weapons", "tools", "materials" }
local byType

-- Which supply category an item belongs to (for trading): our tables first, then
-- the item's display category. nil when it is none of them.
function Loot.kindOf(fullType, category, hunger)
    if byType == nil then
        byType = {}
        for _, kind in ipairs(KIND_ORDER) do
            for _, row in ipairs(Loot.tables[kind]) do
                if byType[row[1]] == nil then byType[row[1]] = kind end
            end
        end
        for _, row in ipairs(Loot.tables.farm) do byType[row[1]] = byType[row[1]] or "food" end
    end
    if fullType ~= nil and byType[tostring(fullType)] ~= nil then return byType[tostring(fullType)] end
    local c = string.lower(tostring(category or ""))
    local t = string.lower(tostring(fullType or ""))
    if string.find(c, "ammo", 1, true) or string.find(t, "bullets", 1, true) or string.find(t, "shells", 1, true) then
        return "ammo"
    end
    if string.find(c, "firstaid", 1, true) or string.find(c, "medical", 1, true) then return "medical" end
    if string.find(c, "weapon", 1, true) then return "weapons" end
    if string.find(c, "water", 1, true) or string.find(t, "water", 1, true) then return "water" end
    if c == "food" or (tonumber(hunger) or 0) < 0 then return "food" end
    if string.find(c, "tool", 1, true) then return "tools" end
    if string.find(c, "material", 1, true) or string.find(c, "junk", 1, true) then return "materials" end
    return nil
end

-- n item types of a category (or "any")
function Loot.roll(cat, n)
    local result = {}
    for _ = 1, math.max(0, math.floor(n or 0)) do
        local category = Loot.categoryFor(cat)
        local item = Loot.pickFrom(Loot.tables[category] or Loot.tables.food)
        if item ~= nil then result[#result + 1] = item end
    end
    return result
end

return Loot
