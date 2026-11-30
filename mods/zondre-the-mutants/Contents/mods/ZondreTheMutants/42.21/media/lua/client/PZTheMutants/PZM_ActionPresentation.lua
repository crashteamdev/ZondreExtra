--[[
    PZM_ActionPresentation.lua
    Author: SiaCatty

    Generic client-side Mutant action presentation FSM.
]]

require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/PZM_Logger"

PZTheMutants.ActionPresentation = PZTheMutants.ActionPresentation or {}

local ActionPresentation = PZTheMutants.ActionPresentation
local ClientNetwork = PZTheMutants.ClientNetwork
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "ActionPresentation"
local NETWORK_LISTENER_NAME = "ActionPresentation"
local MAX_CONTROLLER_NAME_LENGTH = 96
local PRESENTATION_RETRY_INTERVAL_TICKS = 15
local PRESENTATION_MAX_RETRY_ATTEMPTS = 20

ActionPresentation.started = ActionPresentation.started or false
ActionPresentation.controllers = ActionPresentation.controllers or {}
ActionPresentation.active = ActionPresentation.active or {}
ActionPresentation.pending = ActionPresentation.pending or {}
ActionPresentation.pendingRetryTicks = ActionPresentation.pendingRetryTicks or 0

local Controllers = ActionPresentation.controllers
local ActivePresentations = ActionPresentation.active
local PendingPresentations = ActionPresentation.pending

---@class PZMClientActionPresentation
---@field key unknown
---@field onlineId integer
---@field zombie IsoZombie
---@field controller table
---@field state table
---@field normalizedProgress number
---@field elapsedTicks number
---@field customVocalHandle number|nil
---@field customVocalSound string|nil
---@field suppressVanillaVocal boolean

---@param value unknown
---@return boolean
local function PZM_isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

---@param value number
---@param minimum number
---@param maximum number
---@return number
local function PZM_clamp(value, minimum, maximum)
    return math.max(minimum, math.min(value, maximum))
end

---@param state table
---@return unknown
local function PZM_getStateKey(state)
    if state.localAuthority == true then
        return state.presentationKey
    end

    return state.onlineId
end

---@param zombie IsoZombie
---@param state table
---@return boolean ready
---@return boolean retryable
local function PZM_getPresentationReadiness(zombie, state)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return false, false end
    if zombie == nil then
        return false, false
    end

    local succeeded, ready, retryable = pcall(function()
        if zombie:isDead() then
            return false, false
        end

        if state.localAuthority ~= true
            and zombie:getOnlineID() ~= state.onlineId then
            return false, false
        end

        if zombie:getCurrentSquare() == nil then
            return false, true
        end

        return true, false
    end)

    if not succeeded then
        return false, false
    end

    return ready == true, retryable == true
end

---@param zombie IsoZombie
---@param state table
local function PZM_queuePendingPresentation(zombie, state)
    if state.localAuthority == true then
        return
    end

    local key = PZM_getStateKey(state)

    if key == nil then
        return
    end

    PendingPresentations[key] = {
        zombie = zombie,
        state = state,
        attempts = 0,
    }

    -- Retry once on the next tick first. If the square is still unavailable,
    -- later retries are throttled by PRESENTATION_RETRY_INTERVAL_TICKS.
    ActionPresentation.pendingRetryTicks = 1
end

---@param state table
local function PZM_clearPendingPresentation(state)
    local key = PZM_getStateKey(state)

    if key ~= nil then
        PendingPresentations[key] = nil
    end
end

---@param presentation PZMClientActionPresentation
---@param callbackName string
---@param ... unknown
---@return boolean
local function PZM_callController(
    presentation,
    callbackName,
    ...
)
    -- A late NPC stamp invalidates even cleanup callbacks that write AI state.
    if PZTheMutants.ZondreForeign.isClaimed(presentation.zombie) then return true end
    local callback = presentation.controller[callbackName]

    if callback == nil then
        return true
    end

    local succeeded, errorMessage = pcall(
        callback,
        presentation,
        ...
    )

    if not succeeded then
        Logger.error(
            LOG_SOURCE,
            "Presentation callback failed: callback=%s mutantType=%s action=%s phase=%s onlineId=%s error=%s",
            tostring(callbackName),
            tostring(presentation.state.mutantType),
            tostring(presentation.state.actionId),
            tostring(presentation.state.phaseId),
            tostring(presentation.onlineId),
            tostring(errorMessage)
        )
        return false
    end

    return true
end

---@param presentation PZMClientActionPresentation
---@return boolean
local function PZM_isZombieUsable(presentation)
    local zombie = presentation.zombie
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return false end

    if zombie == nil then
        return false
    end

    local succeeded, usable = pcall(function()
        if zombie:isDead()
            or zombie:getCurrentSquare() == nil then
            return false
        end

        if presentation.state.localAuthority == true then
            return true
        end

        return zombie:getOnlineID() == presentation.onlineId
    end)

    return succeeded and usable
end

---@param state table
---@return number elapsedTicks
---@return number normalizedProgress
local function PZM_calculateProgress(state)
    local elapsedTicks = state.actionElapsedTicks
    local gameTime = getGameTime()

    if gameTime ~= nil then
        local currentWorldAgeHours = gameTime:getWorldAgeHours()

        if PZM_isFiniteNumber(currentWorldAgeHours) then
            local worldAgeDelta = math.max(
                0,
                currentWorldAgeHours - state.sentAtWorldAgeHours
            )

            elapsedTicks = elapsedTicks
                + worldAgeDelta * state.actionTicksPerWorldHour
        end
    end

    elapsedTicks = PZM_clamp(
        elapsedTicks,
        0,
        state.actionDurationTicks
    )

    return elapsedTicks,
        PZM_clamp(elapsedTicks / state.actionDurationTicks, 0, 1)
end

---------------------------------------------------------------------------
--Generic phase audio presentation
---------------------------------------------------------------------------

---@param presentation PZMClientActionPresentation
---@return string|nil
local function PZM_getPhaseSound(presentation)
    local definition = presentation.controller.presentation

    if type(definition) ~= "table" then
        return nil
    end

    local actions = definition.actions

    if type(actions) ~= "table" then
        return nil
    end

    local actionDefinition =
        actions[presentation.state.actionId]

    if type(actionDefinition) ~= "table" then
        return nil
    end

    local phases = actionDefinition.phases

    if type(phases) ~= "table" then
        return nil
    end

    local phaseDefinition =
        phases[presentation.state.phaseId]

    if type(phaseDefinition) ~= "table" then
        return nil
    end

    local sound = phaseDefinition.sound

    local soundSelector = phaseDefinition.soundSelector

    if type(soundSelector) == "function" then
        local succeeded, selectedOrError = pcall(
            soundSelector,
            presentation
        )

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "Phase sound selector failed: mutantType=%s action=%s phase=%s onlineId=%s error=%s",
                tostring(presentation.state.mutantType),
                tostring(presentation.state.actionId),
                tostring(presentation.state.phaseId),
                tostring(presentation.onlineId),
                tostring(selectedOrError)
            )
            return nil
        end

        sound = selectedOrError
    end

    if type(sound) ~= "string" or sound == "" then
        return nil
    end

    return sound
end

---@param presentation PZMClientActionPresentation
local function PZM_stopCustomVocal(presentation)
    local handle = presentation.customVocalHandle

    presentation.customVocalHandle = nil
    presentation.customVocalSound = nil

    if handle == nil or handle == 0 then
        return
    end

    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    local succeeded, errorMessage = pcall(function()
        zombie:getEmitter():stopSoundLocal(handle)
    end)

    if not succeeded then
        Logger.error(
            LOG_SOURCE,
            "Failed to stop custom vocal: mutantType=%s action=%s phase=%s onlineId=%s error=%s",
            tostring(presentation.state.mutantType),
            tostring(presentation.state.actionId),
            tostring(presentation.state.phaseId),
            tostring(presentation.onlineId),
            tostring(errorMessage)
        )
    end
end

-- Prevents ZombieVocalsManager from playing its normal vocal while a phase owns custom vocal presentation.
---@param presentation PZMClientActionPresentation
local function PZM_suppressVanillaVocal(presentation)
    if presentation.suppressVanillaVocal ~= true then
        return
    end

    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    local succeeded, errorMessage = pcall(function()
        local vanillaHandle = zombie.vocalEvent

        if vanillaHandle ~= nil
            and vanillaHandle ~= 0 then
            zombie:getEmitter():stopSoundLocal(vanillaHandle)
            zombie.vocalEvent = 0
        end
    end)

    if not succeeded then
        Logger.error(
            LOG_SOURCE,
            "Failed to suppress vanilla vocal: mutantType=%s action=%s phase=%s onlineId=%s error=%s",
            tostring(presentation.state.mutantType),
            tostring(presentation.state.actionId),
            tostring(presentation.state.phaseId),
            tostring(presentation.onlineId),
            tostring(errorMessage)
        )
    end
end

---@param presentation PZMClientActionPresentation
local function PZM_applyPhaseVocal(presentation)
    PZM_stopCustomVocal(presentation)

    presentation.suppressVanillaVocal = false

    local sound = PZM_getPhaseSound(presentation)

    if sound == nil then
        return
    end

    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    -- Suppress any vanilla vocal already active before starting the custom phase vocal. Future vanilla vocals are suppressed from OnTick.
    presentation.suppressVanillaVocal = true
    PZM_suppressVanillaVocal(presentation)

    local succeeded, handleOrError = pcall(function()
        return zombie:getEmitter():playVocals(sound)
    end)

    if not succeeded then
        presentation.suppressVanillaVocal = false

        Logger.error(
            LOG_SOURCE,
            "Failed to start custom vocal: mutantType=%s action=%s phase=%s sound=%s onlineId=%s error=%s",
            tostring(presentation.state.mutantType),
            tostring(presentation.state.actionId),
            tostring(presentation.state.phaseId),
            tostring(sound),
            tostring(presentation.onlineId),
            tostring(handleOrError)
        )
        return
    end

    local handle = handleOrError

    if handle == nil or handle == 0 then
        presentation.suppressVanillaVocal = false

        Logger.error(
            LOG_SOURCE,
            "Custom vocal returned no playable handle: mutantType=%s action=%s phase=%s sound=%s onlineId=%s",
            tostring(presentation.state.mutantType),
            tostring(presentation.state.actionId),
            tostring(presentation.state.phaseId),
            tostring(sound),
            tostring(presentation.onlineId)
        )
        return
    end

    presentation.customVocalHandle = handle
    presentation.customVocalSound = sound
end

---@param presentation PZMClientActionPresentation
local function PZM_cleanupPhaseVocal(presentation)
    PZM_stopCustomVocal(presentation)
    presentation.suppressVanillaVocal = false
end

---------------------------------------------------------------------------
-- Presentation lifecycle
---------------------------------------------------------------------------

---@param presentation PZMClientActionPresentation
---@param reason string
local function PZM_stopPresentation(presentation, reason)
    if ActivePresentations[presentation.key] == presentation then
        ActivePresentations[presentation.key] = nil
    end

    PZM_cleanupPhaseVocal(presentation)

    PZM_callController(
        presentation,
        "onStop",
        tostring(reason or "stopped")
    )
end

---@param zombie IsoZombie
---@param state table
---@param controller table
---@return PZMClientActionPresentation|nil
local function PZM_startPresentation(zombie, state, controller)
    local presentationKey = PZM_getStateKey(state)

    if presentationKey == nil then
        return nil
    end

    ---@type PZMClientActionPresentation
    local presentation = {
        key = presentationKey,
        onlineId = state.onlineId,
        zombie = zombie,
        controller = controller,
        state = state,
        normalizedProgress = 0,
        elapsedTicks = 0,
        customVocalHandle = nil,
        customVocalSound = nil,
        suppressVanillaVocal = false,
    }

    presentation.elapsedTicks,
        presentation.normalizedProgress = PZM_calculateProgress(state)

    ActivePresentations[presentationKey] = presentation

    if not PZM_callController(presentation, "onStart") then
        PZM_stopPresentation(presentation, "start-error")
        return nil
    end

    PZM_applyPhaseVocal(presentation)

    Logger.debug(
        LOG_SOURCE,
        "Started action presentation: mutantType=%s action=%s phase=%s onlineId=%s",
        tostring(state.mutantType),
        tostring(state.actionId),
        tostring(state.phaseId),
        tostring(state.onlineId)
    )

    return presentation
end

---@param zombie IsoZombie
---@param state table
local function PZM_applyActionState(zombie, state)
    if zombie == nil or state == nil then
        return
    end

    local controller = Controllers[state.mutantType]

    if controller == nil then
        return
    end

    if state.localAuthority ~= true then
        local ready, retryable =
            PZM_getPresentationReadiness(zombie, state)

        if not ready then
            if retryable then
                PZM_queuePendingPresentation(zombie, state)
            else
                PZM_clearPendingPresentation(state)
            end

            return
        end

        PZM_clearPendingPresentation(state)
    end

    local presentationKey = PZM_getStateKey(state)

    if presentationKey == nil then
        return
    end

    local current = ActivePresentations[presentationKey]

    if current == nil then
        PZM_startPresentation(zombie, state, controller)
        return
    end

    local previousState = current.state
    local sameAction = previousState.runtimeId == state.runtimeId
        and previousState.actionSequence == state.actionSequence
        and previousState.actionId == state.actionId
        and current.controller == controller

    if not sameAction or current.zombie ~= zombie then
        PZM_stopPresentation(current, "state-replaced")
        PZM_startPresentation(zombie, state, controller)
        return
    end

    current.state = state
    current.elapsedTicks,
        current.normalizedProgress = PZM_calculateProgress(state)

    local phaseChanged =
        previousState.transitionSequence ~= state.transitionSequence
        or previousState.phaseId ~= state.phaseId

    if phaseChanged then
        if not PZM_callController(
            current,
            "onPhaseChanged",
            previousState
        ) then
            PZM_stopPresentation(current, "phase-change-error")
            return
        end

        -- Audio only reacts to an actual authoritative phase transition.
        -- Repeated state synchronization inside the same phase never restarts the sound.
        PZM_applyPhaseVocal(current)
    end
end

---@param event table
local function PZM_onNetworkActionEvent(event)
    if event == nil then
        return
    end

    if event.type == ClientNetwork.Event.ACTION_STATE then
        PZM_applyActionState(event.zombie, event.state)
        return
    end

    if event.type == ClientNetwork.Event.ACTION_STOP then
        PendingPresentations[event.onlineId] = nil

        local presentation = ActivePresentations[event.onlineId]

        if presentation ~= nil then
            local reason = event.stop
                and (event.stop.terminalType .. ":" .. event.stop.reason)
                or "authoritative-stop"

            PZM_stopPresentation(presentation, reason)
        end
    end
end

local function PZM_updatePendingPresentations()
    if table.isempty(PendingPresentations) then
        ActionPresentation.pendingRetryTicks = 0
        return
    end

    local retryTicks = math.max(
        0,
        math.floor(
            tonumber(ActionPresentation.pendingRetryTicks) or 0
        )
    )

    if retryTicks > 1 then
        ActionPresentation.pendingRetryTicks = retryTicks - 1
        return
    end

    ActionPresentation.pendingRetryTicks =
        PRESENTATION_RETRY_INTERVAL_TICKS

    for key, pending in pairs(PendingPresentations) do
        local state = pending.state
        local zombie = pending.zombie

        -- Stop/replace packets invalidate the exact state object stored by
        -- ClientNetwork, so stale pending presentations can be discarded
        -- without scanning the world or looking the zombie up again.
        if state == nil
            or ClientNetwork.getActionState(state.onlineId) ~= state then
            PendingPresentations[key] = nil
        else
            local ready, retryable =
                PZM_getPresentationReadiness(zombie, state)

            if ready then
                PendingPresentations[key] = nil
                PZM_applyActionState(zombie, state)
            elseif not retryable then
                PendingPresentations[key] = nil
            else
                pending.attempts =
                    (tonumber(pending.attempts) or 0) + 1

                if pending.attempts >= PRESENTATION_MAX_RETRY_ATTEMPTS then
                    PendingPresentations[key] = nil

                    Logger.trace(
                        LOG_SOURCE,
                        "Pending action presentation timed out: onlineId=%s mutantType=%s action=%s phase=%s attempts=%s",
                        tostring(state.onlineId),
                        tostring(state.mutantType),
                        tostring(state.actionId),
                        tostring(state.phaseId),
                        tostring(pending.attempts)
                    )
                end
            end
        end
    end
end

local function PZM_onTick()
    PZM_updatePendingPresentations()

    for _, presentation in pairs(ActivePresentations) do
        if not PZM_isZombieUsable(presentation) then
            PZM_stopPresentation(presentation, "zombie-unavailable")
        else
            -- ZombieVocalsManager may periodically assign a normal zombie
            -- vocal while a custom action phase owns the vocal channel.
            -- Remove only that vanilla handle; the custom handle is stored
            -- separately and is never written to zombie.vocalEvent.
            PZM_suppressVanillaVocal(presentation)

            local elapsedTicks, normalizedProgress = PZM_calculateProgress(presentation.state)

            presentation.elapsedTicks = elapsedTicks
            presentation.normalizedProgress = normalizedProgress

            if not PZM_callController(
                presentation,
                "onUpdate",
                normalizedProgress,
                elapsedTicks
            ) then
                PZM_stopPresentation(presentation, "update-error")
            end
        end
    end
end

---@param presentationDefinition unknown
---@return boolean
---@return string|nil
local function PZM_validatePresentationDefinition(
    presentationDefinition
)
    if presentationDefinition == nil then
        return true, nil
    end

    if type(presentationDefinition) ~= "table" then
        return false, "controller.presentation must be a table"
    end

    local actions = presentationDefinition.actions

    if actions == nil then
        return true, nil
    end

    if type(actions) ~= "table" then
        return false, "controller.presentation.actions must be a table"
    end

    for actionId, actionDefinition in pairs(actions) do
        if type(actionDefinition) ~= "table" then
            return false,
                "presentation action definition must be a table: action="
                .. tostring(actionId)
        end

        local phases = actionDefinition.phases

        if phases ~= nil then
            if type(phases) ~= "table" then
                return false,
                    "presentation phases must be a table: action="
                    .. tostring(actionId)
            end

            for phaseId, phaseDefinition in pairs(phases) do
                if type(phaseDefinition) ~= "table" then
                    return false,
                        "presentation phase definition must be a table: action="
                        .. tostring(actionId)
                        .. " phase="
                        .. tostring(phaseId)
                end

                local sound = phaseDefinition.sound

                if sound ~= nil
                    and (
                        type(sound) ~= "string"
                        or sound == ""
                    ) then
                    return false,
                        "presentation phase sound must be a non-empty string or nil: action="
                        .. tostring(actionId)
                        .. " phase="
                        .. tostring(phaseId)
                end
            end
        end
    end

    return true, nil
end

---@param mutantType string
---@param controller table
---@return boolean
---@return string|nil
function ActionPresentation.registerController(
    mutantType,
    controller
)
    if type(mutantType) ~= "string"
        or mutantType == ""
        or #mutantType > MAX_CONTROLLER_NAME_LENGTH then
        return false, "mutantType is invalid"
    end

    if type(controller) ~= "table" then
        return false, "controller must be a table"
    end

    local callbackNames = {
        "onStart",
        "onPhaseChanged",
        "onUpdate",
        "onStop",
    }

    for index = 1, #callbackNames do
        local callback = controller[callbackNames[index]]

        if callback ~= nil and type(callback) ~= "function" then
            return false,
                callbackNames[index] .. " must be a function"
        end
    end

    local validPresentation, presentationError =
        PZM_validatePresentationDefinition(
            controller.presentation
        )

    if not validPresentation then
        return false, presentationError
    end

    Controllers[mutantType] = controller
    return true, nil
end

---@param mutantType string
---@return boolean
function ActionPresentation.unregisterController(mutantType)
    local controller = Controllers[mutantType]

    if controller == nil then
        return false
    end

    Controllers[mutantType] = nil

    for _, presentation in pairs(ActivePresentations) do
        if presentation.controller == controller then
            PZM_stopPresentation(
                presentation,
                "controller-unregistered"
            )
        end
    end

    return true
end

---@param onlineId integer
---@return PZMClientActionPresentation|nil
function ActionPresentation.getPresentation(onlineId)
    return ActivePresentations[onlineId]
end

---Applies one authoritative action state directly in singleplayer.
---
---Singleplayer has no ActionState packet and zombie online IDs are not a
---safe local presentation key. The zombie object itself is stable for the
---lifetime of its registered runtime, so it is used only for this local path.
---@param zombie IsoZombie
---@param state table
---@return boolean
function ActionPresentation.applySingleplayerState(zombie, state)
    if isClient() or isServer()
        or zombie == nil
        or type(state) ~= "table" then
        return false
    end

    state.localAuthority = true
    state.presentationKey = zombie

    PZM_applyActionState(zombie, state)

    return ActivePresentations[zombie] ~= nil
end

---Stops one singleplayer presentation without touching server FSM state.
---@param zombie IsoZombie
---@param reason string|nil
---@return boolean
function ActionPresentation.stopSingleplayerState(zombie, reason)
    if isClient() or isServer() or zombie == nil then
        return false
    end

    local presentation = ActivePresentations[zombie]

    if presentation == nil then
        return false
    end

    PZM_stopPresentation(
        presentation,
        tostring(reason or "singleplayer-stop")
    )

    return true
end

---@param zombie IsoZombie
---@return boolean
function ActionPresentation.reconcileZombie(zombie)
    return ClientNetwork.reconcileActionState(zombie)
end

---@return boolean
function ActionPresentation.start()
    if isServer() then
        return false
    end

    if ActionPresentation.started then
        return true
    end

    if not ClientNetwork.addActionListener(
        NETWORK_LISTENER_NAME,
        PZM_onNetworkActionEvent
    ) then
        Logger.error(
            LOG_SOURCE,
            "Failed to register the client action network listener"
        )
        return false
    end

    local succeeded, errorMessage = pcall(function()
        Events.OnTick.Add(PZM_onTick)
    end)

    if not succeeded then
        ClientNetwork.removeActionListener(NETWORK_LISTENER_NAME)
        Logger.error(
            LOG_SOURCE,
            "Failed to register presentation tick: error=%s",
            tostring(errorMessage)
        )
        return false
    end

    ActionPresentation.started = true

    -- Normally the network starts after this module. This replay also makes client Lua reloads and pre-existing snapshot state deterministic.
    ClientNetwork.forEachActionState(function(onlineId, state)
        PZM_applyActionState(
            ClientNetwork.findZombieByOnlineId(onlineId),
            state
        )
    end)

    Logger.debug(LOG_SOURCE, "Client action presentation FSM started")
    return true
end
