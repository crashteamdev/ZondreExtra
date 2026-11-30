--[[
    PZM_Puker_Moodle.lua
    Author: SiaCatty

    Optional client-side MoodleFramework presentation for the Puked effect.
]]

require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Shared"

PZTheMutants.PukerMoodle = PZTheMutants.PukerMoodle or {}

local PukerMoodle = PZTheMutants.PukerMoodle
local ClientNetwork = PZTheMutants.ClientNetwork
local PukerShared = PZTheMutants.PukerShared
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "PukerMoodle"
local LISTENER_NAME = "PukerMoodle"
local MOODLE_FRAMEWORK_MOD_ID = "MoodleFramework"
local MOODLE_NAME = "PZTheMutants_Puked"
local BAD = 2
local NEUTRAL_VALUE = 0.50
local RECONCILE_INTERVAL_TICKS = 180

local STAGE_VALUES = {
    [1] = 0.35,
    [2] = 0.25,
    [3] = 0.15,
    [4] = 0.05,
}

PukerMoodle.started = PukerMoodle.started or false
PukerMoodle.frameworkAvailable = PukerMoodle.frameworkAvailable or false
PukerMoodle.clockTicks = tonumber(PukerMoodle.clockTicks) or 0
PukerMoodle.nextReconcileTicks = tonumber(PukerMoodle.nextReconcileTicks) or 0
PukerMoodle.stagesByPlayerNum = PukerMoodle.stagesByPlayerNum or {}

local StagesByPlayerNum = PukerMoodle.stagesByPlayerNum

---@return boolean
local function PZM_hasFrameworkApi()
    return type(MF) == "table"
        and type(MF.createMoodle) == "function"
        and type(MF.getMoodle) == "function"
end

---@return boolean
local function PZM_isFrameworkActivated()
    if PZM_hasFrameworkApi() then
        return true
    end

    local succeeded, activated = pcall(function()
        local mods = getActivatedMods()

        return mods ~= nil
            and mods:contains(MOODLE_FRAMEWORK_MOD_ID)
    end)

    return succeeded and activated == true
end

---@return boolean
local function PZM_loadFramework()
    if PZM_hasFrameworkApi() then
        return true
    end

    if not PZM_isFrameworkActivated() then
        return false
    end

    local succeeded = pcall(require, "MF_ISMoodle")

    return succeeded and PZM_hasFrameworkApi()
end

---@param playerNum integer
---@return table|nil
local function PZM_getMoodle(playerNum)
    if not PukerMoodle.frameworkAvailable then
        return nil
    end

    local succeeded, moodle = pcall(function()
        return MF.getMoodle(MOODLE_NAME, playerNum)
    end)

    if not succeeded then
        return nil
    end

    return moodle
end

---@param playerNum integer
---@return table|nil
local function PZM_configureMoodle(playerNum)
    local moodle = PZM_getMoodle(playerNum)

    if moodle == nil then
        return nil
    end

    -- Use all four MoodleFramework bad levels:
    -- 4 = strongest, 1 = weakest, neutral = hidden.
    moodle:setThresholds(
        0.10,
        0.20,
        0.30,
        0.40,
        nil,
        nil,
        nil,
        nil
    )

    moodle:setTitle(BAD, 1, getText("Moodles_PZTheMutants_Puked_Title"))
    moodle:setDescription(
        BAD,
        1,
        getText("Moodles_PZTheMutants_Puked_Desc1")
    )

    moodle:setTitle(BAD, 2, getText("Moodles_PZTheMutants_Puked_Title"))
    moodle:setDescription(
        BAD,
        2,
        getText("Moodles_PZTheMutants_Puked_Desc2")
    )

    moodle:setTitle(BAD, 3, getText("Moodles_PZTheMutants_Puked_Title"))
    moodle:setDescription(
        BAD,
        3,
        getText("Moodles_PZTheMutants_Puked_Desc3")
    )

    moodle:setTitle(BAD, 4, getText("Moodles_PZTheMutants_Puked_Title"))
    moodle:setDescription(
        BAD,
        4,
        getText("Moodles_PZTheMutants_Puked_Desc4")
    )

    return moodle
end

---@param player IsoPlayer|nil
---@param stage integer|nil
local function PZM_setStage(player, stage)
    if player == nil then
        return
    end

    local playerNum = player:getPlayerNum()

    if playerNum == nil or playerNum < 0 then
        return
    end

    local normalizedStage = tonumber(stage)

    if normalizedStage == nil
        or normalizedStage < 1
        or normalizedStage > 4 then
        normalizedStage = 0
    end

    StagesByPlayerNum[playerNum] = normalizedStage

    local moodle = PZM_configureMoodle(playerNum)

    if moodle == nil then
        return
    end

    moodle:setValue(
        STAGE_VALUES[normalizedStage] or NEUTRAL_VALUE
    )
end

---@param onlineId integer
---@return IsoPlayer|nil
local function PZM_findLocalPlayerByOnlineId(onlineId)
    for playerNum = 0, getNumActivePlayers() - 1 do
        local player = getSpecificPlayer(playerNum)

        if player ~= nil and player:getOnlineID() == onlineId then
            return player
        end
    end

    return nil
end

---@param player IsoPlayer
---@return integer
local function PZM_getSingleplayerPersistedStage(player)
    local playerEffects = PZTheMutants.PlayerEffects
    local state = playerEffects
        and type(playerEffects.getState) == "function"
        and playerEffects.getState(
            player,
            PukerShared.EffectId.PUKED
        )
        or nil
    local stage = type(state) == "table"
        and tonumber(state.stage)
        or nil

    if stage == 1 or stage == 2 or stage == 3 or stage == 4 then
        return stage
    end

    return 0
end

---@param player IsoPlayer
---@return boolean
function PukerMoodle.refreshPlayer(player)
    if not PukerMoodle.started
        or not PukerMoodle.frameworkAvailable
        or player == nil then
        return false
    end

    local stage

    if isClient() then
        stage = ClientNetwork.getPlayerEffectLevel(
            player:getOnlineID(),
            PukerShared.EffectId.PUKED
        ) or 0
    else
        stage = PZM_getSingleplayerPersistedStage(player)
    end

    PZM_setStage(player, stage)
    return true
end

---@param event table
local function PZM_onPlayerEffectEvent(event)
    if type(event) ~= "table"
        or event.effectId ~= PukerShared.EffectId.PUKED then
        return
    end

    local player = PZM_findLocalPlayerByOnlineId(
        event.playerOnlineId
    )

    if player == nil then
        return
    end

    if event.type == ClientNetwork.Event.PLAYER_EFFECT_STATE then
        PZM_setStage(player, event.level)
        return
    end

    if event.type == ClientNetwork.Event.PLAYER_EFFECT_STOP then
        PZM_setStage(player, 0)
    end
end

---@param playerNum integer
---@param player IsoPlayer|nil
local function PZM_onCreatePlayer(playerNum, player)
    if player == nil then
        player = getSpecificPlayer(playerNum)
    end

    if player == nil then
        return
    end

    PZM_configureMoodle(playerNum)

    if not isClient() then
        PZM_setStage(
            player,
            PZM_getSingleplayerPersistedStage(player)
        )
        return
    end

    PZM_setStage(
        player,
        ClientNetwork.getPlayerEffectLevel(
            player:getOnlineID(),
            PukerShared.EffectId.PUKED
        ) or StagesByPlayerNum[playerNum] or 0
    )
end

local function PZM_reconcileLocalPlayers()
    for playerNum = 0, getNumActivePlayers() - 1 do
        local player = getSpecificPlayer(playerNum)

        if player ~= nil then
            if not isClient() then
                local stage = PZM_getSingleplayerPersistedStage(player)

                if StagesByPlayerNum[playerNum] ~= stage then
                    PZM_setStage(player, stage)
                elseif PZM_getMoodle(playerNum) == nil then
                    PZM_configureMoodle(playerNum)
                end
            else
                local stage = ClientNetwork.getPlayerEffectLevel(
                    player:getOnlineID(),
                    PukerShared.EffectId.PUKED
                ) or 0

                if StagesByPlayerNum[playerNum] ~= stage then
                    PZM_setStage(player, stage)
                elseif PZM_getMoodle(playerNum) == nil then
                    PZM_configureMoodle(playerNum)
                end
            end
        end
    end
end

local function PZM_onTick()
    local gameTime = getGameTime()

    if gameTime == nil then
        return
    end

    PukerMoodle.clockTicks = PukerMoodle.clockTicks + gameTime:getTimeDelta() * 60

    if PukerMoodle.clockTicks < PukerMoodle.nextReconcileTicks then
        return
    end

    PukerMoodle.nextReconcileTicks = PukerMoodle.clockTicks + RECONCILE_INTERVAL_TICKS

    PZM_reconcileLocalPlayers()
end

---@return boolean
---@return string|nil
function PukerMoodle.start()
    if isServer() then
        return false, "server-environment"
    end

    if PukerMoodle.started then
        return true, nil
    end

    if not PZM_loadFramework() then
        PukerMoodle.started = true
        PukerMoodle.frameworkAvailable = false
        Logger.debug(
            LOG_SOURCE,
            "MoodleFramework unavailable; Puked Moodle disabled"
        )
        return true, nil
    end

    local created, createError = pcall(function()
        MF.createMoodle(MOODLE_NAME)
    end)

    if not created then
        PukerMoodle.started = true
        PukerMoodle.frameworkAvailable = false
        Logger.warn(
            LOG_SOURCE,
            "MoodleFramework initialization failed; Puked Moodle disabled: error=%s",
            tostring(createError)
        )
        return true, nil
    end

    PukerMoodle.frameworkAvailable = true

    local listenerRegistered =
        ClientNetwork.addPlayerEffectListener(
            LISTENER_NAME,
            PZM_onPlayerEffectEvent
        )

    if not listenerRegistered then
        return false, "player-effect-listener-registration-failed"
    end

    local eventsRegistered, eventError = pcall(function()
        Events.OnCreatePlayer.Add(PZM_onCreatePlayer)
        Events.OnTick.Add(PZM_onTick)
    end)

    if not eventsRegistered then
        ClientNetwork.removePlayerEffectListener(LISTENER_NAME)
        return false, tostring(eventError)
    end

    PukerMoodle.started = true
    PukerMoodle.nextReconcileTicks = 0

    -- Handles hot reload / startup orders where a local player already exists.
    PZM_reconcileLocalPlayers()

    Logger.debug(LOG_SOURCE, "Puked Moodle presentation started")
    return true, nil
end
