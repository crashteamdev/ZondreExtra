-- The settlement economy (hourly, server): needs, two meals a day from the storage,
-- drinking water, beds, morale and people leaving when life there is miserable.
--
-- needs (0..100): food, water, rest, safety, comfort, social
-- morale = .30 food + .20 water + .15 safety + .15 comfort + .10 social + .10 health
--          + what they remember of the last days (ZS_Memories) - tiredness (ZS_Work)
-- What the base is built of (ZS_Buildings) adds comfort, safety and rain water;
-- a cook at a stove makes the food go further (ZS_Work).
-- When the storage is not loaded, meals become debt paid when it loads again.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Storage"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Buildings"
require "ZondreSettlement/ZS_Work"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members
local Storage = ZS.Storage
local Economy = ZS.Economy or { adapters = {}, metrics = { meals = 0, short = 0, left = 0 } }
ZS.Economy = Economy

Economy.settings = {
    mealHours = { [8] = true, [19] = true },
    foodDecayPerHour = 3.5,
    waterDecayPerHour = 4.5,
    mealFood = 50,           -- need points one full meal restores
    mealWater = 50,
    leaveMoraleBelow = 25,
    leaveAfterHours = 48,
    starveLeaveHours = 48,
    debtStarveHours = 48,
    ownersAwayFreezeHours = 2,
}

-- helpers ---------------------------------------------------------------------------------

local function call(object, method)
    return ZS.call(object, method)
end

-- hunger units an item gives (1 unit = 0.01 of a full belly); 0 for non-food
function Economy.foodValue(item)
    if type(Economy.adapters.foodValue) == "function" then return Economy.adapters.foodValue(item) end
    local hunger = tonumber(call(item, "getHungChange")) or 0
    if hunger >= 0 then return 0 end
    if call(item, "isRotten") == true then return 0 end
    if call(item, "isPoison") == true then return 0 end
    local fullType = tostring(call(item, "getFullType") or "")
    if string.find(fullType, "Seed", 1, true) then return 0 end
    return math.floor(-hunger * 100 + 0.5)
end

-- how soon an item spoils (higher = sooner); non-perishables last
local function spoilRank(item)
    local age = tonumber(call(item, "getAge")) or 0
    local limit = tonumber(call(item, "getOffAgeMax")) or 0
    if limit <= 0 or limit >= 1000000 then return -1 end
    return age / limit
end

local function is(object, class)
    local ok, value = pcall(function() return instanceof(object, class) end)
    return ok and value == true
end

-- tainted water is drunk only when there is a stove to boil it on
function Economy.canBoil(settlement)
    local b = settlement and settlement.buildings
    return b ~= nil and (tonumber(b.stoves) or 0) > 0
end

-- Litres of drinkable water in an item or a world object. World objects (wells,
-- barrels, collectors, sinks and toilets with water in the pipes) go through the
-- game's own water source calls; items through their fluid container.
function Economy.waterIn(object, boil)
    if type(Economy.adapters.waterIn) == "function" then return Economy.adapters.waterIn(object, boil) end
    local litres = 0
    if is(object, "IsoObject") then
        pcall(function()
            if object:isFloor() or object:hasWater() ~= true then return end
            if object:isTaintedWater() == true and not boil then return end
            litres = tonumber(object:getFluidAmount()) or 0
        end)
        return math.max(0, litres)
    end
    pcall(function()
        local fluid = object:getFluidContainer()
        if fluid == nil then return end
        local amount = tonumber(fluid:getAmount()) or 0
        if amount <= 0 then return end
        local drinkable, tainted = false, false
        pcall(function()
            local primary = fluid:getPrimaryFluid()
            local name = string.lower(tostring(primary and (primary:getFluidTypeString() or primary:toString()) or ""))
            if string.find(name, "water", 1, true) then drinkable = true end
            if string.find(name, "tainted", 1, true) then tainted = true end
        end)
        pcall(function() if fluid:isTainted() == true then tainted = true end end)
        if drinkable and (boil or not tainted) then litres = amount end
    end)
    return litres
end

function Economy.takeWater(object, litres)
    if type(Economy.adapters.takeWater) == "function" then return Economy.adapters.takeWater(object, litres) end
    local taken = 0
    if is(object, "IsoObject") then
        -- useFluid also syncs the object and tells the rain barrel system
        pcall(function() taken = tonumber(object:useFluid(litres)) or 0 end)
        return taken
    end
    pcall(function()
        local fluid = object:getFluidContainer()
        local amount = tonumber(fluid:getAmount()) or 0
        taken = math.min(amount, litres)
        if fluid.removeFluid ~= nil then fluid:removeFluid(taken) else fluid:adjustAmount(amount - taken) end
    end)
    if taken > 0 and ZS.isMPServer() and type(sendItemStats) == "function" then
        pcall(sendItemStats, object)
        Storage.resync(ZS.call(object, "getContainer"))
    end
    return taken
end

-- the wells, barrels, collectors and taps on the territory (and on the storage squares)
function Economy.waterObjects(settlement)
    if type(Economy.adapters.waterObjects) == "function" then return Economy.adapters.waterObjects(settlement) end
    local result = {}
    local points = {}
    for _, point in ipairs(settlement.storage or {}) do points[#points + 1] = point end
    for _, point in ipairs(settlement.buildings and settlement.buildings.collectorSpots or {}) do
        points[#points + 1] = point
    end
    for _, point in ipairs(Storage.waterSpots(settlement)) do points[#points + 1] = point end
    local seen = {}
    for _, point in ipairs(points) do
        local square = Storage.square(point)
        if square ~= nil then
            pcall(function()
                local objects = square:getObjects()
                for i = 0, objects:size() - 1 do
                    local object = objects:get(i)
                    if not seen[object] and Storage.isWaterSource(object) then
                        seen[object] = true
                        result[#result + 1] = object
                    end
                end
            end)
        end
    end
    return result
end

-- food --------------------------------------------------------------------------------------

-- Removes food worth `units` from the storage (spoiling first). Returns units eaten.
function Economy.eat(settlement, units)
    local candidates = {}
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            local value = Economy.foodValue(item)
            if value > 0 then candidates[#candidates + 1] = { item = item, container = container, value = value,
                rank = spoilRank(item) } end
        end
    end
    table.sort(candidates, function(a, b)
        if a.rank ~= b.rank then return a.rank > b.rank end
        return a.value < b.value
    end)
    local eaten = 0
    for _, row in ipairs(candidates) do
        if eaten >= units then break end
        if Storage.remove(row.container, row.item) then eaten = eaten + row.value end
    end
    return eaten
end

function Economy.drink(settlement, litres)
    local drunk, boil = 0, Economy.canBoil(settlement)
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            if drunk >= litres then return drunk end
            if Economy.waterIn(item, boil) > 0 then drunk = drunk + Economy.takeWater(item, litres - drunk) end
        end
    end
    for _, object in ipairs(Economy.waterObjects(settlement)) do
        if drunk >= litres then return drunk end
        if Economy.waterIn(object, boil) > 0 then drunk = drunk + Economy.takeWater(object, litres - drunk) end
    end
    return drunk
end

-- What the storage holds (for the panel and for "wealth").
function Economy.inventory(settlement)
    local food, water, items = 0, 0, 0
    local boil = Economy.canBoil(settlement)
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            items = items + 1
            food = food + Economy.foodValue(item)
            water = water + Economy.waterIn(item, boil)
        end
    end
    for _, object in ipairs(Economy.waterObjects(settlement)) do water = water + Economy.waterIn(object, boil) end
    return food, water, items
end

-- beds: counted with the rest of the base by ZS_Buildings (adapters.countBeds still overrides)

-- morale ---------------------------------------------------------------------------------------

function Economy.ownersOnline(settlement)
    local count = 0
    for _, player in ipairs(ZS.onlinePlayers()) do
        if Ledger.isOwner(settlement, player) then count = count + 1 end
    end
    return count
end

function Economy.morale(member, facts)
    local needs = member.needs or {}
    local health = 100
    local state = member.shellState
    if type(state) == "table" and tonumber(state.health) and tonumber(state.maximumHealth) and state.maximumHealth > 0 then
        health = 100 * state.health / state.maximumHealth
    end
    local value = 0.30 * (needs.food or 50) + 0.20 * (needs.water or 50) + 0.15 * (needs.safety or 50)
        + 0.15 * (needs.comfort or 50) + 0.10 * (needs.social or 50) + 0.10 * ZS.clamp(health, 0, 100)
    ZS.Memories.prune(member)
    value = value + ZS.Memories.effect(member) - ZS.Work.moralePenalty(member)
    return ZS.clamp(value, 0, 100)
end

function Economy.facts(settlement, members)
    local guards, present = 0, 0
    for _, member in ipairs(members) do
        if member.status == "active" then present = present + 1 end
        if member.status == "active" and ZS.Roles.watching(member) then guards = guards + 1 end
    end
    local economy = settlement.economy or {}
    return {
        safetyBonus = ZS.Buildings.safety(settlement), comfortBonus = ZS.Buildings.comfort(settlement),
        members = #members, present = present, guards = guards,
        beds = tonumber(settlement.beds) or 0,
        ownersOnline = Economy.ownersOnline(settlement),
        raidedRecently = (ZS.hours() - (tonumber(economy.lastAttackHours) or -1000)) < 24,
    }
end

function Economy.updateSoftNeeds(member, facts)
    local needs = member.needs
    local traits = member.traits or {}
    local safety = 45 + math.min(40, facts.guards * 15)
    if facts.raidedRecently then safety = safety - 30 end
    safety = safety + (facts.safetyBonus or 0)
    needs.safety = ZS.clamp(safety, 0, 100)
    local comfort = facts.members > 0 and (30 + 60 * math.min(1, facts.beds / facts.members)) or 50
    comfort = comfort + (facts.comfortBonus or 0)
    needs.comfort = ZS.clamp(comfort, 0, 100)
    local sociability = tonumber(traits.sociability) or 50
    local company = math.min(1, (facts.present - 1 + facts.ownersOnline) / 3)
    local social = 50 + (company - 0.5) * sociability
    -- friends nearby help, a rival under the same roof does not (ZS_Bonds)
    if ZS.Bonds ~= nil then social = social + ZS.Bonds.socialShift(member) end
    needs.social = ZS.clamp(social, 0, 100)
end

-- hourly ----------------------------------------------------------------------------------------

function Economy.mealFor(settlement, members)
    local economy = settlement.economy
    local eaters = {}
    for _, member in ipairs(members) do
        if member.status == "active" then eaters[#eaters + 1] = member end
    end
    if #eaters == 0 then return end
    Economy.metrics.meals = Economy.metrics.meals + 1
    local saving, cook = ZS.Work.cookSaving(settlement)
    local perMeal = ZS.getNumber("FoodPerMemberPerDay") / 2 * (1 - saving)
    local waterPerMeal = ZS.getNumber("WaterPerMemberPerDay") / 2
    local foodNeeded = math.max(0, perMeal * #eaters - (economy.foodCredit or 0))
    local waterNeeded = math.max(0, waterPerMeal * #eaters - (economy.waterCredit or 0))
    local foodShare, waterShare = 1, 1
    local consumedFood = 0
    if Storage.loaded(settlement) then
        local debtFood, debtWater = economy.foodDebt or 0, economy.waterDebt or 0
        local eaten = foodNeeded + debtFood > 0 and Economy.eat(settlement, foodNeeded + debtFood) or 0
        consumedFood = eaten
        local drunk = waterNeeded + debtWater > 0 and Economy.drink(settlement, waterNeeded + debtWater) or 0
        -- pay old debt first, then this meal
        local paidFood = math.min(eaten, debtFood)
        economy.foodDebt = debtFood - paidFood
        local mealFood = eaten - paidFood
        local paidWater = math.min(drunk, debtWater)
        economy.waterDebt = debtWater - paidWater
        local mealWater = drunk - paidWater
        economy.foodCredit = math.max(0, mealFood - foodNeeded)
        economy.waterCredit = math.max(0, mealWater - waterNeeded)
        foodShare = foodNeeded > 0 and math.min(1, mealFood / foodNeeded) or 1
        waterShare = waterNeeded > 0 and math.min(1, mealWater / waterNeeded) or 1
        economy.debtSinceHours = (economy.foodDebt or 0) > 0 and economy.debtSinceHours or nil
    else
        -- nobody can reach the storage right now: eat on credit
        economy.foodDebt = (economy.foodDebt or 0) + foodNeeded
        economy.waterDebt = (economy.waterDebt or 0) + waterNeeded
        economy.debtSinceHours = economy.debtSinceHours or ZS.hours()
        economy.foodCredit, economy.waterCredit = 0, 0
        local starving = ZS.hours() - economy.debtSinceHours >= Economy.settings.debtStarveHours
        foodShare = starving and 0 or 1
        waterShare = starving and 0 or 1
    end
    for _, member in ipairs(eaters) do
        member.needs.food = ZS.clamp(member.needs.food + Economy.settings.mealFood * foodShare, 0, 100)
        member.needs.water = ZS.clamp(member.needs.water + Economy.settings.mealWater * waterShare, 0, 100)
        if foodShare < 0.75 then
            ZS.Memories.add(member, "hungry_meal")
        elseif cook ~= nil and foodShare >= 0.9 and Storage.loaded(settlement) then
            ZS.Memories.add(member, "cooked_meal", { name = cook.name })
        elseif foodShare >= 1 and waterShare >= 1 and Storage.loaded(settlement) then
            ZS.Memories.add(member, "good_meal")
        end
    end
    if cook ~= nil and foodShare > 0 and Storage.loaded(settlement) then ZS.Work.onMealCooked(cook, consumedFood) end
    if foodShare < 0.75 then
        Economy.metrics.short = Economy.metrics.short + 1
        Ledger.journal(settlement.sid, "j_meal_short", {})
    end
    if waterShare < 0.75 then Ledger.journal(settlement.sid, "j_water_short", {}) end
end

function Economy.leaveCheck(member)
    if member.status ~= "active" then return false end
    if ZS.Loyalty ~= nil and ZS.Loyalty.bad(member) then
        -- schemers stay until they strike (ZS_Loyalty)
        if (member.needs.food or 0) > 5 then return false end
    end
    local now = ZS.hours()
    if (member.morale or 60) < Economy.settings.leaveMoraleBelow then
        member.miserableSince = member.miserableSince or now
    else
        member.miserableSince = nil
    end
    if (member.needs.food or 0) < 5 then
        member.starvingSince = member.starvingSince or now
        if now - member.starvingSince >= 6 and member.starvingNoted ~= true then
            member.starvingNoted = true
            Ledger.journal(member.sid, "j_starving", { name = member.name })
        end
    else
        member.starvingSince, member.starvingNoted = nil, nil
    end
    local leave = (member.miserableSince ~= nil and now - member.miserableSince >= Economy.settings.leaveAfterHours)
        or (member.starvingSince ~= nil and now - member.starvingSince >= Economy.settings.starveLeaveHours)
    -- a shelter-seeker moves on when they are back on their feet and not happy
    if member.motive == "shelter" and now - (member.joinedAtHours or now) >= 72 and (member.morale or 60) < 45 then
        leave = true
    end
    if leave then
        local shell = ZS.shellFor(member.uid)
        if shell ~= nil then ZS.Sync.say(shell, "leave") end
        Economy.metrics.left = Economy.metrics.left + 1
        Members.leave(member, "left", "j_left")
        return true
    end
    return false
end

function Economy.settlementHour(settlement)
    settlement.economy = settlement.economy or {}
    local economy = settlement.economy
    local members = Ledger.membersOf(settlement.sid)
    local now = ZS.hours()
    local hour = math.floor(ZS.hourOfDay())

    -- once a day: beds and storage wealth
    if (economy.scanDay or -1) ~= ZS.day() then
        economy.scanDay = ZS.day()
        ZS.Buildings.refresh(settlement)
        if Storage.loaded(settlement) then
            local food, water, items = Economy.inventory(settlement)
            economy.food, economy.water, economy.items = food, water, items
            economy.wealth = ZS.clamp(math.floor(items / 15), 0, 20)
        end
    end

    -- frozen while every owner is away (sandbox)
    if ZS.get("EconomyWhileOwnersOffline") ~= true then
        if Economy.ownersOnline(settlement) > 0 then
            economy.ownersSeenHours = now
            economy.frozen = nil
        elseif now - (tonumber(economy.ownersSeenHours) or now) >= Economy.settings.ownersAwayFreezeHours then
            economy.frozen = true
        end
    end
    if economy.frozen or ZS.get("Economy") == false then return end

    for _, member in ipairs(members) do
        member.needs = member.needs or { food = 80, water = 80, rest = 80, safety = 60, comfort = 50, social = 60 }
        if member.status == "active" then
            member.needs.food = ZS.clamp(member.needs.food - Economy.settings.foodDecayPerHour, 0, 100)
            member.needs.water = ZS.clamp(member.needs.water - Economy.settings.waterDecayPerHour, 0, 100)
        end
    end
    if Economy.settings.mealHours[hour] then Economy.mealFor(settlement, members) end
    local night = ZS.isNight()
    for _, member in ipairs(members) do ZS.Work.fatigueHour(member, settlement, night) end
    local facts = Economy.facts(settlement, members)
    for _, member in ipairs(members) do
        Economy.updateSoftNeeds(member, facts)
        local before = Ledger.moodOf(member)
        member.morale = Economy.morale(member, facts)
        if not Economy.leaveCheck(member) and Ledger.moodOf(member) ~= before then Ledger.touchMember(member.uid) end
    end
    -- panel numbers
    if Storage.loaded(settlement) then
        local food, water = Economy.inventory(settlement)
        economy.food, economy.water = food, water
    end
    local count = math.max(1, #members)
    economy.foodDays = (economy.food or 0) / (ZS.getNumber("FoodPerMemberPerDay") * count)
    economy.waterDays = (economy.water or 0) / math.max(0.1, ZS.getNumber("WaterPerMemberPerDay") * count)
    -- the territory view carries the days in half-day steps: resend only when a step changes
    local step = math.floor(economy.foodDays * 2) .. "|" .. math.floor(economy.waterDays * 2)
    if economy.daysStep ~= step then
        economy.daysStep = step
        Ledger.touchTerritory(settlement.sid)
    end
end

function Economy.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Economy.settlementHour, settlement)
            if not ok then ZS.log("economy", sid, err) end
        end
    end
end

-- A-Life raids and fights at the base lower safety (called by loyalty on attacks).
function Economy.noteAttack(sid)
    local settlement = Ledger.settlement(sid)
    if settlement == nil then return end
    settlement.economy = settlement.economy or {}
    settlement.economy.lastAttackHours = ZS.hours()
end

return Economy
