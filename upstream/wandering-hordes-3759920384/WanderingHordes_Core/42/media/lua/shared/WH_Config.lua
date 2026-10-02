-- Wandering Hordes B42
-- Core configuration & Migration map system

WanderingHordesCoreStatus = "work"

WanderingHordes = WanderingHordes or {}
WanderingHordes.Defaults = {
    EnableWanderingHorde = true,
    WanderingMaxHours = 48,
    WanderingSoloChance = 50,
    WanderingSmallChance = 30,
    WanderingMediumChance = 15,
    WanderingLargeChance = 5,
    WanderingSoloMin = 1,
    WanderingSoloMax = 2,
    WanderingSmallMin = 5,
    WanderingSmallMax = 10,
    WanderingMediumMin = 15,
    WanderingMediumMax = 25,
    WanderingLargeMin = 30,
    WanderingLargeMax = 50,
    WanderingSpawnRadiusTiles = 75,
    WanderingExitDistance = 75,
    WanderingSpread = 18,
    DirectionSpread = 110,
    SpawnSearchAttempts = 64,

    EnableNormalHordeSpeech = false,
    EnableCataclysmHordeSpeech = false,
    EnableWanderingHordeSpeech = false,

    -- Настройки миграции
    MigrationMinSpawnChance = 2,
    MigrationFinalDay = 14,
    MigrationStartHighwayPassability = 0.70,
    MigrationFinalHighwayPassability = 0.94,
    MigrationStartForestPassability = 0.50,
    MigrationFinalForestPassability = 0.72,
    MigrationFinalPopDistributionPercent = 30,

    MigrationRosewoodChance = 8,
    MigrationRiversideChance = 10,
    MigrationMuldraughChance = 12,
    MigrationWestPointChance = 18,
    MigrationLouisvilleChance = 28,
    MigrationMarchRidgeChance = 14,
    MigrationFallasLakeChance = 5,
    MigrationBrandenburgChance = 12,
    MigrationEkronChance = 8,
    MigrationIrvingtonChance = 10,

    TurnPassabilityCheck = true,
}

for h = 0, 23 do
    WanderingHordes.Defaults["Hour" .. h .. "spawnrate"] = 100.0
end

WanderingHordes.HighwayCells = WanderingHordes.HighwayCells or {}

local function addHwy(x1, y1, x2, y2)
    x2 = x2 or x1
    y2 = y2 or y1
    local startX, endX = math.min(x1, x2), math.max(x1, x2)
    local startY, endY = math.min(y1, y2), math.max(y1, y2)
    for x = startX, endX do
        for y = startY, endY do
            WanderingHordes.HighwayCells[x .. "_" .. y] = true
        end
    end
end

-- Заполнение координат шоссе
addHwy(48, 15, 48, 18)
addHwy(49, 18, 49, 25)
addHwy(48, 25)
addHwy(48, 26)
addHwy(47, 26)
addHwy(47, 27)
addHwy(47, 28, 45, 28)
addHwy(45, 29, 45, 34)
addHwy(44, 34, 41, 34)
addHwy(41, 35, 41, 43)
addHwy(40, 43, 19, 43)
addHwy(19, 42)
addHwy(18, 42)
addHwy(18, 41)
addHwy(17, 41)
addHwy(17, 40)
addHwy(17, 39)
addHwy(16, 39)
addHwy(16, 38, 16, 35)
addHwy(15, 35)
addHwy(15, 34)
addHwy(14, 34)
addHwy(14, 33, 14, 23)
addHwy(15, 23, 19, 23)
addHwy(19, 22, 24, 22)
addHwy(13, 24, 10, 24)

function WanderingHordes.IsHighwayCell(cx, cy)
    return WanderingHordes.HighwayCells[cx .. "_" .. cy] == true
end

local cachedMigrationMap = {}
local workingMigrationMap = nil
local isMigrationMapBuilt = false
local lastKnownDay = nil

-- Структуры состояния для фонового плавного расчета
local isAsyncCalculating = false
local asyncCurrentIter = 0
local asyncMaxIters = 100
local asyncDaysPassed = 0
local asyncCurrentHwy = 0
local asyncCurrentForest = 0
local asyncTickCounter = 0

local neighbors = { {-1, 0}, {1, 0}, {0, -1}, {0, 1} }

local function readSandboxValue(key)
    if SandboxVars then
        local val = nil
        if SandboxVars.WanderingHordes and SandboxVars.WanderingHordes[key] ~= nil then
            val = SandboxVars.WanderingHordes[key]
        end

        if val ~= nil then
            if type(val) == "boolean" then return val end
            local num = tonumber(val)
            if num and num >= 0 then return num end
        end
    end
    return WanderingHordes.Defaults[key]
end

function WanderingHordes.Get(key)
    return readSandboxValue(key)
end

function WanderingHordes.GetNumber(key)
    local value = tonumber(readSandboxValue(key))
    if value == nil then return tonumber(WanderingHordes.Defaults[key]) or 0 end
    return value
end

function WanderingHordes.GetBool(key)
    local value = readSandboxValue(key)
    return value == true or value == 1 or value == "true"
end

function WanderingHordes.Log(message)
    print("[WanderingHordes] " .. tostring(message))
end

function WanderingHordes.DebugPrint(message)
    if WanderingHordes.GetBool("Debug") then
        WanderingHordes.Log(message)
    end
end

-- Вспомогательная функция сборки начальной сетки с городами
local function prepareMigrationGrid(daysPassed)
    local finalDay = WanderingHordes.GetNumber("MigrationFinalDay")
    local ratio = (finalDay >= 1) and math.min(1.0, math.max(0.0, daysPassed / finalDay)) or 1.0

    local startHwy = WanderingHordes.GetNumber("MigrationStartHighwayPassability")
    local finalHwy = WanderingHordes.GetNumber("MigrationFinalHighwayPassability")
    local currentHwy = startHwy + (finalHwy - startHwy) * ratio

    local startForest = WanderingHordes.GetNumber("MigrationStartForestPassability")
    local finalForest = WanderingHordes.GetNumber("MigrationFinalForestPassability")
    local currentForest = startForest + (finalForest - startForest) * ratio

    local finalPopMult = WanderingHordes.GetNumber("MigrationFinalPopDistributionPercent") / 100.0
    local cityMultFactor = 1.0 - ratio * (1.0 - finalPopMult)

    local grid = {}
    for x = 0, 64 do
        grid[x] = {}
        for y = 0, 64 do
            grid[x][y] = 0
        end
    end

    local function addCityCell(cx, cy, cityChance)
        if cx >= 0 and cx <= 64 and cy >= 0 and cy <= 64 then
            grid[cx][cy] = math.min(100.0, cityChance * cityMultFactor)
        end
    end

    -- Заполнение исходных значений городов
    local rwChance = WanderingHordes.GetNumber("MigrationRosewoodChance")
    for _, pos in ipairs({{29,46}, {30,46}, {31,45}, {32,45}, {31,44}}) do
        addCityCell(pos[1], pos[2], rwChance)
    end

    local mulChance = WanderingHordes.GetNumber("MigrationMuldraughChance")
    for x = 41, 42 do
        for y = 36, 41 do addCityCell(x, y, mulChance) end
    end

    local wpChance = WanderingHordes.GetNumber("MigrationWestPointChance")
    for x = 44, 47 do
        for y = 26, 27 do addCityCell(x, y, wpChance) end
    end

    local rivChance = WanderingHordes.GetNumber("MigrationRiversideChance")
    for x = 23, 26 do
        for y = 20, 21 do addCityCell(x, y, rivChance) end
    end

    local louChance = WanderingHordes.GetNumber("MigrationLouisvilleChance")
    for x = 46, 54 do
        for y = 4, 13 do addCityCell(x, y, louChance) end
    end

    local marchChance = WanderingHordes.GetNumber("MigrationMarchRidgeChance")
    for x = 38, 41 do
        for y = 49, 51 do addCityCell(x, y, marchChance) end
    end

    local fallasChance = WanderingHordes.GetNumber("MigrationFallasLakeChance")
    for x = 28, 29 do
        for y = 32, 33 do addCityCell(x, y, fallasChance) end
    end

    local brandenChance = WanderingHordes.GetNumber("MigrationBrandenburgChance")
    for x = 6, 9 do
        for y = 22, 25 do addCityCell(x, y, brandenChance) end
    end

    local ekronChance = WanderingHordes.GetNumber("MigrationEkronChance")
    for x = 1, 3 do
        for y = 37, 38 do addCityCell(x, y, ekronChance) end
    end

    local irvingtonChance = WanderingHordes.GetNumber("MigrationIrvingtonChance")
    for x = 7, 12 do
        for y = 54, 58 do addCityCell(x, y, irvingtonChance) end
    end

    return grid, currentHwy, currentForest
end

-- Шаг диффузии волны по всей сетке 65x65
local function runDiffusionStep(grid, currentHwy, currentForest)
    for x = 0, 64 do
        for y = 0, 64 do
            local currentVal = grid[x][y]
            local maxPassValue = 0

            for _, dir in ipairs(neighbors) do
                local nx, ny = x + dir[1], y + dir[2]
                if nx >= 0 and nx <= 64 and ny >= 0 and ny <= 64 then
                    local neighborVal = grid[nx][ny]
                    if neighborVal > currentVal then
                        local isHwy = WanderingHordes.IsHighwayCell(x, y)
                        local passability = isHwy and currentHwy or currentForest
                        local val = neighborVal * passability
                        if val > maxPassValue then
                            maxPassValue = val
                        end
                    end
                end
            end

            if maxPassValue > currentVal then
                grid[x][y] = math.min(100.0, maxPassValue)
            end
        end
    end
end

function WanderingHordes.UpdateMigrationMap(forceInstant)
    if WanderingHordesPresetStatus ~= "work" then return end

    local daysPassed = 0
    pcall(function()
        local Data = ModData.getOrCreate("WanderingHordes1")
        local currentHours = getGameTime():getWorldAgeHours()
        local elapsedHours = math.max(0, currentHours - 24)
        daysPassed = math.floor(elapsedHours / 24)
    end)

    if not forceInstant and isMigrationMapBuilt and lastKnownDay ~= nil and lastKnownDay >= daysPassed then
        return
    end

    -- 1. Мгновенная пиковая загрузка (при старте сервера или входе в мир)
    if forceInstant or not isMigrationMapBuilt then
        isAsyncCalculating = false
        lastKnownDay = daysPassed
        isMigrationMapBuilt = true

        local grid, currentHwy, currentForest = prepareMigrationGrid(daysPassed)
        for iter = 1, 100 do
            runDiffusionStep(grid, currentHwy, currentForest)
        end

        cachedMigrationMap = grid
        WanderingHordes.Log("Migration map generated INSTANTLY for day " .. tostring(daysPassed) .. " (100 iterations).")
        return
    end

    -- 2. Запуск фонового плавного расчета при смене суток
    if isAsyncCalculating then return end

    lastKnownDay = daysPassed
    asyncDaysPassed = daysPassed
    asyncCurrentIter = 0
    asyncTickCounter = 0
    workingMigrationMap, asyncCurrentHwy, asyncCurrentForest = prepareMigrationGrid(daysPassed)
    isAsyncCalculating = true
    WanderingHordes.Log("Started smooth background migration map calculation for day " .. tostring(daysPassed) .. "...")
end

-- Функция пошаговой фоновой обработки на тиках
function WanderingHordes.StepAsyncMigrationUpdate()
    if not isAsyncCalculating or not workingMigrationMap then return end

    asyncTickCounter = asyncTickCounter + 1
    -- Проводим 1 итерацию каждые 5 тиков (100 итераций займут ~15 секунд)
    if asyncTickCounter >= 5 then
        asyncTickCounter = 0
        asyncCurrentIter = asyncCurrentIter + 1
        
        runDiffusionStep(workingMigrationMap, asyncCurrentHwy, asyncCurrentForest)

        if asyncCurrentIter >= asyncMaxIters then
            cachedMigrationMap = workingMigrationMap
            workingMigrationMap = nil
            isAsyncCalculating = false
            isMigrationMapBuilt = true
            WanderingHordes.Log("Smooth migration map calculation COMPLETED for day " .. tostring(asyncDaysPassed) .. ".")
        end
    end
end

function WanderingHordes.GetCellMigrationChance(cx, cy)
    if not isMigrationMapBuilt then
        WanderingHordes.UpdateMigrationMap(true)
    end

    local baseChance = WanderingHordes.GetNumber("MigrationMinSpawnChance")
    local chunkVal = 0

    if cx >= 0 and cx <= 64 and cy >= 0 and cy <= 64 then
        chunkVal = (cachedMigrationMap[cx] and cachedMigrationMap[cx][cy]) or 0
    end

    chunkVal = math.min(100.0, chunkVal)
    return math.min(100.0, chunkVal + baseChance)
end

--[[ 
================================================================================
СТРУКТУРА КОДА И ПОРЯДОК АКТИВАЦИИ ФУНКЦИЙ (WH_Core.lua)
================================================================================

1. СТРУКТУРА КОДА:
   - Таблица настроек по умолчанию ( WanderingHordes.Defaults ).
   - Таблица ячеек шоссе Knox Country ( WanderingHordes.HighwayCells ) и генератор дорог addHwy.
   - Читатели параметров Песочницы SandboxVars ( Get, GetNumber, GetBool ).
   - Расчет матрицы карты миграции 65x65 ( UpdateMigrationMap ).
   - Публичное API получения шансов спавна в чанке ( GetCellMigrationChance ).

2. ПОРЯДОК ВЫЗОВА И ИСПОЛЬЗОВАНИЯ ФУНКЦИЙ:
   [Загрузка Lua-файлов]
     └─> Инициализация таблицы WanderingHordes.Defaults
     └─> Вызовы addHwy() для построения дорожной сетки

   [Запросы конфигурации во время игры]
     └─> WanderingHordes.GetBool() / GetNumber() -> readSandboxValue()

   [Запрос данных о шансе спавна в чанке]
     └─> WanderingHordes.GetCellMigrationChance(cx, cy)
           ├─> Если карта не собрана -> WanderingHordes.UpdateMigrationMap(true)
           │     ├─> Заполнение точек городов addCityCell()
           │     └─> 100 итераций волновой диффузии по ячейкам
           └─> Возврат итогового значения = min(100, BaseChance + CellValue)
================================================================================
]]