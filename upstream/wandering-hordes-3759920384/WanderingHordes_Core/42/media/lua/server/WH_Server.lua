-- Wandering Hordes B42
-- Server-side logic

require "WH_Config"

WanderingHordes = WanderingHordes or {}
WanderingHordes.Server = WanderingHordes.Server or {}

local Bit = {}

-- Проверка: установлен ли бит bitValue (1, 2, 4, 8...) в маске
function Bit.has(mask, bitValue)
    if not mask or mask == 0 then return false end
    return (math.floor(mask / bitValue) % 2) == 1
end

-- Добавить бит в маску
function Bit.add(mask, bitValue)
    if not Bit.has(mask, bitValue) then
        return mask + bitValue
    end
    return mask
end

-- Удалить бит из маски
function Bit.remove(mask, bitValue)
    if Bit.has(mask, bitValue) then
        return mask - bitValue
    end
    return mask
end

-- Одноразовая миграция старых данных modData в упакованный битовый формат v2
local function migrateLegacyModData()
    local oldGrid = ModData.get("WH_PassabilityGrid")
    if not oldGrid then return end

    local newGrid = ModData.getOrCreate("WH_PassabilityGrid_v2")
    local convertedCount = 0

    for gridKey, bucket in pairs(oldGrid) do
        if type(bucket) == "table" then
            for tileKey, oldTile in pairs(bucket) do
                if type(oldTile) == "table" then
                    local mask = 8 -- MASK_SCANNED
                    if oldTile.north == true then mask = mask + 1 end
                    if oldTile.west == true then mask = mask + 2 end
                    if oldTile.water == true then mask = mask + 4 end

                    if not newGrid[gridKey] then
                        newGrid[gridKey] = {}
                    end
                    newGrid[gridKey][tileKey] = mask
                    convertedCount = convertedCount + 1
                end
            end
        end
    end

    ModData.remove("WH_PassabilityGrid")
end

local lastWanderingHour = nil

-- Runtime-структуры менеджеров. Источник истины для wandering-zombie —
-- passport lists ниже; отдельного списка physical-zombie больше нет.
-- PendingSpawn — независимый per-attempt watcher; реальные Lua-потоки не используются.
local pendingSpawns = {}
local pendingSpawnById = {}
local pendingZombieOwner = {}
local nextPendingSpawnId = 0
local nextWorldZombieMaintenanceIndex = 0

-- Счётчик именно активных simulation-tick. На паузе не растёт.
-- Используется только для распределения нагрузки и коротких cache/pending окон.
local simulationTickCounter = 0
local PROCESSING_CYCLE_TICKS = 60

-- Обновляется нативным EveryOneMinute и инициализируется при старте сервера.
-- Это игровое время, поэтому пауза его не увеличивает.
local currentGameMinuteStamp = nil

local DIRS = {
    [0] = { dx =  0, dy = -1 }, -- NORTH
    [1] = { dx =  1, dy =  0 }, -- EAST
    [2] = { dx =  0, dy =  1 }, -- SOUTH
    [3] = { dx = -1, dy =  0 }  -- WEST
}

local squareZCache = {}

-- Формула получения ключей сетки 10x10 и конкретного тайла
local function getGridAndTileKeys(x, y)
    local gx = math.floor(x / 10)
    local gy = math.floor(y / 10)
    return gx * 100000 + gy, x * 100000 + y
end

local MASK_NORTH   = 1
local MASK_WEST    = 2
local MASK_WATER   = 4
local MASK_SCANNED = 8

-- Чтение данных тайла из modData (возвращает битовую маску числом)
local function getTileModData(x, y)
    local gridData = ModData.getOrCreate("WH_PassabilityGrid_v2")
    local gridKey, tileKey = getGridAndTileKeys(x, y)
    local bucket = gridData[gridKey]
    if bucket then
        return bucket[tileKey] or 0
    end
    return 0
end

-- Запись данных тайла в modData
local function setTileModData(x, y, northBlocked, westBlocked, isWater, gridData)
    -- Сканеры передают уже полученный gridData, чтобы не делать
    -- ModData.getOrCreate() для каждого отдельного тайла.
    gridData = gridData or ModData.getOrCreate("WH_PassabilityGrid_v2")
    local gridKey, tileKey = getGridAndTileKeys(x, y)

    local mask = MASK_SCANNED
    if northBlocked then mask = mask + MASK_NORTH end
    if westBlocked  then mask = mask + MASK_WEST end
    if isWater       then mask = mask + MASK_WATER end

    local bucket = gridData[gridKey]
    if not bucket then
        bucket = {}
        gridData[gridKey] = bucket
    end

    -- Не перезаписываем запись, если битовая маска тайла не изменилась.
    if bucket[tileKey] ~= mask then
        bucket[tileKey] = mask
    end
end

local function clampRange(minValue, maxValue)
    minValue = math.floor(tonumber(minValue) or 0)
    maxValue = math.floor(tonumber(maxValue) or minValue)
    if maxValue < minValue then maxValue = minValue end
    return minValue, maxValue
end

local function randomBetween(minValue, maxValue)
    minValue, maxValue = clampRange(minValue, maxValue)
    if maxValue <= minValue then return minValue end
    return ZombRand(minValue, maxValue + 1)
end

local function getPlayerList()
    local players = {}
    if isServer and isServer() then
        local onlinePlayers = getOnlinePlayers()
        if onlinePlayers then
            for i = 0, onlinePlayers:size() - 1 do
                local player = onlinePlayers:get(i)
                if player and not player:isDead() then
                    table.insert(players, player)
                end
            end
        end
    else
        local numPlayers = 1
        pcall(function() numPlayers = getNumActivePlayers() end)
        for i = 0, numPlayers - 1 do
            local player = getSpecificPlayer(i)
            if player and not player:isDead() then
                table.insert(players, player)
            end
        end
    end
    return players
end

local function checkPass(gridData, fromX, fromY, toX, toY)
    local gxTo = math.floor(toX / 10)
    local gyTo = math.floor(toY / 10)
    local gridKeyTo = gxTo * 100000 + gyTo
    local bucketTo = gridData[gridKeyTo]

    local tileKeyTo = toX * 100000 + toY
    local toMask = bucketTo and bucketTo[tileKeyTo] or 0

    if toMask == 0 then
        return false, true -- nil / unscanned out of bounds
    end

    local gxFrom = math.floor(fromX / 10)
    local gyFrom = math.floor(fromY / 10)
    local fromMask = 0

    if gxFrom == gxTo and gyFrom == gyTo then
        fromMask = bucketTo[fromX * 100000 + fromY] or 0
    else
        local gridKeyFrom = gxFrom * 100000 + gyFrom
        local bucketFrom = gridData[gridKeyFrom]
        fromMask = bucketFrom and bucketFrom[fromX * 100000 + fromY] or 0
    end

    if Bit.has(toMask, MASK_WATER) or Bit.has(fromMask, MASK_WATER) then
        return true, false
    end

    local dx = toX - fromX
    local dy = toY - fromY

    if dy == -1 then
        if Bit.has(fromMask, MASK_NORTH) then return true, false end
    elseif dy == 1 then
        if Bit.has(toMask, MASK_NORTH) then return true, false end
    elseif dx == -1 then
        if Bit.has(fromMask, MASK_WEST) then return true, false end
    elseif dx == 1 then
        if Bit.has(toMask, MASK_WEST) then return true, false end
    end

    return false, false
end

local function isSideBlocked(sq, isNorth)
    if not sq then return false end

    local x, y = sq:getX(), sq:getY()

    if not sq.getProperties or type(sq.getProperties) ~= "function" then
        local mask = getTileModData(x, y)
        if mask > 0 then
            return isNorth and Bit.has(mask, MASK_NORTH) or Bit.has(mask, MASK_WEST)
        end
        return false
    end

    -- Ломаемые стены/заборы/ворота (IsoThumpable) проверяем первыми.
    -- Открытое состояние должно иметь приоритет над статическими collideN/collideW,
    -- иначе открытые ворота снова засчитываются как стена последующей проверкой флагов.
    if sq.getThumpableWall and type(sq.getThumpableWall) == "function" then
        local okThump, thump = pcall(function() return sq:getThumpableWall(isNorth) end)
        if okThump and thump then
            local isOpen = false
            if thump.IsOpen and type(thump.IsOpen) == "function" then
                local okOpen, openValue = pcall(function() return thump:IsOpen() end)
                isOpen = okOpen and openValue == true
            end

            if isOpen then
                return false
            end

            -- Закрытый thumpable (ломаемый забор/ворота/стена) считается преградой.
            return true
        end
    end

    if getCell then
        local cell = getCell()
        if cell then
            local z = (sq.getZ and type(sq.getZ) == "function") and sq:getZ() or 0
            local targetSq = isNorth and cell:getGridSquare(x, y - 1, z) or cell:getGridSquare(x - 1, y, z)
            if targetSq and sq.isBlockedTo and type(sq.isBlockedTo) == "function" then
                local ok, blocked = pcall(function() return sq:isBlockedTo(targetSq) end)
                if ok and blocked == true then return true end
            end
        end
    end

    local ok, blocked = pcall(function()
        if sq.getWall and type(sq.getWall) == "function" and sq:getWall(isNorth) ~= nil then return true end

        if IsoFlagType ~= nil and sq.getProperties and type(sq.getProperties) == "function" then
            local flag = isNorth and IsoFlagType.collideN or IsoFlagType.collideW
            local props = sq:getProperties()
            if props ~= nil and flag ~= nil and props.has and type(props.has) == "function" and props:has(flag) then return true end
            if sq.Is and type(sq.Is) == "function" and sq:Is(flag) then return true end
        end

        return false
    end)

    if ok and blocked == true then return true end

    local mask = getTileModData(x, y)
    if mask > 0 then
        return isNorth and Bit.has(mask, MASK_NORTH) or Bit.has(mask, MASK_WEST)
    end

    return false
end


--------------------------------------------------------------------------------
-- LIVE-КЛАССИФИКАЦИЯ РЕБРА МЕЖДУ ДВУМЯ СОСЕДНИМИ ТАЙЛАМИ
--
-- Эти helpers НИЧЕГО не записывают в WH_PassabilityGrid_v2.
-- Они нужны:
--   1) squareIsEnclosed(): исправить ложную "глухую стену" на low fence/window;
--   2) physical-ray routing: анализировать загруженный мир напрямую через API.
--------------------------------------------------------------------------------

local function getEdgeOwnerSquareAndOrientation(fromSq, toSq)
    if not fromSq or not toSq then return nil, nil end

    local fx, fy = fromSq:getX(), fromSq:getY()
    local tx, ty = toSq:getX(), toSq:getY()
    local dx, dy = tx - fx, ty - fy

    -- В PZ ребро NORTH хранится на южном тайле,
    -- ребро WEST — на восточном тайле.
    if dx == 0 and dy == -1 then
        return fromSq, true
    elseif dx == 0 and dy == 1 then
        return toSq, true
    elseif dx == -1 and dy == 0 then
        return fromSq, false
    elseif dx == 1 and dy == 0 then
        return toSq, false
    end

    return nil, nil
end

local function squareHasDirectionalFlag(square, isNorth, northFlag, westFlag)
    if not square or IsoFlagType == nil then return false end

    local flag = isNorth and northFlag or westFlag
    if flag == nil then return false end

    local found = false
    pcall(function()
        local props = square.getProperties and square:getProperties() or nil
        if props and props.has and props:has(flag) then
            found = true
            return
        end

        if square.Is and type(square.Is) == "function" and square:Is(flag) then
            found = true
        end
    end)

    return found == true
end

-- TallHoppable намеренно НЕ считается low fence.
-- Это отдельный тип высокого перелезаемого препятствия.
local function edgeIsTallHoppable(fromSq, toSq)
    local ownerSq, isNorth = getEdgeOwnerSquareAndOrientation(fromSq, toSq)

    if ownerSq and IsoFlagType ~= nil then
        if squareHasDirectionalFlag(
            ownerSq,
            isNorth,
            IsoFlagType.TallHoppableN,
            IsoFlagType.TallHoppableW
        ) then
            return true
        end
    end

    -- Relation API для "hoppable wall" используется как дополнительная страховка
    -- для объектов, которые не представлены обычным sprite-flag.
    if fromSq and fromSq.getWallHoppableTo and type(fromSq.getWallHoppableTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getWallHoppableTo(toSq) end)
        if ok and obj ~= nil then return true end
    end

    return false
end

local function edgeIsLowHoppable(fromSq, toSq)
    if not fromSq or not toSq then return false end

    local ownerSq, isNorth = getEdgeOwnerSquareAndOrientation(fromSq, toSq)

    -- Для статических map-tiles сначала читаем ЯВНЫЕ sprite flags.
    -- TallHoppable имеет абсолютный приоритет над Hoppable.
    if ownerSq and IsoFlagType ~= nil then
        if squareHasDirectionalFlag(
            ownerSq,
            isNorth,
            IsoFlagType.TallHoppableN,
            IsoFlagType.TallHoppableW
        ) then
            return false
        end

        if squareHasDirectionalFlag(
            ownerSq,
            isNorth,
            IsoFlagType.HoppableN,
            IsoFlagType.HoppableW
        ) then
            return true
        end
    end

    -- Для объектов без надёжного sprite-flag отдельно исключаем wall-hoppable.
    -- Это страховка от ошибочной классификации высокого перелезаемого забора как low.
    if fromSq.getWallHoppableTo and type(fromSq.getWallHoppableTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getWallHoppableTo(toSq) end)
        if ok and obj ~= nil then return false end
    end

    -- Player-built / IsoThumpable low fence.
    if fromSq.getHoppableThumpableTo and type(fromSq.getHoppableThumpableTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getHoppableThumpableTo(toSq) end)
        if ok and obj ~= nil then
            local hoppable = true
            if obj.isHoppable and type(obj.isHoppable) == "function" then
                local okHop, value = pcall(function() return obj:isHoppable() end)
                if okHop then hoppable = value == true end
            end
            if hoppable then return true end
        end
    end

    -- General low-hoppable relation API. Tall wall был исключён выше.
    if fromSq.getHoppableTo and type(fromSq.getHoppableTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getHoppableTo(toSq) end)
        if ok and obj ~= nil then return true end
    end

    if fromSq.isHoppableTo and type(fromSq.isHoppableTo) == "function" then
        local ok, value = pcall(function() return fromSq:isHoppableTo(toSq) end)
        if ok and value == true then return true end
    end

    return false
end

-- Возвращает конкретный window-like объект на cardinal edge.
-- Приоритет:
--   IsoWindow -> player-built IsoThumpable window -> bare IsoWindowFrame.
-- Это позволяет physical-ray различать ЦЕЛОЕ и уже РАЗБИТОЕ окно.
local function getEdgeWindowLikeObject(fromSq, toSq)
    if not fromSq or not toSq then return nil, nil end

    if fromSq.getWindowTo and type(fromSq.getWindowTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getWindowTo(toSq) end)
        if ok and obj ~= nil then return obj, "window" end
    end

    if fromSq.getWindowThumpableTo and type(fromSq.getWindowThumpableTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getWindowThumpableTo(toSq) end)
        if ok and obj ~= nil then return obj, "thumpableWindow" end
    end

    if fromSq.getWindowFrameTo and type(fromSq.getWindowFrameTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getWindowFrameTo(toSq) end)
        if ok and obj ~= nil then return obj, "windowFrame" end
    end

    return nil, nil
end

local function getEdgeDoorLikeObject(fromSq, toSq)
    if not fromSq or not toSq then return nil end

    -- Основной relation API: door object между двумя соседними squares.
    if fromSq.getDoorTo and type(fromSq.getDoorTo) == "function" then
        local ok, obj = pcall(function() return fromSq:getDoorTo(toSq) end)
        if ok and obj ~= nil then return obj end
    end

    return nil
end

-- true только если на объекте всё ещё есть реальная barricade.
-- Проверка нужна ДО smashed/destroyed/open: разбитое стекло за целой
-- баррикадой не превращает edge в воздух.
local function objectIsBarricaded(obj)
    if not obj or not obj.isBarricaded or type(obj.isBarricaded) ~= "function" then
        return false
    end

    local ok, value = pcall(function() return obj:isBarricaded() end)
    return ok and value == true
end

local function objectIsDestroyed(obj)
    if not obj or not obj.isDestroyed or type(obj.isDestroyed) ~= "function" then
        return false
    end

    local ok, value = pcall(function() return obj:isDestroyed() end)
    return ok and value == true
end

local function objectIsOpen(obj)
    if not obj or not obj.IsOpen or type(obj.IsOpen) ~= "function" then
        return false
    end

    local ok, value = pcall(function() return obj:IsOpen() end)
    return ok and value == true
end

local function windowIsSmashed(obj)
    if not obj or not obj.isSmashed or type(obj.isSmashed) ~= "function" then
        return false
    end

    local ok, value = pcall(function() return obj:isSmashed() end)
    return ok and value == true
end

-- Результат:
--   "free"    = opening уже разрушен/open и без barricade;
--   "assault" = целое/закрытое окно или дверь (либо barricade);
--   nil       = на edge нет window/door relation.
local function classifyWindowDoorEdge(fromSq, toSq)
    if not fromSq or not toSq then return nil end

    local windowObj, windowKind = getEdgeWindowLikeObject(fromSq, toSq)
    if windowObj ~= nil then
        if objectIsBarricaded(windowObj) then
            return "assault"
        end

        if windowKind == "windowFrame" then
            -- Голая оконная рама сама по себе не является стеклом, которое надо ломать.
            return "free"
        end

        if windowIsSmashed(windowObj) or objectIsDestroyed(windowObj) or objectIsOpen(windowObj) then
            return "free"
        end

        return "assault"
    end

    -- Relation fallback: если engine говорит "window", но конкретный объект
    -- получить не удалось, состояние smashed узнать невозможно. Консервативно
    -- оставляем прежнюю семантику целого окна.
    if fromSq.isWindowTo and type(fromSq.isWindowTo) == "function" then
        local ok, value = pcall(function() return fromSq:isWindowTo(toSq) end)
        if ok and value == true then return "assault" end
    end

    local doorObj = getEdgeDoorLikeObject(fromSq, toSq)
    if doorObj ~= nil then
        if objectIsBarricaded(doorObj) then
            return "assault"
        end

        if objectIsDestroyed(doorObj) or objectIsOpen(doorObj) then
            return "free"
        end

        return "assault"
    end

    -- Аналогичный conservative fallback для door relation без объекта.
    if fromSq.isDoorTo and type(fromSq.isDoorTo) == "function" then
        local ok, value = pcall(function() return fromSq:isDoorTo(toSq) end)
        if ok and value == true then return "assault" end
    end

    return nil
end

local function edgeHasWindowLike(fromSq, toSq)
    if not fromSq or not toSq then return false end

    local obj = getEdgeWindowLikeObject(fromSq, toSq)
    if obj ~= nil then return true end

    if fromSq.isWindowTo and type(fromSq.isWindowTo) == "function" then
        local ok, value = pcall(function() return fromSq:isWindowTo(toSq) end)
        if ok and value == true then return true end
    end

    return false
end

local function edgeHasDoorLike(fromSq, toSq)
    if not fromSq or not toSq then return false end

    if getEdgeDoorLikeObject(fromSq, toSq) ~= nil then
        return true
    end

    if fromSq.isDoorTo and type(fromSq.isDoorTo) == "function" then
        local ok, value = pcall(function() return fromSq:isDoorTo(toSq) end)
        if ok and value == true then return true end
    end

    return false
end

-- Для squareIsEnclosed:
-- low fence и окно/оконная рама считаются реальным выходом из ограждения.
-- TallHoppable остаётся стеной.
local function edgeIsOpenForEnclosure(fromSq, toSq)
    if edgeIsLowHoppable(fromSq, toSq) then return true end
    if edgeHasWindowLike(fromSq, toSq) then return true end
    return false
end

local function squareIsEnclosed(square)
    local MAX_STEPS = 1000
    local diagnostics = {
        maxSteps = MAX_STEPS,
        stepsUsed = 0,
        wallsNearbySteps = 0,
        wallInFrontSteps = 0,
        escapeReason = nil
    }

    if not square then
        diagnostics.escapeReason = "encountered an unscanned tile in modData"
        return false, diagnostics
    end

    local startX, startY = square:getX(), square:getY()
    local gridData = ModData.getOrCreate("WH_PassabilityGrid_v2")

    -- Только READ из live-world. Никаких новых route-тайлов в ModData.
    -- Если нужные squares уже выгружены, остаётся прежний результат checkPass().
    local liveCell = getCell and getCell() or nil

    local startGx = math.floor(startX / 10)
    local startGy = math.floor(startY / 10)
    local startBucket = gridData[startGx * 100000 + startGy]
    local startMask = startBucket and startBucket[startX * 100000 + startY] or 0

    if Bit.has(startMask, MASK_WATER) then
        return true, diagnostics
    end

    local curX, curY = startX, startY
    local currentDir = 0

    -- Память "крысы":
    -- previousX/Y          - тайл, с которого был сделан предыдущий шаг;
    -- followSide           - с какой стороны траектории удерживается конкретная стена;
    -- followedWallOnPreviousTile - предыдущий шаг был прямо вдоль этой стены.
    --
    -- Именно followedWallOnPreviousTile позволяет отличить "конец старого забора"
    -- от совершенно новой стены, которая случайно появилась впереди.
    local previousX, previousY = nil, nil
    local followSide = nil -- "left" / "right"
    local followedWallOnPreviousTile = false

    local visited = {}
    local visitedList = {}
    -- Аварийный режим после обнаружения цикла: крыса обязана идти только NORTH,
    -- пока непосредственно северный проход не окажется перекрыт стеной.
    local escapeNorthMode = false

    local startKey = startX * 100000 + startY
    visited[startKey] = true
    table.insert(visitedList, startKey)

    local function getSideDir(dir, side)
        if side == "right" then
            return (dir + 1) % 4
        end
        return (dir + 3) % 4
    end

    for step = 1, MAX_STEPS do
        diagnostics.stepsUsed = step - 1

        if math.abs(curX - startX) > 300 or math.abs(curY - startY) > 300 then
            diagnostics.escapeReason = "escaped beyond the 300-tile distance limit"
            return false, diagnostics
        end

        local moved = false
        local wallNearbyThisStep = false
        local wallInFrontThisStep = false

        -- Результаты checkPass кэшируются только на текущем шаге крысы.
        local checked = {}

        local function inspectDir(d)
            local cached = checked[d]
            if cached then
                return cached.blocked, cached.isNil
            end

            local dirInfo = DIRS[d]
            local tx = curX + dirInfo.dx
            local ty = curY + dirInfo.dy
            local isBlocked, isNil = checkPass(gridData, curX, curY, tx, ty)

            -- В WH_PassabilityGrid low fence по-прежнему может иметь collide/isBlockedTo
            -- и потому храниться как blocked. Для enclosure это НЕ глухая стена:
            -- zombie может перелезть low fence; окно также является разрушаемым выходом.
            --
            -- ВАЖНО: TallHoppable здесь НЕ открывается.
            if isBlocked and not isNil and liveCell then
                local fromSq = liveCell:getGridSquare(curX, curY, square:getZ())
                local toSq = liveCell:getGridSquare(tx, ty, square:getZ())
                if fromSq and toSq and edgeIsOpenForEnclosure(fromSq, toSq) then
                    isBlocked = false
                end
            end

            checked[d] = {
                blocked = isBlocked == true,
                isNil = isNil == true
            }

            if isBlocked then
                wallNearbyThisStep = true
                if d == currentDir then
                    wallInFrontThisStep = true
                end
            end

            return isBlocked == true, isNil == true
        end

        local function abortOnNil(isNil)
            if not isNil then return false end

            if wallNearbyThisStep then
                diagnostics.wallsNearbySteps = diagnostics.wallsNearbySteps + 1
            end
            if wallInFrontThisStep then
                diagnostics.wallInFrontSteps = diagnostics.wallInFrontSteps + 1
            end

            diagnostics.escapeReason = "encountered an unscanned tile in modData"
            return true
        end

        -- Делает один обычный кардинальный шаг и сохраняет координату прошлого тайла.
        -- armWallContinuation=true означает:
        -- "мы шли прямо вдоль стены, поэтому на следующем тайле обязаны проверить,
        -- продолжилась ли ИМЕННО ЭТА стена".
        local function commitMove(nextDir, armWallContinuation)
            previousX = curX
            previousY = curY

            local dirInfo = DIRS[nextDir]
            curX = curX + dirInfo.dx
            curY = curY + dirInfo.dy
            currentDir = nextDir
            followedWallOnPreviousTile = armWallContinuation == true
            moved = true
        end

        ------------------------------------------------------------------------
        -- 0. АВАРИЙНЫЙ ПОБЕГ ИЗ ЦИКЛА: ТОЛЬКО НА СЕВЕР.
        --
        -- После телепорта в самый северо-восточный посещённый тайл этот режим
        -- имеет абсолютный приоритет над всей логикой стен.
        --
        -- Пока NORTH открыт:
        --   * игнорируем стены слева/справа;
        --   * не ищем старую стену;
        --   * не примыкаем к новому забору;
        --   * не выключаем режим из-за нового непосещённого тайла;
        --   * делаем только следующий шаг NORTH.
        --
        -- Если NORTH ведёт в unscanned область — это успешный побег наружу.
        -- Если NORTH перекрыт стеной — побег заканчивается, и на этом же тайле
        -- снова начинает работать обычный алгоритм следования вдоль стен.
        ------------------------------------------------------------------------
        if escapeNorthMode then
            local northBlocked, northNil = inspectDir(0)
            if abortOnNil(northNil) then
                return false, diagnostics
            end

            if not northBlocked then
                commitMove(0, false)
            else
                escapeNorthMode = false
                currentDir = 0

                previousX = nil
                previousY = nil
                followSide = nil
                followedWallOnPreviousTile = false
            end
        end

        ------------------------------------------------------------------------
        -- 1. ЕСЛИ СТОРОНА СТЕНЫ ЕЩЁ НЕ ИЗВЕСТНА — ПЫТАЕМСЯ ЕЁ ОПРЕДЕЛИТЬ.
        ------------------------------------------------------------------------
        if not moved and followSide == nil then
            local leftDir = (currentDir + 3) % 4
            local rightDir = (currentDir + 1) % 4

            local leftBlocked, leftNil = inspectDir(leftDir)
            if abortOnNil(leftNil) then return false, diagnostics end

            local rightBlocked, rightNil = inspectDir(rightDir)
            if abortOnNil(rightNil) then return false, diagnostics end

            if leftBlocked then
                followSide = "left"
            elseif rightBlocked then
                followSide = "right"
            end
        end

        ------------------------------------------------------------------------
        -- 2. ГЛАВНЫЙ ФИКС: ПОТЕРЯ КОНКРЕТНОЙ СТАРОЙ СТЕНЫ.
        --
        -- Если на прошлом тайле крыса шла ПРЯМО вдоль стены, а на новом тайле
        -- с той же стороны проход уже открыт, это геометрически означает,
        -- что крыса только что прошла за конец тонкого ребра стены.
        --
        -- ЛЮБАЯ новая стена впереди/сзади/с другой стороны имеет меньший приоритет.
        -- Первый обязательный манёвр — шаг в сторону потерянной стены.
        ------------------------------------------------------------------------
        if not moved and followSide ~= nil and followedWallOnPreviousTile and previousX ~= nil then
            local lostSideDir = getSideDir(currentDir, followSide)
            local stillBlocked, sideNil = inspectDir(lostSideDir)
            if abortOnNil(sideNil) then return false, diagnostics end

            if not stillBlocked then
                -- Потерянная сторона открыта, следовательно этот шаг физически допустим.
                --
                -- После него возможны только два естественных исхода:
                --   A) впереди на новой ориентации слева/справа окажется продолжение стены
                --      -> крыса пойдёт прямо: суммарный поворот 90 градусов;
                --   B) продолжения нет
                --      -> обычное правило руки на следующем шаге снова повернёт
                --         в ту же сторону: суммарный поворот 180 градусов и
                --         выход на обратную сторону старого забора.
                commitMove(lostSideDir, false)
            end
        end

        ------------------------------------------------------------------------
        -- 3. СТАРОЕ ПОВЕДЕНИЕ В ПОЛНОСТЬЮ ОТКРЫТОМ ПОЛЕ.
        --
        -- На север автоматически идём ТОЛЬКО если крыса ещё не привязалась
        -- к конкретной стене. После контакта со стеной all-open больше не имеет
        -- права сбрасывать направление на NORTH.
        ------------------------------------------------------------------------
        if not moved and followSide == nil then
            local allOpen = true

            for d = 0, 3 do
                local isBlocked, isNil = inspectDir(d)
                if abortOnNil(isNil) then return false, diagnostics end
                if isBlocked then
                    allOpen = false
                    break
                end
            end

            if allOpen then
                commitMove(0, false)
            end
        end

        ------------------------------------------------------------------------
        -- 4. escapeNorthMode обрабатывается в самом начале шага и потому
        -- имеет более высокий приоритет, чем любая обычная логика стен.
        ------------------------------------------------------------------------

        ------------------------------------------------------------------------
        -- 5. ОБЫЧНОЕ СЛЕДОВАНИЕ ВДОЛЬ СТЕНЫ.
        --
        -- Если старая стена удерживалась слева:
        --   left -> straight -> right -> back
        --
        -- Если справа:
        --   right -> straight -> left -> back
        --
        -- После принудительного первого шага вокруг конца стены этот же блок
        -- автоматически определяет 90 или 180 градусов:
        --   * сторона заблокирована новым сегментом того же забора -> прямо (90);
        --   * сторона открыта -> ещё один поворот к старой стене (180).
        ------------------------------------------------------------------------
        if not moved then
            local checkDirs

            if followSide == "right" then
                checkDirs = {
                    (currentDir + 1) % 4,
                    currentDir,
                    (currentDir + 3) % 4,
                    (currentDir + 2) % 4
                }
            else
                checkDirs = {
                    (currentDir + 3) % 4,
                    currentDir,
                    (currentDir + 1) % 4,
                    (currentDir + 2) % 4
                }
            end

            local sideBlockedBeforeMove = false
            if followSide ~= nil then
                local sideDir = getSideDir(currentDir, followSide)
                local sideBlocked, sideNil = inspectDir(sideDir)
                if abortOnNil(sideNil) then return false, diagnostics end
                sideBlockedBeforeMove = sideBlocked
            end

            for i = 1, 4 do
                local nextDir = checkDirs[i]
                local isBlocked, isNil = inspectDir(nextDir)
                if abortOnNil(isNil) then return false, diagnostics end

                if not isBlocked then
                    local wasStraightAlongWall =
                        followSide ~= nil and
                        nextDir == currentDir and
                        sideBlockedBeforeMove

                    commitMove(nextDir, wasStraightAlongWall)
                    break
                end
            end
        end

        ------------------------------------------------------------------------
        -- 6. Если сторона стены ещё не была известна до движения, следующий шаг
        -- сам определит её по фактически соседнему ребру.
        --
        -- Если же текущая сторона больше никогда не встретит старую стену из-за
        -- аномальной геометрии, visited/escapeNorthMode ниже разорвёт локальный цикл.
        ------------------------------------------------------------------------

        if wallNearbyThisStep then
            diagnostics.wallsNearbySteps = diagnostics.wallsNearbySteps + 1
        end
        if wallInFrontThisStep then
            diagnostics.wallInFrontSteps = diagnostics.wallInFrontSteps + 1
        end

        if not moved then
            diagnostics.stepsUsed = step
            return true, diagnostics
        end

        diagnostics.stepsUsed = step

        local key = curX * 100000 + curY

        if escapeNorthMode then
            -- Пока идёт аварийный побег, новые северные тайлы только записываются.
            -- Новый непосещённый тайл НЕ выключает escapeNorthMode.
            if not visited[key] then
                visited[key] = true
                table.insert(visitedList, key)
            end

        elseif visited[key] then
            --------------------------------------------------------------------
            -- ОБНАРУЖЕН ЦИКЛ.
            --
            -- Телепортируем крысу в самый северный посещённый тайл.
            -- При одинаковом Y выбираем самый восточный X.
            -- После этого гарантированно включается постоянный побег NORTH.
            --------------------------------------------------------------------
            local bestKey = key
            local minY = 999999
            local maxX = -999999

            for i = 1, #visitedList do
                local k = visitedList[i]
                local vx = math.floor(k / 100000)
                local vy = k % 100000

                if vy < minY then
                    minY = vy
                    maxX = vx
                    bestKey = k
                elseif vy == minY and vx > maxX then
                    maxX = vx
                    bestKey = k
                end
            end

            curX = math.floor(bestKey / 100000)
            curY = bestKey % 100000
            currentDir = 0
            escapeNorthMode = true

            previousX = nil
            previousY = nil
            followSide = nil
            followedWallOnPreviousTile = false

        else
            visited[key] = true
            table.insert(visitedList, key)
        end
    end

    diagnostics.stepsUsed = MAX_STEPS
    return true, diagnostics
end

local function squareIsWater(square)
    if not square then return false end

    local x, y = square:getX(), square:getY()
    local mask = getTileModData(x, y)
    if Bit.has(mask, MASK_WATER) then return true end

    local ok, wet = pcall(function()
        if not IsoFlagType or not IsoFlagType.water then return false end
        if square:has(IsoFlagType.water) then return true end
        local p = square:getProperties()
        if p and p:has(IsoFlagType.water) then return true end
        local f = square:getFloor()
        return f and f:hasProperty(IsoFlagType.water) or false
    end)
    
    if not ok then return false end
    return wet == true
end

-- TRUE-only проверки занятости центра тайла.
-- Если API отсутствует, падает или возвращает что-либо кроме literal true,
-- тайл НЕ блокируется этой проверкой. То есть здесь fail-open семантика.
local function squareIsSolidTransBlocked(square)
    if not square or not square.isSolidTrans or type(square.isSolidTrans) ~= "function" then
        return false
    end

    local ok, value = pcall(function() return square:isSolidTrans() end)
    return ok and value == true
end

local function squareHasVehicleIntersection(square)
    if not square or not square.isVehicleIntersecting or type(square.isVehicleIntersecting) ~= "function" then
        return false
    end

    local ok, value = pcall(function() return square:isVehicleIntersecting() end)
    return ok and value == true
end

local function canPass(fromSq, toSq, fromX, fromY, toX, toY)
    if fromSq and not (fromX and fromY) then
        fromX = fromSq:getX()
        fromY = fromSq:getY()
    end
    if toSq and not (toX and toY) then
        toX = toSq:getX()
        toY = toSq:getY()
    end

    if not fromX or not fromY or not toX or not toY then
        if not toSq then return false, true end
        if not fromSq then return true, false end
    end

    local toMask = getTileModData(toX, toY)
    local fromMask = getTileModData(fromX, fromY)

    if squareIsWater(toSq) or Bit.has(toMask, MASK_WATER) or
       squareIsWater(fromSq) or Bit.has(fromMask, MASK_WATER) then
        return true, false
    end

    local isBlocked = false
    local dx = toX - fromX
    local dy = toY - fromY

    if dy == -1 then
        if (fromSq and isSideBlocked(fromSq, true)) or Bit.has(fromMask, MASK_NORTH) then isBlocked = true end
    elseif dy == 1 then
        if (toSq and isSideBlocked(toSq, true)) or Bit.has(toMask, MASK_NORTH) then isBlocked = true end
    elseif dx == -1 then
        if (fromSq and isSideBlocked(fromSq, false)) or Bit.has(fromMask, MASK_WEST) then isBlocked = true end
    elseif dx == 1 then
        if (toSq and isSideBlocked(toSq, false)) or Bit.has(fromMask, MASK_WEST) then isBlocked = true end
    end

    local isNil = (not toSq) and (toMask == 0)
    return isBlocked, isNil
end

local function squareIsSafehouse(square)
    if not square or SafeHouse == nil then return false end
    local found = false
    local ok = pcall(function()
        if SafeHouse.getSafeHouse then
            found = SafeHouse.getSafeHouse(square) ~= nil
        end
        if not found and SafeHouse.getSafehouseOverlapping then
            local x, y = square:getX(), square:getY()
            found = SafeHouse.getSafehouseOverlapping(x, y, x, y) ~= nil
        end
    end)
    return ok and found
end

-- Проверка пригодности тайла
local function squareIsUsable(square, allowIndoorFallback)
    if not square then return false end

    if not square.getProperties or type(square.getProperties) ~= "function" then
        return false
    end

    local solid = false
    if square.isSolid and type(square.isSolid) == "function" then
        pcall(function() solid = square:isSolid() end)
    end
    if solid then return false end

    -- Дополнительная защита spawn-square от мебели solidtrans и машин.
    -- Блокируем только при подтверждённом literal true; ошибка/нет API/false
    -- сами по себе НЕ делают square непригодным.
    if squareIsSolidTransBlocked(square) then return false end
    if squareHasVehicleIntersection(square) then return false end

    if squareIsWater(square) or squareIsSafehouse(square) then return false end

    if not allowIndoorFallback then
        local outside = true
        if square.isOutside and type(square.isOutside) == "function" then
            pcall(function() outside = (square:isOutside() == true) end)
        end
        if not outside then return false end

        local insideBuildingOrRoom = false
        pcall(function()
            local room = (square.getRoom and type(square.getRoom) == "function") and square:getRoom() or nil
            local bldg = (square.getBuilding and type(square.getBuilding) == "function") and square:getBuilding() or nil
            insideBuildingOrRoom = (room ~= nil) or (bldg ~= nil)
        end)
        if insideBuildingOrRoom then return false end
    end

    return true
end

--------------------------------------------------------------------------------
-- ЕДИНЫЙ API ПРОВЕРКИ БЕЗОПАСНОСТИ ТАЙЛА
--------------------------------------------------------------------------------
local function getSpawnSafetyResult(square, allowIndoorFallback)
    if not square then return false, "not usable", nil end
    if squareIsWater(square) then return false, "on water", nil end
    if squareIsSafehouse(square) then return false, "safehouse", nil end
    if not squareIsUsable(square, allowIndoorFallback) then return false, "not usable", nil end

    local ok, isEnclosed, enclosureData = pcall(squareIsEnclosed, square)
    if not ok then return false, "not usable", nil end
    if isEnclosed then return false, "enclosed", enclosureData end

    return true, nil, enclosureData
end

function isSquareSafeForSpawn(square, allowIndoorFallback)
    local safe = getSpawnSafetyResult(square, allowIndoorFallback)
    return safe == true
end

local function writeSpawnSuccessLog(groupType, spawnedCount, enclosureData)
    local data = enclosureData or {
        maxSteps = 1000,
        stepsUsed = 0,
        wallsNearbySteps = 0,
        wallInFrontSteps = 0,
        escapeReason = "encountered an unscanned tile in modData"
    }

    print("WANDERING HORDES LOG:")
    print("Successful spawn of horde. Size: " .. tostring(groupType) .. ". Zombies: " .. tostring(spawnedCount) .. ".")
    print("isEnclosed data: Spawned due to " .. tostring(data.escapeReason or "encountered an unscanned tile in modData") .. ". Amount of steps used from " .. tostring(data.maxSteps or 1000) .. ": " .. tostring(data.stepsUsed or 0) .. ". Number of steps with walls nearby: " .. tostring(data.wallsNearbySteps or 0) .. ". Number of steps with the wall in front: " .. tostring(data.wallInFrontSteps or 0) .. ".")
end

local function writeSpawnFailureLog(reason)
    print("WANDERING HORDES LOG: Failed spawn of horde: Reason: tile is " .. tostring(reason or "not usable") .. ".")
end

local function rememberSquareZ(square, z)
    if square then
        local x, y, sqZ = square:getX(), square:getY(), square:getZ()
        local key = (x + 30000) * 1200000 + (y + 30000) * 16 + sqZ
        squareZCache[key] = math.floor(tonumber(z) or 0)
    end
    return square
end

local function getSquareZ(square, fallback)
    if square then
        local x, y, sqZ = square:getX(), square:getY(), square:getZ()
        local key = (x + 30000) * 1200000 + (y + 30000) * 16 + sqZ
        if squareZCache[key] ~= nil then
            return squareZCache[key]
        end
        local ok, result = pcall(function() return square:getZ() end)
        if ok and result ~= nil then return math.floor(result) end
    end
    return math.floor(tonumber(fallback) or 0)
end

local function getPlayerZ(player, square, fallback)
    local z = nil
    if player then
        pcall(function() z = player:getZ() end)
    end
    if z == nil and square then
        z = getSquareZ(square, nil)
    end
    return math.floor(tonumber(z) or tonumber(fallback) or 0)
end

local function serverRuntimeActive()
    local active = false
    pcall(function() active = isServer and isServer() == true end)
    return active
end

local function clientRuntimeActive()
    local active = false
    pcall(function() active = isClient and isClient() == true end)
    return active
end

local function serverLogicAllowed()
    return serverRuntimeActive() or not clientRuntimeActive()
end

local function readGameMinuteStamp()
    local gameTime = getGameTime and getGameTime() or nil
    if not gameTime then return 0 end

    local hours = 0
    pcall(function() hours = gameTime:getWorldAgeHours() end)
    return math.floor((tonumber(hours) or 0) * 60 + 0.000001)
end

local function refreshGameMinuteStamp()
    currentGameMinuteStamp = readGameMinuteStamp()
end

local function getCurrentGameMinuteStamp()
    if currentGameMinuteStamp == nil then
        refreshGameMinuteStamp()
    end
    return tonumber(currentGameMinuteStamp) or 0
end

local function perTickBudget(total)
    total = math.max(0, math.floor(tonumber(total) or 0))
    if total <= 0 then return 0 end
    return math.max(1, math.ceil(total / PROCESSING_CYCLE_TICKS))
end

local function gameSimulationPaused()
    local paused = false
    pcall(function()
        if GameTime and GameTime.isGamePaused then
            paused = GameTime.isGamePaused() == true
        elseif getGameSpeed then
            paused = getGameSpeed() == 0
        end
    end)
    return paused
end

local function zombieIsDead(zombie)
    -- Единственный критерий смерти physical zombie: штатный IsoGameCharacter:isDead().
    -- nil, выгрузка чанка, removeFromWorld() и отсутствие square НЕ являются смертью.
    if not zombie then return false end

    local ok, dead = pcall(function() return zombie:isDead() end)
    return ok and dead == true
end

local function zombieHasLoadedSquare(zombie)
    -- Наличие загруженного physical-представления проверяем только через getSquare().
    -- Если ссылка nil, square отсутствует или вызов временно недоступен, это MISSING,
    -- а не DEAD. Дальше решение принимает physical-passport generation/recovery.
    if not zombie then return false end

    local ok, square = pcall(function() return zombie:getSquare() end)
    return ok and square ~= nil
end

-- Сравнение synthetic Sound-goal теперь строится ТОЛЬКО на фактической
-- цели PathFindBehavior2, которую сам движок хранит после pathToSound().
-- Старый helper сравнения цели больше не используется.
local SOUND_TARGET_COMPARE_EPSILON = 0.001

local function readPathBehaviorTarget(pathBehavior)
    if not pathBehavior then return nil, nil, nil, false end

    if not pathBehavior.getTargetX or type(pathBehavior.getTargetX) ~= "function" or
       not pathBehavior.getTargetY or type(pathBehavior.getTargetY) ~= "function" or
       not pathBehavior.getTargetZ or type(pathBehavior.getTargetZ) ~= "function" then
        return nil, nil, nil, false
    end

    local x, y, z = nil, nil, nil

    local okX = pcall(function() x = pathBehavior:getTargetX() end)
    local okY = pcall(function() y = pathBehavior:getTargetY() end)
    local okZ = pcall(function() z = pathBehavior:getTargetZ() end)

    x = tonumber(x)
    y = tonumber(y)
    z = tonumber(z)

    if not okX or not okY or not okZ or x == nil or y == nil or z == nil then
        return nil, nil, nil, false
    end

    return x, y, z, true
end

local function pathBehaviorTargetsMatch(ax, ay, az, bx, by, bz)
    ax, ay, az = tonumber(ax), tonumber(ay), tonumber(az)
    bx, by, bz = tonumber(bx), tonumber(by), tonumber(bz)

    if ax == nil or ay == nil or az == nil or
       bx == nil or by == nil or bz == nil then
        return false
    end

    return math.abs(ax - bx) <= SOUND_TARGET_COMPARE_EPSILON and
           math.abs(ay - by) <= SOUND_TARGET_COMPARE_EPSILON and
           math.abs(az - bz) <= SOUND_TARGET_COMPARE_EPSILON
end

local function getZombieInterruptionState(zombie)
    if not zombie or zombieIsDead(zombie) or not zombieHasLoadedSquare(zombie) then return "invalid" end

    -- Игрок: маршрут Wandering Hordes отключается навсегда для этой physical-жизни,
    -- но паспорт сохраняется для идентификации, таймера и удаления за render-zone.
    local target = nil
    pcall(function() target = zombie:getTarget() end)
    if target and instanceof(target, "IsoPlayer") then
        return "player"
    end

    -- Thump-state намеренно НЕ является interruption.
    -- WH больше не отслеживает getThumpTarget(): если текущая WH-цель ведёт
    -- через окно/дверь, route-builder помечает её как "assault", а stuck-manager
    -- временно игнорирует такого zombie. Новый WH route можно выдавать даже во
    -- время ломания объекта; vanilla физически удержит zombie у препятствия,
    -- пока оно не будет разрушено.

    -- Поедание тела — vanilla-действие, которое старый stable-код тоже защищал
    -- от перезаписи wandering-route.
    local eatTarget = nil
    pcall(function() eatTarget = zombie:getEatBodyTarget() end)
    if eatTarget ~= nil then
        return "eat"
    end

    -- Звук: только временно отдаём управление vanilla AI.
    -- В отличие от getLastHeardSound(), isGoalSound() показывает текущий тип Goal
    -- внутри PathFindBehavior2.
    --
    -- Для synthetic WH pathToSound() НЕ сравниваем координаты, которые мы просили
    -- у pathToSound(). После выдачи маршрута WH сохраняет фактические targetX/Y/Z,
    -- которые вернул сам PathFindBehavior2 через getTargetX/Y/Z().
    --
    -- Здесь снова читаем ТЕКУЩИЕ engine targetX/Y/Z. Если они совпадают с сохранённой
    -- engine-целью WH, это "whsound". Если Goal.Sound есть, но target уже другой,
    -- значит Sound-goal был перезаписан внешним vanilla-звуком.
    local pathBehavior = nil
    pcall(function() pathBehavior = zombie:getPathFindBehavior2() end)
    if pathBehavior and pathBehavior.isGoalSound then
        local ok, isSound = pcall(function() return pathBehavior:isGoalSound() end)
        if ok and isSound == true then
            local modData = zombie:getModData()
            local savedX = modData and tonumber(modData.whOwnSoundPathX) or nil
            local savedY = modData and tonumber(modData.whOwnSoundPathY) or nil
            local savedZ = modData and tonumber(modData.whOwnSoundPathZ) or nil

            local currentX, currentY, currentZ, gotCurrentTarget =
                readPathBehaviorTarget(pathBehavior)

            if gotCurrentTarget and
               pathBehaviorTargetsMatch(
                   currentX, currentY, currentZ,
                   savedX, savedY, savedZ
               ) then
                return "whsound"
            end

            return "sound"
        end
    end

    return "none"
end

local PATH_UPDATE_INTERVAL_GAME_MINUTES = 1

-- Prototype physical route:
-- 7 Chebyshev-tiles, live API rays, no route tiles written to ModData.
local PATH_LOOKAHEAD_TILES = 7
local PATH_RAY_STEP_DEGREES = 4
local PATH_RAY_FULL_TURN_DEGREES = 360

local function roundPathCoordinate(value)
    if value >= 0 then
        return math.floor(value + 0.5)
    end
    return math.ceil(value - 0.5)
end

-- Радиус штурма домов.
-- Если настройка отсутствует/не читается, используется 30 тайлов.
local function getHouseAssaultRadius()
    local radius = nil

    if WanderingHordes and WanderingHordes.GetNumber then
        local ok, value = pcall(function()
            return WanderingHordes.GetNumber("HouseAssaultRadius")
        end)
        if ok then
            radius = tonumber(value)
        end
    end

    if radius == nil then
        radius = 30
    end

    return math.max(0, radius)
end

-- true = рядом есть хотя бы один живой игрок, поэтому здания разрешено штурмовать.
-- Проверяется ОДИН раз на одно реальное построение маршрута, а не для каждой точки.
local function zombieMayAssaultHouses(zombie)
    if not zombie then return false end

    local radius = getHouseAssaultRadius()
    local radiusSq = radius * radius
    local zx, zy = zombie:getX(), zombie:getY()
    local players = getPlayerList()

    for i = 1, #players do
        local player = players[i]
        if player then
            local dx = zx - player:getX()
            local dy = zy - player:getY()
            if (dx * dx + dy * dy) <= radiusSq then
                return true
            end
        end
    end

    return false
end

--------------------------------------------------------------------------------
-- LIVE PHYSICAL-RAY ROUTING
--
-- Здесь WH_PassabilityGrid_v2 НЕ читается и НЕ изменяется.
-- Все squares/edges берутся напрямую из загруженного IsoCell.
--------------------------------------------------------------------------------

local function liveSquareIsWater(square)
    if not square then return true end

    local wet = false
    pcall(function()
        if not IsoFlagType or not IsoFlagType.water then return end

        if square.has and type(square.has) == "function" and square:has(IsoFlagType.water) then
            wet = true
            return
        end

        local props = square.getProperties and square:getProperties() or nil
        if props and props.has and props:has(IsoFlagType.water) then
            wet = true
            return
        end

        local floor = square.getFloor and square:getFloor() or nil
        if floor and floor.hasProperty and floor:hasProperty(IsoFlagType.water) then
            wet = true
        end
    end)

    return wet == true
end

local function liveSquareCenterBlocked(square)
    if not square then return true end
    if liveSquareIsWater(square) then return true end

    local solid = false
    if square.isSolid and type(square.isSolid) == "function" then
        local ok, value = pcall(function() return square:isSolid() end)
        solid = ok and value == true
    end
    if solid == true then return true end

    -- Не даём physical-ray считать доступным центр square, если движок
    -- ПОДТВЕРДИЛ solidtrans или пересечение с машиной. Ошибка API и false
    -- трактуются как "нет подтверждённой блокировки".
    if squareIsSolidTransBlocked(square) then return true end
    if squareHasVehicleIntersection(square) then return true end

    return false
end

local function liveRouteEdgePassable(fromSq, toSq, allowHouseAssault)
    if not fromSq or not toSq then return false, false end

    local ok, blocked = pcall(function()
        return fromSq:isBlockedTo(toSq)
    end)

    if not ok then
        return false, false
    end

    if blocked ~= true then
        return true, false
    end

    -- ВАЖНО: window/door определяем ДО LowHoppable.
    -- Разбитое/уничтоженное/open opening БЕЗ barricade = обычный проход.
    -- Целое закрытое окно/дверь = прежний assault edge внутри HouseAssaultRadius.
    local openingState = classifyWindowDoorEdge(fromSq, toSq)

    if openingState == "free" then
        return true, false
    elseif openingState == "assault" then
        if allowHouseAssault then
            -- true во втором return = это assault edge.
            return true, true
        end

        -- Вне HouseAssaultRadius целое окно/дверь остаются препятствием.
        return false, false
    end

    -- Только теперь разрешаем настоящий low-hoppable fence.
    if edgeIsLowHoppable(fromSq, toSq) then
        return true, false
    end

    return false, false
end

-- Проверяет один cardinal переход плюс центр нового тайла.
-- Второе значение = этот конкретный edge является разрешённым окном/дверью.
local function liveRouteCanStep(fromSq, toSq, allowHouseAssault)
    if not toSq then return false, false end
    if liveSquareCenterBlocked(toSq) then return false, false end
    return liveRouteEdgePassable(fromSq, toSq, allowHouseAssault)
end

-- Supercover/DDA trace через непрерывную координату zombie.
-- Проверяет КАЖДОЕ пересечённое N/W-ребро через relation API.
-- На exact-corner принимается любой из двух реальных L-переходов.
local function traceLiveRouteRay(zx, zy, z, angle, gridDistance, allowHouseAssault, preferLeft)
    local cell = getCell and getCell()
    if not cell then return false, nil, nil, false end

    local dirX = math.cos(angle)
    local dirY = math.sin(angle)
    local maxComponent = math.max(math.abs(dirX), math.abs(dirY))
    if maxComponent <= 0 then return false, nil, nil, false end

    gridDistance = math.max(0, tonumber(gridDistance) or 0)
    local travelT = gridDistance / maxComponent

    local curX = math.floor(zx)
    local curY = math.floor(zy)
    local curSq = cell:getGridSquare(curX, curY, z)
    if not curSq or liveSquareCenterBlocked(curSq) then
        return false, nil, nil, false
    end

    local stepX = 0
    if dirX > 0 then stepX = 1 elseif dirX < 0 then stepX = -1 end

    local stepY = 0
    if dirY > 0 then stepY = 1 elseif dirY < 0 then stepY = -1 end

    local INF = math.huge
    local absDirX = math.abs(dirX)
    local absDirY = math.abs(dirY)

    local tDeltaX = absDirX > 0 and (1 / absDirX) or INF
    local tDeltaY = absDirY > 0 and (1 / absDirY) or INF

    local tMaxX = INF
    if stepX > 0 then
        tMaxX = ((curX + 1) - zx) / dirX
    elseif stepX < 0 then
        tMaxX = (zx - curX) / (-dirX)
    end

    local tMaxY = INF
    if stepY > 0 then
        tMaxY = ((curY + 1) - zy) / dirY
    elseif stepY < 0 then
        tMaxY = (zy - curY) / (-dirY)
    end

    local EPS = 0.000001

    while true do
        local nextT = math.min(tMaxX, tMaxY)
        if nextT > travelT + EPS then
            break
        end

        if tMaxX < tMaxY - EPS then
            local nextX = curX + stepX
            local nextY = curY
            local nextSq = cell:getGridSquare(nextX, nextY, z)

            local canStep, assaultEdge = liveRouteCanStep(curSq, nextSq, allowHouseAssault)
            if not canStep then
                return false, nil, nil, false
            end

            -- Первое окно/дверь завершает ray НЕМЕДЛЕННО.
            -- Не проверяем комнату/стены за ним.
            -- Final sound tile = ровно соседний tile ЗА этим edge.
            if assaultEdge then
                return true, nextX, nextY, true
            end

            curX, curY, curSq = nextX, nextY, nextSq
            tMaxX = tMaxX + tDeltaX

        elseif tMaxY < tMaxX - EPS then
            local nextX = curX
            local nextY = curY + stepY
            local nextSq = cell:getGridSquare(nextX, nextY, z)

            local canStep, assaultEdge = liveRouteCanStep(curSq, nextSq, allowHouseAssault)
            if not canStep then
                return false, nil, nil, false
            end

            if assaultEdge then
                return true, nextX, nextY, true
            end

            curX, curY, curSq = nextX, nextY, nextSq
            tMaxY = tMaxY + tDeltaY

        else
            --------------------------------------------------------------------
            -- ТОЧНОЕ ПОПАДАНИЕ В УГОЛ СЕТКИ
            --
            -- Нельзя просто "диагонально перепрыгнуть" угол: это позволило бы
            -- пролезть через щель нулевой ширины между двумя стенами.
            --
            -- Но и прежнее требование открыть ВСЕ четыре edge было слишком строгим.
            -- Реального tile-width пути достаточно, если открыт ХОТЯ БЫ ОДИН L:
            --
            --   X-first: current -> X -> diagonal
            --      ИЛИ
            --   Y-first: current -> Y -> diagonal
            --------------------------------------------------------------------
            local xSq = cell:getGridSquare(curX + stepX, curY, z)
            local ySq = cell:getGridSquare(curX, curY + stepY, z)
            local diagX = curX + stepX
            local diagY = curY + stepY
            local diagSq = cell:getGridSquare(diagX, diagY, z)

            if not diagSq or liveSquareCenterBlocked(diagSq) then
                return false, nil, nil, false
            end

            local function testLPath(firstSq)
                if not firstSq then
                    return false, nil, nil, false
                end

                local pass1, assault1 = liveRouteCanStep(curSq, firstSq, allowHouseAssault)
                if not pass1 then
                    return false, nil, nil, false
                end

                if assault1 then
                    -- Door/window on the first leg: target is directly behind it.
                    return true, firstSq:getX(), firstSq:getY(), true
                end

                local pass2, assault2 = liveRouteCanStep(firstSq, diagSq, allowHouseAssault)
                if not pass2 then
                    return false, nil, nil, false
                end

                if assault2 then
                    -- Door/window on the second leg: diagonal square is behind it.
                    return true, diagX, diagY, true
                end

                return true, nil, nil, false
            end

            -- Определяем, какой из двух соседних tile лежит слева/справа
            -- от МАТЕМАТИЧЕСКОГО луча в точке exact-corner.
            --
            -- В координатах PZ ось +Y направлена вниз, поэтому отрицательный
            -- 2D cross здесь соответствует визуальной LEFT-стороне луча,
            -- положительный — RIGHT.
            local cornerX = zx + dirX * nextT
            local cornerY = zy + dirY * nextT

            local xCenterX = xSq and (xSq:getX() + 0.5) or cornerX
            local xCenterY = xSq and (xSq:getY() + 0.5) or cornerY
            local yCenterX = ySq and (ySq:getX() + 0.5) or cornerX
            local yCenterY = ySq and (ySq:getY() + 0.5) or cornerY

            local crossX = dirX * (xCenterY - cornerY) - dirY * (xCenterX - cornerX)
            local crossY = dirX * (yCenterY - cornerY) - dirY * (yCenterX - cornerX)

            local firstSq, secondSq
            if preferLeft == true then
                if crossX <= crossY then
                    firstSq, secondSq = xSq, ySq
                else
                    firstSq, secondSq = ySq, xSq
                end
            else
                if crossX >= crossY then
                    firstSq, secondSq = xSq, ySq
                else
                    firstSq, secondSq = ySq, xSq
                end
            end

            -- Тип edge НЕ влияет на приоритет.
            -- Если первый L-путь геометрически допустим, он побеждает:
            -- OPEN остаётся OPEN, WINDOW/DOOR немедленно становится ASSAULT.
            local firstValid, firstTargetX, firstTargetY, firstAssault = testLPath(firstSq)
            if firstValid then
                if firstAssault then
                    return true, firstTargetX, firstTargetY, true
                end

                curX, curY, curSq = diagX, diagY, diagSq
                tMaxX = tMaxX + tDeltaX
                tMaxY = tMaxY + tDeltaY
            else
                -- Противоположный L проверяем ТОЛЬКО если L на постоянной
                -- стороне zombie оказался физически закрыт.
                local secondValid, secondTargetX, secondTargetY, secondAssault = testLPath(secondSq)
                if not secondValid then
                    return false, nil, nil, false
                end

                if secondAssault then
                    return true, secondTargetX, secondTargetY, true
                end

                curX, curY, curSq = diagX, diagY, diagSq
                tMaxX = tMaxX + tDeltaX
                tMaxY = tMaxY + tDeltaY
            end
        end
    end

    -- Обычный waypoint ставим в ЦЕНТР последнего полностью проверенного tile.
    -- Он никогда не оказывается ровно на N/W edge и не требует дополнительного
    -- непроверенного перехода.
    return true, curX + 0.5, curY + 0.5, false
end

-- Быстрая проверка cooldown БЕЗ построения траектории.
-- Используется менеджером до getPathWaypoint(), чтобы live-ray fan вообще
-- не запускался, пока zombie не получил право обновить path.
local function pathUpdateCooldownReady(zombie, forceUpdate)
    if forceUpdate then return true end
    if not zombie then return false end

    local modData = zombie:getModData()
    if not modData then return false end

    local lastPathMinute = tonumber(modData.whLastPathUpdateGameMinute)
    if lastPathMinute == nil then return true end

    local currentMinute = getCurrentGameMinuteStamp()

    -- На случай отката/перезагрузки игрового stamp разрешаем обновление.
    if currentMinute < lastPathMinute then
        return true
    end

    return (currentMinute - lastPathMinute) >= PATH_UPDATE_INTERVAL_GAME_MINUTES
end

local function getBlindSoundWaypoint(zombie, targetX, targetY)
    if not zombie then return nil, nil end

    local zx, zy = zombie:getX(), zombie:getY()
    local dx = targetX - zx
    local dy = targetY - zy
    local dist = math.sqrt(dx * dx + dy * dy)

    if dist <= 0 then
        return targetX, targetY
    end

    -- Тот же прямой аварийный «таран», который раньше создавался только
    -- после провала всех physical rays: ровно 7 Chebyshev-тайлов в сторону
    -- конечной passport-target, без WH-проверки стен/воды/solid/usable tile.
    local dirX = dx / dist
    local dirY = dy / dist
    local maxComponent = math.max(math.abs(dirX), math.abs(dirY))
    local scale = PATH_LOOKAHEAD_TILES
    if maxComponent > 0 then
        scale = PATH_LOOKAHEAD_TILES / maxComponent
    end

    return zx + dirX * scale, zy + dirY * scale
end

local function getPathWaypoint(zombie, targetX, targetY, targetZ)
    local zx, zy = zombie:getX(), zombie:getY()
    local dx = targetX - zx
    local dy = targetY - zy
    local dist = math.sqrt(dx * dx + dy * dy)

    if dist <= 0 then
        return targetX, targetY, "normal"
    end

    -- 7 тайлов именно по квадратной/Chebyshev геометрии PZ.
    -- По диагонали реальная евклидова длина может достигать 7*sqrt(2).
    local targetGridDistance = math.max(math.abs(dx), math.abs(dy))
    local rayDistance = math.min(PATH_LOOKAHEAD_TILES, targetGridDistance)
    local baseAngle = math.atan2(dy, dx)

    -- HouseAssaultRadius вычисляется один раз на весь fan.
    -- Window/door API дальше вообще не вызывается, если assault=false.
    local allowHouseAssault = zombieMayAssaultHouses(zombie)

    -- Постоянная сторона конкретного zombie/passport.
    -- Нужна ДО проверки 0°-луча, потому что exact-corner внутри любого луча
    -- тоже должен выбирать первый L-переход по той же постоянной LEFT/RIGHT стороне.
    local modData = zombie:getModData()
    local preferLeft = modData and modData.whRayPreferLeft
    if preferLeft == nil then
        preferLeft = (ZombRand(2) == 0)
        if modData then
            modData.whRayPreferLeft = preferLeft
        end
    else
        preferLeft = preferLeft == true
    end

    local function tryOffsetDegrees(offsetDeg)
        -- В координатах PZ +Y идёт на юг:
        -- отрицательный угол визуально поворачивает влево,
        -- положительный — вправо.
        local angle = baseAngle + math.rad(offsetDeg)
        return traceLiveRouteRay(
            zx,
            zy,
            math.floor(tonumber(targetZ) or tonumber(zombie:getZ()) or 0),
            angle,
            rayDistance,
            allowHouseAssault,
            preferLeft
        )
    end

    -- Сначала всегда идеальное направление на individual target.
    local clear, waypointX, waypointY, destructivePath = tryOffsetDegrees(0)
    if clear then
        return waypointX, waypointY, destructivePath == true and "assault" or "normal"
    end

    local preferredSign = preferLeft and -1 or 1

    -- 0 уже проверен.
    --
    -- ДАЛЬШЕ zombie вращает веер ТОЛЬКО в своей постоянной стороне,
    -- но проходит полный круг 360°:
    --
    -- LEFT :  0, -4, -8, -12, ... -180, ... -352, -356
    -- RIGHT:  0, +4, +8, +12, ... +180, ... +352, +356
    --
    -- После прохождения 180° луч физически оказывается на "другой стороне"
    -- стартового направления, но zombie НЕ меняет сторону поиска:
    -- например +330° вправо геометрически эквивалентно -30° влево,
    -- однако этот луч будет проверен только после полного clockwise-обхода до +330°.
    --
    -- 360° не проверяется, потому что это тот же самый луч, что и 0°.
    for magnitude = PATH_RAY_STEP_DEGREES,
                    PATH_RAY_FULL_TURN_DEGREES - PATH_RAY_STEP_DEGREES,
                    PATH_RAY_STEP_DEGREES do

        clear, waypointX, waypointY, destructivePath = tryOffsetDegrees(preferredSign * magnitude)
        if clear then
            return waypointX, waypointY, destructivePath == true and "assault" or "normal"
        end
    end

    -- АВАРИЙНЫЙ РЕЖИМ.
    --
    -- Если ВСЕ проверенные rays провалились, больше не доверяем упрощённой
    -- collision-геометрии WH. Выдаём vanilla zombie полноценный Goal.Sound
    -- РОВНО на 7 Chebyshev-тайлов в сторону конечной passport-target.
    --
    -- ВАЖНО:
    --   * здесь НЕТ проверки стен;
    --   * НЕТ проверки воды;
    --   * НЕТ проверки solid/furniture;
    --   * НЕТ проверки loaded/usable target tile;
    --   * даже если final target ближе 7 тайлов, аварийная точка всё равно
    --     строится на PATH_LOOKAHEAD_TILES по тому же направлению.
    --
    -- Возвращаем goalType="blindSound", поэтому assignIncrementalPath()
    -- вызовет pathToSound(), а native PZ pathfinder сам попробует найти путь.
    local blindX, blindY = getBlindSoundWaypoint(zombie, targetX, targetY)
    return blindX, blindY, "blindSound"
end

-- Полный сброс ТОЛЬКО текущего native path/goal непосредственно перед
-- фактической выдачей нового WH-маршрута.
-- Это заменяет прежний 10-minute soft reset: старый незавершённый маршрут
-- никогда не должен мешать принять свежий waypoint.
local function resetCurrentWanderingPathBeforeAssignment(zombie)
    if not zombie then return false end

    local modData = zombie:getModData()
    local pathBehavior = nil
    pcall(function()
        pathBehavior = zombie:getPathFindBehavior2()
    end)

    local touched = false

    if pathBehavior then
        if pathBehavior.cancel and type(pathBehavior.cancel) == "function" then
            local okCancel = pcall(function()
                pathBehavior:cancel()
            end)
            touched = touched or okCancel
        end

        if pathBehavior.reset and type(pathBehavior.reset) == "function" then
            local okReset = pcall(function()
                pathBehavior:reset()
            end)
            touched = touched or okReset
        end
    end

    -- Старые transient markers относятся к уже отменённому route.
    modData.whOwnSoundPathX = nil
    modData.whOwnSoundPathY = nil
    modData.whOwnSoundPathZ = nil
    modData.whWaypointX = nil
    modData.whWaypointY = nil
    modData.whRouteGoalType = nil
    modData.whLastPathUpdateGameMinute = nil

    return touched
end

local function assignIncrementalPath(zombie, targetX, targetY, targetZ, forceUpdate, forcedGoalType)
    if not zombie or zombieIsDead(zombie) or not zombieHasLoadedSquare(zombie) then return false end

    -- Внутренняя страховка для любых прямых вызовов функции.
    -- До истечения cooldown getPathWaypoint() и тяжёлые проверки не запускаются.
    if not pathUpdateCooldownReady(zombie, forceUpdate) then
        return false
    end

    local modData = zombie:getModData()
    local currentMinute = getCurrentGameMinuteStamp()

    -- Semantic goal type:
    --   normal     = обычный location-waypoint;
    --   assault    = ray упёрся в разрешённое окно/дверь;
    --   blindSound = все rays провалились, аварийный pathToSound.
    --
    -- forcedGoalType="blindSound" полностью пропускает 360-degree live-ray fan
    -- и сразу строит тот же прямой аварийный waypoint. Это используется
    -- stuck-manager после 5 игровых минут без заметного движения.
    local waypointX, waypointY, goalType
    if forcedGoalType == "blindSound" then
        waypointX, waypointY = getBlindSoundWaypoint(zombie, targetX, targetY)
        goalType = "blindSound"
    else
        waypointX, waypointY, goalType = getPathWaypoint(zombie, targetX, targetY, targetZ)
        goalType = goalType or "normal"
    end

    if waypointX == nil or waypointY == nil then
        return false
    end

    -- ВАЖНО: reset выполняется КАЖДЫЙ раз непосредственно перед новой выдачей
    -- WH route, но только после cooldown и успешного построения нового waypoint.
    resetCurrentWanderingPathBeforeAssignment(zombie)

    local useSoundPath = (goalType == "assault" or goalType == "blindSound")
    local usedOwnSoundPath = false
    local soundX, soundY, soundZ = nil, nil, nil
    local ok = false

    if useSoundPath == true then
        -- B42 API: pathToSound(int x, int y, int z).
        -- Это НЕ создаёт WorldSound и не привлекает остальных zombie:
        -- меняется только Goal данного PathFindBehavior2.
        soundX = roundPathCoordinate(waypointX)
        soundY = roundPathCoordinate(waypointY)
        soundZ = math.floor(tonumber(targetZ) or tonumber(zombie:getZ()) or 0)

        local okSound = pcall(function()
            zombie:pathToSound(soundX, soundY, soundZ)
        end)

        if okSound then
            -- Сразу после pathToSound() читаем НЕ requested soundX/Y/Z,
            -- а фактическую цель, которую сохранил сам PathFindBehavior2.
            -- Именно эти engine-координаты затем используются для определения
            -- "наш synthetic Sound или внешний vanilla Sound".
            local pathBehavior = nil
            pcall(function()
                pathBehavior = zombie:getPathFindBehavior2()
            end)

            local engineX, engineY, engineZ, gotEngineTarget =
                readPathBehaviorTarget(pathBehavior)

            if gotEngineTarget then
                soundX = engineX
                soundY = engineY
                soundZ = engineZ
                ok = true
                usedOwnSoundPath = true
            else
                -- Защитный fallback на случай несовместимой/сломавшейся сборки:
                -- если pathToSound() вызвался, но прочитать его engine-target нельзя,
                -- не оставляем неидентифицируемый Goal.Sound, который на следующем
                -- цикле был бы ошибочно принят за внешний звук.
                if pathBehavior then
                    if pathBehavior.cancel and type(pathBehavior.cancel) == "function" then
                        pcall(function() pathBehavior:cancel() end)
                    end
                    if pathBehavior.reset and type(pathBehavior.reset) == "function" then
                        pcall(function() pathBehavior:reset() end)
                    end
                end

                ok = pcall(function()
                    zombie:pathToLocationF(waypointX, waypointY, targetZ)
                end)
            end
        else
            -- Fail-safe: если bridge конкретной сборки внезапно не экспонирует
            -- pathToSound, zombie не зависает — используем location path.
            ok = pcall(function()
                zombie:pathToLocationF(waypointX, waypointY, targetZ)
            end)
        end
    else
        ok = pcall(function()
            zombie:pathToLocationF(waypointX, waypointY, targetZ)
        end)
    end

    if ok then
        modData.whLastPathUpdateGameMinute = currentMinute
        modData.whWaypointX = waypointX
        modData.whWaypointY = waypointY
        modData.whRouteGoalType = goalType

        if usedOwnSoundPath then
            -- ВАЖНО: здесь хранятся НЕ координаты, переданные в pathToSound(),
            -- а фактические engine targetX/Y/Z, прочитанные через getTargetX/Y/Z()
            -- сразу после назначения Goal.Sound.
            -- Только числа. Никаких Java-object ссылок, очередей или растущих cache.
            modData.whOwnSoundPathX = soundX
            modData.whOwnSoundPathY = soundY
            modData.whOwnSoundPathZ = soundZ
        else
            modData.whOwnSoundPathX = nil
            modData.whOwnSoundPathY = nil
            modData.whOwnSoundPathZ = nil
        end
    end

    return ok
end

-- Принудительный stuck-recovery: без ray-fan, без collision-проверок WH.
-- forceUpdate=true обходит обычный минутный cooldown; внутри assignIncrementalPath()
-- всё равно выполняется полный resetCurrentWanderingPathBeforeAssignment().
local function assignForcedBlindSoundPath(zombie, targetX, targetY, targetZ)
    return assignIncrementalPath(
        zombie,
        targetX,
        targetY,
        targetZ,
        true,
        "blindSound"
    )
end

local function configureZombieSprinterStatus(modData)
    local currentHourOfDay = getGameTime():getHour()
    local hourKey = "Hour" .. tostring(currentHourOfDay) .. "SprintersPercent"
    local hourSprintersPercent = SandboxVars.WanderingHordes and SandboxVars.WanderingHordes[hourKey]

    if hourSprintersPercent ~= nil and hourSprintersPercent ~= -1 then
        if hourSprintersPercent > 0 and ZombRand(100) < hourSprintersPercent then
            modData.isSprinter = true
        end
    else
        local speedToggle = SandboxVars.WanderingHordes and SandboxVars.WanderingHordes.ZombieSpeedToggle or 1

        if speedToggle == 1 then
            if SandboxVars.ZombieLore and SandboxVars.ZombieLore.Speed == 4 then
                local vanillaChance = SandboxVars.ZombieLore.SprinterChance or 0
                if vanillaChance > 0 and ZombRand(100) < vanillaChance then
                    modData.isSprinter = true
                end
            end
        elseif speedToggle == 2 then
            local modChance = SandboxVars.WanderingHordes and SandboxVars.WanderingHordes.ZombieSprintersPercent or 0
            if modChance > 0 and ZombRand(100) < modChance then
                modData.isSprinter = true
            end
        end
    end
end

--------------------------------------------------------------------------------
-- ВИРТУАЛЬНЫЕ ПАСПОРТА WANDERING-ЗОМБИ
--
-- Паспорт — единственный источник истины для модового zombie.
-- Physical IsoZombie существует только пока zombie находится рядом с игроком.
--------------------------------------------------------------------------------

local VIRTUAL_ZOMBIE_STORE_TAG = "WH_VirtualZombies_v2"

-- Номинальная виртуальная скорость была 1.5 тайла/реальную секунду.
-- При 90 реальных минутах на игровые сутки одна игровая минута = 3.75 реальных секунды,
-- поэтому эквивалентный шаг равен 1.5 * 3.75 = 5.625 тайла/игровую минуту.
local VIRTUAL_TILES_PER_GAME_MINUTE = 5.625

-- Все большие runtime-списки обслуживаются round-robin за максимум 60 simulation-tick.
-- 1..60 объектов = 1/tick; 61..120 = 2/tick; 121..180 = 3/tick и т.д.

-- Физическая материализация: максимум один API spawn за tick.
-- Каждый physical-spawn имеет СОБСТВЕННЫЙ PendingSpawn:
-- свой preSpawnSet, scanIndex, timeout и точку ожидания.
-- Все активные PendingSpawn обслуживаются каждый simulation-tick независимо.
-- Каждый из них просматривает весь engine ZombieList максимум за 60 tick.
local PENDING_LIFETIME_TICKS = 180
local PENDING_ORPHAN_CLEANUP_TICKS = 180
local PENDING_MATCH_RADIUS_TILES = 4
local PENDING_MATCH_RADIUS_SQ = PENDING_MATCH_RADIUS_TILES * PENDING_MATCH_RADIUS_TILES

-- После неудачной materialization паспорт обязан прожить хотя бы одну игровую минуту
-- как virtual, чтобы сдвиг действительно успел продолжить движение.
local MATERIALIZE_RETRY_GAME_MINUTES = 1

-- Аварийно пропавший physical считается действительно потерянным только после
-- трёх последовательных игровых минут отсутствия (~11.25 s при сутках за 90 min).
local PHYSICAL_MISSING_GAME_MINUTES = 3
local MAX_MATERIALIZE_ATTEMPTS = 10

-- Через 5 игровых минут без заметного движения принудительно выдаём
-- прямой blindSound-«таран». 30 минут остаются hard-stuck пределом.
local STUCK_RAM_GAME_MINUTES = 5
local STUCK_LIMIT_GAME_MINUTES = 30

local virtualPassportIds = {}
local virtualPassportSet = {}
local physicalPassportIds = {}
local physicalPassportSet = {}

local nextVirtualPassportIndex = 1
local nextPhysicalPassportIndex = 1       -- state/lifecycle manager
local nextPhysicalSyncPassportIndex = 1   -- physical -> passport coordinates
local nextPhysicalPathPassportIndex = 1   -- route/stuck/interruption manager

local physicalZombieByPassportId = {}
local physicalMissingSinceMinute = {}
local virtualRetryAfterMinute = {}

local materializationQueue = {}
local materializationQueueFirst = 1
local materializationQueueLast = 0
local materializationQueued = {}

local function getVirtualZombieStore()
    local store = ModData.getOrCreate(VIRTUAL_ZOMBIE_STORE_TAG)
    if type(store.records) ~= "table" then store.records = {} end
    store.nextId = math.max(0, math.floor(tonumber(store.nextId) or 0))
    store.nextGroupId = math.max(0, math.floor(tonumber(store.nextGroupId) or 0))
    store.schemaVersion = 2
    return store
end

local function virtualIdKey(id)
    if id == nil then return nil end
    return tostring(id)
end

local function getVirtualPassport(id)
    local key = virtualIdKey(id)
    if not key then return nil end
    return getVirtualZombieStore().records[key]
end

local function removeIdFromRuntimeList(list, set, id)
    id = virtualIdKey(id)
    if not id or not set[id] then return end

    for i = #list, 1, -1 do
        if tostring(list[i]) == id then
            table.remove(list, i)
            break
        end
    end
    set[id] = nil
end

local function addIdToRuntimeList(list, set, id)
    id = virtualIdKey(id)
    if not id or set[id] then return end
    table.insert(list, id)
    set[id] = true
end

local function setPassportState(passport, state)
    if not passport or passport.id == nil then return end
    local id = virtualIdKey(passport.id)
    passport.id = id

    removeIdFromRuntimeList(virtualPassportIds, virtualPassportSet, id)
    removeIdFromRuntimeList(physicalPassportIds, physicalPassportSet, id)

    passport.state = state
    if state == "virtual" then
        addIdToRuntimeList(virtualPassportIds, virtualPassportSet, id)
    elseif state == "physical" then
        addIdToRuntimeList(physicalPassportIds, physicalPassportSet, id)
    end

    if nextVirtualPassportIndex > #virtualPassportIds then nextVirtualPassportIndex = 1 end
    if nextPhysicalPassportIndex > #physicalPassportIds then nextPhysicalPassportIndex = 1 end
    if nextPhysicalSyncPassportIndex > #physicalPassportIds then nextPhysicalSyncPassportIndex = 1 end
    if nextPhysicalPathPassportIndex > #physicalPassportIds then nextPhysicalPathPassportIndex = 1 end
end

local function markPhysicalZombieTerminal(zombie)
    if not zombie then return end
    pcall(function()
        local modData = zombie:getModData()
        if modData then
            modData.isWandering = nil
            modData.wanderingdelete = true
            modData.whVirtualId = nil
            modData.whVirtualGeneration = nil
        end
    end)
end

local function retireVirtualPassport(passport, reason)
    if not passport then return end
    local id = virtualIdKey(passport.id)

    -- Перед удалением паспорта делаем его physical-проекцию терминальной.
    -- Иначе OnZombieUpdate может успеть увидеть isWandering=true при уже удалённом
    -- паспорте и ошибочно создать новый паспорт тому же zombie.
    local physicalZombie = id and physicalZombieByPassportId[id] or nil
    if physicalZombie then
        markPhysicalZombieTerminal(physicalZombie)
    end

    removeIdFromRuntimeList(virtualPassportIds, virtualPassportSet, id)
    removeIdFromRuntimeList(physicalPassportIds, physicalPassportSet, id)

    physicalZombieByPassportId[id] = nil
    physicalMissingSinceMinute[id] = nil
    virtualRetryAfterMinute[id] = nil
    materializationQueued[id] = nil

    local store = getVirtualZombieStore()
    if id then store.records[id] = nil end
end

local function createVirtualPassport(x, y, z, targetX, targetY, data)
    data = data or {}
    local store = getVirtualZombieStore()
    store.nextId = store.nextId + 1

    local id = tostring(store.nextId)
    local currentHours = getGameTime():getWorldAgeHours()

    -- Постоянный приоритет обхода препятствий для всей жизни passport.
    -- Выбирается ОДИН раз 50/50 и переживает virtual <-> physical materialization.
    local rayPreferLeft = data.rayPreferLeft
    if rayPreferLeft == nil then
        rayPreferLeft = (ZombRand(2) == 0)
    else
        rayPreferLeft = rayPreferLeft == true
    end

    local passport = {
        id = id,
        groupId = tostring(data.groupId or id),
        state = data.state or "virtual",

        x = tonumber(x) or 0,
        y = tonumber(y) or 0,
        z = math.floor(tonumber(z) or 0),

        targetX = tonumber(targetX) or tonumber(x) or 0,
        targetY = tonumber(targetY) or tonumber(y) or 0,
        targetZ = math.floor(tonumber(data.targetZ) or tonumber(z) or 0),

        speed = tonumber(data.speed) or VIRTUAL_TILES_PER_GAME_MINUTE,
        generation = math.max(1, math.floor(tonumber(data.generation) or 1)),
        spawnAttempts = math.max(0, math.floor(tonumber(data.spawnAttempts) or 0)),
        deleteTime = tonumber(data.deleteTime) or (currentHours + 48),
        lastVirtualGameMinute = tonumber(data.lastVirtualGameMinute) or getCurrentGameMinuteStamp(),

        isSprinter = data.isSprinter == true,
        safeSpawn = data.safeSpawn ~= false,
        routeDisabled = data.routeDisabled == true,
        routeDisabledReason = data.routeDisabledReason,

        -- true только для автоматической группы с параллельным маршрутом.
        -- У каждого zombie остаётся СВОЙ targetX/targetY, но вектор
        -- (target - spawn) одинаков для всей группы.
        parallelRoute = data.parallelRoute == true,

        -- true = при равном угловом отклонении сначала проверять лучи слева;
        -- false = сначала справа. Значение больше не меняется каждый маршрут.
        rayPreferLeft = rayPreferLeft,

        groupType = data.groupType
    }

    if data.isSprinter == nil then
        configureZombieSprinterStatus(passport)
    end

    store.records[id] = passport
    setPassportState(passport, passport.state)
    return passport
end

local function getPassportForPhysicalZombie(zombie)
    if not zombie then return nil end
    local modData = zombie:getModData()
    if not modData then return nil end
    return getVirtualPassport(modData.whVirtualId)
end

local function removePhysicalZombieNow(zombie)
    if not zombie then return end
    pcall(function()
        zombie:removeFromWorld()
        zombie:removeFromSquare()
    end)
end

local function syncPassportFromPhysical(zombie, passport)
    if not zombie or not passport then return end

    passport.x = zombie:getX()
    passport.y = zombie:getY()
    passport.z = math.floor(tonumber(zombie:getZ()) or tonumber(passport.z) or 0)

    local modData = zombie:getModData()
    if modData then
        if modData.targetX ~= nil then passport.targetX = tonumber(modData.targetX) or passport.targetX end
        if modData.targetY ~= nil then passport.targetY = tonumber(modData.targetY) or passport.targetY end
        if modData.targetZ ~= nil then passport.targetZ = math.floor(tonumber(modData.targetZ) or passport.targetZ or 0) end
        if modData.deleteTime ~= nil then passport.deleteTime = tonumber(modData.deleteTime) or passport.deleteTime end
        if modData.isSprinter then passport.isSprinter = true end
        if modData.whRayPreferLeft ~= nil then
            passport.rayPreferLeft = modData.whRayPreferLeft == true
        end
        if modData.whRouteDisabled or modData.whSawPlayer or modData.whStuckRouteDisabled then
            passport.routeDisabled = true
            passport.routeDisabledReason = modData.whRouteDisabledReason or passport.routeDisabledReason
        end
    end
end

local function bindPhysicalZombieToPassport(zombie, passport, generation, forcePath)
    if not zombie or not passport then return false end

    local expectedGeneration = math.floor(tonumber(generation) or tonumber(passport.generation) or 1)
    if expectedGeneration ~= math.floor(tonumber(passport.generation) or 1) then
        return false
    end

    local id = tostring(passport.id)
    local existing = physicalZombieByPassportId[id]
    if existing and existing ~= zombie then
        return false
    end

    local modData = zombie:getModData()
    modData.whVirtualId = id
    modData.whVirtualGeneration = expectedGeneration
    modData.isWandering = true
    modData.wanderingdelete = nil
    modData.whPendingSpawnId = nil
    modData.whPendingPassportId = nil
    modData.whPendingGeneration = nil

    modData.targetX = passport.targetX
    modData.targetY = passport.targetY
    modData.targetZ = passport.targetZ

    -- Не бросаем монетку на каждом waypoint: physical zombie получает
    -- постоянную сторону своего passport.
    if passport.rayPreferLeft == nil then
        passport.rayPreferLeft = (ZombRand(2) == 0)
    end
    modData.whRayPreferLeft = passport.rayPreferLeft == true

    -- Synthetic pathToSound относится только к текущей physical-проекции.
    modData.whOwnSoundPathX = nil
    modData.whOwnSoundPathY = nil
    modData.whOwnSoundPathZ = nil
    modData.whRouteGoalType = nil

    modData.whLastPathUpdateGameMinute = nil

    if passport.routeDisabled then
        modData.whRouteDisabled = true
        modData.whRouteDisabledReason = passport.routeDisabledReason or modData.whRouteDisabledReason or "disabled"
        if passport.routeDisabledReason == "player" then
            modData.whSawPlayer = true
        elseif passport.routeDisabledReason == "stuck" then
            modData.whStuckRouteDisabled = true
        end
    else
        modData.whRouteDisabled = nil
        modData.whRouteDisabledReason = nil
        modData.whSawPlayer = nil
        modData.whStuckRouteDisabled = nil
    end

    -- stuckTicks теперь означает количество игровых минут без заметного движения.
    modData.stuckTicks = 0
    modData.lastX = zombie:getX()
    modData.lastY = zombie:getY()
    modData.whStuckLastGameMinute = getCurrentGameMinuteStamp()
    modData.whNextStuckRamAtTicks = nil
    modData.deleteTime = passport.deleteTime

    if passport.isSprinter then
        modData.isSprinter = true
    else
        modData.isSprinter = nil
    end

    setPassportState(passport, "physical")
    syncPassportFromPhysical(zombie, passport)
    physicalZombieByPassportId[id] = zombie
    physicalMissingSinceMinute[id] = nil
    materializationQueued[id] = nil
    virtualRetryAfterMinute[id] = nil
    passport.lastVirtualGameMinute = nil

    if not passport.routeDisabled then
        assignIncrementalPath(
            zombie,
            tonumber(passport.targetX) or zombie:getX(),
            tonumber(passport.targetY) or zombie:getY(),
            math.floor(tonumber(passport.targetZ) or tonumber(passport.z) or 0),
            forcePath == true
        )
    end

    return true
end

local function createPassportFromPhysicalZombie(zombie)
    if not zombie or zombieIsDead(zombie) or not zombieHasLoadedSquare(zombie) then return nil end

    local modData = zombie:getModData()
    local existing = modData and getVirtualPassport(modData.whVirtualId) or nil
    if existing then
        physicalZombieByPassportId[tostring(existing.id)] = zombie
        setPassportState(existing, "physical")
        syncPassportFromPhysical(zombie, existing)
        return existing
    end

    -- A permanently route-disabled zombie is allowed to exist only together
    -- with its original physical passport. If that passport is already gone,
    -- this is a stale physical object and must never receive a fresh identity.
    if modData and (modData.whRouteDisabled or modData.whSawPlayer or modData.whStuckRouteDisabled) then
        markPhysicalZombieTerminal(zombie)
        removePhysicalZombieNow(zombie)
        return nil
    end

    local store = getVirtualZombieStore()
    store.nextGroupId = store.nextGroupId + 1
    local currentHours = getGameTime():getWorldAgeHours()

    local passport = createVirtualPassport(
        zombie:getX(),
        zombie:getY(),
        zombie:getZ(),
        modData and modData.targetX or zombie:getX(),
        modData and modData.targetY or zombie:getY(),
        {
            targetZ = modData and modData.targetZ or zombie:getZ(),
            state = "physical",
            groupId = "legacy-" .. tostring(store.nextGroupId),
            generation = 1,
            deleteTime = (modData and tonumber(modData.deleteTime)) or (currentHours + 48),
            isSprinter = modData and modData.isSprinter == true,
            safeSpawn = true,
            routeDisabled = modData and (modData.whRouteDisabled == true or modData.whSawPlayer == true or modData.whStuckRouteDisabled == true),
            routeDisabledReason = modData and modData.whRouteDisabledReason or nil,
            rayPreferLeft = modData and modData.whRayPreferLeft or nil
        }
    )

    if modData then
        modData.whVirtualId = passport.id
        modData.whVirtualGeneration = passport.generation
        modData.deleteTime = passport.deleteTime
    end

    physicalZombieByPassportId[passport.id] = zombie
    physicalMissingSinceMinute[passport.id] = nil
    return passport
end

-- Проверка физической точки материализации.
-- Вода/дом/safehouse проверяются по живому IsoGridSquare.
-- Забор/ограждение использует WH_PassabilityGrid_v2, но НЕ требует, чтобы зона
-- была просканирована: unscanned в squareIsEnclosed означает "не доказано, что закрыто".
local function validateMaterializedSquare(square)
    if not square then return false, "not loaded" end
    local safe, reason = getSpawnSafetyResult(square, false)
    return safe == true, reason
end

local function validateMaterializedZombie(zombie)
    if not zombie or zombieIsDead(zombie) or not zombieHasLoadedSquare(zombie) then return false, "not usable" end
    local square = zombie:getSquare()
    return validateMaterializedSquare(square)
end

local function shiftPassportAfterFailedMaterialization(passport)
    if not passport then return end

    local x = tonumber(passport.x) or 0
    local y = tonumber(passport.y) or 0
    local tx = tonumber(passport.targetX) or x
    local ty = tonumber(passport.targetY) or y

    local dx = tx - x
    local dy = ty - y
    local len = math.sqrt(dx * dx + dy * dy)

    local dirX, dirY
    if len > 0.001 then
        dirX = dx / len
        dirY = dy / len
    else
        local angle = ZombRandFloat(0.0, math.pi * 2.0)
        dirX = math.cos(angle)
        dirY = math.sin(angle)
    end

    local side = (ZombRand(2) == 0) and -1 or 1
    local sideX = -dirY * side
    local sideY = dirX * side

    local newX = x - dirX * 10 + sideX * 15
    local newY = y - dirY * 10 + sideY * 15
    local shiftX = newX - x
    local shiftY = newY - y

    passport.x = newX
    passport.y = newY

    -- Автоматическая параллельная орда меняет "полосу", но не направление.
    -- Ручной spawn сохраняет старую семантику точной конечной target-точки.
    if passport.parallelRoute == true then
        passport.targetX = tx + shiftX
        passport.targetY = ty + shiftY
    end
end

local function clearPendingSpawnTag(zombie, pendingId)
    if not zombie then return end
    pcall(function()
        local modData = zombie:getModData()
        if not modData then return end
        if pendingId == nil or tostring(modData.whPendingSpawnId or "") == tostring(pendingId) then
            modData.whPendingSpawnId = nil
            modData.whPendingPassportId = nil
            modData.whPendingGeneration = nil
        end
    end)
end

local function releasePendingZombieOwner(pending)
    if not pending then return end
    local zombie = pending.ownedZombie
    if zombie and pendingZombieOwner[zombie] == pending.id then
        pendingZombieOwner[zombie] = nil
    end
    pending.ownedZombie = nil
end

local function movePendingToCleanup(pending, removeOwnedZombie)
    if not pending then return end
    if pending.state == "resolved" then return end

    if removeOwnedZombie and pending.ownedZombie then
        local zombie = pending.ownedZombie
        local modData = nil
        pcall(function() modData = zombie:getModData() end)
        if not (modData and virtualIdKey(modData.whVirtualId)) then
            removePhysicalZombieNow(zombie)
        end
        clearPendingSpawnTag(zombie, pending.id)
    end

    releasePendingZombieOwner(pending)
    pending.state = "cleanup"
    pending.cleanupExpireTick = math.max(
        tonumber(pending.cleanupExpireTick) or 0,
        simulationTickCounter + PENDING_ORPHAN_CLEANUP_TICKS
    )
end

local function invalidatePendingEntriesForPassport(passportId)
    local id = tostring(passportId or "")
    if id == "" then return end

    -- Каждый PendingSpawn независим. При провале конкретного паспорта все его
    -- незавершённые попытки переводятся в cleanup-grace. В этом состоянии они
    -- уже не могут привязать zombie к паспорту, но ещё ловят и удаляют поздний
    -- orphan от старой generation, чтобы он не остался vanilla-дубликатом.
    for i = 1, #pendingSpawns do
        local pending = pendingSpawns[i]
        if pending and pending.state == "watching" and tostring(pending.passportId) == id then
            movePendingToCleanup(pending, true)
        end
    end
end

local function failVirtualMaterialization(passport, reason, invalidateGeneration)
    if not passport then return end

    invalidatePendingEntriesForPassport(passport.id)

    passport.spawnAttempts = math.max(0, math.floor(tonumber(passport.spawnAttempts) or 0)) + 1
    if invalidateGeneration then
        passport.generation = math.max(1, math.floor(tonumber(passport.generation) or 1)) + 1
    end

    shiftPassportAfterFailedMaterialization(passport)
    setPassportState(passport, "virtual")

    local id = tostring(passport.id)
    local minute = getCurrentGameMinuteStamp()
    passport.lastVirtualGameMinute = minute
    virtualRetryAfterMinute[id] = minute + MATERIALIZE_RETRY_GAME_MINUTES
    materializationQueued[id] = nil
end

local function snapshotCurrentZombieSet(zombieList)
    local set = {}
    if not zombieList then return set end

    -- ВАЖНО: snapshot делается отдельно для КАЖДОЙ попытки непосредственно перед
    -- её addZombiesInOutfit(). Это намеренно атомарная операция, а не растянутый
    -- на несколько tick сбор: иначе pre-spawn snapshot перестал бы означать
    -- "кто существовал до ИМЕННО ЭТОГО spawn" и появились бы гонки.
    for i = 0, zombieList:size() - 1 do
        local zombie = zombieList:get(i)
        if zombie then set[zombie] = true end
    end
    return set
end

local function createPendingSpawn(passport, zombieList, x, y, z)
    nextPendingSpawnId = nextPendingSpawnId + 1
    local pending = {
        id = tostring(nextPendingSpawnId),
        passportId = tostring(passport.id),
        groupId = tostring(passport.groupId or ""),
        generation = math.floor(tonumber(passport.generation) or 1),
        x = x,
        y = y,
        z = z,
        state = "watching",
        createdTick = simulationTickCounter,
        spawnTick = simulationTickCounter,
        expireTick = simulationTickCounter + PENDING_LIFETIME_TICKS,
        cleanupExpireTick = nil,
        preSpawnSet = snapshotCurrentZombieSet(zombieList),
        scanIndex = 0,
        ownedZombie = nil
    }

    table.insert(pendingSpawns, pending)
    pendingSpawnById[pending.id] = pending
    return pending
end

local function tagDirectZombieForPending(zombie, pending)
    if not zombie or not pending then return end
    pcall(function()
        local modData = zombie:getModData()
        if modData then
            -- Временный токен живёт только пока PendingSpawn не resolved/cleanup.
            -- Если API вернул zombie напрямую, это даёт 100% ownership без геометрии.
            modData.whPendingSpawnId = pending.id
            modData.whPendingPassportId = pending.passportId
            modData.whPendingGeneration = pending.generation
        end
    end)
end

local function pendingDistanceSq(pending, zombie)
    if not pending or not zombie then return math.huge end
    local dx = zombie:getX() - pending.x
    local dy = zombie:getY() - pending.y
    return dx * dx + dy * dy
end

local function pendingCanConsiderZombie(pending, zombie)
    if not pending or (pending.state ~= "watching" and pending.state ~= "cleanup") then return false, math.huge end
    if not zombie or zombieIsDead(zombie) then return false, math.huge end
    if pending.preSpawnSet and pending.preSpawnSet[zombie] then return false, math.huge end

    local modData = zombie:getModData()
    if modData and virtualIdKey(modData.whVirtualId) then
        return false, math.huge
    end

    -- Если zombie имеет временный ownership-token другого PendingSpawn, чужие
    -- Pending вообще не имеют права его трогать, даже если координаты пересекаются.
    local taggedPendingId = modData and modData.whPendingSpawnId or nil
    if taggedPendingId ~= nil and tostring(taggedPendingId) ~= tostring(pending.id) then
        return false, math.huge
    end

    local ownerId = pendingZombieOwner[zombie]
    if ownerId ~= nil and tostring(ownerId) ~= tostring(pending.id) then
        return false, math.huge
    end

    local zz = math.floor(tonumber(zombie:getZ()) or 0)
    if zz ~= pending.z then return false, math.huge end

    local d2 = pendingDistanceSq(pending, zombie)
    if d2 > PENDING_MATCH_RADIUS_SQ then return false, d2 end

    if pending.state == "watching" then
        local passport = getVirtualPassport(pending.passportId)
        if not passport or passport.state ~= "materializing" or
           math.floor(tonumber(passport.generation) or 1) ~= pending.generation then
            return false, d2
        end
    end

    return true, d2
end

-- Независимый ownership без повторного перебора ВСЕХ PendingSpawn.
--
-- Watching:
--   * exact temporary-token другого Pending = запрет;
--   * pendingZombieOwner другого Pending = запрет;
--   * иначе первый конкретный Pending, который увидел подходящего candidate,
--     может его зарезервировать. Безвредная перестановка A/B допускается.
--
-- Cleanup:
--   * не ловит случайного untagged vanilla-zombie только по геометрии;
--   * удаляет лишь объект, который имеет точный token/owner-reference этого Pending.
-- Это устраняет O(P^2) и риск cleanup удалить чужого нового zombie.
local function pendingCanClaimZombie(pending, zombie)
    if not pending or not zombie then return false end

    if pending.state == "cleanup" then
        local modData = zombie:getModData()
        local taggedPendingId = modData and modData.whPendingSpawnId or nil
        local ownerId = pendingZombieOwner[zombie]

        local exactOwnership =
            (taggedPendingId ~= nil and tostring(taggedPendingId) == tostring(pending.id)) or
            (ownerId ~= nil and tostring(ownerId) == tostring(pending.id)) or
            (pending.ownedZombie == zombie)

        if not exactOwnership then
            return false
        end
    end

    local ok = pendingCanConsiderZombie(pending, zombie)
    return ok == true
end

local function resolvePendingZombieForOwner(pending, zombie)
    if not pending or not zombie or zombieIsDead(zombie) then return end

    pendingZombieOwner[zombie] = pending.id
    pending.ownedZombie = zombie

    if pending.state == "cleanup" then
        -- Поздний physical от уже проваленной generation. Он не должен пережить
        -- timeout как vanilla zombie и не должен стать дубликатом следующей попытки.
        removePhysicalZombieNow(zombie)
        clearPendingSpawnTag(zombie, pending.id)
        releasePendingZombieOwner(pending)
        return
    end

    if pending.state ~= "watching" then
        releasePendingZombieOwner(pending)
        return
    end

    local passport = getVirtualPassport(pending.passportId)
    if not passport or passport.state ~= "materializing" or
       math.floor(tonumber(passport.generation) or 1) ~= pending.generation then
        removePhysicalZombieNow(zombie)
        clearPendingSpawnTag(zombie, pending.id)
        movePendingToCleanup(pending, false)
        return
    end

    local safe, reason = validateMaterializedZombie(zombie)
    if safe then
        if bindPhysicalZombieToPassport(zombie, passport, pending.generation, true) then
            clearPendingSpawnTag(zombie, pending.id)
            pending.state = "resolved"
            releasePendingZombieOwner(pending)
            return
        end

        -- Если паспорт уже получил другую physical-проекцию, этот zombie — дубль.
        local existing = physicalZombieByPassportId[tostring(passport.id)]
        if existing and existing ~= zombie then
            removePhysicalZombieNow(zombie)
            clearPendingSpawnTag(zombie, pending.id)
            pending.state = "resolved"
            releasePendingZombieOwner(pending)
            return
        end
    end

    removePhysicalZombieNow(zombie)
    clearPendingSpawnTag(zombie, pending.id)
    releasePendingZombieOwner(pending)
    failVirtualMaterialization(passport, reason or "not usable", true)
end

local function expirePendingSpawns()
    for index = #pendingSpawns, 1, -1 do
        local pending = pendingSpawns[index]
        local removeRecord = false

        if not pending then
            removeRecord = true

        elseif pending.state == "resolved" then
            removeRecord = true

        elseif pending.state == "watching" and
               simulationTickCounter >= (tonumber(pending.expireTick) or simulationTickCounter) then
            local passport = getVirtualPassport(pending.passportId)
            if passport and passport.state == "materializing" and
               math.floor(tonumber(passport.generation) or 1) == pending.generation then
                failVirtualMaterialization(passport, "pending timeout", true)
            else
                movePendingToCleanup(pending, true)
            end

        elseif pending.state == "cleanup" and
               simulationTickCounter >= (tonumber(pending.cleanupExpireTick) or simulationTickCounter) then
            removeRecord = true
        end

        if removeRecord then
            releasePendingZombieOwner(pending)
            if pending and pending.id then
                pendingSpawnById[tostring(pending.id)] = nil
            end
            table.remove(pendingSpawns, index)
        end
    end
end

local function processPendingSpawns(zombieList)
    if #pendingSpawns == 0 then return end

    expirePendingSpawns()
    if #pendingSpawns == 0 or not zombieList then return end

    local total = zombieList:size()
    if total <= 0 then return end

    -- Tick-asynchronous схема: КАЖДЫЙ активный PendingSpawn имеет собственный
    -- scanIndex и получает свой slice ZombieList КАЖДЫЙ simulation-tick.
    -- Поэтому второй/третий Pending не "стоят в очереди" за первым.
    for p = 1, #pendingSpawns do
        local pending = pendingSpawns[p]
        if pending and (pending.state == "watching" or pending.state == "cleanup") then
            total = zombieList:size()
            if total <= 0 then break end

            local budget = math.min(perTickBudget(total), total)
            for _ = 1, budget do
                total = zombieList:size()
                if total <= 0 then break end

                if pending.scanIndex >= total then
                    pending.scanIndex = 0
                end

                local zombie = zombieList:get(pending.scanIndex)
                pending.scanIndex = pending.scanIndex + 1

                if zombie and not zombieIsDead(zombie) then
                    -- Каждый Pending проверяет candidate только относительно СЕБЯ.
                    -- Никакого вложенного поиска по pendingSpawns здесь больше нет.
                    if pendingCanClaimZombie(pending, zombie) then
                        resolvePendingZombieForOwner(pending, zombie)
                    end
                end
            end
        end
    end

    -- resolved записи удаляем сразу после текущего прохода.
    expirePendingSpawns()
end

local function registerWanderingZombieIfNeeded(zombie)
    if not zombie or zombieIsDead(zombie) or not zombieHasLoadedSquare(zombie) then return end

    local modData = zombie:getModData()
    if not modData or not modData.isWandering or modData.wanderingdelete then return end

    local passport = getVirtualPassport(modData.whVirtualId)
    if not passport then
        if modData.whRouteDisabled or modData.whSawPlayer or modData.whStuckRouteDisabled then
            markPhysicalZombieTerminal(zombie)
            removePhysicalZombieNow(zombie)
            return
        end
        passport = createPassportFromPhysicalZombie(zombie)
    else
        local generation = math.floor(tonumber(modData.whVirtualGeneration) or 0)
        if generation <= 0 then
            modData.whVirtualGeneration = passport.generation
        elseif generation < passport.generation then
            removePhysicalZombieNow(zombie)
            return
        else
            local id = tostring(passport.id)
            passport.generation = generation

            if passport.state ~= "physical" or physicalZombieByPassportId[id] ~= zombie then
                setPassportState(passport, "physical")
                physicalZombieByPassportId[id] = zombie
                physicalMissingSinceMinute[id] = nil
                syncPassportFromPhysical(zombie, passport)
            else
                physicalMissingSinceMinute[id] = nil
            end
        end
    end

    if passport and passport.routeDisabled then
        modData.whRouteDisabled = true
    end

    if modData.whStuckLastGameMinute == nil then
        modData.stuckTicks = 0
        modData.lastX = zombie:getX()
        modData.lastY = zombie:getY()
        modData.whStuckLastGameMinute = getCurrentGameMinuteStamp()
        modData.whNextStuckRamAtTicks = nil
    end
end

local function resetStuckWindowForInterruption(zombie)
    if not zombie then return end
    local modData = zombie:getModData()
    modData.stuckTicks = 0
    modData.lastX = zombie:getX()
    modData.lastY = zombie:getY()
    modData.whStuckLastGameMinute = getCurrentGameMinuteStamp()
    modData.whNextStuckRamAtTicks = nil
end

local function disableWanderingRoutePermanently(zombie, passport, reason)
    if not zombie then return end

    local modData = zombie:getModData()
    modData.whRouteDisabled = true
    modData.whRouteDisabledReason = tostring(reason or "disabled")
    modData.whOwnSoundPathX = nil
    modData.whOwnSoundPathY = nil
    modData.whOwnSoundPathZ = nil
    modData.whRouteGoalType = nil
    modData.whLastPathUpdateGameMinute = nil

    if reason == "player" then
        modData.whSawPlayer = true
    elseif reason == "stuck" then
        modData.whStuckRouteDisabled = true
    end

    -- ВАЖНО: isWandering / whVirtualId / generation / deleteTime не трогаем.
    -- Zombie остаётся модовым physical с паспортом, просто WH больше не выдаёт ему маршрут.
    if passport then
        passport.routeDisabled = true
        passport.routeDisabledReason = tostring(reason or "disabled")
        syncPassportFromPhysical(zombie, passport)
    end

    resetStuckWindowForInterruption(zombie)
end

local function updateStuckScoreForZombie(zombie, passport, routeGoalType)
    local modData = zombie:getModData()
    local currentMinute = getCurrentGameMinuteStamp()
    routeGoalType = routeGoalType or "normal"

    -- ASSAULT-цель является осознанной остановкой у окна/двери.
    -- Пока последний реально выданный WH route имеет такую семантику,
    -- zombie вообще не накапливает hard-stuck минуты.
    if routeGoalType == "assault" then
        modData.stuckTicks = 0
        modData.lastX = zombie:getX()
        modData.lastY = zombie:getY()
        modData.whStuckLastGameMinute = currentMinute
        modData.whNextStuckRamAtTicks = nil
        return false
    end

    -- normal и blindSound проходят обычную stuck-защиту.
    local lastMinute = tonumber(modData.whStuckLastGameMinute)

    if lastMinute == nil then
        modData.whStuckLastGameMinute = currentMinute
        modData.stuckTicks = 0
        modData.lastX = zombie:getX()
        modData.lastY = zombie:getY()
        modData.whNextStuckRamAtTicks = nil
        return false
    end

    local elapsedMinutes = math.floor(currentMinute - lastMinute)
    if elapsedMinutes <= 0 then return false end

    modData.whStuckLastGameMinute = currentMinute

    local cx, cy = zombie:getX(), zombie:getY()
    local lastX = tonumber(modData.lastX) or cx
    local lastY = tonumber(modData.lastY) or cy

    local insideStuckBox =
        cx < (lastX + 2) and cx > (lastX - 2) and
        cy < (lastY + 2) and cy > (lastY - 2)

    if insideStuckBox then
        modData.stuckTicks = (tonumber(modData.stuckTicks) or 0) + elapsedMinutes
    else
        -- Zombie реально выбрался из прежнего 2-tile stuck box:
        -- начинаем hard-stuck наблюдение заново уже из новой позиции.
        modData.stuckTicks = 0
        modData.lastX = cx
        modData.lastY = cy
        modData.whNextStuckRamAtTicks = nil
    end

    local stuckTicks = tonumber(modData.stuckTicks) or 0

    -- Старый 30-minute hard-stuck предел сохраняем без изменений.
    if stuckTicks >= STUCK_LIMIT_GAME_MINUTES then
        disableWanderingRoutePermanently(zombie, passport, "stuck")
        return true
    end

    -- Мягкое восстановление маршрута каждые 5 stuck-минут:
    -- 1) НЕ ставим zombie на удаление и НЕ отключаем WH route;
    -- 2) assignForcedBlindSoundPath() обходит ray-fan;
    -- 3) внутри assignIncrementalPath() сначала полностью обнуляется текущий
    --    native path/goal, затем выдаётся тот же blindSound «таран», что и
    --    при провале всех rays.
    local nextRamAt = tonumber(modData.whNextStuckRamAtTicks) or STUCK_RAM_GAME_MINUTES
    if stuckTicks >= nextRamAt then
        local tx = tonumber(passport and passport.targetX) or zombie:getX()
        local ty = tonumber(passport and passport.targetY) or zombie:getY()
        local tz = math.floor(tonumber(passport and passport.targetZ) or tonumber(zombie:getZ()) or 0)

        assignForcedBlindSoundPath(zombie, tx, ty, tz)

        -- Не обнуляем stuckTicks: 30-minute hard fallback по-прежнему достижим.
        -- Но повторный «таран» не спамится каждый manager pass, а возможен
        -- только ещё через STUCK_RAM_GAME_MINUTES stuck-минут.
        modData.whNextStuckRamAtTicks = stuckTicks + STUCK_RAM_GAME_MINUTES
    end

    return false
end

local function updatePhysicalCoordinateSyncManager()
    local total = #physicalPassportIds
    if total == 0 then
        nextPhysicalSyncPassportIndex = 1
        return
    end

    local count = math.min(perTickBudget(total), total)
    for _ = 1, count do
        if #physicalPassportIds == 0 then break end
        if nextPhysicalSyncPassportIndex > #physicalPassportIds then
            nextPhysicalSyncPassportIndex = 1
        end

        local id = tostring(physicalPassportIds[nextPhysicalSyncPassportIndex])
        nextPhysicalSyncPassportIndex = nextPhysicalSyncPassportIndex + 1

        local passport = getVirtualPassport(id)
        local zombie = physicalZombieByPassportId[id]
        if passport and passport.state == "physical" and
           zombie and not zombieIsDead(zombie) and zombieHasLoadedSquare(zombie) then
            syncPassportFromPhysical(zombie, passport)
        end
    end
end

local function updatePhysicalPathManager()
    local total = #physicalPassportIds
    if total == 0 then
        nextPhysicalPathPassportIndex = 1
        return
    end

    local count = math.min(perTickBudget(total), total)
    for _ = 1, count do
        if #physicalPassportIds == 0 then break end
        if nextPhysicalPathPassportIndex > #physicalPassportIds then
            nextPhysicalPathPassportIndex = 1
        end

        local id = tostring(physicalPassportIds[nextPhysicalPathPassportIndex])
        nextPhysicalPathPassportIndex = nextPhysicalPathPassportIndex + 1

        local passport = getVirtualPassport(id)
        local zombie = physicalZombieByPassportId[id]

        if passport and passport.state == "physical" and
           zombie and not zombieIsDead(zombie) and zombieHasLoadedSquare(zombie) then

            local modData = zombie:getModData()

            if not (modData.whRouteDisabled or passport.routeDisabled) then
                local interruptionState = getZombieInterruptionState(zombie)

                if interruptionState == "player" then
                    disableWanderingRoutePermanently(zombie, passport, "player")

                elseif interruptionState == "sound" or
                       interruptionState == "eat" then
                    -- Настоящий внешний sound/eat имеет приоритет над WH.
                    -- Если внешний звук перезаписал наш synthetic Sound-goal,
                    -- stale marker и semantic goal немедленно удаляются.
                    if interruptionState == "sound" then
                        modData.whOwnSoundPathX = nil
                        modData.whOwnSoundPathY = nil
                        modData.whOwnSoundPathZ = nil
                        modData.whRouteGoalType = nil
                    end

                    modData.whLastPathUpdateGameMinute = nil
                    resetStuckWindowForInterruption(zombie)

                elseif interruptionState == "none" or interruptionState == "whsound" then
                    -- whsound — это наш собственный pathToSound:
                    -- assault либо blindSound. Он остаётся частью WH route
                    -- и не блокирует менеджер.
                    local routeGoalType = modData.whRouteGoalType or "normal"
                    if not updateStuckScoreForZombie(zombie, passport, routeGoalType) then
                        local tx = tonumber(passport.targetX) or zombie:getX()
                        local ty = tonumber(passport.targetY) or zombie:getY()
                        local tz = math.floor(tonumber(passport.targetZ) or tonumber(zombie:getZ()) or 0)

                        local dx = zombie:getX() - tx
                        local dy = zombie:getY() - ty
                        local distSq = dx * dx + dy * dy

                        if distSq <= 9 then
                            markPhysicalZombieTerminal(zombie)
                            retireVirtualPassport(passport, "target reached")
                            removePhysicalZombieNow(zombie)
                        elseif pathUpdateCooldownReady(zombie, false) then
                            -- До истечения cooldown даже не заходим в построение
                            -- 360-degree live-ray fan.
                            assignIncrementalPath(zombie, tx, ty, tz, false)
                        end
                    end
                end
            end
        end
    end
end

local function updateWorldZombieMaintenance(zombieList, currentHours)
    if not zombieList then
        nextWorldZombieMaintenanceIndex = 0
        return
    end

    local total = zombieList:size()
    if total <= 0 then
        nextWorldZombieMaintenanceIndex = 0
        return
    end

    currentHours = tonumber(currentHours) or getGameTime():getWorldAgeHours()
    local budget = math.min(perTickBudget(total), total)

    -- Вместо двух полных ZombieList-sweep каждые 10 игровых минут
    -- обслуживаем весь загруженный список максимум за 60 simulation-tick.
    for _ = 1, budget do
        total = zombieList:size()
        if total <= 0 then
            nextWorldZombieMaintenanceIndex = 0
            break
        end

        if nextWorldZombieMaintenanceIndex >= total then
            nextWorldZombieMaintenanceIndex = 0
        end

        local index = nextWorldZombieMaintenanceIndex
        local zombie = zombieList:get(index)
        nextWorldZombieMaintenanceIndex = index + 1

        if zombie then
            local modData = zombie:getModData()
            local passport = modData and getVirtualPassport(modData.whVirtualId) or nil

            if zombieIsDead(zombie) then
                if passport then retireVirtualPassport(passport, "dead") end
            else
                local expired = false
                if modData and (modData.isWandering or modData.wanderingdelete) and modData.deleteTime ~= nil then
                    local deleteTime = tonumber(modData.deleteTime) or 0
                    expired = deleteTime > 0 and currentHours >= deleteTime
                end

                if expired then
                    markPhysicalZombieTerminal(zombie)
                    if passport then retireVirtualPassport(passport, "timer expired") end
                    removePhysicalZombieNow(zombie)
                else
                    registerWanderingZombieIfNeeded(zombie)
                end
            end
        end
    end
end

local function collectSpawnedZombies(result)
    local zombies = {}
    if result == nil then return zombies end

    if instanceof(result, "IsoZombie") then
        table.insert(zombies, result)
        return zombies
    end

    if instanceof(result, "List") or instanceof(result, "ArrayList") or (type(result.size) == "function") then
        local okSize, size = pcall(function() return result:size() end)
        size = tonumber(size) or 0
        if okSize and size > 0 then
            for i = 0, size - 1 do
                local okItem, item = pcall(function() return result:get(i) end)
                if okItem and item and instanceof(item, "IsoZombie") then
                    table.insert(zombies, item)
                end
            end
        end
    end

    return zombies
end

local function spawnZombieAt(x, y, z)
    local ok, result = pcall(function()
        return addZombiesInOutfit(x, y, z, 1, nil, 50, false, false, false, false, false, false, 1.0)
    end)

    if not ok then
        return false, result, "outfit", nil
    end

    -- В B42 direct-result обычно содержит IsoZombie, но pending остаётся страховкой.
    -- Успешный вызов API считается запущенной попыткой даже если bridge вернул nil/empty.
    local spawnedZombies = collectSpawnedZombies(result)
    return true, nil, "outfit", spawnedZombies
end

local function getZombieRenderDistance()
    local value = WanderingHordes.GetNumber("ZombieRenderDist")
    if value == nil or value <= 0 then value = 60 end
    return math.max(10, math.min(75, value))
end

--------------------------------------------------------------------------------
-- MATERIALIZATION / VIRTUALIZATION
--------------------------------------------------------------------------------

local function enqueueMaterialization(passport)
    if not passport or passport.state ~= "virtual" then return end
    local id = tostring(passport.id)
    if materializationQueued[id] then return end
    materializationQueued[id] = true
    materializationQueueLast = materializationQueueLast + 1
    materializationQueue[materializationQueueLast] = id
end

local function beginVirtualMaterialization(passport, zombieList)
    if not passport or passport.state ~= "virtual" then return false end

    local id = tostring(passport.id)
    materializationQueued[id] = nil

    local currentMinute = getCurrentGameMinuteStamp()
    if currentMinute < (tonumber(virtualRetryAfterMinute[id]) or 0) then return false end

    local attempts = math.max(0, math.floor(tonumber(passport.spawnAttempts) or 0))
    if attempts >= MAX_MATERIALIZE_ATTEMPTS then
        retireVirtualPassport(passport, "materialization attempts exhausted")
        return false
    end

    local sx = roundPathCoordinate(tonumber(passport.x) or 0)
    local sy = roundPathCoordinate(tonumber(passport.y) or 0)
    local sz = math.floor(tonumber(passport.z) or 0)

    local cell = getCell and getCell()
    local square = cell and cell:getGridSquare(sx, sy, sz) or nil

    -- Если square ещё не загружен, попытка ничего не расходует.
    -- Никакого отдельного real-time retry: паспорт просто снова попадёт в round-robin
    -- максимум через 60 simulation-tick.
    if not square then
        return false
    end

    local safe, reason = validateMaterializedSquare(square)
    if not safe then
        failVirtualMaterialization(passport, reason or "not usable", false)
        return false
    end

    -- Один независимый PendingSpawn на ОДНУ физическую попытку. groupId здесь
    -- не объединяет попытки: он остаётся только метаданными принадлежности к орде.
    local pending = createPendingSpawn(passport, zombieList, sx, sy, sz)

    setPassportState(passport, "materializing")
    local attemptGeneration = math.floor(tonumber(passport.generation) or 1)

    local okSpawn, err, _, directZombies = spawnZombieAt(sx, sy, sz)
    if not okSpawn then
        failVirtualMaterialization(passport, tostring(err or "spawn failed"), false)
        return false
    end

    if directZombies then
        for _, zombie in ipairs(directZombies) do
            if zombie and not zombieIsDead(zombie) then
                tagDirectZombieForPending(zombie, pending)

                if pending.state == "watching" and
                   passport.state == "materializing" and
                   passport.generation == attemptGeneration then
                    -- Direct-result имеет точный ownership-token и потому не зависит
                    -- от геометрического arbitration fallback-scanner.
                    resolvePendingZombieForOwner(pending, zombie)
                else
                    -- addZombiesInOutfit(..., 1, ...) не должен вернуть лишних zombie.
                    -- Если bridge всё же вернул больше одного — не оставляем orphan.
                    removePhysicalZombieNow(zombie)
                    clearPendingSpawnTag(zombie, pending.id)
                end
            end
        end
    end

    return true
end

local function processMaterializationQueue(zombieList)
    -- Максимум ОДНА реальная materialization attempt за simulation-tick.
    -- Но stale ID не должен съедать целый tick и создавать многосекундный хвост
    -- после долгой сессии. Это безопасное поведение возвращено из первой
    -- virtual-версии: до 16 дешёвых stale queue-record можно пропустить сразу.
    local guard = 0
    local attemptedMaterialization = false

    while not attemptedMaterialization and
          materializationQueueFirst <= materializationQueueLast and
          guard < 16 do

        guard = guard + 1

        local id = materializationQueue[materializationQueueFirst]
        materializationQueue[materializationQueueFirst] = nil
        materializationQueueFirst = materializationQueueFirst + 1

        if id ~= nil then
            materializationQueued[id] = nil
            local passport = getVirtualPassport(id)

            if passport and passport.state == "virtual" then
                attemptedMaterialization = true
                beginVirtualMaterialization(passport, zombieList)
            end
        end
    end

    if materializationQueueFirst > materializationQueueLast then
        materializationQueue = {}
        materializationQueueFirst = 1
        materializationQueueLast = 0
    end
end

local function convertPhysicalZombieToVirtual(zombie, passport)
    if not zombie or not passport then return false end

    syncPassportFromPhysical(zombie, passport)

    -- Permanently route-disabled zombie (player/stuck) больше не возвращается в virtual simulation.
    -- При выходе из physical/render зоны он завершается полностью.
    local modData = zombie:getModData()
    if passport.routeDisabled or (modData and modData.whRouteDisabled) then
        markPhysicalZombieTerminal(zombie)
        retireVirtualPassport(passport, "route disabled left render zone")
        removePhysicalZombieNow(zombie)
        return true
    end

    passport.generation = math.max(1, math.floor(tonumber(passport.generation) or 1)) + 1
    setPassportState(passport, "virtual")

    local id = tostring(passport.id)
    local minute = getCurrentGameMinuteStamp()
    passport.lastVirtualGameMinute = minute

    physicalZombieByPassportId[id] = nil
    physicalMissingSinceMinute[id] = nil
    virtualRetryAfterMinute[id] = nil

    removePhysicalZombieNow(zombie)
    return true
end

local function advanceVirtualPassportToCurrentGameMinute(passport, currentMinute, currentHours)
    if not passport or passport.state ~= "virtual" then return false end

    local deleteTime = tonumber(passport.deleteTime) or 0
    if deleteTime > 0 and currentHours >= deleteTime then
        retireVirtualPassport(passport, "timer expired")
        return false
    end

    local lastMinute = tonumber(passport.lastVirtualGameMinute)
    if lastMinute == nil then
        passport.lastVirtualGameMinute = currentMinute
        return true
    end

    local elapsedMinutes = math.floor(currentMinute - lastMinute)
    if elapsedMinutes <= 0 then return true end
    passport.lastVirtualGameMinute = currentMinute

    local x = tonumber(passport.x) or 0
    local y = tonumber(passport.y) or 0
    local tx = tonumber(passport.targetX) or x
    local ty = tonumber(passport.targetY) or y
    local dx = tx - x
    local dy = ty - y
    local dist = math.sqrt(dx * dx + dy * dy)

    if dist <= 3.0 then
        retireVirtualPassport(passport, "target reached")
        return false
    end

    if dist > 0 then
        local move = math.min(
            (tonumber(passport.speed) or VIRTUAL_TILES_PER_GAME_MINUTE) * elapsedMinutes,
            dist
        )
        passport.x = x + (dx / dist) * move
        passport.y = y + (dy / dist) * move

        local rx = tx - passport.x
        local ry = ty - passport.y
        if (rx * rx + ry * ry) <= 9 then
            retireVirtualPassport(passport, "target reached")
            return false
        end
    end

    return true
end

local function updateVirtualPassports(players, currentHours, currentMinute)
    local total = #virtualPassportIds
    if total == 0 then
        nextVirtualPassportIndex = 1
        return
    end

    local renderDist = getZombieRenderDistance and getZombieRenderDistance() or 60
    local renderDistSq = renderDist * renderDist
    currentHours = tonumber(currentHours) or getGameTime():getWorldAgeHours()
    currentMinute = tonumber(currentMinute) or getCurrentGameMinuteStamp()

    -- Тот же round-robin максимум за 60 tick. Здесь одновременно:
    -- 1) лениво применяются все прошедшие игровые минуты движения;
    -- 2) проверяется materialization radius.
    -- Никакого полного sweep всех virtual раз в игровую минуту больше нет.
    local count = math.min(perTickBudget(total), #virtualPassportIds)

    for _ = 1, count do
        if #virtualPassportIds == 0 then break end
        if nextVirtualPassportIndex > #virtualPassportIds then nextVirtualPassportIndex = 1 end

        local id = tostring(virtualPassportIds[nextVirtualPassportIndex])
        nextVirtualPassportIndex = nextVirtualPassportIndex + 1
        local passport = getVirtualPassport(id)

        if passport and passport.state == "virtual" then
            if materializationQueued[id] then
                -- Паспорт уже пересёк materialization-radius.
                -- Пока очередь выдаёт максимум одну физическую попытку за tick,
                -- virtual x/y больше НЕ двигаются и zombie не может "пройти мимо"
                -- игрока до того, как очередь дошла до него.
                local deleteTime = tonumber(passport.deleteTime) or 0
                if deleteTime > 0 and currentHours >= deleteTime then
                    retireVirtualPassport(passport, "timer expired")
                else
                    -- Не накапливаем catch-up время за ожидание очереди.
                    passport.lastVirtualGameMinute = currentMinute
                end
            else
                local stillActive = advanceVirtualPassportToCurrentGameMinute(
                    passport,
                    currentMinute,
                    currentHours
                )

                if stillActive and
                   currentMinute >= (tonumber(virtualRetryAfterMinute[id]) or 0) then

                    local bestDistSq = math.huge
                    for i = 1, #(players or {}) do
                        local player = players[i]
                        if player and not player:isDead() then
                            local pdx = player:getX() - (tonumber(passport.x) or 0)
                            local pdy = player:getY() - (tonumber(passport.y) or 0)
                            local d2 = pdx * pdx + pdy * pdy
                            if d2 < bestDistSq then bestDistSq = d2 end
                        end
                    end

                    if bestDistSq <= renderDistSq then
                        enqueueMaterialization(passport)
                    end
                end
            end
        end
    end
end

local function updatePhysicalStateManager(players, currentHours, currentMinute)
    local total = #physicalPassportIds
    if total == 0 then
        nextPhysicalPassportIndex = 1
        return
    end

    local renderDist = getZombieRenderDistance and getZombieRenderDistance() or 60
    local virtualizeDist = renderDist + 5
    local virtualizeDistSq = virtualizeDist * virtualizeDist
    currentHours = tonumber(currentHours) or getGameTime():getWorldAgeHours()
    currentMinute = tonumber(currentMinute) or getCurrentGameMinuteStamp()

    -- Один объединённый проход вместо двух отдельных списков
    -- (physical->virtual + reconcile). Полный список <= 60 tick.
    local count = math.min(perTickBudget(total), #physicalPassportIds)

    for _ = 1, count do
        if #physicalPassportIds == 0 then break end
        if nextPhysicalPassportIndex > #physicalPassportIds then nextPhysicalPassportIndex = 1 end

        local id = tostring(physicalPassportIds[nextPhysicalPassportIndex])
        nextPhysicalPassportIndex = nextPhysicalPassportIndex + 1

        local passport = getVirtualPassport(id)
        local zombie = physicalZombieByPassportId[id]

        if passport and passport.state == "physical" then
            -- DEAD и MISSING принципиально разные состояния:
            -- DEAD = только isDead(); MISSING = нет physical-ссылки или загруженного square.
            local dead = zombieIsDead(zombie)
            local present = (not dead) and zombieHasLoadedSquare(zombie)

            if dead then
                retireVirtualPassport(passport, "dead")

            elseif not present then
                local missingSince = tonumber(physicalMissingSinceMinute[id])
                if missingSince == nil then
                    physicalMissingSinceMinute[id] = currentMinute
                elseif (currentMinute - missingSince) >= PHYSICAL_MISSING_GAME_MINUTES then
                    if passport.routeDisabled then
                        -- Для permanently route-disabled zombie виртуального продолжения уже нет.
                        retireVirtualPassport(passport, "route disabled physical missing")
                        if zombie then
                            removePhysicalZombieNow(zombie)
                        end
                    else
                        -- Аварийное восстановление обычного wandering zombie.
                        passport.generation = math.max(1, math.floor(tonumber(passport.generation) or 1)) + 1

                        if zombie then
                            removePhysicalZombieNow(zombie)
                        end

                        physicalZombieByPassportId[id] = nil
                        physicalMissingSinceMinute[id] = nil
                        setPassportState(passport, "virtual")
                        passport.lastVirtualGameMinute = currentMinute
                        virtualRetryAfterMinute[id] = currentMinute + MATERIALIZE_RETRY_GAME_MINUTES
                    end
                end

            else
                physicalMissingSinceMinute[id] = nil

                local deleteTime = tonumber(passport.deleteTime) or 0
                if deleteTime > 0 and currentHours >= deleteTime then
                    markPhysicalZombieTerminal(zombie)
                    retireVirtualPassport(passport, "timer expired")
                    removePhysicalZombieNow(zombie)
                else
                    local bestDistSq = math.huge
                    for i = 1, #(players or {}) do
                        local player = players[i]
                        if player and not player:isDead() then
                            local dx = player:getX() - zombie:getX()
                            local dy = player:getY() - zombie:getY()
                            local d2 = dx * dx + dy * dy
                            if d2 < bestDistSq then bestDistSq = d2 end
                        end
                    end

                    if bestDistSq > virtualizeDistSq then
                        local modData = zombie:getModData()
                        if passport.routeDisabled or (modData and modData.whRouteDisabled) then
                            -- Permanently route-disabled zombie за границей physical-зоны удаляется
                            -- полностью: и IsoZombie, и его паспорт.
                            markPhysicalZombieTerminal(zombie)
                            retireVirtualPassport(passport, "route disabled left render zone")
                            removePhysicalZombieNow(zombie)
                        else
                            convertPhysicalZombieToVirtual(zombie, passport)
                        end
                    end
                end
            end
        end
    end
end

local function updateWanderingHordesManagers()
    if WanderingHordesPresetStatus ~= "work" then return end
    if gameSimulationPaused() then return end

    simulationTickCounter = simulationTickCounter + 1

    local players = getPlayerList()
    local currentHours = getGameTime():getWorldAgeHours()
    local currentMinute = getCurrentGameMinuteStamp()

    -- ZombieList берётся ровно один раз на core tick.
    -- Это живая engine-ссылка; копировать весь список в Lua каждый tick не нужно.
    local cell = getCell and getCell() or nil
    local zombieList = cell and cell:getZombieList() or nil

    processPendingSpawns(zombieList)
    updateVirtualPassports(players, currentHours, currentMinute)
    processMaterializationQueue(zombieList)
    updatePhysicalCoordinateSyncManager()
    updatePhysicalStateManager(players, currentHours, currentMinute)
    updatePhysicalPathManager()
    updateWorldZombieMaintenance(zombieList, currentHours)
end

local function normalizeVirtualStoreAfterLoad()
    -- Сломанная экспериментальная v1 больше не используется.
    ModData.remove("WH_VirtualZombies_v1")

    virtualPassportIds = {}
    virtualPassportSet = {}
    physicalPassportIds = {}
    physicalPassportSet = {}
    physicalZombieByPassportId = {}
    physicalMissingSinceMinute = {}
    virtualRetryAfterMinute = {}
    materializationQueue = {}
    materializationQueueFirst = 1
    materializationQueueLast = 0
    materializationQueued = {}
    pendingSpawns = {}
    pendingSpawnById = {}
    pendingZombieOwner = {}
    nextPendingSpawnId = 0

    nextVirtualPassportIndex = 1
    nextPhysicalPassportIndex = 1
    nextPhysicalSyncPassportIndex = 1
    nextPhysicalPathPassportIndex = 1
    nextWorldZombieMaintenanceIndex = 0

    local store = getVirtualZombieStore()
    local stale = {}
    local currentMinute = getCurrentGameMinuteStamp()

    for id, passport in pairs(store.records) do
        if type(passport) ~= "table" then
            table.insert(stale, id)
        else
            passport.id = tostring(id)
            passport.generation = math.max(1, math.floor(tonumber(passport.generation) or 1))
            passport.spawnAttempts = math.max(0, math.floor(tonumber(passport.spawnAttempts) or 0))
            passport.speed = VIRTUAL_TILES_PER_GAME_MINUTE
            passport.routeDisabled = passport.routeDisabled == true
            passport.parallelRoute = passport.parallelRoute == true

            -- Миграция старых passport: назначаем сторону один раз и сохраняем в ModData.
            if passport.rayPreferLeft == nil then
                passport.rayPreferLeft = (ZombRand(2) == 0)
            else
                passport.rayPreferLeft = passport.rayPreferLeft == true
            end

            if passport.routeDisabled and passport.routeDisabledReason == nil then
                passport.routeDisabledReason = "disabled"
            end

            if passport.state == "materializing" then
                passport.generation = passport.generation + 1
                passport.state = "virtual"
            end

            if passport.state == "physical" then
                addIdToRuntimeList(physicalPassportIds, physicalPassportSet, passport.id)
            else
                passport.state = "virtual"
                passport.lastVirtualGameMinute =
                    tonumber(passport.lastVirtualGameMinute) or currentMinute
                addIdToRuntimeList(virtualPassportIds, virtualPassportSet, passport.id)
            end
        end
    end

    for i = 1, #stale do store.records[stale[i]] = nil end
end

local function parseGroupSize(size)
    if type(size) == "number" then
        return math.max(1, math.floor(size)), "custom"
    end

    local sizeStr = (type(size) == "string") and string.lower(size) or "random"

    if sizeStr == "solo" then
        local minC = WanderingHordes.GetNumber("WanderingSoloMin")
        local maxC = WanderingHordes.GetNumber("WanderingSoloMax")
        return randomBetween(minC, maxC), "solo"
    elseif sizeStr == "small" then
        local minC = WanderingHordes.GetNumber("WanderingSmallMin")
        local maxC = WanderingHordes.GetNumber("WanderingSmallMax")
        return randomBetween(minC, maxC), "small"
    elseif sizeStr == "medium" then
        local minC = WanderingHordes.GetNumber("WanderingMediumMin")
        local maxC = WanderingHordes.GetNumber("WanderingMediumMax")
        return randomBetween(minC, maxC), "medium"
    elseif sizeStr == "large" then
        local minC = WanderingHordes.GetNumber("WanderingLargeMin")
        local maxC = WanderingHordes.GetNumber("WanderingLargeMax")
        return randomBetween(minC, maxC), "large"
    end

    -- Если передана неизвестная строка или nil — рассчитываем случайный вариант по шансам
    local soloChance = WanderingHordes.GetNumber("WanderingSoloChance")
    local smallChance = WanderingHordes.GetNumber("WanderingSmallChance")
    local mediumChance = WanderingHordes.GetNumber("WanderingMediumChance")
    local largeChance = WanderingHordes.GetNumber("WanderingLargeChance")
    local totalChance = soloChance + smallChance + mediumChance + largeChance

    if totalChance > 0 then
        local scaledTotal = math.floor(totalChance * 100 + 0.5)
        if scaledTotal > 0 then
            local roll = ZombRand(scaledTotal)
            if roll < (soloChance * 100) then
                return parseGroupSize("solo")
            elseif roll < ((soloChance + smallChance) * 100) then
                return parseGroupSize("small")
            elseif roll < ((soloChance + smallChance + mediumChance) * 100) then
                return parseGroupSize("medium")
            else
                return parseGroupSize("large")
            end
        end
    end

    local fallbackTypes = { "solo", "small", "medium", "large" }
    return parseGroupSize(fallbackTypes[ZombRand(#fallbackTypes) + 1])
end

--------------------------------------------------------------------------------
-- 1. ТОЧНЫЙ СПАВН С ЦЕНТРОМ И ТРАЕКТОРИЕЙ (spawnExactlyAt)
--------------------------------------------------------------------------------
function spawnExactlyAt(centerX, centerY, targetX, targetY, size, safespawn, customZ, suppressSpawnLog, parallelGroupRoute)
    if not serverLogicAllowed() then
        if not suppressSpawnLog then writeSpawnFailureLog("not usable") end
        return false, 0, "not usable", nil, nil
    end

    local z = math.floor(tonumber(customZ) or 0)
    safespawn = (safespawn == nil) and true or (safespawn == true)

    local groupSize, groupType = parseGroupSize(size)
    if groupSize <= 0 then
        if not suppressSpawnLog then writeSpawnFailureLog("not usable") end
        return false, 0, "not usable", nil, groupType
    end

    local store = getVirtualZombieStore()
    store.nextGroupId = store.nextGroupId + 1
    local groupId = tostring(store.nextGroupId)

    local spread = math.max(3, math.floor(WanderingHordes.GetNumber("WanderingSpread")))
    local clusterSpread = math.max(3, math.floor(spread * 0.5))
    local registered = 0

    -- Вектор центральной траектории. Для автоматической группы каждый zombie
    -- получает НЕ общую target-точку, а собственную:
    -- individualTarget = individualSpawn + groupRouteVector.
    local groupRouteDX = (tonumber(targetX) or tonumber(centerX) or 0) - (tonumber(centerX) or 0)
    local groupRouteDY = (tonumber(targetY) or tonumber(centerY) or 0) - (tonumber(centerY) or 0)

    for _ = 1, groupSize do
        local ox = math.floor(centerX + ZombRand(-clusterSpread, clusterSpread + 1))
        local oy = math.floor(centerY + ZombRand(-clusterSpread, clusterSpread + 1))

        local individualTargetX = targetX
        local individualTargetY = targetY

        if parallelGroupRoute == true then
            individualTargetX = ox + groupRouteDX
            individualTargetY = oy + groupRouteDY
        end

        createVirtualPassport(
            ox,
            oy,
            z,
            individualTargetX,
            individualTargetY,
            {
                targetZ = z,
                groupId = groupId,
                safeSpawn = safespawn,
                groupType = groupType,
                generation = 1,
                spawnAttempts = 0,
                parallelRoute = parallelGroupRoute == true
            }
        )
        registered = registered + 1
    end

    if registered > 0 then
        local diagnostics = {
            maxSteps = 1000,
            stepsUsed = 0,
            wallsNearbySteps = 0,
            wallInFrontSteps = 0,
            escapeReason = "virtual horde registered; physical safety deferred"
        }

        if not suppressSpawnLog then
            writeSpawnSuccessLog(groupType, registered, diagnostics)
        end
        return true, registered, nil, diagnostics, groupType
    end

    if not suppressSpawnLog then writeSpawnFailureLog("not usable") end
    return false, 0, "not usable", nil, groupType
end

--------------------------------------------------------------------------------
-- 2. АВТОМАТИЧЕСКИЙ СПАВН ВОКРУГ ИГРОКА (spawnAroundPlayer)
--------------------------------------------------------------------------------
function spawnAroundPlayer(player, size, safespawn)
    if not player then
        writeSpawnFailureLog("not usable")
        return false, 0
    end

    local playerSquare = player:getSquare()
    if not playerSquare then
        writeSpawnFailureLog("not usable")
        return false, 0
    end

    safespawn = (safespawn == nil) and true or (safespawn == true)

    local px, py = playerSquare:getX(), playerSquare:getY()
    local routeZ = 0

    local spawnRadius = math.floor(WanderingHordes.GetNumber("WanderingSpawnRadiusTiles"))
    if spawnRadius <= 0 then spawnRadius = 75 end

    -- WanderingExitDistance теперь буквально длина маршрута от точки spawn.
    -- Fallback сохраняет старое разумное значение только для <= 0.
    local routeDistance = math.floor(tonumber(WanderingHordes.GetNumber("WanderingExitDistance")) or 0)
    if routeDistance <= 0 then routeDistance = spawnRadius + 40 end

    -- Virtual-first: сторону выбираем один раз и не переносим орду на другую сторону
    -- из-за воды/забора. Неудачная материализация решается паспортом позже.
    local spawnX, spawnY = px, py
    if ZombRand(0, 2) == 0 then
        spawnX = px + (ZombRand(0, 2) == 0 and -spawnRadius or spawnRadius)
        spawnY = py + ZombRand(-spawnRadius, spawnRadius + 1)
    else
        spawnX = px + ZombRand(-spawnRadius, spawnRadius + 1)
        spawnY = py + (ZombRand(0, 2) == 0 and -spawnRadius or spawnRadius)
    end

    local targetAngle = math.atan2(py - spawnY, px - spawnX)
    local dirSpread = math.max(0, math.floor(tonumber(WanderingHordes.GetNumber("DirectionSpread")) or 0))

    -- DirectionSpread=0 означает строго "в направлении игрока", а не 0 градусов
    -- мирового компаса. Поэтому ZombRand здесь вообще не вызывается.
    local angleOffsetDeg = 0
    if dirSpread > 0 then
        -- Например DirectionSpread=110 => целочисленный диапазон -55..+55.
        -- Это именно отклонение от направления spawn -> player.
        local halfSpread = math.floor(dirSpread / 2)
        angleOffsetDeg = ZombRand(-halfSpread, halfSpread + 1)
    end

    local movementAngle = targetAngle + math.rad(angleOffsetDeg)

    -- Ключевой фикс геометрии: target строится ОТ spawn-point.
    -- Поэтому routeDistance — реальная длина заданной прямой, а spread не
    -- "стягивает" все траектории обратно к позиции игрока.
    local tx = roundPathCoordinate(spawnX + math.cos(movementAngle) * routeDistance)
    local ty = roundPathCoordinate(spawnY + math.sin(movementAngle) * routeDistance)

    local ok, registeredCount, failureReason, diagnostics, groupType =
        spawnExactlyAt(spawnX, spawnY, tx, ty, size, safespawn, routeZ, true, true)

    if ok and registeredCount > 0 then
        writeSpawnSuccessLog(groupType or "custom", registeredCount, diagnostics)
        return true, registeredCount
    end

    writeSpawnFailureLog(failureReason or "not usable")
    return false, 0
end

--------------------------------------------------------------------------------
-- 3. РУЧНОЙ SERVER-SIDE СПАВН ИЗ ПАРАМЕТРОВ ПЕСОЧНИЦЫ
--------------------------------------------------------------------------------
local function checkManualSpawn()
    if WanderingHordesPresetStatus ~= "work" then return end
    if not serverLogicAllowed() then return end

    local sandbox = SandboxVars and SandboxVars.WanderingHordes
    if not sandbox then return end

    local rawSpawnX = sandbox.ManualSpawnX
    local rawSpawnY = sandbox.ManualSpawnY
    local rawTargetX = sandbox.ManualTargetX
    local rawTargetY = sandbox.ManualTargetY
    local rawSafeSpawn = sandbox.SafeSpawn
    local rawManualChance = sandbox.ManualChance

    -- Ручная обработка полностью отключена, если отсутствует хотя бы один параметр.
    if rawSpawnX == nil or rawSpawnY == nil or
       rawTargetX == nil or rawTargetY == nil or
       rawSafeSpawn == nil or rawManualChance == nil then
        return
    end

    local spawnX = tonumber(rawSpawnX)
    local spawnY = tonumber(rawSpawnY)
    local targetX = tonumber(rawTargetX)
    local targetY = tonumber(rawTargetY)
    local safeSpawnValue = tonumber(rawSafeSpawn)
    local manualChance = tonumber(rawManualChance)

    -- Некорректные значения не должны создавать попытку спавна и не должны писать лог.
    if spawnX == nil or spawnY == nil or targetX == nil or targetY == nil or
       safeSpawnValue == nil or manualChance == nil then
        return
    end

    -- -1 в любой ручной координате полностью отключает ручную обработку.
    if spawnX == -1 or spawnY == -1 or targetX == -1 or targetY == -1 then
        return
    end

    spawnX = math.floor(spawnX)
    spawnY = math.floor(spawnY)
    targetX = math.floor(targetX)
    targetY = math.floor(targetY)

    -- Шанс задаётся в процентах: 0 = никогда, 100 = всегда.
    manualChance = math.max(0, math.min(100, manualChance))
    if ZombRand(10000) >= (manualChance * 100) then
        return
    end

    local safeSpawn = (safeSpawnValue == 1)

    -- Virtual-first: исходный тайл не обязан быть загружен. Безопасность проверяется при materialization.

    -- "random" использует существующие шансы solo/small/medium/large.
    -- suppressSpawnLog = false: сама spawnExactlyAt пишет единый итоговый лог.
    spawnExactlyAt(spawnX, spawnY, targetX, targetY, "random", safeSpawn, 0, false)
end

local function spawnWanderingHorde(player, forceCount)
    local ok, spawnedCount = spawnAroundPlayer(player, forceCount, true)
    if ok then
        lastWanderingHour = getGameTime():getWorldAgeHours()
        return true
    end
    return false
end

local function getPlayerClusters()
    local players = getPlayerList()
    if #players == 0 then return {} end

    table.sort(players, function(a, b)
        return a:getY() < b:getY()
    end)

    local clusters = {}
    local visited = {}

    for i = 1, #players do
        if not visited[i] then
            local basePlayer = players[i]
            local cluster = { basePlayer }
            visited[i] = true

            local bx, by = basePlayer:getX(), basePlayer:getY()

            for j = i + 1, #players do
                if not visited[j] then
                    local p = players[j]
                    local dx = math.abs(p:getX() - bx)
                    local dy = math.abs(p:getY() - by)

                    if dx < 200 and dy < 200 then
                        table.insert(cluster, p)
                        visited[j] = true
                    end
                end
            end
            table.insert(clusters, cluster)
        end
    end

    return clusters
end

local function checkWanderingHordeTimer()
    if WanderingHordesPresetStatus ~= "work" then return end
    if not WanderingHordes.GetBool("EnableWanderingHorde") then return end

    local currentHour = getGameTime():getWorldAgeHours()
    if lastWanderingHour == nil then
        lastWanderingHour = currentHour
        return
    end

    local hoursPassed = currentHour - lastWanderingHour
    local maxHours = WanderingHordes.GetNumber("WanderingMaxHours")

    local clusters = getPlayerClusters()
    if #clusters == 0 then return end

    local currentHourOfDay = getGameTime():getHour()
    local hourKey = "Hour" .. tostring(currentHourOfDay) .. "spawnrate"
    local hourPercent = WanderingHordes.GetNumber(hourKey)
    if hourPercent == 0 and WanderingHordes.Get(hourKey) == nil then
        hourPercent = 100
    end

    local attempted = false

    for _, cluster in ipairs(clusters) do
        local targetPlayer = cluster[ZombRand(#cluster) + 1]
        local tickChance = 0
        if targetPlayer then
            local cellX = math.floor(targetPlayer:getX() / 256)
            local cellY = math.floor(targetPlayer:getY() / 256)
            tickChance = WanderingHordes.GetCellMigrationChance(cellX, cellY)
        end

        tickChance = math.min(100.0, tickChance * (hourPercent / 100.0))

        if hoursPassed >= maxHours then
            spawnWanderingHorde(targetPlayer, nil)
            attempted = true
        elseif ZombRand(10000) < (tickChance * 100) then
            spawnWanderingHorde(targetPlayer, nil)
            attempted = true
        end
    end

    if attempted or hoursPassed >= maxHours then
        lastWanderingHour = currentHour
    end
end

function WanderingHordes.Server.OnClientCommand(module, command, player, args)
    if WanderingHordesPresetStatus ~= "work" then return end
    if not serverLogicAllowed() then return end

    local targetModule = WanderingHordes.CommandModule or "WanderingHordes"
    if module ~= targetModule and module ~= "WanderingHordes" then return end

    if command == "RequestPassability" then
        local cellX = tonumber(args and args.cellX) or 0
        local cellY = tonumber(args and args.cellY) or 0
        local chance = WanderingHordes.GetCellMigrationChance(cellX, cellY)

        local currentHourOfDay = getGameTime():getHour()
        local hourKey = "Hour" .. tostring(currentHourOfDay) .. "spawnrate"
        local hourPercent = WanderingHordes.GetNumber(hourKey)
        if hourPercent == 0 and WanderingHordes.Get(hourKey) == nil then
            hourPercent = 100
        end

        chance = math.min(100.0, chance * (hourPercent / 100.0))
        sendServerCommand(player, targetModule, "ReceivePassability", { chance = chance })

    elseif command == "TestSpawnNear" then
        spawnWanderingHorde(player, WanderingHordes.GetNumber("TestZombieCount"))
    elseif command == "ForceSpawn" or command == "ForceCataclysm" or command == "ForceWandering" then
        spawnWanderingHorde(player, nil)
    end
end

local function initWorldModData()
    if WanderingHordesPresetStatus ~= "work" then return end
    pcall(function()
        local Data = ModData.getOrCreate("WanderingHordes1")
        if Data.StartHours == nil then
            Data.StartHours = getGameTime():getWorldAgeHours()
            if isServer and isServer() then
                ModData.transmit("WanderingHordes1")
            end
        end
    end)
end

local function initServerLogic()
    if WanderingHordesPresetStatus ~= "work" then return end
    migrateLegacyModData()
    initWorldModData()
    refreshGameMinuteStamp()
    normalizeVirtualStoreAfterLoad()

    if lastWanderingHour == nil then
        lastWanderingHour = getGameTime():getWorldAgeHours()
    end

    WanderingHordes.UpdateMigrationMap(true)
    -- Physical bindings после загрузки восстанавливаются распределённым
    -- ZombieList registry-manager (<=60 ticks) и OnZombieUpdate.
end

-- Возвращает идентичность паспорта, связанную с конкретным IsoZombie.
-- Основной источник — modData самого zombie. Runtime object-reference используется
-- как страховка на случай, если modData в момент death-event временно недоступна.
local function resolveDeathPassportIdentity(zombie, modData)
    if not zombie then return nil, nil, nil end

    local passportId = nil
    local generation = nil
    local pending = nil

    if modData then
        passportId = virtualIdKey(modData.whVirtualId)
        generation = tonumber(modData.whVirtualGeneration)

        local taggedPendingId = modData.whPendingSpawnId
        if taggedPendingId ~= nil then
            pending = pendingSpawnById[tostring(taggedPendingId)]
        end

        if not passportId then
            passportId = virtualIdKey(modData.whPendingPassportId)
            generation = tonumber(modData.whPendingGeneration) or generation
        end
    end

    -- Если permanent modData уже недоступна, object-reference текущего physical
    -- остаётся достаточно сильной идентичностью.
    if not passportId then
        for id, physicalZombie in pairs(physicalZombieByPassportId) do
            if physicalZombie == zombie then
                passportId = tostring(id)
                local passport = getVirtualPassport(passportId)
                if passport then
                    generation = tonumber(passport.generation)
                end
                break
            end
        end
    end

    -- Pending fallback: zombie мог умереть между reservation и окончательным bind().
    local ownerId = pendingZombieOwner[zombie]
    if ownerId ~= nil then
        local ownerPending = pendingSpawnById[tostring(ownerId)]
        if ownerPending then
            pending = pending or ownerPending
            passportId = passportId or virtualIdKey(ownerPending.passportId)
            generation = generation or tonumber(ownerPending.generation)
        end
    end

    -- Последняя страховка для ownedZombie, если owner-map уже очищена.
    if not passportId then
        for i = 1, #pendingSpawns do
            local p = pendingSpawns[i]
            if p and p.ownedZombie == zombie then
                pending = p
                passportId = virtualIdKey(p.passportId)
                generation = tonumber(p.generation)
                break
            end
        end
    end

    return passportId, generation, pending
end

local function handleZombieDead(zombie)
    if WanderingHordesPresetStatus ~= "work" then return end
    if not serverLogicAllowed() then return end
    if not zombie then return end

    -- OnZombieDead передаёт ещё сам IsoZombie, до появления IsoDeadBody.
    -- В нормальном случае modData доступна; pcall оставлен как fail-safe.
    local modData = nil
    pcall(function() modData = zombie:getModData() end)

    local passportId, deathGeneration, pending =
        resolveDeathPassportIdentity(zombie, modData)

    if not passportId then
        -- Обычный vanilla zombie либо WH-zombie, который никогда не успел получить
        -- ни permanent, ни pending identity. Не трогаем чужие сущности.
        return
    end

    passportId = tostring(passportId)
    local passport = getVirtualPassport(passportId)

    -- Паспорт уже был корректно удалён раньше. Очищаем только runtime reservation/tag.
    if not passport then
        if pendingZombieOwner[zombie] ~= nil then
            pendingZombieOwner[zombie] = nil
        end
        if pending and pending.ownedZombie == zombie then
            releasePendingZombieOwner(pending)
            if pending.state == "watching" then
                movePendingToCleanup(pending, false)
            end
        end
        clearPendingSpawnTag(zombie, pending and pending.id or nil)
        return
    end

    local currentGeneration = math.floor(tonumber(passport.generation) or 1)
    local generation = math.floor(tonumber(deathGeneration) or 0)

    -- Если generation отсутствует, доверяем только точной object-reference.
    if generation <= 0 then
        local currentPhysical = physicalZombieByPassportId[passportId]
        if currentPhysical == zombie then
            generation = currentGeneration
        elseif pending and
               tostring(pending.passportId or "") == passportId and
               math.floor(tonumber(pending.generation) or 0) == currentGeneration and
               (pending.ownedZombie == nil or pending.ownedZombie == zombie) then
            generation = currentGeneration
        else
            return
        end
    end

    -- КРИТИЧЕСКАЯ ЗАЩИТА:
    -- смерть старой/чужой generation НИКОГДА не удаляет актуальный паспорт.
    if generation ~= currentGeneration then
        if physicalZombieByPassportId[passportId] == zombie then
            physicalZombieByPassportId[passportId] = nil
            physicalMissingSinceMinute[passportId] = nil
        end

        if pendingZombieOwner[zombie] ~= nil then
            pendingZombieOwner[zombie] = nil
        end
        if pending and pending.ownedZombie == zombie then
            releasePendingZombieOwner(pending)
        end
        clearPendingSpawnTag(zombie, pending and pending.id or nil)
        return
    end

    local ownsCurrentLife = false

    if passport.state == "physical" then
        local currentPhysical = physicalZombieByPassportId[passportId]

        -- existing==nil допускается: death-event теоретически может прийти в узком
        -- окне после записи whVirtualId, но до помещения ссылки в runtime-map.
        ownsCurrentLife = (currentPhysical == nil or currentPhysical == zombie)

    elseif passport.state == "materializing" then
        -- Zombie мог умереть после API spawn/reservation, но до bind().
        if pending and
           tostring(pending.passportId or "") == passportId and
           math.floor(tonumber(pending.generation) or 0) == currentGeneration and
           (pending.ownedZombie == nil or pending.ownedZombie == zombie) then
            ownsCurrentLife = true
        else
            local ownerId = pendingZombieOwner[zombie]
            local owner = ownerId and pendingSpawnById[tostring(ownerId)] or nil
            if owner and
               tostring(owner.passportId or "") == passportId and
               math.floor(tonumber(owner.generation) or 0) == currentGeneration then
                ownsCurrentLife = true
                pending = pending or owner
            end
        end
    end

    -- Если паспорт уже virtual, либо у него есть ДРУГОЙ текущий physical-zombie,
    -- умерший объект является stale/duplicate и не имеет права удалить паспорт.
    if not ownsCurrentLife then
        clearPendingSpawnTag(zombie, pending and pending.id or nil)
        if pendingZombieOwner[zombie] ~= nil then
            pendingZombieOwner[zombie] = nil
        end
        return
    end

    -- Все unresolved попытки этого паспорта переводим в cleanup, чтобы поздний
    -- physical той же materialization не стал vanilla orphan после смерти.
    invalidatePendingEntriesForPassport(passportId)

    -- Сначала делаем сам умерший physical терминальным, затем удаляем паспорт.
    markPhysicalZombieTerminal(zombie)
    retireVirtualPassport(passport, "dead")

    if pendingZombieOwner[zombie] ~= nil then
        pendingZombieOwner[zombie] = nil
    end
    clearPendingSpawnTag(zombie, pending and pending.id or nil)
end

local function handleZombieUpdate(zombie)
    if WanderingHordesPresetStatus ~= "work" then return end
    if not zombie then return end

    local modData = zombie:getModData()
    if not modData then return end

    -- Для обычного vanilla zombie обработчик заканчивается сразу.
    -- Это важно, потому что OnZombieUpdate может вызываться очень часто.
    if modData.whVirtualId == nil and
       not modData.isWandering and
       not modData.wanderingdelete and
       not modData.isSprinter then
        return
    end

    local passport = getVirtualPassport(modData.whVirtualId)

    if zombieIsDead(zombie) then
        -- Fallback/reconciliation. Основной момент смерти теперь ловит OnZombieDead.
        -- Здесь используется тот же generation-safe handler, поэтому stale generation
        -- не может удалить актуальный паспорт.
        handleZombieDead(zombie)
        return
    end

    if passport then
        local generation = math.floor(tonumber(modData.whVirtualGeneration) or 0)
        local currentGeneration = math.floor(tonumber(passport.generation) or 1)

        if generation > 0 and generation < currentGeneration then
            removePhysicalZombieNow(zombie)
            return
        elseif generation > currentGeneration then
            passport.generation = generation
        end

        if passport.state == "virtual" and generation == passport.generation then
            -- Старый physical-клон вернулся после virtualization/recovery.
            removePhysicalZombieNow(zombie)
            return
        end

        if passport.state == "physical" and generation == passport.generation then
            local id = tostring(passport.id)
            local existing = physicalZombieByPassportId[id]
            if existing and existing ~= zombie then
                removePhysicalZombieNow(zombie)
                return
            end

            physicalZombieByPassportId[id] = zombie
            physicalMissingSinceMinute[id] = nil

            -- OnZombieUpdate ловит даже короткий момент реального player-target,
            -- чтобы round-robin не успел его пропустить.
            if not passport.routeDisabled and getZombieInterruptionState(zombie) == "player" then
                modData.whSawPlayer = true
                modData.whRouteDisabled = true
                modData.whRouteDisabledReason = "player"
                modData.whOwnSoundPathX = nil
                modData.whOwnSoundPathY = nil
                modData.whOwnSoundPathZ = nil
                modData.whRouteGoalType = nil
                modData.whLastPathUpdateGameMinute = nil
                passport.routeDisabled = true
                passport.routeDisabledReason = "player"
            end
        end

    elseif modData.isWandering and not modData.wanderingdelete then
        if modData.whRouteDisabled or modData.whSawPlayer or modData.whStuckRouteDisabled then
            -- Passport уже был терминально удалён, а старый physical снова всплыл.
            -- Не создаём новую идентичность: уничтожаем stale physical.
            markPhysicalZombieTerminal(zombie)
            removePhysicalZombieNow(zombie)
            return
        end
        passport = createPassportFromPhysicalZombie(zombie)
    end

    if modData.isSprinter then
        if zombie:getSpeedType() ~= 1 then
            zombie:doZombieSpeed(1)
        end
    end
end

--------------------------------------------------------------------------------
-- ТРЁХУРОВНЕВЫЙ СКАНЕР ПРОХОДИМОСТИ
--
-- 1) FAST:      радиус 3, 7 тайлов/игрок/tick, полный цикл за 7 ticks.
--               Всегда перечитывает мир. Нужен для строительства/ворот рядом.
-- 2) DISCOVERY: радиус 30, 61 кандидат/игрок/tick, полный охват за 61 tick.
--               Полностью проверяет только НОВЫЕ тайлы, которых ещё нет в ModData.
-- 3) REFRESH:   радиус 30, 6 тайлов/игрок/tick, полный цикл за 621 tick
--               (~10.35 сек при 60 ticks/s). Всегда перечитывает мир.
--
-- Все три слоя используют общий checkedThisTick: один world tile не проходит
-- тяжёлую проверку дважды в одном и том же tick, даже при пересечении игроков.
--------------------------------------------------------------------------------

local FAST_SCAN_RADIUS = 3
local DISCOVERY_SCAN_RADIUS = 30
local REFRESH_SCAN_RADIUS = 30
local REFRESH_TILES_PER_TICK = 6

local fastScanColumn = 0
local fastPlayerCoords = nil

local discoveryScanColumn = 0
local discoveryPlayerCoords = nil

local refreshScanIndex = 0
local refreshPlayerCoords = nil

local function captureScannerPlayerCoords()
    local coords = {}
    local players = getPlayerList()

    for i = 1, #players do
        local p = players[i]
        if p then
            table.insert(coords, {
                x = math.floor(p:getX()),
                y = math.floor(p:getY())
            })
        end
    end

    return coords
end

-- Быстрая проверка существования записи без вызова getTileModData(),
-- чтобы discovery-сканер делал только дешёвый Lua lookup по таблице.
local function tileAlreadyStored(gridData, x, y)
    local gridKey, tileKey = getGridAndTileKeys(x, y)
    local bucket = gridData[gridKey]
    return bucket ~= nil and bucket[tileKey] ~= nil
end

-- Единственная точка тяжёлой проверки тайла для всех трёх сканеров.
-- onlyIfUnknown=true используется discovery-слоем.
local function scanPassabilityTile(cell, gridData, checkedThisTick, x, y, onlyIfUnknown)
    if onlyIfUnknown and tileAlreadyStored(gridData, x, y) then
        -- Это НЕ считается тяжёлой проверкой. Fast/Refresh в этом же tick
        -- всё ещё имеют право реально перечитать данный тайл.
        return false
    end

    local _, tileKey = getGridAndTileKeys(x, y)
    if checkedThisTick[tileKey] then
        return false
    end

    -- Помечаем до getGridSquare: если квадрат сейчас не прогружен, нет смысла
    -- другим сканерам повторять ту же попытку в этом же tick.
    checkedThisTick[tileKey] = true

    local sq = cell:getGridSquare(x, y, 0)
    if not sq then return false end

    local northBlocked = isSideBlocked(sq, true)
    local westBlocked = isSideBlocked(sq, false)
    local isWater = squareIsWater(sq)

    setTileModData(x, y, northBlocked, westBlocked, isWater, gridData)
    return true
end

local function runFastPassabilityScanner(cell, gridData, checkedThisTick)
    local width = FAST_SCAN_RADIUS * 2 + 1 -- 7

    if fastPlayerCoords == nil or #fastPlayerCoords == 0 or fastScanColumn >= width then
        fastPlayerCoords = captureScannerPlayerCoords()
        fastScanColumn = 0
    end

    if #fastPlayerCoords == 0 then return end

    local relX = fastScanColumn - FAST_SCAN_RADIUS

    for i = 1, #fastPlayerCoords do
        local pCoord = fastPlayerCoords[i]
        local targetX = pCoord.x + relX

        for relY = -FAST_SCAN_RADIUS, FAST_SCAN_RADIUS do
            scanPassabilityTile(
                cell,
                gridData,
                checkedThisTick,
                targetX,
                pCoord.y + relY,
                false
            )
        end
    end

    fastScanColumn = fastScanColumn + 1
end

local function runDiscoveryPassabilityScanner(cell, gridData, checkedThisTick)
    local width = DISCOVERY_SCAN_RADIUS * 2 + 1 -- 61

    if discoveryPlayerCoords == nil or #discoveryPlayerCoords == 0 or discoveryScanColumn >= width then
        discoveryPlayerCoords = captureScannerPlayerCoords()
        discoveryScanColumn = 0
    end

    if #discoveryPlayerCoords == 0 then return end

    local relX = discoveryScanColumn - DISCOVERY_SCAN_RADIUS

    for i = 1, #discoveryPlayerCoords do
        local pCoord = discoveryPlayerCoords[i]
        local targetX = pCoord.x + relX

        for relY = -DISCOVERY_SCAN_RADIUS, DISCOVERY_SCAN_RADIUS do
            local targetY = pCoord.y + relY

            -- На уже известных координатах здесь вообще не вызываются
            -- isSideBlocked()/squareIsWater(): только lookup в ModData.
            scanPassabilityTile(
                cell,
                gridData,
                checkedThisTick,
                targetX,
                targetY,
                true
            )
        end
    end

    discoveryScanColumn = discoveryScanColumn + 1
end

local function runRefreshPassabilityScanner(cell, gridData, checkedThisTick)
    local width = REFRESH_SCAN_RADIUS * 2 + 1 -- 61
    local totalTiles = width * width            -- 3721

    if refreshPlayerCoords == nil or #refreshPlayerCoords == 0 or refreshScanIndex >= totalTiles then
        refreshPlayerCoords = captureScannerPlayerCoords()
        refreshScanIndex = 0
    end

    if #refreshPlayerCoords == 0 then return end

    local lastIndex = math.min(refreshScanIndex + REFRESH_TILES_PER_TICK - 1, totalTiles - 1)

    for index = refreshScanIndex, lastIndex do
        local relX = math.floor(index / width) - REFRESH_SCAN_RADIUS
        local relY = (index % width) - REFRESH_SCAN_RADIUS

        for i = 1, #refreshPlayerCoords do
            local pCoord = refreshPlayerCoords[i]
            scanPassabilityTile(
                cell,
                gridData,
                checkedThisTick,
                pCoord.x + relX,
                pCoord.y + relY,
                false
            )
        end
    end

    refreshScanIndex = lastIndex + 1
end

local function updateTilePassabilityScanners()
    local cell = getCell and getCell()
    if not cell then return end

    -- Один lookup ModData на весь scanner tick вместо lookup на каждый тайл.
    local gridData = ModData.getOrCreate("WH_PassabilityGrid_v2")

    -- Живёт только в рамках текущего OnTick-вызова.
    local checkedThisTick = {}

    -- Приоритет: ближняя динамическая зона -> новые тайлы -> медленный refresh.
    runFastPassabilityScanner(cell, gridData, checkedThisTick)
    runDiscoveryPassabilityScanner(cell, gridData, checkedThisTick)
    runRefreshPassabilityScanner(cell, gridData, checkedThisTick)
end

-- Регистрация нативных событий B42
Events.OnClientCommand.Add(WanderingHordes.Server.OnClientCommand)
Events.OnTick.Add(updateWanderingHordesManagers)
Events.OnTick.Add(updateTilePassabilityScanners)
Events.OnTick.Add(WanderingHordes.StepAsyncMigrationUpdate)

-- Игровая минута только обновляет единый stamp.
-- Сами virtual/stuck объекты применяют накопившиеся минуты распределённо на OnTick.
Events.EveryOneMinute.Add(refreshGameMinuteStamp)

Events.EveryTenMinutes.Add(function()
    WanderingHordes.UpdateMigrationMap()
    checkManualSpawn()
    checkWanderingHordeTimer()
end)

Events.OnGameStart.Add(initServerLogic)
Events.OnServerStarted.Add(initServerLogic)
-- Нативный момент смерти: callback получает IsoZombie до создания IsoDeadBody.
Events.OnZombieDead.Add(handleZombieDead)

-- Оставлен как дополнительный reconciliation/failsafe.
Events.OnZombieUpdate.Add(handleZombieUpdate)