--[[
    PZM_Puker_Effects.lua
    Author: SiaCatty

    Server-authoritative persistent player effects caused by the Puker.
]]

require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_PlayerEffects"
require "PZTheMutants/PZM_Network"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Shared"

PZTheMutants.PukerEffects = PZTheMutants.PukerEffects or {}

local PukerEffects = PZTheMutants.PukerEffects
local PlayerEffects = PZTheMutants.PlayerEffects
local Network = PZTheMutants.Network
local PukerShared = PZTheMutants.PukerShared
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "PukerEffects"

PukerEffects.Config = {
    PULSE_INTERVAL_TICKS = 180,

    BODY_DIRT_APPLY_LEVEL_MIN = 0.55,
    BODY_DIRT_APPLY_LEVEL_MAX = 0.75,
    CLOTHING_DIRT_APPLY_LEVEL_MIN = 0.55,
    CLOTHING_DIRT_APPLY_LEVEL_MAX = 0.75,

    -- Puked is removed after body dirt falls to 30% of
    -- the level measured immediately after the latest puke hit.
    BODY_DIRT_WASH_REMAIN_RATIO = 0.30,

    MAX_DURATION_HOURS = 3,

    STAGES = {
        {
            level = 4,
            minRemainingHours = 2.25,
            radius = 150,
            volume = 150,
        },
        {
            level = 3,
            minRemainingHours = 1.5,
            radius = 115,
            volume = 115,
        },
        {
            level = 2,
            minRemainingHours = 0.75,
            radius = 80,
            volume = 80,
        },
        {
            level = 1,
            minRemainingHours = 0,
            radius = 50,
            volume = 50,
        },
    },
}

---@param value number
---@return number
local function PZM_clamp01(value)
    if value < 0 then
        return 0
    end

    if value > 1 then
        return 1
    end

    return value
end

---@param state table
---@return number
local function PZM_getRemainingHours(state)
    local expiresAt =
        tonumber(state.expiresAtWorldAgeHours)

    if expiresAt == nil then
        return 0
    end

    local gameTime = getGameTime()

    if gameTime == nil then
        return 0
    end

    return math.max(
        0,
        expiresAt - gameTime:getWorldAgeHours()
    )
end

---@param remainingHours number
---@return table|nil
local function PZM_getStage(remainingHours)
    for _, stage in ipairs(PukerEffects.Config.STAGES) do
        if remainingHours > stage.minRemainingHours then
            return stage
        end
    end

    return nil
end

---@param player IsoPlayer
---@param state PZMPlayerEffectPersistentState
---@param stage table|nil
---@param force boolean|nil
local function PZM_syncPukedStage(player, state, stage, force)
    local level = stage and tonumber(stage.level) or nil
    local previousLevel = tonumber(state.stage)

    if level == nil then
        state.stage = nil

        if force or previousLevel ~= nil then
            Network.sendPlayerEffectStop(
                player,
                PukerShared.EffectId.PUKED
            )
        end
        return
    end

    state.stage = level

    if force or previousLevel ~= level then
        Network.sendPlayerEffectState(
            player,
            PukerShared.EffectId.PUKED,
            level
        )
    end
end

---@param player IsoPlayer
local function PZM_refreshLocalPukedMoodle(player)
    -- MP presentation is updated through the normal server -> client packet.
    -- This direct refresh is only needed in singleplayer.
    if isServer() then
        return
    end

    local pukerMoodle = PZTheMutants.PukerMoodle

    if pukerMoodle == nil
        or type(pukerMoodle.refreshPlayer) ~= "function" then
        return
    end

    pukerMoodle.refreshPlayer(player)
end

---@param player IsoPlayer
---@return number
local function PZM_getAverageBodyDirt(player)
    local visual = player:getHumanVisual()

    if visual == nil then
        return 0
    end

    local partCount = BloodBodyPartType.MAX:index()

    if partCount <= 0 then
        return 0
    end

    local total = 0

    for index = 0, partCount - 1 do
        local part = BloodBodyPartType.FromIndex(index)

        total = total + visual:getDirt(part)
    end

    return total / partCount
end

---@param minimum number
---@param maximum number
---@return number
local function PZM_randomDirtAddition(minimum, maximum)
    local minLevel = PZM_clamp01(minimum)
    local maxLevel = PZM_clamp01(maximum)

    if maxLevel < minLevel then
        minLevel, maxLevel = maxLevel, minLevel
    end

    if minLevel == maxLevel then
        return minLevel
    end

    return ZombRandFloat(minLevel, maxLevel)
end

---@param player IsoPlayer
local function PZM_applyBodyDirt(player)
    local visual = player:getHumanVisual()

    if visual == nil then
        return
    end

    for index = 0, BloodBodyPartType.MAX:index() - 1 do
        local part = BloodBodyPartType.FromIndex(index)
        local currentDirt = visual:getDirt(part)
        local addedDirt = PZM_randomDirtAddition(
            PukerEffects.Config.BODY_DIRT_APPLY_LEVEL_MIN,
            PukerEffects.Config.BODY_DIRT_APPLY_LEVEL_MAX
        )

        visual:setDirt(
            part,
            PZM_clamp01(currentDirt + addedDirt)
        )
    end
end

---@param player IsoPlayer
local function PZM_applyClothingDirt(player)
    local wornItems = player:getWornItems()

    if wornItems == nil then
        return
    end

    for index = 0, wornItems:size() - 1 do
        local wornItem = wornItems:get(index)
        local item = wornItem and wornItem:getItem() or nil

        if item ~= nil and instanceof(item, "Clothing") then
            local bloodClothingTypes =
                item:getBloodClothingType()
            local coveredParts = bloodClothingTypes
                and BloodClothingType.getCoveredParts(
                    bloodClothingTypes
                )
                or nil

            if coveredParts ~= nil then
                for partIndex = 0, coveredParts:size() - 1 do
                    local part = coveredParts:get(partIndex)
                    local currentDirt = item:getDirt(part)
                    local addedDirt = PZM_randomDirtAddition(
                        PukerEffects.Config
                            .CLOTHING_DIRT_APPLY_LEVEL_MIN,
                        PukerEffects.Config
                            .CLOTHING_DIRT_APPLY_LEVEL_MAX
                    )

                    item:setDirt(
                        part,
                        PZM_clamp01(currentDirt + addedDirt)
                    )
                end

                BloodClothingType.calcTotalDirtLevel(item)
            end
        end
    end
end

---@param player IsoPlayer
local function PZM_syncPukedVisuals(player)
    if isServer() then
        -- Sync worn clothing visuals / dirt fields to clients.
        syncVisuals(player)
        syncClothingFields(player)

        -- Sync body HumanVisual dirt to clients.
        sendHumanVisual(player)
        return
    end

    -- Singleplayer: dirt values changed locally, so force the
    -- character model textures to rebuild on the next frame.
    player:resetModelNextFrame()
end

---@param player IsoPlayer
---@param state PZMPlayerEffectPersistentState
---@param refreshed boolean
local function PZM_onPukedApply(player, state, refreshed)
    local gameTime = getGameTime()

    if gameTime ~= nil then
        state.expiresAtWorldAgeHours =
            gameTime:getWorldAgeHours()
                + PukerEffects.Config.MAX_DURATION_HOURS
    end

    PZM_applyBodyDirt(player)

    local bodyDirt = PZM_getAverageBodyDirt(player)

    state.washThreshold =
        bodyDirt
            * PukerEffects.Config.BODY_DIRT_WASH_REMAIN_RATIO

    -- Clear obsolete wash-state fields from older versions.
    state.bodyDirtBaseline = nil
    state.bodyDirtAfterPuke = nil

    PZM_applyClothingDirt(player)
    PZM_syncPukedVisuals(player)

    local stage = PZM_getStage(PZM_getRemainingHours(state))
    PZM_syncPukedStage(player, state, stage, not refreshed)
    PZM_refreshLocalPukedMoodle(player)

    Logger.debug(
        LOG_SOURCE,
        "%s Puked effect: player=%s bodyDirt=%.3f washThreshold=%.3f remainingHours=%.2f",
        refreshed and "Refreshed" or "Applied",
        tostring(player:getUsername()),
        bodyDirt,
        state.washThreshold,
        PZM_getRemainingHours(state)
    )
end

---@param player IsoPlayer
---@param state PZMPlayerEffectPersistentState
local function PZM_onPukedRestore(player, state)
    if tonumber(state.washThreshold) == nil then
        local referenceDirt =
            tonumber(state.bodyDirtAfterPuke)
                or PZM_getAverageBodyDirt(player)

        state.washThreshold =
            referenceDirt
                * PukerEffects.Config.BODY_DIRT_WASH_REMAIN_RATIO
    end

    -- Clear obsolete wash-state fields from older versions.
    state.bodyDirtBaseline = nil
    state.bodyDirtAfterPuke = nil

    local stage = PZM_getStage(PZM_getRemainingHours(state))

    -- Force a presentation refresh after save/load or MP reconnect. Gameplay
    -- state remains entirely in the persisted server-side effect state.
    PZM_syncPukedStage(player, state, stage, true)
end

---@param player IsoPlayer
---@param state PZMPlayerEffectPersistentState
---@return boolean
---@return string|nil
local function PZM_pukedCondition(player, state)
    local remainingHours = PZM_getRemainingHours(state)

    if remainingHours <= 0 then
        return false, "duration-expired"
    end

    local averageDirt = PZM_getAverageBodyDirt(player)
    local washThreshold = tonumber(state.washThreshold)

    if washThreshold == nil then
        washThreshold =
            averageDirt
                * PukerEffects.Config.BODY_DIRT_WASH_REMAIN_RATIO

        state.washThreshold = washThreshold
    end

    if averageDirt <= washThreshold then
        return false, "body-cleaned"
    end

    return true, nil
end

---@param player IsoPlayer
---@param state PZMPlayerEffectPersistentState
local function PZM_pukedPulse(player, state)
    local remainingHours = PZM_getRemainingHours(state)
    local stage = PZM_getStage(remainingHours)

    -- This runs on the registered 180-tick PlayerEffects interval,
    -- after the condition check has passed.
    Logger.debug(
        LOG_SOURCE,
        "Puked dirt check: player=%s average=%.4f threshold=%.4f remainingHours=%.2f",
        tostring(player:getUsername()),
        PZM_getAverageBodyDirt(player),
        tonumber(state.washThreshold) or -1,
        remainingHours
    )

    if stage == nil then
        return
    end

    PZM_syncPukedStage(player, state, stage, false)

    local square = player:getCurrentSquare()

    if square == nil then
        return
    end

    local worldSoundManager = getWorldSoundManager()

    if worldSoundManager == nil then
        return
    end

    worldSoundManager:addSound(
        player,
        square:getX(),
        square:getY(),
        square:getZ(),
        stage.radius,
        stage.volume
    )

    Logger.trace(
        LOG_SOURCE,
        "Puked attraction pulse: player=%s stage=%s square=(%s,%s,%s) radius=%s volume=%s remainingHours=%.2f",
        tostring(player:getUsername()),
        tostring(stage.level),
        tostring(square:getX()),
        tostring(square:getY()),
        tostring(square:getZ()),
        tostring(stage.radius),
        tostring(stage.volume),
        remainingHours
    )
end

---@param player IsoPlayer
---@param state PZMPlayerEffectPersistentState
---@param reason string
local function PZM_onPukedRemove(player, state, reason)
    PZM_syncPukedStage(player, state, nil, true)
    PZM_refreshLocalPukedMoodle(player)

    Logger.debug(
        LOG_SOURCE,
        "Removed Puked effect: player=%s reason=%s bodyDirt=%.3f remainingHours=%.2f",
        tostring(player:getUsername()),
        tostring(reason),
        PZM_getAverageBodyDirt(player),
        PZM_getRemainingHours(state)
    )
end

PukerEffects.Definition = {
    intervalTicks = PukerEffects.Config.PULSE_INTERVAL_TICKS,
    condition = PZM_pukedCondition,
    effect = PZM_pukedPulse,
    onApply = PZM_onPukedApply,
    onRemove = PZM_onPukedRemove,
    onRestore = PZM_onPukedRestore,
}

---@return boolean
---@return string|nil
function PukerEffects.register()
    return PlayerEffects.register(
        PukerShared.EffectId.PUKED,
        PukerEffects.Definition
    )
end

---@param player IsoPlayer
---@return boolean
---@return string|nil
function PukerEffects.applyPuked(player)
    return PlayerEffects.apply(player, PukerShared.EffectId.PUKED)
end

---@param player IsoPlayer
---@return number
function PukerEffects.getAverageBodyDirt(player)
    if player == nil then
        return 0
    end

    return PZM_getAverageBodyDirt(player)
end
