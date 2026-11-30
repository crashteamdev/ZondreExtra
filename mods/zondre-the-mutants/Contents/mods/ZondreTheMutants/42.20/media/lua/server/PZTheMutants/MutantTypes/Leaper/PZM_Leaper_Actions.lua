--[[
    PZM_Leaper_Actions.lua
    Author: SiaCatty

    Server-authoritative Leaper Pounce action.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/PZM_Targeting"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_Shared"

PZTheMutants.LeaperActions = PZTheMutants.LeaperActions or {}

local LeaperActions = PZTheMutants.LeaperActions
local MutantAction = PZTheMutants.MutantAction
local Targeting = PZTheMutants.Targeting
local LeaperShared = PZTheMutants.LeaperShared
local AnimationStatePolicy = MutantAction.AnimationStatePolicy

local CONTROLLER_STATE_KEY = "Leaper"
local MIN_DIRECTION_LENGTH_SQUARED = 0.000001

LeaperActions.ActionId = LeaperShared.ActionId
LeaperActions.PhaseId = LeaperShared.PhaseId

LeaperActions.StartAnimationStates = {
    [LeaperActions.ActionId.POUNCE] = {
        walktoward = true,
        lunge = true,
    },
}

LeaperActions.ContinueAnimationStates =
    LeaperShared.ContinueAnimationStates

-- At 1x speed, 60 action ticks are approximately one real-time second.
LeaperActions.Config = {
    IDLE_UPDATE_INTERVAL_TICKS = 3,

    TRIGGER_MIN_DISTANCE = 0,
    TRIGGER_MAX_DISTANCE = 3,

    WINDUP_DURATION_TICKS = 40,
    JUMP_DURATION_TICKS = 40,
    RECOVERY_DURATION_TICKS = 30,

    COOLDOWN_DURATION_TICKS = 600,
    CANCEL_RETRY_DELAY_TICKS = 60,
}

local triggerCriteria, triggerCriteriaError =
    Targeting.createCriteria({
        minDistance = LeaperActions.Config.TRIGGER_MIN_DISTANCE,
        maxDistance = LeaperActions.Config.TRIGGER_MAX_DISTANCE,
        requireSameLevel = true,
        requireLineOfSight = true,
    })

LeaperActions.TriggerCriteria = triggerCriteria
LeaperActions.initializationError = triggerCriteriaError

---@param runtime PZMMutantRuntime
---@return table
local function PZM_getControllerState(runtime)
    local state = runtime.controllerState[CONTROLLER_STATE_KEY]

    if type(state) ~= "table" then
        state = {
            cooldownUntilTicks = 0,
        }

        runtime.controllerState[CONTROLLER_STATE_KEY] = state
    elseif type(state.cooldownUntilTicks) ~= "number" then
        state.cooldownUntilTicks = 0
    end

    return state
end

---@param zombie IsoZombie
---@param target IsoPlayer
---@return boolean
local function PZM_isPounceLaneClear(zombie, target)
    return not LosUtil.lineClearCollide(
        zombie:getXi(),
        zombie:getYi(),
        zombie:getZi(),
        target:getXi(),
        target:getYi(),
        target:getZi(),
        false
    )
end

---@param directionX number
---@param directionY number
---@return number|nil
---@return number|nil
local function PZM_normalizeDirection(directionX, directionY)
    if type(directionX) ~= "number"
        or type(directionY) ~= "number" then
        return nil, nil
    end

    local lengthSquared = directionX * directionX
        + directionY * directionY

    if lengthSquared <= MIN_DIRECTION_LENGTH_SQUARED then
        return nil, nil
    end

    local inverseLength = 1 / math.sqrt(lengthSquared)

    return directionX * inverseLength, directionY * inverseLength
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param phase PZMMutantActionPhaseDefinition
---@param reason string
local function PZM_onWindupExit(runtime, action, phase, reason)
    if reason ~= "completed" then
        return
    end

    local zombie = runtime.zombie
    local target = action.target
    local directionX = nil
    local directionY = nil

    if target ~= nil
        and not target:isDead()
        and target:getCurrentSquare() ~= nil then
        directionX, directionY = PZM_normalizeDirection(
            target:getX() - zombie:getX(),
            target:getY() - zombie:getY()
        )
    end

    if directionX == nil then
        local forward = zombie:getForwardDirection()

        if forward ~= nil then
            directionX, directionY = PZM_normalizeDirection(
                forward:getX(),
                forward:getY()
            )
        end
    end

    action.context.jumpFacingX = directionX
    action.context.jumpFacingY = directionY

    -- From this point the Pounce no longer tracks the action snapshot target.
    -- The vanilla zombie target remains untouched and may still be used by the owning client for collision eligibility and one-shot launch correction.
    action.target = nil
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onJumpEnter(runtime, action)
    local state = PZM_getControllerState(runtime)
    local now = MutantAction.clockTicks
    local directionX = action.context.jumpFacingX
    local directionY = action.context.jumpFacingY

    state.cooldownUntilTicks = now
        + LeaperActions.Config.COOLDOWN_DURATION_TICKS

    if directionX ~= nil and directionY ~= nil then
        action.lockedFacingX = directionX
        action.lockedFacingY = directionY
        runtime.zombie:setTargetAndCurrentDirection(
            directionX,
            directionY
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param stateName string
---@return PZMAnimationStatePolicy|nil
local function PZM_resolveAnimationStatePolicy(
    runtime,
    action,
    stateName
)
    local policy = LeaperShared.resolveAnimationStatePolicy(
        action.id,
        action.phaseId,
        stateName
    )

    -- The owning client resolves explicit non-HOLD states such as bumped.
    -- Undefined states still yield the action to vanilla.
    if isServer()
        and runtime.zombie:getOwner() ~= nil
        and policy ~= nil
        and policy ~= AnimationStatePolicy.HOLD then
        return AnimationStatePolicy.HOLD
    end

    return policy
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param stateName string
---@param policy PZMAnimationStatePolicy
local function PZM_onAnimationStatePolicy(
    runtime,
    action,
    stateName,
    policy
)
    if policy == AnimationStatePolicy.SUPPRESS then
        if stateName ~= "bumped" then
            error(
                "unsupported Leaper SUPPRESS state: "
                    .. tostring(stateName)
            )
        end

        LeaperShared.suppressPounceBump(
            runtime.zombie,
            stateName
        )

        return
    end

    error(
        "unsupported Leaper animation-state policy: "
            .. tostring(policy)
    )
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param reason string
local function PZM_onActionCancel(runtime, action, reason)
    local state = PZM_getControllerState(runtime)
    local now = MutantAction.clockTicks
    local retryAt = now
        + LeaperActions.Config.CANCEL_RETRY_DELAY_TICKS

    state.cooldownUntilTicks = math.max(
        state.cooldownUntilTicks,
        retryAt
    )
end

---@param runtime PZMMutantRuntime
---@param reason string|nil
---@return boolean
---@return string|nil
function LeaperActions.requestPounceSuccess(runtime, reason)
    local action = runtime and runtime.action or nil

    if type(action) ~= "table"
        or action.id ~= LeaperActions.ActionId.POUNCE then
        return false, "pounce-action-not-active"
    end

    return MutantAction.requestActionCompletion(
        runtime,
        reason or "client-target-collision"
    )
end

---@type PZMMutantActionDefinition
local PounceActionDefinition = {
    id = LeaperActions.ActionId.POUNCE,
    oneTime = true,
    allowCrawler = false,
    targetPolicy = MutantAction.TargetPolicy.SNAPSHOT,
    initialPhase = LeaperActions.PhaseId.WINDUP,
    startAnimationStates = LeaperActions.StartAnimationStates[
        LeaperActions.ActionId.POUNCE
    ],
    continueAnimationStates = LeaperActions.ContinueAnimationStates[
        LeaperActions.ActionId.POUNCE
    ],
    resolveAnimationStatePolicy = PZM_resolveAnimationStatePolicy,
    onAnimationStatePolicy = PZM_onAnimationStatePolicy,
    resumeVanillaOnComplete = true,
    onCancel = PZM_onActionCancel,
    phases = {
        [LeaperActions.PhaseId.WINDUP] = {
            durationTicks =
                LeaperActions.Config.WINDUP_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.TRACK_TARGET,
            next = LeaperActions.PhaseId.JUMP,
            onExit = PZM_onWindupExit,
        },
        [LeaperActions.PhaseId.JUMP] = {
            durationTicks =
                LeaperActions.Config.JUMP_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.LOCK_ON_ENTER,
            next = LeaperActions.PhaseId.RECOVERY,
            onEnter = PZM_onJumpEnter,
        },
        [LeaperActions.PhaseId.RECOVERY] = {
            durationTicks =
                LeaperActions.Config.RECOVERY_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.LOCK_ON_ENTER,
            next = nil,
        },
    },
}

---@param runtime PZMMutantRuntime
local function PZM_updateIdle(runtime)
    local state = PZM_getControllerState(runtime)

    if triggerCriteria == nil
        or MutantAction.clockTicks < state.cooldownUntilTicks then
        return
    end

    local stateEligible =
        MutantAction.isActionStartStateEligible(
            runtime,
            LeaperActions.ActionId.POUNCE
        )

    if not stateEligible then
        return
    end

    local target =
        Targeting.evaluateVanillaPlayerTarget(
            runtime.zombie,
            triggerCriteria
        )

    if target == nil or target:getVehicle() ~= nil or target:isOnFloor() then
        return
    end

    local laneClear = PZM_isPounceLaneClear(runtime.zombie, target)

    if not laneClear then
        return
    end

    MutantAction.startAction(
        runtime,
        LeaperActions.ActionId.POUNCE,
        target
    )
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@return boolean
---@return string|nil
---@return PZMActionCancelMode|nil
local function PZM_canContinue(runtime, action)
    if action.phaseId == LeaperActions.PhaseId.WINDUP then
        local target = action.target

        if target == nil then
            return false,
                "snapshot-target-missing",
                MutantAction.CancelMode.RESUME_VANILLA
        end

        if target:isDead() then
            return false,
                "snapshot-target-dead",
                MutantAction.CancelMode.RESUME_VANILLA
        end

        if target:getCurrentSquare() == nil then
            return false,
                "snapshot-target-unloaded",
                MutantAction.CancelMode.RESUME_VANILLA
        end
    end

    return true, nil, nil
end

---@type PZMMutantController
local Controller = {
    idleUpdateIntervalTicks =
        LeaperActions.Config.IDLE_UPDATE_INTERVAL_TICKS,
    actions = {
        [LeaperActions.ActionId.POUNCE] = PounceActionDefinition,
    },
    updateIdle = PZM_updateIdle,
    canContinue = PZM_canContinue,
}

LeaperActions.Controller = Controller
LeaperActions.PounceActionDefinition = PounceActionDefinition

---@return PZMMutantController|nil
---@return string|nil
function LeaperActions.getController()
    if triggerCriteria == nil then
        return nil, triggerCriteriaError
            or "failed to create Leaper trigger criteria"
    end

    return Controller, nil
end

---@param runtime PZMMutantRuntime
---@return table
function LeaperActions.getControllerState(runtime)
    return PZM_getControllerState(runtime)
end
