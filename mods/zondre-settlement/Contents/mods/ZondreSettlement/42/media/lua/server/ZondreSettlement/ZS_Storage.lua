-- The settlement's storage: every container on the territory, on every floor and
-- in the basement - crates, fridges, shelves, the trunks of the cars parked inside,
-- and the bags lying in them. The marked storage squares and the depot come
-- first: runners and farmers put their finds there, and meals are taken from
-- there before the rest of the house.
-- Finding the containers walks the whole territory, so the spots are kept in
-- memory and looked for again every few hours (or when the territory changes).
-- Only loaded squares are reachable; callers handle "not loaded".

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Territory"

local ZS = ZondreSettlement
local T = ZS.Territory
local Storage = ZS.Storage or { adapters = {}, metrics = { walks = 0 } }
ZS.Storage = Storage

Storage.settings = {
    refreshHours = 3,      -- how old the list of container spots may get
    retryHours = 0.25,     -- when nothing of the territory was loaded at the last look
    squareBudget = 80000,  -- squares one walk may visit (all floors)
    nestDepth = 3,         -- a bag in a backpack in a crate
    waterKept = 48,        -- water sources remembered (barrels, collectors, wells, taps)
}
-- spots per settlement, memory only: sid -> { sig, hours, containers, water, vehicles = {{x,y,z}...}, squares }
Storage.cache = Storage.cache or {}

local function square(point)
    if point == nil then return nil end
    local found
    pcall(function() found = getCell():getGridSquare(math.floor(point.x), math.floor(point.y), math.floor(point.z or 0)) end)
    return found
end
Storage.square = square

local function is(object, class)
    local ok, value = pcall(function() return instanceof(object, class) end)
    return ok and value == true
end

local function add(container, into, seen)
    if container ~= nil and not seen[container] then
        seen[container] = true
        into[#into + 1] = container
    end
end

-- the containers of one object: furniture (a fridge has two), or a bag dropped on
-- the floor (loose items on the floor are the cleaner's business)
local function objectContainers(object, into, seen)
    if is(object, "IsoWorldInventoryObject") then
        add(ZS.call(ZS.call(object, "getItem"), "getInventory"), into, seen)
        return
    end
    if is(object, "IsoDeadBody") then return end
    local count = 0
    pcall(function() count = tonumber(object:getContainerCount()) or 0 end)
    if count > 0 then
        for c = 0, count - 1 do
            local container
            pcall(function() container = object:getContainerByIndex(c) end)
            add(container, into, seen)
        end
    else
        local container
        pcall(function() container = object:getContainer() end)
        add(container, into, seen)
    end
end

local function containersOn(sq, into, seen)
    if sq == nil then return end
    pcall(function()
        local objects = sq:getObjects()
        for i = 0, objects:size() - 1 do objectContainers(objects:get(i), into, seen) end
    end)
end

local function piped()
    return IsoFlagType ~= nil and IsoFlagType.waterPiped or nil
end

-- A well, a barrel, a rain collector, a sink, a bathtub or a toilet: a fluid
-- container, or plumbing with water in it (the mains, the reserve left in the pipes).
-- Not the floor: puddles and lakes are water sources to the game too.
function Storage.isWaterSource(object)
    if type(Storage.adapters.isWaterSource) == "function" then return Storage.adapters.isWaterSource(object) end
    local floor = false
    pcall(function() floor = object:isFloor() == true end)
    if floor then return false end
    local fluid
    pcall(function() fluid = object:getFluidContainer() end)
    if fluid ~= nil then return true end
    local water = false
    pcall(function()
        local flag = piped()
        if flag ~= nil and not object:getProperties():has(flag) then return end
        water = object:hasWater() == true
    end)
    return water
end

-- the bags, boxes and backpacks inside a container (and theirs), appended to `into`
local function nested(container, into, seen, depth)
    if depth <= 0 then return end
    pcall(function()
        local items = container:getItems()
        for i = 0, items:size() - 1 do
            local inner = ZS.call(items:get(i), "getInventory")
            if inner ~= nil and not seen[inner] then
                seen[inner] = true
                into[#into + 1] = inner
                nested(inner, into, seen, depth - 1)
            end
        end
    end)
end

-- the walk ----------------------------------------------------------------------------------

-- the floors of a column: B42 chunks know their lowest and highest level
local function levelsOf(sq, chunks)
    local chunk
    pcall(function() chunk = sq:getChunk() end)
    if chunk == nil then return 0, 1 end
    local known = chunks[chunk]
    if known ~= nil then return known[1], known[2] end
    local low, high
    pcall(function() low = tonumber(chunk:getMinLevel()) end)
    pcall(function() high = tonumber(chunk:getMaxLevel()) end)
    low, high = math.min(0, low or 0), math.max(0, high or 1)
    chunks[chunk] = { low, high }
    return low, high
end

-- Visits every loaded square of the territory, every floor: fn(square, x, y, z).
-- Overlapping rectangles are visited once. Returns the number of squares visited.
function Storage.walk(settlement, fn)
    if type(Storage.adapters.walk) == "function" then return Storage.adapters.walk(settlement, fn) end
    local rects = settlement.rects or {}
    local cell = getCell()
    if cell == nil then return 0 end
    local chunks, visited, budget = {}, 0, Storage.settings.squareBudget
    for index, rect in ipairs(rects) do
        local earlier = {}
        for j = 1, index - 1 do earlier[#earlier + 1] = rects[j] end
        for x = rect.x1, rect.x2 do
            for y = rect.y1, rect.y2 do
                if visited >= budget then return visited end
                if #earlier == 0 or not T.contains(earlier, x, y, 0) then
                    local ground = cell:getGridSquare(x, y, 0)
                    if ground ~= nil then
                        local low, high = levelsOf(ground, chunks)
                        for z = low, high do
                            local sq = ground
                            if z ~= 0 then sq = cell:getGridSquare(x, y, z) end
                            if sq ~= nil then
                                visited = visited + 1
                                fn(sq, x, y, z)
                            end
                        end
                    end
                end
            end
        end
    end
    return visited
end

-- spots -------------------------------------------------------------------------------------

local function signature(settlement)
    local parts = {}
    for _, r in ipairs(settlement.rects or {}) do parts[#parts + 1] = r.x1 .. "," .. r.y1 .. "," .. r.x2 .. "," .. r.y2 end
    return table.concat(parts, ";")
end

-- One square of the scan: is there a container, a water source, a car? This runs
-- for every square of the territory, so it calls the engine directly under a
-- single pcall; the expensive hasWater only for plumbing.
local function inspect(sq, flag)
    local box, water, car = false, false, nil
    pcall(function()
        car = sq:getVehicleContainer()
        local objects = sq:getObjects()
        for i = 0, objects:size() - 1 do
            local object = objects:get(i)
            if not box then
                if object:getContainerCount() > 0 then
                    box = true
                elseif instanceof(object, "IsoWorldInventoryObject")
                        and instanceof(object:getItem(), "InventoryContainer") then
                    box = true
                end
            end
            if not water and not object:isFloor() then
                if object:getFluidContainer() ~= nil then
                    water = true
                elseif flag ~= nil and object:getProperties() ~= nil and object:getProperties():has(flag)
                        and object:hasWater() then
                    water = true
                end
            end
        end
    end)
    return box, water, car
end

-- where the containers, the water sources and the parked cars of a territory stand
function Storage.scan(settlement)
    Storage.metrics.walks = Storage.metrics.walks + 1
    local found = { containers = {}, water = {}, vehicles = {} }
    local cars, flag = {}, piped()
    found.squares = Storage.walk(settlement, function(sq, x, y, z)
        local box, water, car = inspect(sq, flag)
        if car ~= nil and not cars[car] then
            cars[car] = true
            found.vehicles[#found.vehicles + 1] = { x = x, y = y, z = z }
        end
        if box then found.containers[#found.containers + 1] = { x = x, y = y, z = z } end
        if water and #found.water < Storage.settings.waterKept then found.water[#found.water + 1] = { x = x, y = y, z = z } end
    end)
    return found
end

-- the remembered spots, looked for again when stale
function Storage.spots(settlement)
    if type(Storage.adapters.spots) == "function" then return Storage.adapters.spots(settlement) end
    local sid = settlement.sid or settlement
    local entry = Storage.cache[sid]
    local now, sig = ZS.hours(), signature(settlement)
    local stale = entry == nil or entry.sig ~= sig
        or now - entry.hours >= (entry.squares > 0 and Storage.settings.refreshHours or Storage.settings.retryHours)
        or now < entry.hours
    if stale then
        local ok, found = pcall(Storage.scan, settlement)
        if not ok or type(found) ~= "table" then
            ZS.log("storage scan failed", settlement.sid, found)
            found = { squares = 0 }
        end
        entry = { sig = sig, hours = now, containers = found.containers or {}, water = found.water or {},
            vehicles = found.vehicles or {}, squares = tonumber(found.squares) or 0 }
        Storage.cache[sid] = entry
    end
    return entry
end

-- forget the spots (the territory or what stands on it changed)
function Storage.forget(settlement)
    if settlement ~= nil then Storage.cache[settlement.sid or settlement] = nil end
end

-- the cars parked on the territory: their trunks, seats and glove boxes
function Storage.vehicleContainers(settlement, into, seen)
    if type(Storage.adapters.vehicleContainers) == "function" then
        return Storage.adapters.vehicleContainers(settlement, into, seen)
    end
    for _, point in ipairs(Storage.spots(settlement).vehicles or {}) do
        pcall(function()
            local car = square(point):getVehicleContainer()
            if car == nil or seen[car] then return end
            seen[car] = true
            -- it may have driven off since the last look
            if not T.contains(settlement.rects, car:getX(), car:getY(), 0) then return end
            for p = 0, car:getPartCount() - 1 do
                local container
                pcall(function() container = car:getPartByIndex(p):getItemContainer() end)
                if container ~= nil and not seen[container] then
                    seen[container] = true
                    into[#into + 1] = container
                end
            end
        end)
    end
end

-- containers --------------------------------------------------------------------------------

-- Where finds are put: the marked storage squares, then the depot.
function Storage.dropContainers(settlement)
    if type(Storage.adapters.containers) == "function" then return Storage.adapters.containers(settlement) end
    local result, seen = {}, {}
    for _, point in ipairs(settlement.storage or {}) do containersOn(square(point), result, seen) end
    if settlement.depot ~= nil then containersOn(square(settlement.depot), result, seen) end
    return result
end

-- Every loaded container of a settlement: the marked storage and the depot first,
-- then the rest of the territory and the cars on it, then the bags inside them.
function Storage.containers(settlement)
    if type(Storage.adapters.containers) == "function" then return Storage.adapters.containers(settlement) end
    local result, seen = {}, {}
    for _, point in ipairs(settlement.storage or {}) do containersOn(square(point), result, seen) end
    if settlement.depot ~= nil then containersOn(square(settlement.depot), result, seen) end
    for _, point in ipairs(Storage.spots(settlement).containers) do containersOn(square(point), result, seen) end
    Storage.vehicleContainers(settlement, result, seen)
    for i = 1, #result do nested(result[i], result, seen, Storage.settings.nestDepth) end
    return result
end

-- the squares with water sources on the territory (barrels, collectors, wells, taps)
function Storage.waterSpots(settlement)
    return Storage.spots(settlement).water
end

-- Some of the territory is loaded: its storage can be reached.
function Storage.loaded(settlement)
    if type(Storage.adapters.loaded) == "function" then return Storage.adapters.loaded(settlement) end
    for _, point in ipairs(settlement.storage or {}) do
        if square(point) ~= nil then return true end
    end
    if settlement.depot ~= nil and square(settlement.depot) ~= nil then return true end
    for _, rect in ipairs(settlement.rects or {}) do
        if square({ x = math.floor((rect.x1 + rect.x2) / 2), y = math.floor((rect.y1 + rect.y2) / 2), z = 0 }) ~= nil then
            return true
        end
    end
    return false
end

function Storage.items(container)
    local result = {}
    pcall(function()
        local items = container:getItems()
        for i = 0, items:size() - 1 do result[#result + 1] = items:get(i) end
    end)
    return result
end

function Storage.add(container, fullType)
    local item
    local ok = pcall(function() item = container:AddItem(fullType) end)
    if not ok or item == nil then return nil end
    if ZS.isMPServer() and type(sendAddItemToContainer) == "function" then
        pcall(sendAddItemToContainer, container, item)
    end
    return item
end

-- In MP the game sends a container change only where it can place the container
-- (furniture, a car, a bag on the floor, a character). A bag lying in a crate is not
-- one of them, so the outermost such bag is sent again whole.
function Storage.resync(container)
    if not ZS.isMPServer() or type(sendAddItemToContainer) ~= "function"
            or type(sendRemoveItemFromContainer) ~= "function" then
        return false
    end
    local bag, outer
    pcall(function()
        local current, depth = container, 0
        while current ~= nil and depth < 8 and current:getParent() == nil and current:getContainingItem() ~= nil do
            bag = current:getContainingItem()
            outer = bag:getContainer()
            current, depth = outer, depth + 1
        end
    end)
    if bag == nil or outer == nil then return false end
    pcall(sendRemoveItemFromContainer, outer, bag)
    pcall(sendAddItemToContainer, outer, bag)
    return true
end

function Storage.remove(container, item)
    local ok = pcall(function()
        if container.DoRemoveItem ~= nil then container:DoRemoveItem(item) else container:Remove(item) end
    end)
    if ok and ZS.isMPServer() and type(sendRemoveItemFromContainer) == "function" then
        pcall(sendRemoveItemFromContainer, container, item)
        Storage.resync(container)
    end
    return ok
end

-- Puts item types into the storage (the marked containers, or any container on the
-- territory when none is marked); returns how many fitted.
function Storage.deliver(settlement, fullTypes)
    local containers = Storage.dropContainers(settlement)
    if #containers == 0 then containers = Storage.containers(settlement) end
    if #containers == 0 then return 0 end
    local added = 0
    for index, fullType in ipairs(fullTypes or {}) do
        local container = containers[((index - 1) % #containers) + 1]
        local placed = Storage.add(container, fullType)
        if placed == nil then
            -- try every container before giving up on this item
            for _, other in ipairs(containers) do
                placed = Storage.add(other, fullType)
                if placed ~= nil then break end
            end
        end
        if placed ~= nil then added = added + 1 end
    end
    if added > 0 and ZS.Smart ~= nil then ZS.Smart.onEvent(settlement.sid, "supplies", false) end
    return added
end

return Storage
