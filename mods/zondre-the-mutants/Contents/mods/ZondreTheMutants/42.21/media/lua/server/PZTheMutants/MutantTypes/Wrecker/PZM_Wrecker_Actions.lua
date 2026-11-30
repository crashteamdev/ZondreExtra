--[[
    PZM_Wrecker_Actions.lua
    Author: SiaCatty

    Server-authoritative Wrecker Charge action.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/PZM_Targeting"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker_Shared"

PZTheMutants.WreckerActions = PZTheMutants.WreckerActions or {}

local WreckerActions = PZTheMutants.WreckerActions
local MutantAction = PZTheMutants.MutantAction
local Targeting = PZTheMutants.Targeting
local WreckerShared = PZTheMutants.WreckerShared
local AnimationStatePolicy = MutantAction.AnimationStatePolicy

local CONTROLLER_STATE_KEY = "Wrecker"

WreckerActions.ActionId = WreckerShared.ActionId
WreckerActions.PhaseId = WreckerShared.PhaseId

WreckerActions.StartAnimationStates = {
    [WreckerActions.ActionId.CHARGE] = {
        walktoward = true,
        lunge = true,
    },
}

WreckerActions.ContinueAnimationStates =
    WreckerShared.ContinueAnimationStates

-- At 1x speed, 60 action ticks are approximately one real-time second.
WreckerActions.Config = {
    IDLE_UPDATE_INTERVAL_TICKS = 6,

    TRIGGER_MIN_DISTANCE = 0,
    TRIGGER_MAX_DISTANCE = 5,
    -- The 240-tick authored Sprint is tuned to this nominal maximum range;
    -- no destination/arrival test is performed while charging.
    CHARGE_MAX_DISTANCE = 10,

    CHARGE_WARN_DURATION_TICKS = 90,
    CHARGE_SPRINT_DURATION_TICKS = 240,
    CHARGE_RECOVERY_DURATION_TICKS = 50,
    -- Only exists to hand control over to vanilla knockdown.
    CHARGE_CRASH_RECOVERY_DURATION_TICKS = 1,

    COOLDOWN_DURATION_TICKS = 600,
    CANCEL_RETRY_DELAY_TICKS = 60,

    -- Crash severity passed through the vanilla BaseVehicle addRandomDamageFromCrash injury formula, minus vehicle-only protection and broken-glass effects.
    CHARGE_CRASH_DAMAGE = 60,
}

local triggerCriteria, triggerCriteriaError =
    Targeting.createCriteria({
        minDistance = WreckerActions.Config.TRIGGER_MIN_DISTANCE,
        maxDistance = WreckerActions.Config.TRIGGER_MAX_DISTANCE,
        requireSameLevel = true,
        requireLineOfSight = true,
    })

WreckerActions.TriggerCriteria = triggerCriteria
WreckerActions.initializationError = triggerCriteriaError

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
local function PZM_isChargeLaneClear(zombie, target)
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

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param phase PZMMutantActionPhaseDefinition
---@param reason string
local function PZM_onWarnExit(runtime, action, phase, reason)
    if reason ~= "completed" then
        return
    end

    -- Sprint preserves the Wrecker's current direction. 
    -- Clearing the action target prevents another server-side target-facing calculation. 
    -- The owning client may still refresh once from zombie:getTarget().
    action.target = nil
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onSprintEnter(runtime, action)
    local context = action.context
    local state = PZM_getControllerState(runtime)
    local now = MutantAction.clockTicks

    state.cooldownUntilTicks = now
        + WreckerActions.Config.COOLDOWN_DURATION_TICKS
    context.sprintTransitionSequence = runtime.transitionSequence
end

---@param runtime PZMMutantRuntime
local function PZM_onCrashRecoveryEnter(runtime)
    local zombie = runtime.zombie

    if zombie == nil
        or zombie:isDead()
        or zombie:isOnFloor()
        or zombie:isKnockedDown() then
        return
    end

    -- A frontal collision should throw the Wrecker backward.
    zombie:setIgnoreMovement(false)
    zombie:setFallOnFront(false)
    zombie:knockDown(false)
end

---@param runtime PZMMutantRuntime
---@param reason string|nil
---@return boolean
---@return string|nil
function WreckerActions.requestCrash(runtime, reason)
    local action = runtime and runtime.action or nil

    if type(action) ~= "table"
        or action.id ~= WreckerActions.ActionId.CHARGE then
        return false, "charge-action-not-active"
    end

    if action.phaseId ~= WreckerActions.PhaseId.SPRINT then
        return false, "charge-sprint-not-active"
    end

    return MutantAction.requestPhaseTransition(
        runtime,
        WreckerActions.PhaseId.CRASH_RECOVERY,
        reason or "charge-world-collision"
    )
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
    local policy = WreckerShared.resolveAnimationStatePolicy(
        action.id,
        action.phaseId,
        stateName
    )

    -- The owning client resolves explicit non-HOLD states such as bumped.
    -- Undefined states (including climbwindow/climbfence) still return nil,
    -- which cancels this action and yields directly to vanilla.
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
                "unsupported Wrecker SUPPRESS state: "
                    .. tostring(stateName)
            )
        end

        WreckerShared.suppressChargeBump(
            runtime.zombie,
            stateName
        )

        return
    end

    error(
        "unsupported Wrecker animation-state policy: "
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
        + WreckerActions.Config.CANCEL_RETRY_DELAY_TICKS

    state.cooldownUntilTicks = math.max(
        state.cooldownUntilTicks,
        retryAt
    )
end

---@type PZMMutantActionDefinition
local ChargeActionDefinition = {
    id = WreckerActions.ActionId.CHARGE,
    oneTime = true,
    allowCrawler = false,
    allowOnFloor = true,
    targetPolicy = MutantAction.TargetPolicy.SNAPSHOT,
    initialPhase = WreckerActions.PhaseId.WARN,
    startAnimationStates = WreckerActions.StartAnimationStates[
        WreckerActions.ActionId.CHARGE
    ],
    continueAnimationStates = WreckerActions.ContinueAnimationStates[
        WreckerActions.ActionId.CHARGE
    ],
    resolveAnimationStatePolicy = PZM_resolveAnimationStatePolicy,
    onAnimationStatePolicy = PZM_onAnimationStatePolicy,
    resumeVanillaOnComplete = true,
    onCancel = PZM_onActionCancel,
    phases = {
        [WreckerActions.PhaseId.WARN] = {
            durationTicks =
                WreckerActions.Config.CHARGE_WARN_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.TRACK_TARGET,
            next = WreckerActions.PhaseId.SPRINT,
            onExit = PZM_onWarnExit,
        },
        [WreckerActions.PhaseId.SPRINT] = {
            durationTicks =
                WreckerActions.Config.CHARGE_SPRINT_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.KEEP,
            next = WreckerActions.PhaseId.RECOVERY,
            onEnter = PZM_onSprintEnter,
        },
        [WreckerActions.PhaseId.RECOVERY] = {
            durationTicks =
                WreckerActions.Config.CHARGE_RECOVERY_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.LOCK_ON_ENTER,
            next = nil,
        },
        [WreckerActions.PhaseId.CRASH_RECOVERY] = {
            durationTicks =
                WreckerActions.Config.CHARGE_CRASH_RECOVERY_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.LOCK_ON_ENTER,
            next = nil,
            onEnter = PZM_onCrashRecoveryEnter,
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
            WreckerActions.ActionId.CHARGE
        )

    if not stateEligible then
        return
    end

    local target =
        Targeting.evaluateVanillaPlayerTarget(
            runtime.zombie,
            triggerCriteria
        )

    if target == nil or target:getVehicle() ~= nil then
        return
    end

    local laneClear = PZM_isChargeLaneClear(runtime.zombie, target)

    if not laneClear then
        return
    end

    MutantAction.startAction(
        runtime,
        WreckerActions.ActionId.CHARGE,
        target
    )
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@return boolean
---@return string|nil
---@return PZMActionCancelMode|nil
local function PZM_canContinue(runtime, action)
    if action.phaseId == WreckerActions.PhaseId.WARN then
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

    if action.phaseId ~= WreckerActions.PhaseId.CRASH_RECOVERY
        and runtime.zombie:isOnFloor() then
        return false,
            "zombie-is-on-floor",
            MutantAction.CancelMode.PRESERVE_VANILLA
    end

    return true, nil, nil
end

---@type PZMMutantController
local Controller = {
    idleUpdateIntervalTicks =
        WreckerActions.Config.IDLE_UPDATE_INTERVAL_TICKS,
    actions = {
        [WreckerActions.ActionId.CHARGE] = ChargeActionDefinition,
    },
    updateIdle = PZM_updateIdle,
    canContinue = PZM_canContinue,
}

WreckerActions.Controller = Controller
WreckerActions.ChargeActionDefinition = ChargeActionDefinition

---@return PZMMutantController|nil
---@return string|nil
function WreckerActions.getController()
    if triggerCriteria == nil then
        return nil, triggerCriteriaError
            or "failed to create Wrecker trigger criteria"
    end

    return Controller, nil
end

---@param runtime PZMMutantRuntime
---@return table
function WreckerActions.getControllerState(runtime)
    return PZM_getControllerState(runtime)
end
