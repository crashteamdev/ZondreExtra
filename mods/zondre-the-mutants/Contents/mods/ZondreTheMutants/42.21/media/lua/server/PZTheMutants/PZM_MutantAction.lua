--[[
    PZM_MutantAction.lua
    Author: SiaCatty

    Server-authoritative action state machine shared by all Mutant types.
]]

require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_Registry"
require "PZTheMutants/PZM_Targeting"
require "PZTheMutants/PZM_ActionStateAdapter"
require "PZTheMutants/PZM_AnimationStatePolicy"

PZTheMutants.MutantAction = PZTheMutants.MutantAction or {}

local MutantAction = PZTheMutants.MutantAction
local Registry = PZTheMutants.Registry
local Targeting = PZTheMutants.Targeting
local ActionStateAdapter = PZTheMutants.ActionStateAdapter
local Logger = PZTheMutants.Logger
local ActiveMutants = PZTheMutants.ActiveMutants

local LOG_SOURCE = "MutantAction"
local MAX_TRANSITIONS_PER_UPDATE = 16
local MIN_DIRECTION_LENGTH_SQUARED = 0.000001
local DEFAULT_IDLE_UPDATE_INTERVAL_TICKS = 6

---@enum PZMMovementPolicy
MutantAction.MovementPolicy = {
    KEEP = "keep",
    LOCKED = "locked",
}

---@enum PZMFacingPolicy
MutantAction.FacingPolicy = {
    KEEP = "keep",
    TRACK_TARGET = "track-target",
    LOCK_ON_ENTER = "lock-on-enter",
}

---@enum PZMActionCancelMode
MutantAction.CancelMode = {
    RESUME_VANILLA = "resume-vanilla",
    PRESERVE_VANILLA = "preserve-vanilla",
}

---@enum PZMAnimationStatePolicy
MutantAction.AnimationStatePolicy =
    PZTheMutants.AnimationStatePolicy

---@enum PZMActionTargetPolicy
MutantAction.TargetPolicy = {
    SNAPSHOT = "snapshot",
    FOLLOW_VANILLA_PLAYER = "follow-vanilla-player",
}

---@enum PZMActionLifecycleEventType
MutantAction.Event = {
    ACTION_STARTED = "action-started",
    PHASE_CHANGED = "phase-changed",
    ACTION_COMPLETED = "action-completed",
    ACTION_CANCELLED = "action-cancelled",
    ACTION_FAILED = "action-failed",
    ACTION_REMOVED = "action-removed",
}

MutantAction.controllers = MutantAction.controllers or {}
MutantAction.clockTicks = tonumber(MutantAction.clockTicks) or 0
MutantAction.idleSchedule = MutantAction.idleSchedule or {}
MutantAction.lifecycleListeners = MutantAction.lifecycleListeners or {}
MutantAction.started = MutantAction.started or false

local Controllers = MutantAction.controllers
local IdleSchedule = MutantAction.idleSchedule
local LifecycleListeners = MutantAction.lifecycleListeners
local validatedDefinitions = {}
local runtimeBuffer = {}

---@class PZMMutantController
---@field actions table<string, PZMMutantActionDefinition>
---@field idleUpdateIntervalTicks number|nil
---@field updateIdle fun(runtime: PZMMutantRuntime, deltaTicks: number)|nil
---@field canContinue fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime): boolean, string|nil, PZMActionCancelMode|nil

---@class PZMMutantActionPhaseDefinition
---@field durationTicks number
---@field movement PZMMovementPolicy|nil
---@field facing PZMFacingPolicy|nil
---@field next string|nil
---@field onEnter fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime, phase: PZMMutantActionPhaseDefinition)|nil
---@field onUpdate fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime, phase: PZMMutantActionPhaseDefinition, deltaTicks: number)|nil
---@field onExit fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime, phase: PZMMutantActionPhaseDefinition, reason: string)|nil

---@class PZMMutantActionDefinition
---@field id string
---@field oneTime boolean|nil True/default for finite phase-chain actions; false for persistent actions
---@field initialPhase string
---@field phases table<string, PZMMutantActionPhaseDefinition>
---@field startAnimationStates table<string, boolean> Canonical ActionContext state names from which this action may start
---@field continueAnimationStates table<string, boolean> Canonical ActionContext state names in which this action may remain active
---@field resolveAnimationStatePolicy fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime, stateName: string): PZMAnimationStatePolicy|nil Optional phase-aware resolver; nil yields to vanilla
---@field onAnimationStatePolicy fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime, stateName: string, policy: PZMAnimationStatePolicy)|nil Handles non-HOLD policies before the normal phase policy update
---@field targetPolicy PZMActionTargetPolicy|nil
---@field resumeVanillaOnComplete boolean|nil
---@field allowCrawler boolean|nil Whether crawling zombies may use this action
---@field allowOnFloor boolean|nil Whether a non-crawler on-floor zombie may keep this action
---@field onStart fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime)|nil
---@field onComplete fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime)|nil
---@field onCancel fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime, reason: string)|nil

---@class PZMMutantActionRuntime
---@field definition PZMMutantActionDefinition
---@field id string
---@field sequence integer
---@field context table
---@field target IsoGameCharacter|nil
---@field phaseId string
---@field phase PZMMutantActionPhaseDefinition
---@field elapsedTicks number
---@field durationTicks number
---@field startedAtTicks number
---@field phaseStartedAtTicks number
---@field totalDurationTicks number
---@field lockedFacingX number|nil
---@field lockedFacingY number|nil
---@field movementOverrideActive boolean
---@field movementStateLease PZMActionStateLease|nil
---@field phaseEntered boolean
---@field phaseExited boolean
---@field cancelHookCalled boolean
---@field zombieOnlineId integer
---@field lifecycleStarted boolean
---@field requestedPhaseId string|nil
---@field requestedPhaseReason string|nil
---@field requestedCompletionReason string|nil
---@field requestedCompletionAtTicks number|nil

---@class PZMActionLifecycleEvent
---@field type PZMActionLifecycleEventType
---@field occurredAtTicks number
---@field runtime PZMMutantRuntime
---@field action PZMMutantActionRuntime
---@field runtimeId integer
---@field mutantType string
---@field zombie IsoZombie
---@field zombieOnlineId integer
---@field actionId string
---@field actionSequence integer
---@field transitionSequence integer
---@field phaseId string
---@field phaseStartedAtTicks number
---@field elapsedTicks number
---@field durationTicks number
---@field previousPhaseId string|nil
---@field reason string|nil

---@alias PZMActionLifecycleListener fun(event: PZMActionLifecycleEvent)

---@param value unknown
---@return boolean
local function PZM_isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

---@param message unknown
---@return string
local function PZM_errorHandler(message)
    local errorText = tostring(message)

    if type(debug) == "table"
        and type(debug.traceback) == "function" then
        return debug.traceback(errorText, 2)
    end

    return errorText
end

---@param callback function
---@return boolean
---@return unknown
local function PZM_protectedCall(callback)
    local succeeded, result = pcall(callback)

    if not succeeded then
        return false, PZM_errorHandler(result)
    end

    return true, result
end

---@param eventType PZMActionLifecycleEventType
---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param reason string|nil
---@param previousPhaseId string|nil
---@param occurredAtTicks number|nil
local function PZM_notifyLifecycleListeners(
    eventType,
    runtime,
    action,
    reason,
    previousPhaseId,
    occurredAtTicks
)
    ---@type PZMActionLifecycleEvent
    local event = {
        type = eventType,
        occurredAtTicks = occurredAtTicks
            or MutantAction.clockTicks,
        runtime = runtime,
        action = action,
        runtimeId = runtime.runtimeId,
        mutantType = runtime.mutantType,
        zombie = runtime.zombie,
        zombieOnlineId = action.zombieOnlineId,
        actionId = action.id,
        actionSequence = action.sequence,
        transitionSequence = runtime.transitionSequence,
        phaseId = action.phaseId,
        phaseStartedAtTicks = action.phaseStartedAtTicks,
        elapsedTicks = action.elapsedTicks,
        durationTicks = action.durationTicks,
        previousPhaseId = previousPhaseId,
        reason = reason,
    }

    Logger.debug(
        LOG_SOURCE,
        "Action lifecycle event: event=%s runtimeId=%s mutantType=%s onlineId=%s action=%s actionSequence=%s transitionSequence=%s phase=%s reason=%s",
        tostring(event.type),
        tostring(event.runtimeId),
        tostring(event.mutantType),
        tostring(event.zombieOnlineId),
        tostring(event.actionId),
        tostring(event.actionSequence),
        tostring(event.transitionSequence),
        tostring(event.phaseId),
        tostring(event.reason or "none")
    )

    for listenerName, listener in pairs(LifecycleListeners) do
        local succeeded, errorMessage = pcall(listener, event)

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "Action lifecycle listener failed: listener=%s event=%s runtimeId=%s mutantType=%s error=%s",
                tostring(listenerName),
                tostring(event.type),
                tostring(event.runtimeId),
                tostring(event.mutantType),
                tostring(errorMessage)
            )
        end
    end
end

---Registers or replaces one lifecycle listener by name.
---Listener failures are isolated from the authoritative action runtime.
---@param listenerName string
---@param listener PZMActionLifecycleListener
---@return boolean
function MutantAction.addLifecycleListener(listenerName, listener)
    if type(listenerName) ~= "string"
        or listenerName == ""
        or type(listener) ~= "function" then
        return false
    end

    LifecycleListeners[listenerName] = listener

    return true
end

---@param listenerName string
---@return boolean
function MutantAction.removeLifecycleListener(listenerName)
    if type(listenerName) ~= "string"
        or LifecycleListeners[listenerName] == nil then
        return false
    end

    LifecycleListeners[listenerName] = nil

    return true
end

---@param ... unknown
---@return table
local function PZM_pack(...)
    return {
        n = select("#", ...),
        ...,
    }
end

---@param runtime PZMMutantRuntime
---@param scope string
---@param hook function
---@param ... unknown
local function PZM_callHook(runtime, scope, hook, ...)
    runtime.actionCallbackScope = scope

    local results = PZM_pack(hook(...))

    runtime.actionCallbackScope = nil

    return unpack(results, 1, results.n)
end

---@param owner table
---@param fieldName string
---@param label string
---@return string|nil
local function PZM_validateHook(owner, fieldName, label)
    local hook = owner[fieldName]

    if hook ~= nil and type(hook) ~= "function" then
        return label .. "." .. fieldName .. " must be a function"
    end

    return nil
end

---@param eligibleStates table<string, boolean>|nil
---@param fieldName string
---@return string|nil
local function PZM_validateAnimationStates(eligibleStates, fieldName)
    if type(eligibleStates) ~= "table" then
        return "definition." .. fieldName .. " must be a table"
    end

    local stateCount = 0

    for stateName, enabled in pairs(eligibleStates) do
        local normalizedName =
            ActionStateAdapter.normalizeAnimationStateName(stateName)

        if normalizedName == nil then
            return "definition." .. fieldName
                .. " has an invalid state name"
        end

        if normalizedName ~= stateName then
            return "definition." .. fieldName
                .. " must use canonical lowercase base names: "
                .. tostring(stateName)
        end

        if enabled ~= true then
            return "definition." .. fieldName
                .. " entries must be true: "
                .. tostring(stateName)
        end

        stateCount = stateCount + 1
    end

    if stateCount == 0 then
        return "definition." .. fieldName .. " must not be empty"
    end

    return nil
end

---@param definition PZMMutantActionDefinition
---@return boolean
---@return string|nil
local function PZM_validateDefinition(definition)
    if type(definition) ~= "table" then
        return false, "definition must be a table"
    end

    local cached = validatedDefinitions[definition]

    if cached ~= nil then
        return cached.valid, cached.reason
    end

    local reason = nil

    if type(definition.id) ~= "string" or definition.id == "" then
        reason = "definition.id must be a non-empty string"
    elseif definition.oneTime ~= nil
        and type(definition.oneTime) ~= "boolean" then
        reason = "definition.oneTime must be a boolean"
    elseif definition.allowCrawler ~= nil
        and type(definition.allowCrawler) ~= "boolean" then
        reason = "definition.allowCrawler must be a boolean"
    elseif definition.allowOnFloor ~= nil
        and type(definition.allowOnFloor) ~= "boolean" then
        reason = "definition.allowOnFloor must be a boolean"
    elseif type(definition.initialPhase) ~= "string"
        or definition.initialPhase == "" then
        reason = "definition.initialPhase must be a non-empty string"
    elseif type(definition.phases) ~= "table" then
        reason = "definition.phases must be a table"
    elseif definition.phases[definition.initialPhase] == nil then
        reason = "definition.initialPhase does not exist in phases"
    elseif definition.targetPolicy ~= nil
        and definition.targetPolicy ~= MutantAction.TargetPolicy.SNAPSHOT
        and definition.targetPolicy
            ~= MutantAction.TargetPolicy.FOLLOW_VANILLA_PLAYER then
        reason = "definition.targetPolicy is invalid"
    else
        reason = PZM_validateAnimationStates(
            definition.startAnimationStates,
            "startAnimationStates"
        )
            or PZM_validateAnimationStates(
                definition.continueAnimationStates,
                "continueAnimationStates"
            )
            or PZM_validateHook(
                definition,
                "resolveAnimationStatePolicy",
                "definition"
            )
            or PZM_validateHook(
                definition,
                "onAnimationStatePolicy",
                "definition"
            )
            or PZM_validateHook(definition, "onStart", "definition")
            or PZM_validateHook(definition, "onComplete", "definition")
            or PZM_validateHook(definition, "onCancel", "definition")
    end

    if reason == nil then
        for phaseId, phase in pairs(definition.phases) do
            local label = "phases[" .. tostring(phaseId) .. "]"

            if type(phaseId) ~= "string" or phaseId == "" then
                reason = "phase IDs must be non-empty strings"
            elseif type(phase) ~= "table" then
                reason = label .. " must be a table"
            elseif not PZM_isFiniteNumber(phase.durationTicks)
                or phase.durationTicks <= 0 then
                reason = label .. ".durationTicks must be greater than zero"
            elseif phase.movement ~= nil
                and phase.movement ~= MutantAction.MovementPolicy.KEEP
                and phase.movement ~= MutantAction.MovementPolicy.LOCKED then
                reason = label .. ".movement is invalid"
            elseif phase.facing ~= nil
                and phase.facing ~= MutantAction.FacingPolicy.KEEP
                and phase.facing ~= MutantAction.FacingPolicy.TRACK_TARGET
                and phase.facing ~= MutantAction.FacingPolicy.LOCK_ON_ENTER then
                reason = label .. ".facing is invalid"
            elseif phase.next ~= nil
                and definition.phases[phase.next] == nil then
                reason = label .. ".next does not exist in phases"
            else
                reason = PZM_validateHook(phase, "onEnter", label)
                    or PZM_validateHook(phase, "onUpdate", label)
                    or PZM_validateHook(phase, "onExit", label)
            end

            if reason ~= nil then
                break
            end
        end
    end

    local totalDurationTicks = nil

    if reason == nil then
        local visited = {}
        local phaseId = definition.initialPhase
        local total = 0

        while phaseId ~= nil do
            if visited[phaseId] then
                reason = "action phase chain contains a cycle at: "
                    .. tostring(phaseId)
                break
            end

            visited[phaseId] = true

            local phase = definition.phases[phaseId]

            if phase == nil then
                reason = "action phase chain references missing phase: "
                    .. tostring(phaseId)
                break
            end

            total = total + phase.durationTicks
            phaseId = phase.next
        end

        if reason == nil then
            totalDurationTicks = total
        end
    end

    local result = {
        valid = reason == nil,
        reason = reason,
        totalDurationTicks = totalDurationTicks,
    }

    validatedDefinitions[definition] = result

    return result.valid, result.reason
end

---@param zombie IsoZombie|nil
---@param eligibleStates table<string, boolean>
---@param eligibilityLabel string
---@param allowCrawler boolean
---@param allowOnFloor boolean
---@return boolean
---@return string|nil
---@return string|nil
local function PZM_isAnimationStateEligible(
    zombie,
    eligibleStates,
    eligibilityLabel,
    allowCrawler,
    allowOnFloor
)
    if zombie == nil then
        return false, "zombie is unavailable", nil
    end

    if zombie:isCrawling() then
        if allowCrawler ~= true then
            return false, "crawler is not action-eligible", nil
        end

    elseif zombie:isOnFloor() and allowOnFloor ~= true then
        return false, "zombie is on floor", nil
    end

    local stateName =
        ActionStateAdapter.getCurrentAnimationStateName(zombie)

    if stateName == nil then
        return false, "current animation state is unavailable", nil
    end

    if eligibleStates[stateName] ~= true then
        return false,
            "animation state cannot " .. eligibilityLabel .. ": "
                .. stateName,
            stateName
    end

    return true, nil, stateName
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_holdMovement(runtime, action)
    local zombie = runtime.zombie

    if not action.movementOverrideActive then
        local lease, acquireReason =
            ActionStateAdapter.acquire(zombie)

        if lease == nil then
            error(
                "cannot acquire Lua-only movement hold: "
                    .. tostring(acquireReason)
            )
        end

        action.movementStateLease = lease
        action.movementOverrideActive = true
    end

    local applied, applyReason = ActionStateAdapter.apply(
        zombie,
        action.movementStateLease
    )

    if not applied and applyReason ~= "vanilla-state-interrupted" then
        error(
            "cannot apply Lua-only movement hold: "
                .. tostring(applyReason)
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime|nil
---@param resumeVanilla boolean|nil
local function PZM_restoreMovement(runtime, action, resumeVanilla)
    if action == nil or not action.movementOverrideActive then
        return
    end

    action.movementOverrideActive = false

    if not Registry.isWorldValid(runtime.zombie) then
        return
    end

    ActionStateAdapter.releaseAuthority(
        runtime.zombie,
        action.movementStateLease,
        resumeVanilla
    )
    action.movementStateLease = nil
end

---@param action PZMMutantActionRuntime
---@return boolean
local function PZM_hasUsableTarget(action)
    local target = action.target

    return target ~= nil
        and not target:isDead()
        and target:getCurrentSquare() ~= nil
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@return boolean
local function PZM_syncActionTarget(runtime, action)
    if action.definition.targetPolicy
        ~= MutantAction.TargetPolicy.FOLLOW_VANILLA_PLAYER then
        return true
    end

    local target = Targeting.getVanillaPlayerTarget(runtime.zombie)

    if target == nil then
        return false
    end

    action.target = target

    return true
end

---@param zombie IsoZombie
---@param action PZMMutantActionRuntime
---@return boolean
local function PZM_faceTarget(zombie, action)
    if not PZM_hasUsableTarget(action) then
        return false
    end

    local dx = action.target:getX() - zombie:getX()
    local dy = action.target:getY() - zombie:getY()
    local lengthSquared = dx * dx + dy * dy

    if lengthSquared <= MIN_DIRECTION_LENGTH_SQUARED then
        return false
    end

    local inverseLength = 1 / math.sqrt(lengthSquared)

    zombie:setTargetAndCurrentDirection(
        dx * inverseLength,
        dy * inverseLength
    )

    return true
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_applyPhasePolicy(runtime, action)
    local zombie = runtime.zombie
    local phase = action.phase

    if phase.movement == MutantAction.MovementPolicy.LOCKED then
        PZM_holdMovement(runtime, action)
    else
        PZM_restoreMovement(runtime, action, true)
    end

    if phase.facing == MutantAction.FacingPolicy.TRACK_TARGET then
        PZM_faceTarget(zombie, action)
    elseif phase.facing == MutantAction.FacingPolicy.LOCK_ON_ENTER then
        if action.lockedFacingX == nil then
            PZM_faceTarget(zombie, action)

            local direction = zombie:getForwardDirection()

            action.lockedFacingX = direction:getX()
            action.lockedFacingY = direction:getY()
        end

        zombie:setTargetAndCurrentDirection(
            action.lockedFacingX,
            action.lockedFacingY
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime|nil
local function PZM_resumeVanilla(runtime, action)
    -- Resolve the Java state currently requested by the still-running vanilla ActionContext. 
    -- This resumes through the normal state's enter() path without clearing or rebuilding the vanilla target/path.
    PZM_restoreMovement(
        runtime,
        action or runtime.action,
        true
    )
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param reason string
local function PZM_cleanupFailedAction(runtime, action, reason)
    if action.phaseEntered
        and not action.phaseExited
        and type(action.phase.onExit) == "function" then
        action.phaseExited = true

        pcall(
            action.phase.onExit,
            runtime,
            action,
            action.phase,
            reason
        )
    end

    if not action.cancelHookCalled
        and type(action.definition.onCancel) == "function" then
        action.cancelHookCalled = true

        pcall(
            action.definition.onCancel,
            runtime,
            action,
            reason
        )
    end
end

---@param runtime PZMMutantRuntime
---@param errorMessage unknown
local function PZM_failRuntime(runtime, errorMessage)
    local action = runtime.action
    local errorText = tostring(errorMessage)

    if runtime.actionCallbackScope ~= nil then
        errorText = runtime.actionCallbackScope .. ": " .. errorText
    end

    if action ~= nil then
        PZM_cleanupFailedAction(runtime, action, "internal-error")
    end

    runtime.action = nil
    runtime.actionCallbackScope = nil
    runtime.customBehaviorDisabled = true
    runtime.customBehaviorError = errorText
    runtime.transitionSequence = (runtime.transitionSequence or 0) + 1

    if action ~= nil then
        pcall(PZM_resumeVanilla, runtime, action)
    end

    Logger.error(
        LOG_SOURCE,
        "Disabled custom behavior for runtimeId=%s mutantType=%s error=%s",
        tostring(runtime.runtimeId),
        tostring(runtime.mutantType),
        errorText
    )

    if action ~= nil and action.lifecycleStarted then
        PZM_notifyLifecycleListeners(
            MutantAction.Event.ACTION_FAILED,
            runtime,
            action,
            errorText,
            nil,
            MutantAction.clockTicks
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_enterPhase(runtime, action)
    action.phaseEntered = true
    action.phaseExited = false
    action.lockedFacingX = nil
    action.lockedFacingY = nil

    PZM_applyPhasePolicy(runtime, action)

    if type(action.phase.onEnter) == "function" then
        PZM_callHook(
            runtime,
            action.id .. "." .. action.phaseId .. ".onEnter",
            action.phase.onEnter,
            runtime,
            action,
            action.phase
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param reason string
local function PZM_exitPhase(runtime, action, reason)
    if action.phaseExited then
        return
    end

    action.phaseExited = true

    if type(action.phase.onExit) == "function" then
        PZM_callHook(
            runtime,
            action.id .. "." .. action.phaseId .. ".onExit",
            action.phase.onExit,
            runtime,
            action,
            action.phase,
            reason
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_completeAction(runtime, action, completedAtTicks)
    completedAtTicks = completedAtTicks
        or (action.phaseStartedAtTicks + action.durationTicks)

    if type(action.definition.onComplete) == "function" then
        PZM_callHook(
            runtime,
            action.id .. ".onComplete",
            action.definition.onComplete,
            runtime,
            action
        )
    end

    if action.definition.resumeVanillaOnComplete ~= false then
        PZM_resumeVanilla(runtime)
    end

    runtime.action = nil
    runtime.transitionSequence = runtime.transitionSequence + 1

    if action.lifecycleStarted then
        PZM_notifyLifecycleListeners(
            MutantAction.Event.ACTION_COMPLETED,
            runtime,
            action,
            "completed",
            nil,
            completedAtTicks
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param nextPhaseId string
---@param phaseStartedAtTicks number
local function PZM_transitionPhase(
    runtime,
    action,
    nextPhaseId,
    phaseStartedAtTicks
)
    local previousPhaseId = action.phaseId

    action.phaseId = nextPhaseId
    action.phase = action.definition.phases[nextPhaseId]
    action.elapsedTicks = 0
    action.durationTicks = action.phase.durationTicks
    action.phaseStartedAtTicks = phaseStartedAtTicks
    action.requestedPhaseId = nil
    action.requestedPhaseReason = nil

    -- Rebuild the remaining timeline from the phase actually selected. 
    -- This keeps client progress valid for actions with an explicitly requested alternate phase, while leaving ordinary linear chains unchanged.
    local remainingDurationTicks = 0
    local remainingPhaseId = nextPhaseId
    local visited = {}

    while remainingPhaseId ~= nil and not visited[remainingPhaseId] do
        visited[remainingPhaseId] = true

        local remainingPhase = action.definition.phases[remainingPhaseId]

        if remainingPhase == nil then
            break
        end

        remainingDurationTicks = remainingDurationTicks
            + remainingPhase.durationTicks
        remainingPhaseId = remainingPhase.next
    end

    action.totalDurationTicks = math.max(
        1,
        phaseStartedAtTicks
            - action.startedAtTicks
            + remainingDurationTicks
    )
    runtime.transitionSequence = runtime.transitionSequence + 1

    PZM_enterPhase(runtime, action)

    if action.lifecycleStarted then
        PZM_notifyLifecycleListeners(
            MutantAction.Event.PHASE_CHANGED,
            runtime,
            action,
            nil,
            previousPhaseId,
            phaseStartedAtTicks
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param deltaTicks number
local function PZM_updateAction(runtime, action, deltaTicks)
    -- Persistent actions use the normal lifecycle and presentation path, but remain in their current phase until cancelled by animation eligibility or controller logic. 
    -- durationTicks does not determine their lifetime.
    if action.definition.oneTime == false then
        PZM_applyPhasePolicy(runtime, action)

        if type(action.phase.onUpdate) == "function" then
            PZM_callHook(
                runtime,
                action.id .. "." .. action.phaseId .. ".onUpdate",
                action.phase.onUpdate,
                runtime,
                action,
                action.phase,
                deltaTicks
            )
        end

        return
    end

    local remainingTicks = deltaTicks
    local transitionCount = 0

    while remainingTicks > 0 and runtime.action == action do
        transitionCount = transitionCount + 1

        if transitionCount > MAX_TRANSITIONS_PER_UPDATE then
            error("too many phase transitions in one update")
        end

        PZM_applyPhasePolicy(runtime, action)

        local availableTicks = action.durationTicks - action.elapsedTicks
        local consumedTicks = math.min(remainingTicks, availableTicks)

        if type(action.phase.onUpdate) == "function" then
            PZM_callHook(
                runtime,
                action.id .. "." .. action.phaseId .. ".onUpdate",
                action.phase.onUpdate,
                runtime,
                action,
                action.phase,
                consumedTicks
            )
        end

        action.elapsedTicks = action.elapsedTicks + consumedTicks
        remainingTicks = remainingTicks - consumedTicks

        if action.requestedCompletionReason ~= nil then
            local completionReason = action.requestedCompletionReason
            local completionAtTicks = action.requestedCompletionAtTicks
                or (MutantAction.clockTicks - remainingTicks)

            PZM_exitPhase(runtime, action, completionReason)
            PZM_completeAction(runtime, action, completionAtTicks)
            return
        end

        local requestedPhaseId = action.requestedPhaseId

        if requestedPhaseId ~= nil then
            local requestedReason = action.requestedPhaseReason
                or "requested"

            PZM_exitPhase(runtime, action, requestedReason)
            PZM_transitionPhase(
                runtime,
                action,
                requestedPhaseId,
                MutantAction.clockTicks - remainingTicks
            )
        elseif action.elapsedTicks >= action.durationTicks then
            local nextPhaseId = action.phase.next

            PZM_exitPhase(runtime, action, "completed")

            if nextPhaseId == nil then
                PZM_completeAction(runtime, action)
            else
                PZM_transitionPhase(
                    runtime,
                    action,
                    nextPhaseId,
                    MutantAction.clockTicks - remainingTicks
                )
            end
        end
    end
end

---@param mutantType string
---@param controller PZMMutantController
---@return boolean
---@return string|nil
function MutantAction.registerController(mutantType, controller)
    if type(mutantType) ~= "string" or mutantType == "" then
        return false, "mutantType must be a non-empty string"
    end

    if type(controller) ~= "table" or type(controller.actions) ~= "table" then
        return false, "controller.actions must be a table"
    end

    if controller.speedType ~= nil and type(controller.speedType) ~= "number" then
        return false, "controller.speedType must be a number"
    end

    if controller.updateIdle ~= nil
        and type(controller.updateIdle) ~= "function" then
        return false, "controller.updateIdle must be a function"
    end

    if controller.canContinue ~= nil
        and type(controller.canContinue) ~= "function" then
        return false, "controller.canContinue must be a function"
    end

    if controller.idleUpdateIntervalTicks ~= nil
        and (
            not PZM_isFiniteNumber(controller.idleUpdateIntervalTicks)
            or controller.idleUpdateIntervalTicks <= 0
        ) then
        return false, "controller.idleUpdateIntervalTicks must be greater than zero"
    end

    for actionId, definition in pairs(controller.actions) do
        local valid, reason = PZM_validateDefinition(definition)

        if not valid then
            return false, "action " .. tostring(actionId) .. ": " .. reason
        end

        if actionId ~= definition.id then
            return false, "action table key must match definition.id: "
                .. tostring(actionId)
        end
    end

    Controllers[mutantType] = controller

    return true, nil
end

---@param mutantType string
---@return PZMMutantController|nil
function MutantAction.getController(mutantType)
    return Controllers[mutantType]
end

---Checks whether one action may start from the zombie's current animation state. 
---This is intentionally separate from targeting so subtype controllers can reject an ineligible state before performing distance or LOS work.
---@param runtime PZMMutantRuntime
---@param actionId string
---@return boolean
---@return string|nil
---@return string|nil currentStateName
function MutantAction.isActionStartStateEligible(runtime, actionId)
    if runtime == nil then
        return false, "runtime is nil", nil
    end

    local controller = Controllers[runtime.mutantType]
    local definition = controller
        and controller.actions[actionId]
        or nil

    if definition == nil then
        return false, "unknown action: " .. tostring(actionId), nil
    end

    local valid, reason = PZM_validateDefinition(definition)

    if not valid then
        return false, reason, nil
    end

    return PZM_isAnimationStateEligible(
        runtime.zombie,
        definition.startAnimationStates,
        "start action",
        definition.allowCrawler,
        definition.allowOnFloor
    )
end

---Checks whether an active action may continue in the zombie's current animation state.
---@param runtime PZMMutantRuntime
---@param actionId string
---@return boolean
---@return string|nil
---@return string|nil currentStateName
function MutantAction.isActionContinuationStateEligible(runtime, actionId)
    if runtime == nil then
        return false, "runtime is nil", nil
    end

    local controller = Controllers[runtime.mutantType]
    local definition = controller
        and controller.actions[actionId]
        or nil

    if definition == nil then
        return false, "unknown action: " .. tostring(actionId), nil
    end

    local valid, reason = PZM_validateDefinition(definition)

    if not valid then
        return false, reason, nil
    end

    return PZM_isAnimationStateEligible(
        runtime.zombie,
        definition.continueAnimationStates,
        "continue action",
        definition.allowCrawler,
        definition.allowOnFloor
    )
end

---Starts one action at elapsed tick zero.
---The new action is not advanced until the next framework update.
---@param runtime PZMMutantRuntime
---@param actionId string
---@param target IsoGameCharacter|nil
---@param context table|nil
---@return boolean
---@return string|nil
function MutantAction.startAction(runtime, actionId, target, context)
    if runtime and PZTheMutants.ZondreForeign.isClaimed(runtime.zombie) then
        return false, "foreign-owner"
    end
    if runtime == nil or Registry.get(runtime.zombie) ~= runtime then
        return false, "runtime is not registered"
    end

    -- This may be duplicate guard at the moment. But no performance cost.
    if isServer() and runtime.zombie:getOnlineID() == -1 then
        return false, "zombie onlineId is unavailable"
    end

    if runtime.customBehaviorDisabled then
        return false, "custom behavior is disabled"
    end

    if runtime.action ~= nil then
        return false, "an action is already active"
    end

    local controller = Controllers[runtime.mutantType]
    local definition = controller
        and controller.actions[actionId]
        or nil

    if definition == nil then
        return false, "unknown action: " .. tostring(actionId)
    end

    local valid, reason = PZM_validateDefinition(definition)

    if not valid then
        return false, reason
    end

    local stateEligible, stateReason =
        PZM_isAnimationStateEligible(
            runtime.zombie,
            definition.startAnimationStates,
            "start action",
            definition.allowCrawler,
            definition.allowOnFloor
        )

    if not stateEligible then
        return false, stateReason
    end

    if definition.targetPolicy
        == MutantAction.TargetPolicy.FOLLOW_VANILLA_PLAYER then
        target = Targeting.getVanillaPlayerTarget(runtime.zombie)

        if target == nil then
            return false, "vanilla player target is unavailable"
        end
    end

    runtime.actionSequence = runtime.actionSequence + 1
    runtime.transitionSequence = runtime.transitionSequence + 1

    local initialPhase = definition.phases[definition.initialPhase]

    ---@type PZMMutantActionRuntime
    local action = {
        definition = definition,
        id = definition.id,
        sequence = runtime.actionSequence,
        context = context or {},
        target = target,
        phaseId = definition.initialPhase,
        phase = initialPhase,
        elapsedTicks = 0,
        durationTicks = initialPhase.durationTicks,
        startedAtTicks = MutantAction.clockTicks,
        phaseStartedAtTicks = MutantAction.clockTicks,
        totalDurationTicks = validatedDefinitions[definition].totalDurationTicks,
        lockedFacingX = nil,
        lockedFacingY = nil,
        movementOverrideActive = false,
        movementStateLease = nil,
        phaseEntered = false,
        phaseExited = false,
        cancelHookCalled = false,
        zombieOnlineId = runtime.zombie:getOnlineID(),
        lifecycleStarted = false,
        requestedPhaseId = nil,
        requestedPhaseReason = nil,
        requestedCompletionReason = nil,
        requestedCompletionAtTicks = nil,
    }

    runtime.action = action

    local succeeded, errorMessage = PZM_protectedCall(function()
        if type(definition.onStart) == "function" then
            PZM_callHook(
                runtime,
                action.id .. ".onStart",
                definition.onStart,
                runtime,
                action
            )
        end

        PZM_enterPhase(runtime, action)
    end)

    if not succeeded then
        PZM_failRuntime(runtime, errorMessage)
        return false, tostring(errorMessage)
    end

    action.lifecycleStarted = true

    PZM_notifyLifecycleListeners(
        MutantAction.Event.ACTION_STARTED,
        runtime,
        action,
        nil,
        nil,
        action.startedAtTicks
    )

    return true, nil
end

---Requests successful completion of the current finite action at the next authoritative update boundary. 
---This is distinct from cancellation: onComplete, vanilla resume, and ACTION_COMPLETED lifecycle semantics are preserved.
---@param runtime PZMMutantRuntime
---@param reason string|nil
---@return boolean
---@return string|nil
function MutantAction.requestActionCompletion(runtime, reason)
    if type(runtime) ~= "table"
        or type(runtime.action) ~= "table" then
        return false, "action is not active"
    end

    local action = runtime.action

    if action.definition.oneTime == false then
        return false, "persistent actions cannot request completion"
    end

    if action.requestedCompletionReason ~= nil then
        return true, nil
    end

    action.requestedCompletionReason = tostring(
        reason or "requested-completion"
    )
    action.requestedCompletionAtTicks = MutantAction.clockTicks

    return true, nil
end

---Requests an alternate phase transition at the end of the current action update slice. 
---Delaying the transition until the update loop regains control keeps phase hooks, elapsed time, lifecycle events, and network ordering on the same path as an ordinary phase completion.
---@param runtime PZMMutantRuntime
---@param nextPhaseId string
---@param reason string|nil
---@return boolean
---@return string|nil
function MutantAction.requestPhaseTransition(
    runtime,
    nextPhaseId,
    reason
)
    if type(runtime) ~= "table"
        or type(runtime.action) ~= "table" then
        return false, "action is not active"
    end

    local action = runtime.action

    if action.definition.oneTime == false then
        return false, "persistent actions cannot request a phase transition"
    end

    if type(nextPhaseId) ~= "string"
        or action.definition.phases[nextPhaseId] == nil then
        return false, "requested phase does not exist"
    end

    if nextPhaseId == action.phaseId then
        return false, "requested phase is already active"
    end

    if action.requestedPhaseId ~= nil then
        if action.requestedPhaseId == nextPhaseId then
            return true, nil
        end

        return false, "a different phase transition is already requested"
    end

    action.requestedPhaseId = nextPhaseId
    action.requestedPhaseReason = tostring(reason or "requested")

    return true, nil
end

---@param runtime PZMMutantRuntime
---@param reason string|nil
---@param mode PZMActionCancelMode|nil
---@return boolean
function MutantAction.cancelAction(runtime, reason, mode)
    if runtime == nil or runtime.action == nil then
        return false
    end

    local action = runtime.action
    local cancelReason = reason or "cancelled"
    local cancelMode = mode

    if cancelMode ~= MutantAction.CancelMode.PRESERVE_VANILLA then
        cancelMode = MutantAction.CancelMode.RESUME_VANILLA
    end

    local succeeded, errorMessage = PZM_protectedCall(function()
        PZM_exitPhase(runtime, action, cancelReason)

        if type(action.definition.onCancel) == "function" then
            action.cancelHookCalled = true

            PZM_callHook(
                runtime,
                action.id .. ".onCancel",
                action.definition.onCancel,
                runtime,
                action,
                cancelReason
            )
        end

        if cancelMode == MutantAction.CancelMode.RESUME_VANILLA then
            PZM_resumeVanilla(runtime)
        else
            -- A vanilla reaction state has already taken ownership. Release
            -- the bookkeeping without changing that state again.
            PZM_restoreMovement(runtime, action, false)
        end
    end)

    if not succeeded then
        PZM_failRuntime(runtime, errorMessage)
        return false
    end

    runtime.action = nil
    runtime.transitionSequence = runtime.transitionSequence + 1

    if action.lifecycleStarted then
        PZM_notifyLifecycleListeners(
            MutantAction.Event.ACTION_CANCELLED,
            runtime,
            action,
            cancelReason,
            nil,
            MutantAction.clockTicks
        )
    end

    return true
end

---@param runtime PZMMutantRuntime
---@param deltaTicks number
---@param controller PZMMutantController|nil
local function PZM_updateRuntimeUnsafe(runtime, deltaTicks, controller)
    if PZTheMutants.ZondreForeign.isClaimed(runtime.zombie) then return end
    if runtime.customBehaviorDisabled then
        return
    end

    if controller == nil then
        return
    end

    local action = runtime.action

    if action == nil then
        if type(controller.updateIdle) == "function" then
            PZM_callHook(
                runtime,
                runtime.mutantType .. ".updateIdle",
                controller.updateIdle,
                runtime,
                deltaTicks
            )
        end

        return
    end

    if action.requestedCompletionReason ~= nil then
        local completionReason = action.requestedCompletionReason
        local completionAtTicks = action.requestedCompletionAtTicks
            or MutantAction.clockTicks

        PZM_exitPhase(runtime, action, completionReason)
        PZM_completeAction(runtime, action, completionAtTicks)
        return
    end

    local stateEligible, stateReason, stateName =
        PZM_isAnimationStateEligible(
            runtime.zombie,
            action.definition.continueAnimationStates,
            "continue action",
            action.definition.allowCrawler,
            action.definition.allowOnFloor
        )

    local policyResolver =
        action.definition.resolveAnimationStatePolicy

    if not stateEligible then
        if type(policyResolver) == "function" then
            PZM_restoreMovement(runtime, action, true)
        end

        MutantAction.cancelAction(
            runtime,
            stateReason or "animation-state-cannot-continue",
            MutantAction.CancelMode.PRESERVE_VANILLA
        )

        return
    end

    if type(policyResolver) == "function" then
        local statePolicy = PZM_callHook(
            runtime,
            action.id .. ".resolveAnimationStatePolicy",
            policyResolver,
            runtime,
            action,
            stateName
        )

        if statePolicy == nil then
            PZM_restoreMovement(runtime, action, true)
            MutantAction.cancelAction(
                runtime,
                "animation-state-policy-undefined: "
                    .. tostring(stateName),
                MutantAction.CancelMode.PRESERVE_VANILLA
            )
            return
        end

        if statePolicy ~= MutantAction.AnimationStatePolicy.HOLD
            and statePolicy
                ~= MutantAction.AnimationStatePolicy.SUPPRESS
            and statePolicy
                ~= MutantAction.AnimationStatePolicy.TRANSITION then
            error(
                "invalid animation-state policy: "
                    .. tostring(statePolicy)
            )
        end

        if statePolicy ~= MutantAction.AnimationStatePolicy.HOLD then
            PZM_restoreMovement(runtime, action, true)

            local policyHook =
                action.definition.onAnimationStatePolicy

            if type(policyHook) ~= "function" then
                error(
                    "non-HOLD animation-state policy has no handler"
                )
            end

            PZM_callHook(
                runtime,
                action.id .. ".onAnimationStatePolicy",
                policyHook,
                runtime,
                action,
                stateName,
                statePolicy
            )

            if runtime.action ~= action then
                return
            end

            if statePolicy
                == MutantAction.AnimationStatePolicy.TRANSITION then
                local requestedPhaseId = action.requestedPhaseId

                if requestedPhaseId == nil then
                    error(
                        "TRANSITION animation-state policy did not request a phase"
                    )
                end

                local requestedReason = action.requestedPhaseReason
                    or "animation-state-transition"

                PZM_exitPhase(runtime, action, requestedReason)
                PZM_transitionPhase(
                    runtime,
                    action,
                    requestedPhaseId,
                    MutantAction.clockTicks
                )
            end

            return
        end
    end

    if not PZM_syncActionTarget(runtime, action) then
        -- Do not restore a stale target that vanilla AI has already dropped or replaced with a non-player target.
        action.target = nil

        MutantAction.cancelAction(
            runtime,
            "vanilla-player-target-lost",
            MutantAction.CancelMode.RESUME_VANILLA
        )
        return
    end

    if type(controller.canContinue) == "function" then
        local canContinue, reason, cancelMode = PZM_callHook(
            runtime,
            runtime.mutantType .. ".canContinue",
            controller.canContinue,
            runtime,
            action
        )

        if not canContinue then
            MutantAction.cancelAction(
                runtime,
                reason or "controller-interrupted",
                cancelMode
            )
            return
        end
    end

    PZM_updateAction(runtime, action, deltaTicks)
end

---@param runtime PZMMutantRuntime
---@param deltaTicks number
---@param controller PZMMutantController|nil
---@return boolean
local function PZM_updateRuntimeProtected(runtime, deltaTicks, controller)
    local succeeded, errorMessage = PZM_protectedCall(function()
        PZM_updateRuntimeUnsafe(runtime, deltaTicks, controller)
    end)

    if not succeeded then
        PZM_failRuntime(runtime, errorMessage)
        return false
    end

    return true
end

---@param runtime PZMMutantRuntime
---@param deltaTicks number
---@return boolean
function MutantAction.updateRuntime(runtime, deltaTicks)
    if runtime and PZTheMutants.ZondreForeign.isClaimed(runtime.zombie) then return false end
    if runtime == nil or runtime.customBehaviorDisabled then
        return false
    end

    if Registry.get(runtime.zombie) ~= runtime then
        return false
    end

    if not PZM_isFiniteNumber(deltaTicks) or deltaTicks < 0 then
        return false
    end

    if deltaTicks == 0 then
        return true
    end

    return PZM_updateRuntimeProtected(
        runtime,
        deltaTicks,
        Controllers[runtime.mutantType]
    )
end

---@param runtime PZMMutantRuntime
---@return PZMMutantActionRuntime|nil
function MutantAction.getAction(runtime)
    return runtime and runtime.action or nil
end

---@param zombie IsoZombie
---@return PZMMutantActionRuntime|nil
function MutantAction.getActionForZombie(zombie)
    local runtime = Registry.get(zombie)

    return runtime and runtime.action or nil
end

---@param action PZMMutantActionRuntime|nil
---@return number
function MutantAction.getPhaseProgress(action)
    if action == nil or action.durationTicks <= 0 then
        return 0
    end

    return math.max(
        0,
        math.min(1, action.elapsedTicks / action.durationTicks)
    )
end

---@param controller PZMMutantController
---@return number
local function PZM_getIdleUpdateInterval(controller)
    return controller.idleUpdateIntervalTicks
        or DEFAULT_IDLE_UPDATE_INTERVAL_TICKS
end

---Returns nil when an idle runtime is not due for a controller update.
---Active actions always receive the current frame's simulation delta.
---@param runtime PZMMutantRuntime
---@param controller PZMMutantController|nil
---@param deltaTicks number
---@return number|nil
local function PZM_getScheduledDelta(runtime, controller, deltaTicks)
    if controller == nil or runtime.customBehaviorDisabled then
        return nil
    end

    local intervalTicks = PZM_getIdleUpdateInterval(controller)
    local schedule = IdleSchedule[runtime]

    if runtime.action ~= nil then
        if schedule ~= nil then
            schedule.lastUpdateAtTicks = MutantAction.clockTicks
            schedule.nextUpdateAtTicks = MutantAction.clockTicks
                + intervalTicks
        end

        return deltaTicks
    end

    if type(controller.updateIdle) ~= "function" then
        return nil
    end

    if schedule == nil then
        local runtimeId = tonumber(runtime.runtimeId) or 0
        local initialOffset = runtimeId % intervalTicks

        schedule = {
            lastUpdateAtTicks = MutantAction.clockTicks - deltaTicks,
            nextUpdateAtTicks = MutantAction.clockTicks + initialOffset,
        }

        IdleSchedule[runtime] = schedule
    end

    if MutantAction.clockTicks < schedule.nextUpdateAtTicks then
        return nil
    end

    local scheduledDelta = MutantAction.clockTicks - schedule.lastUpdateAtTicks

    schedule.lastUpdateAtTicks = MutantAction.clockTicks
    schedule.nextUpdateAtTicks = MutantAction.clockTicks + intervalTicks

    return scheduledDelta
end

function MutantAction.update()
    local gameTime = getGameTime()
    local deltaTicks = gameTime:getTimeDelta() * 60

    if not PZM_isFiniteNumber(deltaTicks) or deltaTicks <= 0 then
        return
    end

    MutantAction.clockTicks = MutantAction.clockTicks + deltaTicks

    local count = 0

    for _, runtime in pairs(ActiveMutants) do
        count = count + 1
        runtimeBuffer[count] = runtime
    end

    for i = 1, count do
        local runtime = runtimeBuffer[i]

        if Registry.get(runtime.zombie) == runtime then
            local controller = Controllers[runtime.mutantType]
            local scheduledDelta = PZM_getScheduledDelta(
                runtime,
                controller,
                deltaTicks
            )

            if scheduledDelta ~= nil then
                PZM_updateRuntimeProtected(
                    runtime,
                    scheduledDelta,
                    controller
                )
            end
        end

        runtimeBuffer[i] = nil
    end
end

---@param runtime PZMMutantRuntime
---@param reason string
local function PZM_onRuntimeUnregistered(runtime, reason)
    local action = runtime.action

    IdleSchedule[runtime] = nil
    runtime.action = nil

    if action == nil then
        return
    end

    runtime.transitionSequence = runtime.transitionSequence + 1

    if action.lifecycleStarted then
        PZM_notifyLifecycleListeners(
            MutantAction.Event.ACTION_REMOVED,
            runtime,
            action,
            reason,
            nil,
            MutantAction.clockTicks
        )
    end

    if reason == "dead"
        or reason == "foreign-owner"
        or reason == "missing-square"
        or reason == "persistent-identity-mismatch" then
        return
    end

    pcall(PZM_resumeVanilla, runtime, action)
end

local function PZM_onTick()
    MutantAction.update()
end

---@return boolean
function MutantAction.start()
    if isClient() then
        return false
    end

    if MutantAction.started then
        return true
    end

    local listenerRegistered = Registry.addUnregisterListener(
        "MutantAction",
        PZM_onRuntimeUnregistered
    )

    if not listenerRegistered then
        Logger.error(
            LOG_SOURCE,
            "Failed to register the runtime unregister listener"
        )
        return false
    end

    Events.OnTick.Add(PZM_onTick)

    MutantAction.started = true

    Logger.debug(LOG_SOURCE, "Server Mutant action FSM started")

    return true
end
