-- Wandering Hordes B42
-- Client-side UI & context menu logic

require "WH_Config"

WanderingHordes = WanderingHordes or {}
local commandModule = WanderingHordes.CommandModule or "WanderingHordes"

local function onCheckZombiePassability(_, player)
    if not player then return end

    local cellX = math.floor(player:getX() / 256)
    local cellY = math.floor(player:getY() / 256)

    if isClient and isClient() then
        sendClientCommand(player, commandModule, "RequestPassability", { cellX = cellX, cellY = cellY })
    else
        local chance = WanderingHordes.GetCellMigrationChance(cellX, cellY)
        local currentHourOfDay = getGameTime():getHour()
        local hourKey = "Hour" .. tostring(currentHourOfDay) .. "spawnrate"
        local hourPercent = WanderingHordes.GetNumber(hourKey)
        
        if hourPercent == 0 and WanderingHordes.Get(hourKey) == nil then
            hourPercent = 100
        end

        chance = math.min(100.0, chance * (hourPercent / 100.0))
        player:Say(string.format("Zombie spawn chance is %.2f%%", chance))
    end
end

local function onServerCommand(module, command, args)
    if WanderingHordesPresetStatus ~= "work" then return end
    
    local targetModule = WanderingHordes.CommandModule or "WanderingHordes"
    if (module == targetModule or module == "WanderingHordes") and command == "ReceivePassability" then
        local player = getSpecificPlayer(0)
        if player and args and args.chance then
            player:Say(string.format("Zombie spawn chance is %.2f%%", args.chance))
        end
    end
end

local function onFillWorldContextMenu(playerIndex, context, worldobjects, test)
    if WanderingHordesPresetStatus ~= "work" or test then return end

    if not WanderingHordes.GetBool("TurnPassabilityCheck") then 
        return 
    end

    local player = getSpecificPlayer(playerIndex)
    if not player or player:isDead() then return end

    context:addOption("Check zombies passability", nil, onCheckZombiePassability, player)
end

local function PresetStatus()
    if WanderingHordesPresetStatus ~= "work" then
        WHErrorNoPreset()
    end
end

Events.OnServerCommand.Add(onServerCommand)
Events.OnFillWorldObjectContextMenu.Add(onFillWorldContextMenu)
Events.OnGameStart.Add(PresetStatus)

--[[ 
================================================================================
СТРУКТУРА КОДА И ПОРЯДОК АКТИВАЦИИ ФУНКЦИЙ (WH_Client.lua)
================================================================================

1. СТРУКТУРА КОДА:
   - Контекстное меню ПКМ ( onFillWorldContextMenu ).
   - Вычисление/запрос шанса спавна ( onCheckZombiePassability ).
   - Прием сетевого ответа от сервера ( onServerCommand ).
   - Проверка наличия пресета конфигурации ( PresetStatus ).

2. ПОРЯДОК АКТИВАЦИИ И ВЫЗОВА ФУНКЦИЙ:
   [Запуск игры]
     └─> Events.OnGameStart -> PresetStatus() (Проверка рабочей среды)

   [Клик ПКМ по миру]
     └─> Events.OnFillWorldObjectContextMenu -> onFillWorldContextMenu()
           └─> Игрок нажимает пункт "Check zombies passability"
                 └─> onCheckZombiePassability()
                       ├─> [Соло-игра] Расчет на месте через WanderingHordes.GetCellMigrationChance() -> player:Say()
                       └─> [Мультиплеер] sendClientCommand("RequestPassability")
                             └─> Сервер обрабатывает запрос
                             └─> Events.OnServerCommand -> onServerCommand() -> player:Say()
================================================================================
]]