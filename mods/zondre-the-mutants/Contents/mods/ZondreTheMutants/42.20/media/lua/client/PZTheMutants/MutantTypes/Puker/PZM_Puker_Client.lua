--[[
    PZM_Puker_Client.lua
    Author: SiaCatty

    Client-side Puker action presentation controller.
]]

require "PZTheMutants/PZM_ActionStateAdapter"
require "PZTheMutants/PZM_ClientControllerRegistration"
require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Shared"

PZTheMutants.PukerClient = PZTheMutants.PukerClient or {}

local PukerClient = PZTheMutants.PukerClient
local ActionStateAdapter = PZTheMutants.ActionStateAdapter
local ClientControllerRegistration = PZTheMutants.ClientControllerRegistration
local PukerShared = PZTheMutants.PukerShared
local Logger = PZTheMutants.Logger
local AnimationStatePolicy = PukerShared.AnimationStatePolicy

local LOG_SOURCE = "PukerClient"
local MOVEMENT_LOCKED = "locked"
local FACING_TRACK_TARGET = "track-target"
local FACING_LOCK_ON_ENTER = "lock-on-enter"
local MIN_DIRECTION_LENGTH_SQUARED = 0.000001

local VARIABLE = {
    ACTION_ACTIVE = "PZTheMutants_ActionActive",
    ACTION_ID = "PZTheMutants_ActionId",
    ACTION_PHASE = "PZTheMutants_ActionPhase",
    ACTION_PROGRESS = "PZTheMutants_ActionProgress",
    PUKER_ACTIVE = "PZTheMutants_PukerActive",
}

local PRESENTATION = {
    actions = {
        [PukerShared.ActionId.PUKE] = {
            phases = {
                [PukerShared.PhaseId.WINDUP] = {
                    sound = "PZTheMutants_Puker_Windup",
                },

                [PukerShared.PhaseId.RELEASE] = {
                    sound = "PZTheMutants_Puker_Release",
                },

                [PukerShared.PhaseId.RECOVERY] = {
                    sound = nil,
                },
            },
        },
    },
}

PukerClient.started = PukerClient.started or false
PukerClient.Variable = VARIABLE

---@param zombie IsoZombie
---@param state table
local function PZM_writeStateVariables(zombie, state)
    zombie:setVariable(VARIABLE.ACTION_ACTIVE, true)
    zombie:setVariable(VARIABLE.ACTION_ID, state.actionId)
    zombie:setVariable(VARIABLE.ACTION_PHASE, state.phaseId)
    zombie:setVariable(VARIABLE.PUKER_ACTIVE, true)
end

---@param zombie IsoZombie
local function PZM_clearStateVariables(zombie)
    zombie:clearVariable(VARIABLE.ACTION_ACTIVE)
    zombie:clearVariable(VARIABLE.ACTION_ID)
    zombie:clearVariable(VARIABLE.ACTION_PHASE)
    zombie:clearVariable(VARIABLE.ACTION_PROGRESS)
    zombie:clearVariable(VARIABLE.PUKER_ACTIVE)
end

---Returns whether the local animation state may safely own Puker presentation.
---This does not decide whether the authoritative action continues.
---@param presentation PZMClientActionPresentation
---@return boolean
---@return string|nil
local function PZM_isPresentationStateCompatible(presentation)
    local zombie = presentation.zombie

    if zombie == nil then
        return false, nil
    end

    local state = presentation.state
    local stateName =
        ActionStateAdapter.getCurrentAnimationStateName(zombie)
    local statePolicy =
        PukerShared.resolveAnimationStatePolicy(
            state and state.actionId or nil,
            state and state.phaseId or nil,
            stateName
        )

    return statePolicy == AnimationStatePolicy.HOLD,
        stateName
end

---Updates local presentation ownership without changing authoritative action
---state. Unknown or incompatible vanilla states always win by default.
---@param presentation PZMClientActionPresentation
---@return boolean
local function PZM_updatePresentationCompatibility(presentation)
    local compatible, stateName = PZM_isPresentationStateCompatible(presentation)
    local wasYielded = presentation.presentationHoldYielded == true

    presentation.presentationHoldYielded = not compatible

    if not compatible then
        -- Don't call releasePresentation here. Vanilla has already selected its new state, so replaying any stored state would overwrite it.
        presentation.movementOverrideActive = false
        presentation.movementStateLease = nil

        if not wasYielded then
            Logger.debug(
                LOG_SOURCE,
                "Yielded client presentation hold: onlineId=%s state=%s",
                tostring(presentation.onlineId),
                tostring(stateName)
            )
        end

        return false
    end

    if wasYielded then
        Logger.debug(
            LOG_SOURCE,
            "Reacquiring client presentation hold: onlineId=%s state=%s",
            tostring(presentation.onlineId),
            tostring(stateName)
        )
    end

    return true
end

---@param presentation PZMClientActionPresentation
---@return boolean
local function PZM_holdMovement(presentation)
    local zombie = presentation.zombie

    if not presentation.movementOverrideActive then
        local lease, acquireReason =
            ActionStateAdapter.acquire(zombie)

        if lease == nil then
            if not presentation.holdFailureLogged then
                presentation.holdFailureLogged = true

                Logger.error(
                    LOG_SOURCE,
                    "Cannot acquire client movement hold: onlineId=%s reason=%s",
                    tostring(presentation.onlineId),
                    tostring(acquireReason)
                )
            end

            return false
        end

        presentation.movementOverrideActive = true
        presentation.movementStateLease = lease
    end

    local applied, applyReason = ActionStateAdapter.applyPresentation(
        zombie,
        presentation.movementStateLease
    )

    if not applied then
        if not presentation.holdFailureLogged then
            presentation.holdFailureLogged = true

            Logger.error(
                LOG_SOURCE,
                "Cannot apply client movement hold: onlineId=%s reason=%s",
                tostring(presentation.onlineId),
                tostring(applyReason)
            )
        end

        return false
    end

    return true
end

---@param presentation PZMClientActionPresentation
---@param resumeVanilla boolean|nil
local function PZM_restoreMovement(presentation, resumeVanilla)
    if not presentation.movementOverrideActive then
        return
    end

    presentation.movementOverrideActive = false

    local zombie = presentation.zombie

    if zombie == nil then
        presentation.movementStateLease = nil
        return
    end

    ActionStateAdapter.releasePresentation(
        zombie,
        presentation.movementStateLease,
        resumeVanilla
    )
    presentation.movementStateLease = nil
end

---@param zombie IsoZombie
---@param directionX number
---@param directionY number
---@return boolean
local function PZM_applyDirection(zombie, directionX, directionY)
    if type(directionX) ~= "number"
        or type(directionY) ~= "number" then
        return false
    end

    local lengthSquared =
        directionX * directionX + directionY * directionY

    if lengthSquared <= MIN_DIRECTION_LENGTH_SQUARED then
        return false
    end

    local inverseLength = 1 / math.sqrt(lengthSquared)

    zombie:setTargetAndCurrentDirection(
        directionX * inverseLength,
        directionY * inverseLength
    )

    return true
end

---@param zombie IsoZombie
---@param targetOnlineId integer|nil
---@return boolean
local function PZM_faceTarget(zombie, targetOnlineId)
    if type(targetOnlineId) ~= "number" then
        return false
    end

    local target = getPlayerByOnlineID(targetOnlineId)

    if target == nil
        or target:isDead()
        or target:getCurrentSquare() == nil then
        return false
    end

    return PZM_applyDirection(
        zombie,
        target:getX() - zombie:getX(),
        target:getY() - zombie:getY()
    )
end

---@param presentation PZMClientActionPresentation
local function PZM_onStart(presentation)
    local zombie = presentation.zombie
    local state = presentation.state

    -- In SP the authoritative FSM and presentation share the same zombie object. 
    -- The server-side action already owns movement and facing.
    -- The local presentation must only expose animation variables.
    if state.localAuthority == true then
        presentation.holdFailureLogged = false
        presentation.presentationHoldYielded = false
        presentation.movementOverrideActive = false
        presentation.movementStateLease = nil
        PZM_writeStateVariables(zombie, state)
        zombie:setVariable(
            VARIABLE.ACTION_PROGRESS,
            presentation.normalizedProgress
        )
        return
    end

    -- A reused onlineId or an out-of-order restart must not inherit an old borrowed AI-state.
    local presentationCompatible =
        PZM_isPresentationStateCompatible(presentation)

    PZM_restoreMovement(
        presentation,
        presentationCompatible
    )

    presentation.holdFailureLogged = false
    presentation.presentationHoldYielded =
        not presentationCompatible
    presentation.movementStateLease = nil

    if presentationCompatible
        and state.movementPolicy == MOVEMENT_LOCKED then
        PZM_holdMovement(presentation)
    end

    PZM_writeStateVariables(zombie, state)
    zombie:setVariable(
        VARIABLE.ACTION_PROGRESS,
        presentation.normalizedProgress
    )

    if presentationCompatible then
        if state.facingPolicy == FACING_TRACK_TARGET then
            PZM_faceTarget(zombie, state.targetOnlineId)
        elseif state.facingPolicy == FACING_LOCK_ON_ENTER then
            PZM_applyDirection(zombie, state.facingX, state.facingY)
        end
    end
end

---@param presentation PZMClientActionPresentation
local function PZM_onPhaseChanged(presentation)
    local zombie = presentation.zombie
    local state = presentation.state

    if state.localAuthority == true then
        PZM_writeStateVariables(zombie, state)
        zombie:setVariable(
            VARIABLE.ACTION_PROGRESS,
            presentation.normalizedProgress
        )
        return
    end

    local presentationCompatible =
        PZM_updatePresentationCompatibility(presentation)

    if presentationCompatible
        and state.movementPolicy == MOVEMENT_LOCKED then
        PZM_holdMovement(presentation)
    else
        PZM_restoreMovement(
            presentation,
            presentationCompatible
        )
    end

    PZM_writeStateVariables(zombie, state)
    zombie:setVariable(
        VARIABLE.ACTION_PROGRESS,
        presentation.normalizedProgress
    )

    if presentationCompatible then
        if state.facingPolicy == FACING_TRACK_TARGET then
            PZM_faceTarget(zombie, state.targetOnlineId)
        elseif state.facingPolicy == FACING_LOCK_ON_ENTER then
            PZM_applyDirection(zombie, state.facingX, state.facingY)
        end
    end
end

---@param presentation PZMClientActionPresentation
---@param normalizedProgress number
local function PZM_onUpdate(
    presentation,
    normalizedProgress
)
    local zombie = presentation.zombie
    local state = presentation.state

    if state.localAuthority == true then
        zombie:setVariable(
            VARIABLE.ACTION_PROGRESS,
            normalizedProgress
        )
        return
    end

    local presentationCompatible =
        PZM_updatePresentationCompatibility(presentation)

    if presentationCompatible
        and state.movementPolicy == MOVEMENT_LOCKED then
        PZM_holdMovement(presentation)
    else
        PZM_restoreMovement(
            presentation,
            presentationCompatible
        )
    end

    if presentationCompatible then
        if state.facingPolicy == FACING_TRACK_TARGET then
            PZM_faceTarget(zombie, state.targetOnlineId)
        elseif state.facingPolicy == FACING_LOCK_ON_ENTER then
            PZM_applyDirection(zombie, state.facingX, state.facingY)
        end
    end

    -- <m_TrackTimeToVariable>PZTheMutants_ActionProgress</m_TrackTimeToVariable>
    zombie:setVariable(
        VARIABLE.ACTION_PROGRESS,
        normalizedProgress
    )
end

---@param presentation PZMClientActionPresentation
---@param reason string
local function PZM_onStop(presentation, reason)
    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    if presentation.state.localAuthority ~= true then
        local presentationCompatible =
            PZM_isPresentationStateCompatible(presentation)

        PZM_restoreMovement(
            presentation,
            presentationCompatible
        )
    end

    PZM_clearStateVariables(zombie)

    Logger.debug(
        LOG_SOURCE,
        "Stopped Puker presentation: onlineId=%s reason=%s",
        tostring(presentation.onlineId),
        tostring(reason)
    )
end

local Controller = {
    onStart = PZM_onStart,
    onPhaseChanged = PZM_onPhaseChanged,
    onUpdate = PZM_onUpdate,
    onStop = PZM_onStop,
    presentation = PRESENTATION
}

PukerClient.Controller = Controller

local REGISTRATION = {
    owner = PukerClient,
    mutantTypeKey = "PUKER",
    mutantLabel = "Puker",
    logSource = LOG_SOURCE,
    controller = Controller,
}

---@return boolean
function PukerClient.start()
    return ClientControllerRegistration.start(REGISTRATION)
end
