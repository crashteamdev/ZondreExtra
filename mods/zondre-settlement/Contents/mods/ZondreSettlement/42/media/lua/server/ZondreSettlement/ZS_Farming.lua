-- Farmers.
--
-- Real farming: the vanilla farming global-object system (SFarmingSystem) is probed
-- at start. When it is there, farmers walk to thirsty plants inside the farm plots
-- (or the territory) and water them with the base's water.
-- Harvest (FarmerHarvest): when the game's crop table (farming_vegetableconf) and the
-- system's own harvest call are there, farmers pick ripe crops: the system resets the
-- plant the way a player's harvest does (with nobody to hand the crop to) and the
-- crop goes to the storage. Only a plant that really stopped being ripe yields
-- anything, so a failed call never duplicates food. Otherwise ripe crops are reported
-- in the journal for the players to harvest.
-- Every engine access is guarded: the 42.21 farming internals are not verified yet.
-- The farm skill (ZS_Skills) waters more per trip and brings more home.
--
-- Abstract farming (no farming system, or RealFarming off): farmers produce some
-- produce into the storage every day from the size of the farm plots.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Loot"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Storage"
require "ZondreSettlement/ZS_Skills"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members
local Storage = ZS.Storage
local Skills = ZS.Skills
local Farming = ZS.Farming or { adapters = {}, probed = nil,
    metrics = { watered = 0, jobs = 0, abstract = 0, harvested = 0, harvestFailed = 0 } }
ZS.Farming = Farming
Farming.metrics.harvested = Farming.metrics.harvested or 0
Farming.metrics.harvestFailed = Farming.metrics.harvestFailed or 0

Farming.settings = { scanBudget = 200, waterAdd = 30, waterLitres = 1, dryBelow = 60, jobMinutes = 30 }

-- the farming system ------------------------------------------------------------------------

function Farming.system()
    if type(Farming.adapters.system) == "function" then return Farming.adapters.system() end
    local sys
    pcall(function() sys = SFarmingSystem and SFarmingSystem.instance end)
    return sys
end

function Farming.probe()
    local sys = Farming.system()
    local ok = sys ~= nil and pcall(function()
        local count = sys:getLuaObjectCount()
        if count == nil then error("no count") end
        if count > 0 then
            local first = sys:getLuaObjectByIndex(1)
            if first == nil then error("no index") end
        end
    end)
    Farming.probed = ok == true
    ZS.log("farming", Farming.probed and "real" or "abstract")
    return Farming.probed
end

function Farming.real()
    if ZS.get("RealFarming") == false then return false end
    if Farming.probed == nil then Farming.probe() end
    return Farming.probed == true
end

local function field(plant, name)
    local value
    pcall(function() value = plant[name] end)
    return value
end

function Farming.plants()
    local sys = Farming.system()
    local result = {}
    if sys == nil then return result end
    pcall(function()
        local count = sys:getLuaObjectCount()
        for i = 1, math.min(count, 2000) do
            local plant = sys:getLuaObjectByIndex(i)
            if plant ~= nil then result[#result + 1] = plant end
        end
    end)
    return result
end

function Farming.alive(plant)
    local state = tostring(field(plant, "state") or "")
    return state ~= "destroyed" and state ~= "dead" and state ~= "rotten" and state ~= "plow"
end

function Farming.thirsty(plant)
    local level = tonumber(field(plant, "waterLvl"))
    if level == nil then return false end
    local needed = tonumber(field(plant, "waterNeeded")) or Farming.settings.dryBelow
    return level < math.min(needed, Farming.settings.dryBelow + 20)
end

function Farming.ripe(plant)
    local can = false
    pcall(function()
        if plant.canHarvest ~= nil then can = plant:canHarvest() == true end
    end)
    return can or field(plant, "hasVegetable") == true
end

local function plantPos(plant)
    local x, y, z = tonumber(field(plant, "x")), tonumber(field(plant, "y")), tonumber(field(plant, "z"))
    return x, y, z or 0
end

local function inFarm(settlement, x, y)
    local plots = settlement.farmPlots or {}
    if #plots > 0 then return T.contains(plots, x, y, 0) end
    return T.contains(settlement.rects, x, y, 0)
end

-- harvest ------------------------------------------------------------------------------------

-- the crop table of the game (shared/Farming/farming_vegetableconf)
function Farming.crops()
    if type(Farming.adapters.crops) == "function" then return Farming.adapters.crops() end
    local props
    pcall(function() props = farming_vegetableconf and farming_vegetableconf.props end)
    return type(props) == "table" and props or nil
end

function Farming.cropOf(plant)
    local crops = Farming.crops()
    local seed = field(plant, "typeOfSeed")
    if crops == nil or seed == nil then return nil end
    local crop = crops[seed]
    if type(crop) ~= "table" or type(crop.vegetableName) ~= "string" then return nil end
    return crop
end

-- can farmers harvest at all? (crop table and the system's harvest call)
function Farming.harvestProbe()
    if ZS.get("FarmerHarvest") == false then return false end
    if type(Farming.adapters.harvestProbe) == "function" then return Farming.adapters.harvestProbe() end
    local sys = Farming.system()
    if sys == nil or Farming.crops() == nil then return false end
    local ok = false
    pcall(function() ok = type(sys.harvest) == "function" end)
    return ok
end

-- the system resets the plant as after a harvest; nobody receives the crop
function Farming.systemHarvest(plant)
    if type(Farming.adapters.systemHarvest) == "function" then return Farming.adapters.systemHarvest(plant) end
    local sys = Farming.system()
    return pcall(function() sys:harvest(plant, nil) end)
end

-- the crop of one plant into the storage; true when it was really picked
function Farming.harvest(settlement, plant, member)
    local crop = Farming.cropOf(plant)
    if crop == nil or not Farming.ripe(plant) then return false end
    local hadSeed = field(plant, "hasSeed") == true
    local x, y, z = plantPos(plant)
    if not Farming.systemHarvest(plant) then
        Farming.metrics.harvestFailed = Farming.metrics.harvestFailed + 1
        return false
    end
    -- did it work? the plant is gone or no longer ripe
    local after = x ~= nil and Farming.findPlant(x, y, z) or nil
    if after ~= nil and Farming.ripe(after) then
        Farming.metrics.harvestFailed = Farming.metrics.harvestFailed + 1
        return false
    end
    local low = tonumber(crop.minVeg) or 2
    local high = math.max(low, tonumber(crop.maxVeg) or 5)
    local eff = member ~= nil and Skills.efficiency(member, "farm") or 1
    local count = math.max(1, math.floor((low + ZS.chance() * (high - low + 1)) * eff))
    local items = {}
    for i = 1, count do items[i] = crop.vegetableName end
    if hadSeed and type(crop.seedName) == "string" then
        for _ = 1, 1 + math.floor(ZS.chance() * 2) do items[#items + 1] = crop.seedName end
    end
    local added = Storage.deliver(settlement, items)
    Farming.metrics.harvested = Farming.metrics.harvested + 1
    if member ~= nil then Skills.practice(member, "farm", 0.5) end
    Ledger.journal(settlement.sid, "j_harvested", { name = member and member.name or "?", count = added })
    return true
end

-- jobs ---------------------------------------------------------------------------------------

function Farming.jobsFor(settlement)
    local water, ripe, picks = {}, 0, {}
    local canPick = Farming.harvestProbe() and Storage.loaded(settlement)
    for _, plant in ipairs(Farming.plants()) do
        local x, y, z = plantPos(plant)
        if x ~= nil and inFarm(settlement, x, y) and Farming.alive(plant) then
            if Farming.ripe(plant) then
                ripe = ripe + 1
                if canPick and Farming.cropOf(plant) ~= nil then picks[#picks + 1] = { x = x, y = y, z = z } end
            end
            if Farming.thirsty(plant) then water[#water + 1] = { x = x, y = y, z = z } end
            if #water >= Farming.settings.scanBudget then break end
        end
    end
    return water, ripe, picks
end

local function freeFarmers(settlement)
    local result = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.role == "farmer" and member.status == "active" and member.directive == nil and not member.exhausted
                and member.smartTask == nil then
            local record = ProjectALife.ActorRegistry.peek(member.uid)
            if record ~= nil and record.lifecycle == "active" then result[#result + 1] = member end
        end
    end
    return result
end

function Farming.scanSettlement(settlement)
    local farmers = freeFarmers(settlement)
    if #farmers == 0 then return end
    local water, ripe, picks = Farming.jobsFor(settlement)
    local taken = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local d = member.directive
        if d ~= nil and d.kind == "farm" and d.plant ~= nil then taken[d.plant.x .. "," .. d.plant.y] = true end
    end
    for _, farmer in ipairs(farmers) do
        -- ripe crops first: they rot, thirst can wait a little
        local job, act
        for _, spot in ipairs(picks) do
            if not taken[spot.x .. "," .. spot.y] then job, act = spot, "harvest"; break end
        end
        if job == nil then
            for _, spot in ipairs(water) do
                if not taken[spot.x .. "," .. spot.y] then job, act = spot, "water"; break end
            end
        end
        if job == nil then break end
        taken[job.x .. "," .. job.y] = true
        Farming.metrics.jobs = Farming.metrics.jobs + 1
        local eff = Skills.efficiency(farmer, "farm")
        Members.direct(farmer, { kind = "farm", x = job.x + 0.5, y = job.y + 1.5, z = job.z, reach = 1.6,
            pose = "farm_tend", poseMs = math.floor(4000 / math.max(0.5, eff)), plant = job, act = act })
    end
    settlement.economy = settlement.economy or {}
    -- what nobody can pick goes to the journal for the players
    if ripe > #picks and settlement.economy.ripeNotedDay ~= ZS.day() then
        settlement.economy.ripeNotedDay = ZS.day()
        Ledger.journal(settlement.sid, "j_harvest_ready", { count = ripe - #picks })
    end
end

function Farming.findPlant(x, y, z)
    local sys = Farming.system()
    if sys == nil then return nil end
    local found
    pcall(function() found = sys:getLuaObjectAt(x, y, z) end)
    if found ~= nil then return found end
    for _, plant in ipairs(Farming.plants()) do
        local px, py, pz = plantPos(plant)
        if px == x and py == y and pz == z then return plant end
    end
    return nil
end

-- the farmer finished tending: water the plant if the base has water
function Farming.onFarmDone(member, directive)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil or directive.plant == nil then return false, "target_changed" end
    local p = directive.plant
    local plant = Farming.findPlant(p.x, p.y, p.z)
    if plant == nil or not Farming.alive(plant) then return false, "target_changed" end
    if directive.act == "harvest" then
        local success = Farming.harvest(settlement, plant, member)
        if success then return true end
        return false, "operation_failed"
    end
    if directive.act == "water" then
        local litres = Farming.settings.waterLitres
        local got = litres
        if ZS.Economy ~= nil and type(ZS.Economy.drink) == "function" and Storage.loaded(settlement) then
            got = ZS.Economy.drink(settlement, litres)
        end
        if got <= 0 then return false, "no_water" end
        local eff = Skills.efficiency(member, "farm")
        local ok = pcall(function()
            plant.waterLvl = math.min(100, (tonumber(plant.waterLvl) or 0) + Farming.settings.waterAdd * eff * got / litres)
            if plant.saveData ~= nil then plant:saveData() end
        end)
        if not ok then return false, "operation_failed" end
        Farming.metrics.watered = Farming.metrics.watered + 1
        Skills.practice(member, "farm", 0.25)
        return true
    end
    return false, "operation_failed"
end

-- abstract farm ---------------------------------------------------------------------------------

function Farming.abstractDay(settlement)
    local farmers = 0
    local diligence = 0
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.role == "farmer" and member.status == "active" and not member.exhausted
                and (ZS.Smart == nil or ZS.Smart.workAllowed(member)) then
            farmers = farmers + 1
            diligence = diligence + (tonumber((member.traits or {}).diligence) or 50) * Skills.efficiency(member, "farm")
            Skills.practice(member, "farm", 1)
        end
    end
    if farmers == 0 then return 0 end
    local tiles = T.totalArea(settlement.farmPlots or {})
    if tiles == 0 then tiles = 12 * farmers end
    local month = 6
    pcall(function() month = getGameTime():getMonth() end)
    local season = (month >= 3 and month <= 9) and 1 or 0.3
    local n = math.min(tiles / 6, farmers * 4) * (diligence / farmers / 50) * season
        * (ZS.getNumber("AbstractFarmYield") / 100)
    n = math.floor(n + ZS.chance())
    if n <= 0 then return 0 end
    local added = Storage.deliver(settlement, ZS.Loot.roll("farm", n))
    if added > 0 then
        Farming.metrics.abstract = Farming.metrics.abstract + added
        Ledger.journal(settlement.sid, "j_farm_yield", { count = added })
        if ZS.Smart ~= nil then
            for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
                if member.role == "farmer" then ZS.Smart.workDone(member, "farm_batch", 1) end
            end
        end
    end
    return added
end

-- ticks -------------------------------------------------------------------------------------------

function Farming.scan()
    if not Farming.real() then return end
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Farming.scanSettlement, settlement)
            if not ok then ZS.log("farming scan", sid, err) end
        end
    end
end

function Farming.hourly()
    if Farming.real() then return end
    if math.floor(ZS.hourOfDay()) ~= 18 then return end
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil and Storage.loaded(settlement) then
            settlement.economy = settlement.economy or {}
            if settlement.economy.farmDay ~= ZS.day() then
                settlement.economy.farmDay = ZS.day()
                pcall(Farming.abstractDay, settlement)
            end
        end
    end
end

if ZS.Service ~= nil then ZS.Service.directiveDone.farm = Farming.onFarmDone end

return Farming
