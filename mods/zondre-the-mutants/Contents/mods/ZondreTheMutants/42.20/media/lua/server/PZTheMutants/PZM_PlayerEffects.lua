--[[
    PZM_PlayerEffects.lua
    Author: SiaCatty

    Generic server-authoritative persistent player-effect framework.
]]

if isClient() then
    return
end

require "PZTheMutants/PZM_Logger"

PZTheMutants.PlayerEffects = PZTheMutants.PlayerEffects or {}

local PlayerEffects = PZTheMutants.PlayerEffects
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "PlayerEffects"

-- Persistent effect state lives in server-owned Global ModData.
local GLOBAL_MOD_DATA_KEY = "PZTheMutants_PlayerEffects"
local GLOBAL_DATA_VERSION = 2
local GLOBAL_PLAYERS_KEY = "players"
local RESTORE_SCAN_INTERVAL_TICKS = 180

PlayerEffects.started = PlayerEffects.started or false
PlayerEffects.clockTicks = tonumber(PlayerEffects.clockTicks) or 0
PlayerEffects.nextCheckTicks = tonumber(PlayerEffects.nextCheckTicks) or math.huge
PlayerEffects.nextRestoreScanTicks = tonumber(PlayerEffects.nextRestoreScanTicks) or 0
PlayerEffects.definitions = PlayerEffects.definitions or {}
PlayerEffects.active = PlayerEffects.active or {}

local Definitions = PlayerEffects.definitions
local Active = PlayerEffects.active

---@param player IsoPlayer
---@return string|nil
local function PZM_getPlayerKey(player)
    if player == nil then
        return nil
    end

    -- SurvivorDesc.id is serialized with the character
    local descriptor = player:getDescriptor()
    local descriptorId = descriptor and descriptor:getID() or nil

    if descriptorId == nil then
        return nil
    end

    -- Multiplayer account name keeps character IDs from different accounts
    -- distinct while remaining independent from Steam availability.
    if isServer() then
        local username = player:getUsername()

        if username ~= nil and username ~= "" then
            return string.format(
                "mp:%s:char:%s",
                tostring(username),
                tostring(descriptorId)
            )
        end
    end

    -- Singleplayer/split-screen characters use the local player slot + the serialized character ID.
    local playerNum = player:getPlayerNum()

    if playerNum ~= nil and playerNum >= 0 then
        return string.format(
            "sp:%s:char:%s",
            tostring(playerNum),
            tostring(descriptorId)
        )
    end

    -- Defensive fallback for unusual initialization timing.
    local username = player:getUsername()

    if username ~= nil and username ~= "" then
        return string.format(
            "user:%s:char:%s",
            tostring(username),
            tostring(descriptorId)
        )
    end

    return nil
end

---@param create boolean
---@return table|nil
local function PZM_getGlobalRoot(create)
    local root

    if create then
        root = ModData.getOrCreate(GLOBAL_MOD_DATA_KEY)
    else
        root = ModData.get(GLOBAL_MOD_DATA_KEY)
    end

    if type(root) ~= "table" then
        return nil
    end

    if create then
        root.version = GLOBAL_DATA_VERSION

        if type(root[GLOBAL_PLAYERS_KEY]) ~= "table" then
            root[GLOBAL_PLAYERS_KEY] = {}
        end
    end

    return root
end

---@param player IsoPlayer
---@param create boolean
---@return table|nil
local function PZM_getPersistentStore(player, create)
    local playerKey = PZM_getPlayerKey(player)

    if playerKey == nil then
        return nil
    end

    local root = PZM_getGlobalRoot(create)

    if root == nil then
        return nil
    end

    local players = root[GLOBAL_PLAYERS_KEY]

    if type(players) ~= "table" then
        if not create then
            return nil
        end

        players = {}
        root[GLOBAL_PLAYERS_KEY] = players
    end

    local effects = players[playerKey]

    if type(effects) ~= "table" then
        if not create then
            return nil
        end

        effects = {}
        players[playerKey] = effects
    end

    return effects
end

---@param player IsoPlayer
local function PZM_prunePersistentStore(player)
    local playerKey = PZM_getPlayerKey(player)
    local root = PZM_getGlobalRoot(false)

    if playerKey == nil or root == nil then
        return
    end

    local players = root[GLOBAL_PLAYERS_KEY]

    if type(players) ~= "table" then
        return
    end

    local effects = players[playerKey]

    if type(effects) == "table" and table.isempty(effects) then
        players[playerKey] = nil
    end
end

---@param player IsoPlayer
---@return boolean
local function PZM_isUsablePlayer(player)
    return player ~= nil
        and instanceof(player, "IsoPlayer")
        and not player:isDead()
end

---@param callback function
---@param ... unknown
---@return boolean
---@return unknown
---@return unknown
local function PZM_call(callback, ...)
    if callback == nil then
        return true, true, nil
    end

    return pcall(callback, ...)
end

local function PZM_recalculateNextCheck()
    local nextCheck = math.huge

    for _, effects in pairs(Active) do
        for _, runtime in pairs(effects) do
            if runtime.nextCheckTicks < nextCheck then
                nextCheck = runtime.nextCheckTicks
            end
        end
    end

    PlayerEffects.nextCheckTicks = nextCheck
end

---@param player IsoPlayer
---@param effectId string
---@param state table
---@param definition table
local function PZM_trackPersistedEffect(
    player,
    effectId,
    state,
    definition
)
    local effects = Active[player]

    if effects == nil then
        effects = {}
        Active[player] = effects
    end

    local runtime = effects[effectId]

    if runtime == nil then
        runtime = {
            state = state,
            nextCheckTicks =
                PlayerEffects.clockTicks + definition.intervalTicks,
        }
        effects[effectId] = runtime

        if definition.onRestore then
            local succeeded, errorMessage = PZM_call(
                definition.onRestore,
                player,
                state
            )

            if not succeeded then
                Logger.error(
                    LOG_SOURCE,
                    "onRestore failed: effectId=%s player=%s error=%s",
                    tostring(effectId),
                    tostring(player:getUsername()),
                    tostring(errorMessage)
                )
            end
        end

        Logger.debug(
            LOG_SOURCE,
            "Restored effect: effectId=%s player=%s",
            tostring(effectId),
            tostring(player:getUsername())
        )
        return
    end

    -- Keep runtime and persistent storage on the same state table if a restore scan discovers an already-tracked effect after reload/rebinding.
    if type(runtime.state) ~= "table" then
        runtime.state = state
    end
end

local function PZM_forEachCurrentPlayer(callback)
    if isServer() then
        local players = getOnlinePlayers()

        for index = 0, players:size() - 1 do
            callback(players:get(index))
        end
        return
    end

    for index = 0, getNumActivePlayers() - 1 do
        callback(getSpecificPlayer(index))
    end
end

local function PZM_restorePersistedEffects()
    local currentPlayers = {}

    PZM_forEachCurrentPlayer(function(player)
        if not PZM_isUsablePlayer(player) then
            return
        end

        currentPlayers[player] = true

        local store = PZM_getPersistentStore(player, false)

        if store == nil then
            return
        end

        for effectId, state in pairs(store) do
            local definition = Definitions[effectId]

            if definition ~= nil and type(state) == "table" then
                PZM_trackPersistedEffect(
                    player,
                    effectId,
                    state,
                    definition
                )
            end
        end
    end)

    for player in pairs(Active) do
        if currentPlayers[player] ~= true then
            Active[player] = nil
        end
    end

    PZM_recalculateNextCheck()
end

---@param effectId string
---@param definition table
---@return boolean
---@return string|nil
function PlayerEffects.register(effectId, definition)
    if type(effectId) ~= "string"
        or effectId == ""
        or type(definition) ~= "table"
        or type(definition.intervalTicks) ~= "number"
        or definition.intervalTicks <= 0 then
        return false, "invalid-definition"
    end

    if definition.condition ~= nil
        and type(definition.condition) ~= "function" then
        return false, "invalid-condition"
    end

    if definition.effect ~= nil
        and type(definition.effect) ~= "function" then
        return false, "invalid-effect"
    end

    if definition.onApply ~= nil
        and type(definition.onApply) ~= "function" then
        return false, "invalid-on-apply"
    end

    if definition.onRemove ~= nil
        and type(definition.onRemove) ~= "function" then
        return false, "invalid-on-remove"
    end

    if definition.onRestore ~= nil
        and type(definition.onRestore) ~= "function" then
        return false, "invalid-on-restore"
    end

    Definitions[effectId] = definition
    return true, nil
end

---@param player IsoPlayer
---@param effectId string
---@return table|nil
function PlayerEffects.getState(player, effectId)
    local effects = Active[player]
    local runtime = effects and effects[effectId] or nil

    if runtime ~= nil and type(runtime.state) == "table" then
        return runtime.state
    end

    local store = PZM_getPersistentStore(player, false)
    local state = store and store[effectId] or nil

    if type(state) == "table" then
        return state
    end

    return nil
end

---@param player IsoPlayer
---@param effectId string
---@return boolean
function PlayerEffects.has(player, effectId)
    return type(PlayerEffects.getState(player, effectId)) == "table"
end

---@param player IsoPlayer
---@param effectId string
---@param reason string|nil
---@return boolean
function PlayerEffects.remove(player, effectId, reason)
    local state = PlayerEffects.getState(player, effectId)

    if type(state) ~= "table" then
        return false
    end

    local definition = Definitions[effectId]
    local store = PZM_getPersistentStore(player, false)

    if store ~= nil then
        store[effectId] = nil
        PZM_prunePersistentStore(player)
    end

    local effects = Active[player]

    if effects ~= nil then
        effects[effectId] = nil

        if table.isempty(effects) then
            Active[player] = nil
        end
    end

    if definition and definition.onRemove then
        local succeeded, errorMessage = PZM_call(
            definition.onRemove,
            player,
            state,
            reason or "removed"
        )

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "onRemove failed: effectId=%s error=%s",
                tostring(effectId),
                tostring(errorMessage)
            )
        end
    end

    Logger.debug(
        LOG_SOURCE,
        "Removed effect: effectId=%s player=%s reason=%s",
        tostring(effectId),
        tostring(player:getUsername()),
        tostring(reason or "removed")
    )

    PZM_recalculateNextCheck()
    return true
end

---@param player IsoPlayer
---@param effectId string
---@return boolean
---@return string|nil
function PlayerEffects.apply(player, effectId)
    if not PZM_isUsablePlayer(player) then
        return false, "invalid-player"
    end

    local definition = Definitions[effectId]

    if definition == nil then
        return false, "definition-not-found"
    end

    local store = PZM_getPersistentStore(player, true)
    local state = store[effectId]
    local refreshed = type(state) == "table"

    if not refreshed then
        state = {}
        store[effectId] = state
    end

    local effects = Active[player]

    if effects == nil then
        effects = {}
        Active[player] = effects
    end

    local runtime = effects[effectId]

    if runtime == nil then
        runtime = {
            state = state,
            nextCheckTicks =
                PlayerEffects.clockTicks + definition.intervalTicks,
        }
        effects[effectId] = runtime
    else
        runtime.state = state
    end

    if definition.onApply then
        local succeeded, errorMessage = PZM_call(
            definition.onApply,
            player,
            state,
            refreshed
        )

        if not succeeded then
            PlayerEffects.remove(player, effectId, "on-apply-error")
            return false, tostring(errorMessage)
        end
    end

    -- Apply checks the custom condition once immediately.
    -- The periodic custom effect itself starts only when intervalTicks has elapsed.
    if definition.condition then
        local succeeded, conditionPassed, conditionReason = PZM_call(
            definition.condition,
            player,
            state
        )

        if not succeeded or conditionPassed ~= true then
            PlayerEffects.remove(
                player,
                effectId,
                succeeded
                    and (conditionReason or "condition-failed")
                    or "condition-error"
            )
            return false, tostring(conditionReason or "condition-failed")
        end
    end

    if runtime.nextCheckTicks < PlayerEffects.nextCheckTicks then
        PlayerEffects.nextCheckTicks = runtime.nextCheckTicks
    end

    Logger.debug(
        LOG_SOURCE,
        "%s effect: effectId=%s player=%s",
        refreshed and "Refreshed" or "Applied",
        tostring(effectId),
        tostring(player:getUsername())
    )

    return true, nil
end

---@param player IsoPlayer
---@param effectId string
---@param runtime table
local function PZM_processEffect(player, effectId, runtime)
    local definition = Definitions[effectId]
    local state = runtime and runtime.state or nil

    if definition == nil or type(state) ~= "table" then
        local effects = Active[player]

        if effects then
            effects[effectId] = nil
        end
        return
    end

    if definition.condition then
        local succeeded, conditionPassed, conditionReason = PZM_call(
            definition.condition,
            player,
            state
        )

        if not succeeded or conditionPassed ~= true then
            PlayerEffects.remove(
                player,
                effectId,
                succeeded
                    and (conditionReason or "condition-failed")
                    or "condition-error"
            )
            return
        end
    end

    if definition.effect then
        local succeeded, errorMessage = PZM_call(
            definition.effect,
            player,
            state
        )

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "Effect callback failed: effectId=%s player=%s error=%s",
                tostring(effectId),
                tostring(player:getUsername()),
                tostring(errorMessage)
            )
            PlayerEffects.remove(player, effectId, "effect-error")
            return
        end
    end

    -- A lag spike or fast-forward never emits several catch-up pulses in the same frame.
    -- The next interval begins from the current simulation time.
    runtime.nextCheckTicks =
        PlayerEffects.clockTicks + definition.intervalTicks
end

local function PZM_processDueEffects()
    for player, effects in pairs(Active) do
        if not PZM_isUsablePlayer(player) then
            Active[player] = nil
        else
            local due = {}

            for effectId, runtime in pairs(effects) do
                if runtime.nextCheckTicks <= PlayerEffects.clockTicks then
                    due[#due + 1] = effectId
                end
            end

            for _, effectId in ipairs(due) do
                local runtime = effects[effectId]

                if runtime then
                    PZM_processEffect(
                        player,
                        effectId,
                        runtime
                    )
                end
            end

            if table.isempty(effects) then
                Active[player] = nil
            end
        end
    end
    PZM_recalculateNextCheck()
end

local function PZM_onTick()
    local gameTime = getGameTime()

    if gameTime == nil then
        return
    end

    PlayerEffects.clockTicks = PlayerEffects.clockTicks
        + gameTime:getTimeDelta() * 60

    local restoreDue = PlayerEffects.clockTicks >= PlayerEffects.nextRestoreScanTicks
    local effectDue = PlayerEffects.clockTicks >= PlayerEffects.nextCheckTicks

    if not restoreDue and not effectDue then
        return
    end

    if restoreDue then
        PZM_restorePersistedEffects()
        PlayerEffects.nextRestoreScanTicks = PlayerEffects.clockTicks + RESTORE_SCAN_INTERVAL_TICKS
    end

    if PlayerEffects.clockTicks >= PlayerEffects.nextCheckTicks then
        PZM_processDueEffects()
    end
end

---@return boolean
---@return string|nil
function PlayerEffects.start()
    if isClient() then
        return false, "client-environment"
    end

    if PlayerEffects.started then
        return true, nil
    end

    -- Ensure the server-owned persistent store exists before gameplay begins.
    PZM_getGlobalRoot(true)

    Events.OnTick.Add(PZM_onTick)

    PlayerEffects.started = true
    PlayerEffects.nextRestoreScanTicks = 0

    Logger.debug(LOG_SOURCE, "Started player-effect scheduler")
    return true, nil
end
