--[[
    PZM_Puker_Actions.lua
    Author: SiaCatty

    Server-authoritative Puker action definitions and controller callbacks.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/PZM_Targeting"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Shared"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Geometry"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Obstruction"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Decals"

PZTheMutants.PukerActions = PZTheMutants.PukerActions or {}

local PukerActions = PZTheMutants.PukerActions
local MutantAction = PZTheMutants.MutantAction
local Targeting = PZTheMutants.Targeting
local PukerShared = PZTheMutants.PukerShared
local PukerGeometry = PZTheMutants.PukerGeometry
local PukerObstruction = PZTheMutants.PukerObstruction
local PukerDecals = PZTheMutants.PukerDecals

local MIN_DIRECTION_LENGTH_SQUARED = 0.000001
local CONTROLLER_STATE_KEY = "Puker"

PukerActions.ActionId = PukerShared.ActionId
PukerActions.PhaseId = PukerShared.PhaseId

PukerActions.StartAnimationStates = {
    [PukerActions.ActionId.PUKE] = {
        walktoward = true,
        lunge = true,
    },
}

PukerActions.ContinueAnimationStates = PukerShared.ContinueAnimationStates

PukerActions.Config = {
    IDLE_UPDATE_INTERVAL_TICKS = 6,

    TRIGGER_MIN_DISTANCE = 0,
    TRIGGER_MAX_DISTANCE = 6,
    RELEASE_RANGE = 8,

    -- Animation frame 0~40 (30fps)
    WINDUP_DURATION_TICKS = 80,

    -- Animation frame 40~70
    RELEASE_DURATION_TICKS = 60,

    -- Animation frame 70~90
    RECOVERY_DURATION_TICKS = 40,
    
    COOLDOWN_DURATION_TICKS = 1800,
    CANCEL_RETRY_DELAY_TICKS = 30,
    RELEASE_WORLD_SOUND_RADIUS = 150,
    RELEASE_WORLD_SOUND_VOLUME = 150,
}

---@class PZMPukerControllerState
---@field cooldownUntilTicks number

---@class PZMPukerActionContext
---@field aimReady boolean
---@field releaseDirectionX number|nil
---@field releaseDirectionY number|nil
---@field affectedCells table<IsoGridSquare, PZMPukerConeCell>|nil
---@field releaseHitTransitionSequence integer|nil

local triggerCriteria, triggerCriteriaError =
    Targeting.createCriteria({
        minDistance = PukerActions.Config.TRIGGER_MIN_DISTANCE,
        maxDistance = PukerActions.Config.TRIGGER_MAX_DISTANCE,
        requireSameLevel = true,
        requireLineOfSight = true,
    })

PukerActions.TriggerCriteria = triggerCriteria
PukerActions.initializationError = triggerCriteriaError

---@param runtime PZMMutantRuntime
---@return PZMPukerControllerState
local function PZM_getControllerState(runtime)
    local state = runtime.controllerState[CONTROLLER_STATE_KEY]

    if type(state) ~= "table" then
        ---@type PZMPukerControllerState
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
---@param context PZMPukerActionContext
---@param target IsoPlayer
---@return boolean
local function PZM_snapshotReleaseAim(zombie, context, target)
    local targetSquare = target:getCurrentSquare()
    local zombieSquare = zombie:getCurrentSquare()

    if targetSquare == nil or zombieSquare == nil or target:isDead() then
        context.aimReady = false
        return false
    end

    local originX = zombie:getX()
    local originY = zombie:getY()
    local aimCellX = targetSquare:getX()
    local aimCellY = targetSquare:getY()

    -- The cell selected at windup completion is authoritative. 
    -- Aim at its center so later player movement cannot change the release direction.
    local aimX = aimCellX + 0.5
    local aimY = aimCellY + 0.5
    local directionX = aimX - originX
    local directionY = aimY - originY
    local lengthSquared =
        directionX * directionX + directionY * directionY

    if lengthSquared > MIN_DIRECTION_LENGTH_SQUARED then
        local inverseLength = 1 / math.sqrt(lengthSquared)

        directionX = directionX * inverseLength
        directionY = directionY * inverseLength
    else
        local forward = zombie:getForwardDirection()

        directionX = forward:getX()
        directionY = forward:getY()
    end

    context.aimReady = true
    context.releaseDirectionX = directionX
    context.releaseDirectionY = directionY

    return true
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onActionStart(runtime, action)
    action.context.aimReady = false
    action.clientHitRegion = nil
end

---@param affectedCells table<IsoGridSquare, PZMPukerConeCell>
---@param affectedCellCount integer
---@return table|nil
local function PZM_buildClientHitRegion(
    affectedCells,
    affectedCellCount
)
    if type(affectedCells) ~= "table"
        or affectedCellCount <= 0 then
        return nil
    end

    local cells = {}

    for square in pairs(affectedCells) do
        cells[#cells + 1] = square:getX()
        cells[#cells + 1] = square:getY()
        cells[#cells + 1] = square:getZ()
    end

    if #cells == 0 then
        return nil
    end

    return {
        kind = "cells",
        cells = cells,
    }
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param phase PZMMutantActionPhaseDefinition
---@param reason string
local function PZM_onWindupExit(runtime, action, phase, reason)
    if reason ~= "completed" then
        return
    end

    local target = action.target

    if target == nil
        or not PZM_snapshotReleaseAim(
            runtime.zombie,
            action.context,
            target
        ) then
        error("windup completed without a usable snapshot target")
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onReleaseEnter(runtime, action)
    local context = action.context

    if not context.aimReady
        or type(context.releaseDirectionX) ~= "number"
        or type(context.releaseDirectionY) ~= "number" then
        error("release phase entered without a valid aim snapshot")
    end

    -- MutantAction applies LOCK_ON_ENTER before this callback. 
    -- Replace temporary facing with the authoritative windup-end snapshot direction.
    action.lockedFacingX = context.releaseDirectionX
    action.lockedFacingY = context.releaseDirectionY

    runtime.zombie:setTargetAndCurrentDirection(
        action.lockedFacingX,
        action.lockedFacingY
    )
    local state = PZM_getControllerState(runtime)
    local now = MutantAction.clockTicks
    state.cooldownUntilTicks = now + PukerActions.Config.COOLDOWN_DURATION_TICKS

    local coneCells =
        PukerGeometry.buildConeCells(
            runtime.zombie,
            context.releaseDirectionX,
            context.releaseDirectionY,
            PukerActions.Config.RELEASE_RANGE
        )

    local affectedCells, affectedCellCount =
        PukerObstruction.filterConeCells(
            runtime.zombie,
            coneCells
        )

    context.affectedCells = affectedCells
    context.releaseHitTransitionSequence =
        runtime.transitionSequence
    action.clientHitRegion = PZM_buildClientHitRegion(
        affectedCells,
        affectedCellCount
    )

    PukerDecals.addCone(affectedCells)
    
    if affectedCellCount > 0 then
        local releaseSquare = runtime.zombie:getCurrentSquare()
        local worldSoundManager = getWorldSoundManager()

        if releaseSquare ~= nil and worldSoundManager ~= nil then
            worldSoundManager:addSound(
                nil,
                releaseSquare:getX(),
                releaseSquare:getY(),
                releaseSquare:getZ(),
                PukerActions.Config.RELEASE_WORLD_SOUND_RADIUS,
                PukerActions.Config.RELEASE_WORLD_SOUND_VOLUME
            )
        end
    end

    -- Release and recovery are self-contained. 
    -- Network synchronization can serialize the numeric context without retaining the player object.
    action.target = nil

    -- Hit detection is performed by each victim client against the replicated authoritative region. 
    -- Accepted claims are validated server-side.
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onReleaseExit(runtime, action)
    action.clientHitRegion = nil
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param reason string
local function PZM_onActionCancel(runtime, action, reason)
    local state = PZM_getControllerState(runtime)
    local now = MutantAction.clockTicks
    local retryAt =
        now + PukerActions.Config.CANCEL_RETRY_DELAY_TICKS

    state.cooldownUntilTicks = math.max(
        state.cooldownUntilTicks,
        retryAt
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
    return PukerShared.resolveAnimationStatePolicy(
        action.id,
        action.phaseId,
        stateName
    )
end

---@type PZMMutantActionDefinition
local PukeActionDefinition = {
    id = PukerActions.ActionId.PUKE,
    oneTime = true,
    allowCrawler = false,
    targetPolicy = MutantAction.TargetPolicy.SNAPSHOT,
    initialPhase = PukerActions.PhaseId.WINDUP,
    startAnimationStates =
        PukerActions.StartAnimationStates[
            PukerActions.ActionId.PUKE
        ],
    continueAnimationStates =
        PukerActions.ContinueAnimationStates[
            PukerActions.ActionId.PUKE
        ],
    resolveAnimationStatePolicy =
        PZM_resolveAnimationStatePolicy,
    resumeVanillaOnComplete = true,
    onStart = PZM_onActionStart,
    onCancel = PZM_onActionCancel,
    phases = {
        [PukerActions.PhaseId.WINDUP] = {
            durationTicks =
                PukerActions.Config.WINDUP_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.TRACK_TARGET,
            next = PukerActions.PhaseId.RELEASE,
            onExit = PZM_onWindupExit,
        },
        [PukerActions.PhaseId.RELEASE] = {
            durationTicks =
                PukerActions.Config.RELEASE_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.LOCK_ON_ENTER,
            next = PukerActions.PhaseId.RECOVERY,
            onEnter = PZM_onReleaseEnter,
            onExit = PZM_onReleaseExit,
        },
        [PukerActions.PhaseId.RECOVERY] = {
            durationTicks =
                PukerActions.Config.RECOVERY_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.LOCKED,
            facing = MutantAction.FacingPolicy.LOCK_ON_ENTER,
            next = nil,
        },
    },
}

---@param runtime PZMMutantRuntime
---@param deltaTicks number
local function PZM_updateIdle(runtime, deltaTicks)
    local state = PZM_getControllerState(runtime)

    if triggerCriteria == nil
        or MutantAction.clockTicks < state.cooldownUntilTicks then
        return
    end

    local stateEligible =
        MutantAction.isActionStartStateEligible(
            runtime,
            PukerActions.ActionId.PUKE
        )

    if not stateEligible then
        return
    end

    local target =
        Targeting.evaluateVanillaPlayerTarget(
            runtime.zombie,
            triggerCriteria
        )

    if target == nil then
        return
    end

    if target:getVehicle() ~= nil then
        return
    end

    ---@type PZMPukerActionContext
    local context = {
        aimReady = false,
    }

    MutantAction.startAction(
        runtime,
        PukerActions.ActionId.PUKE,
        target,
        context
    )
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@return boolean
---@return string|nil
---@return PZMActionCancelMode|nil
local function PZM_canContinue(runtime, action)
    if action.phaseId ~= PukerActions.PhaseId.WINDUP then
        return true, nil, nil
    end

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

    return true, nil, nil
end

---@type PZMMutantController
local Controller = {
    idleUpdateIntervalTicks =
        PukerActions.Config.IDLE_UPDATE_INTERVAL_TICKS,
    actions = {
        [PukerActions.ActionId.PUKE] = PukeActionDefinition,
    },
    updateIdle = PZM_updateIdle,
    canContinue = PZM_canContinue,
}

PukerActions.Controller = Controller
PukerActions.PukeActionDefinition = PukeActionDefinition

---@return PZMMutantController|nil
---@return string|nil
function PukerActions.getController()
    if triggerCriteria == nil then
        return nil, triggerCriteriaError
            or "failed to create Puker trigger criteria"
    end

    return Controller, nil
end

---@param runtime PZMMutantRuntime
---@return PZMPukerControllerState
function PukerActions.getControllerState(runtime)
    return PZM_getControllerState(runtime)
end
