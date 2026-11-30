-- What the base is built of, recognised from the objects on the territory (no
-- menus to mark them): beds, a kitchen stove, generators, rain collectors, a
-- radio, a workbench, a well, the fence around it, boarded windows - and an infirmary
-- (a bed and medical supplies in the storage). A daily scan of the loaded squares,
-- every floor and the basement; each thing gives a bonus and some roles need one
-- (ZS_Roles.needs, ZS_Work).
--
--   settlement.buildings = { beds, stoves, generators, generatorsOn, collectors, wells, radios, workbenches,
--       windows, boarded, fence (0..1), meds, infirmary, containers, collectorSpots = {...}, day }
-- Engine reads are guarded: object kinds are told apart by class, properties and
-- sprite names, which may differ between game versions.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Storage"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Storage = ZS.Storage
local Buildings = ZS.Buildings or { adapters = {}, metrics = { scans = 0 } }
ZS.Buildings = Buildings

Buildings.settings = { fenceSample = 400, infirmaryMeds = 3, collectorsKept = 6 }

local function call(object, method, ...)
    return ZS.call(object, method, ...)
end

local function is(object, class)
    local ok, value = pcall(function() return instanceof(object, class) end)
    return ok and value == true
end

local function spriteName(object)
    local name = ""
    pcall(function()
        local sprite = object:getSprite()
        if sprite ~= nil then name = string.lower(tostring(sprite:getName() or "")) end
    end)
    return name
end

-- a sprite flag (WallN, HoppableW...) or a named property (BedType, CustomName).
-- 42.21 PropertyContainer: has(IsoFlagType) / has(String) / get(String); older
-- builds had Is / Val.
local function prop(object, key)
    local has, props = false, nil
    pcall(function() props = object:getProperties() end)
    if props == nil then return false end
    pcall(function()
        local flag = IsoFlagType ~= nil and IsoFlagType[key] or nil
        if flag ~= nil and props:has(flag) == true then has = true end
    end)
    if not has then pcall(function() has = props:has(key) == true end) end
    if has then return true end
    pcall(function() has = props:Is(key) == true end)
    return has
end

local function customName(object)
    local name = ""
    pcall(function()
        local props = object:getProperties()
        if props == nil then return end
        local value
        pcall(function() if props:has("CustomName") then value = props:get("CustomName") end end)
        if value == nil then pcall(function() if props:Is("CustomName") then value = props:Val("CustomName") end end) end
        if value ~= nil then name = string.lower(tostring(value)) end
    end)
    return name
end

-- object kinds ---------------------------------------------------------------------------

function Buildings.kindOf(object)
    if type(Buildings.adapters.kindOf) == "function" then return Buildings.adapters.kindOf(object) end
    local sprite = spriteName(object)
    if prop(object, "BedType") or string.find(sprite, "bed", 1, true) then return "bed" end
    if is(object, "IsoGenerator") then return "generator" end
    if is(object, "IsoStove") or string.find(sprite, "appliances_cooking", 1, true) then return "stove" end
    local radio = false
    pcall(function()
        local data = object:getDeviceData()
        if data ~= nil then
            local tv = false
            pcall(function() tv = data:getIsTelevision() == true end)
            radio = not tv
        end
    end)
    if radio then return "radio" end
    local custom = customName(object)
    if string.find(custom, "workbench", 1, true) or string.find(sprite, "workbench", 1, true) then return "workbench" end
    local collector, well = false, sprite == "camping_01_16"
    pcall(function()
        local fluid = object:getFluidContainer()
        if fluid == nil then return end
        -- a well also catches a little rain (entity Well: RainFactor 0.1)
        if string.lower(tostring(fluid:getContainerName() or "")) == "well" then well = true return end
        local rain = 0
        pcall(function() rain = tonumber(fluid:getRainCatcher()) or 0 end)
        if rain > 0 then collector = true end
    end)
    if well then return "well" end
    if collector or string.find(sprite, "collector", 1, true) or string.find(custom, "rain", 1, true) then
        return "collector"
    end
    return nil
end

function Buildings.generatorOn(object)
    local on = false
    pcall(function() on = object:isActivated() == true end)
    return on
end

-- a wall or a fence on this square (the base's perimeter)
function Buildings.blocked(square)
    if type(Buildings.adapters.blocked) == "function" then return Buildings.adapters.blocked(square) end
    local found = false
    pcall(function()
        local objects = square:getObjects()
        for i = 0, objects:size() - 1 do
            local object = objects:get(i)
            for _, key in ipairs({ "WallN", "WallW", "WallNW", "HoppableN", "HoppableW", "TallHoppableN",
                    "TallHoppableW", "WallNTrans", "WallWTrans" }) do
                if prop(object, key) then found = true; return end
            end
            local sprite = spriteName(object)
            if string.find(sprite, "fencing", 1, true) or string.find(sprite, "walls_", 1, true) then
                found = true; return
            end
        end
    end)
    return found
end

-- medical supplies (the medic's stock, the infirmary)
function Buildings.isMedical(item)
    local category = string.lower(tostring(call(item, "getDisplayCategory") or call(item, "getCategory") or ""))
    if category == "firstaid" or category == "medical" then return true end
    local fullType = tostring(call(item, "getFullType") or "")
    for _, word in ipairs({ "Bandage", "RippedSheets", "AlcoholWipes", "Disinfectant", "Pills", "Antibiotics",
            "Suture", "Splint", "Cotton" }) do
        if string.find(fullType, word, 1, true) then return true end
    end
    return false
end

function Buildings.medicalItems(settlement)
    local result = {}
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            if Buildings.isMedical(item) then result[#result + 1] = { item = item, container = container } end
        end
    end
    return result
end

-- the scan ---------------------------------------------------------------------------------

local function perimeter(rects, limit)
    local spots, seen = {}, {}
    local function add(x, y)
        local key = x .. "," .. y
        if seen[key] or #spots >= limit then return end
        if not T.contains(rects, x, y, 0) then return end
        seen[key] = true
        spots[#spots + 1] = { x = x, y = y }
    end
    for _, r in ipairs(rects or {}) do
        for x = r.x1, r.x2 do add(x, r.y1); add(x, r.y2) end
        for y = r.y1, r.y2 do add(r.x1, y); add(r.x2, y) end
    end
    -- keep only the outer edge: a spot with a neighbour outside every rect
    local edge = {}
    for _, spot in ipairs(spots) do
        if not T.contains(rects, spot.x - 1, spot.y, 0) or not T.contains(rects, spot.x + 1, spot.y, 0)
                or not T.contains(rects, spot.x, spot.y - 1, 0) or not T.contains(rects, spot.x, spot.y + 1, 0) then
            edge[#edge + 1] = spot
        end
    end
    return edge
end

local function fenceShare(settlement)
    local spots = perimeter(settlement.rects, Buildings.settings.fenceSample)
    if #spots == 0 then return 0 end
    local blocked, loaded = 0, 0
    for _, spot in ipairs(spots) do
        local square = Storage.square({ x = spot.x, y = spot.y, z = 0 })
        if square ~= nil then
            loaded = loaded + 1
            -- the wall of a square may stand on the next one (north / west sides)
            local east = Storage.square({ x = spot.x + 1, y = spot.y, z = 0 })
            local south = Storage.square({ x = spot.x, y = spot.y + 1, z = 0 })
            if Buildings.blocked(square) or (east ~= nil and Buildings.blocked(east))
                    or (south ~= nil and Buildings.blocked(south)) then
                blocked = blocked + 1
            end
        end
    end
    if loaded == 0 then return 0 end
    return blocked / loaded
end

-- windows of the buildings on the territory (for the builder)
function Buildings.windows(settlement)
    if type(Buildings.adapters.windows) == "function" then return Buildings.adapters.windows(settlement) end
    local result = {}
    local builder = ProjectALife and ProjectALife.OutpostBuilder
    if builder == nil or type(builder.probeBuilding) ~= "function" then return result end
    local seen, buildings = {}, {}
    for _, r in ipairs(settlement.rects or {}) do
        for x = r.x1, r.x2, 2 do
            for y = r.y1, r.y2, 2 do
                local square = Storage.square({ x = x, y = y, z = 0 })
                local building
                pcall(function() building = square and square:getBuilding() or nil end)
                if building ~= nil and not seen[building] then
                    seen[building] = true
                    buildings[#buildings + 1] = building
                end
            end
        end
    end
    for _, building in ipairs(buildings) do
        local probe
        pcall(function() probe = builder.probeBuilding(building) end)
        if probe ~= nil then
            for _, opening in ipairs(probe.windows()) do
                if T.contains(settlement.rects, opening.x, opening.y, 1) then result[#result + 1] = opening end
            end
        end
    end
    return result
end

function Buildings.scan(settlement)
    if type(Buildings.adapters.scan) == "function" then return Buildings.adapters.scan(settlement) end
    local found = { beds = 0, stoves = 0, generators = 0, generatorsOn = 0, collectors = 0, radios = 0,
        workbenches = 0, wells = 0, collectorSpots = {} }
    local halfBeds = 0
    local function look(square, x, y, z)
        pcall(function()
            local objects = square:getObjects()
            for i = 0, objects:size() - 1 do
                local object = objects:get(i)
                local kind = Buildings.kindOf(object)
                if kind == "bed" then
                    halfBeds = halfBeds + 1   -- a bed is two tiles
                elseif kind == "generator" then
                    found.generators = found.generators + 1
                    if Buildings.generatorOn(object) then found.generatorsOn = found.generatorsOn + 1 end
                elseif kind == "stove" then
                    found.stoves = found.stoves + 1
                elseif kind == "radio" then
                    found.radios = found.radios + 1
                elseif kind == "workbench" then
                    found.workbenches = found.workbenches + 1
                elseif kind == "collector" then
                    found.collectors = found.collectors + 1
                    if #found.collectorSpots < Buildings.settings.collectorsKept then
                        found.collectorSpots[#found.collectorSpots + 1] = { x = x, y = y, z = z }
                    end
                elseif kind == "well" then
                    found.wells = found.wells + 1
                end
            end
        end)
    end
    -- every loaded square of the territory, every floor and the basement
    Storage.walk(settlement, look)
    found.beds = math.floor(halfBeds / 2 + 0.5)
    found.fence = fenceShare(settlement)
    local windows = Buildings.windows(settlement)
    found.windows, found.boarded = #windows, 0
    for _, opening in ipairs(windows) do
        if opening.barricaded then found.boarded = found.boarded + 1 end
    end
    return found
end

-- radios in the storage count too (a walkie-talkie on the shelf)
local function radioInStorage(settlement)
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            local fullType = tostring(call(item, "getFullType") or "")
            if string.find(fullType, "Radio", 1, true) or string.find(fullType, "WalkieTalkie", 1, true) then
                return true
            end
        end
    end
    return false
end

-- Scans now (daily from the economy, or when a role needs to know).
function Buildings.refresh(settlement)
    Buildings.metrics.scans = Buildings.metrics.scans + 1
    local ok, found = pcall(Buildings.scan, settlement)
    if not ok or type(found) ~= "table" then
        ZS.log("buildings scan failed", settlement.sid, found)
        found = settlement.buildings or {}
    end
    -- the bed count also has its own adapter (older tests, ZS_Economy)
    if ZS.Economy ~= nil and type(ZS.Economy.adapters.countBeds) == "function" then
        found.beds = ZS.Economy.adapters.countBeds(settlement)
    end
    if Storage.loaded(settlement) then
        -- look for the containers again too (moved furniture, a new shelf)
        Storage.forget(settlement)
        found.containers = #Storage.containers(settlement)
        found.meds = #Buildings.medicalItems(settlement)
        if (found.radios or 0) == 0 and radioInStorage(settlement) then found.radios = 1 end
        if ZS.Work ~= nil then found.planks = #ZS.Work.planks(settlement) end
    else
        found.meds = settlement.buildings and settlement.buildings.meds or 0
        found.containers = settlement.buildings and settlement.buildings.containers or nil
        found.planks = settlement.buildings and settlement.buildings.planks or nil
    end
    found.infirmary = (found.beds or 0) > 0 and (found.meds or 0) >= Buildings.settings.infirmaryMeds
    found.day = ZS.day()
    settlement.buildings = found
    settlement.beds = found.beds or 0
    Ledger.touchTerritory(settlement.sid)
    return found
end

function Buildings.of(settlement)
    if settlement == nil then return {} end
    if settlement.buildings == nil then return Buildings.refresh(settlement) end
    return settlement.buildings
end

function Buildings.has(settlement, kind)
    return (tonumber(Buildings.of(settlement)[kind]) or 0) > 0
end

-- the public part (Territory tab)
function Buildings.public(settlement)
    local b = settlement and settlement.buildings
    if b == nil then return nil end
    return { beds = b.beds, stoves = b.stoves, generators = b.generators, generatorsOn = b.generatorsOn,
        collectors = b.collectors, wells = b.wells, containers = b.containers, radios = b.radios, workbenches = b.workbenches, windows = b.windows,
        boarded = b.boarded, fence = b.fence and ZS.round((b.fence or 0) * 100) or 0, infirmary = b.infirmary,
        meds = b.meds, planks = b.planks, mess = ZS.copy(settlement.mess) }
end

-- bonuses ----------------------------------------------------------------------------------

-- comfort points the base gives on top of beds (ZS_Economy)
function Buildings.comfort(settlement)
    local b = Buildings.of(settlement)
    local c = 0
    if (b.stoves or 0) > 0 then c = c + 5 end
    if (b.generatorsOn or 0) > 0 then c = c + 10 end
    return c
end

-- safety points from walls and boarded windows (ZS_Economy)
function Buildings.safety(settlement)
    local b = Buildings.of(settlement)
    return 15 * ZS.clamp(tonumber(b.fence) or 0, 0, 1) + math.min(10, 2 * (tonumber(b.boarded) or 0))
end

-- what walls and boards add to a far fight (ZS_Raids.balance)
function Buildings.defense(settlement)
    local b = Buildings.of(settlement)
    return 3 * ZS.clamp(tonumber(b.fence) or 0, 0, 1) + math.min(3, 0.25 * (tonumber(b.boarded) or 0))
end

return Buildings
