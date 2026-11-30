--[[
    PZM_Skitter_Actions.lua
    Author: SiaCatty

    Server-authoritative Skitter action definition.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/MutantTypes/Skitter/PZM_Skitter_Shared"

PZTheMutants.SkitterActions = PZTheMutants.SkitterActions or {}

local SkitterActions = PZTheMutants.SkitterActions
local MutantAction = PZTheMutants.MutantAction
local SkitterShared = PZTheMutants.SkitterShared

SkitterActions.ActionId = SkitterShared.ActionId
SkitterActions.PhaseId = SkitterShared.PhaseId

SkitterActions.StartAnimationStates = {
    [SkitterActions.ActionId.RUSH] = {
        walktoward = true,
        turn = true,
        attack = true,
    },
}

SkitterActions.ContinueAnimationStates = SkitterShared.ContinueAnimationStates

SkitterActions.Config = {
    IDLE_UPDATE_INTERVAL_TICKS = 10,
}

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onRushStart(runtime, action)
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param reason string
local function PZM_onRushCancel(runtime, action, reason)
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
    return SkitterShared.resolveAnimationStatePolicy(
        action.id,
        action.phaseId,
        stateName
    )
end

---@type PZMMutantActionDefinition
local RushActionDefinition = {
    id = SkitterActions.ActionId.RUSH,
    oneTime = false,
    allowCrawler = true,

    targetPolicy = MutantAction.TargetPolicy.FOLLOW_VANILLA_PLAYER,

    initialPhase = SkitterActions.PhaseId.ACTIVE,

    startAnimationStates =
        SkitterActions.StartAnimationStates[
            SkitterActions.ActionId.RUSH
        ],

    continueAnimationStates =
        SkitterActions.ContinueAnimationStates[
            SkitterActions.ActionId.RUSH
        ],

    resolveAnimationStatePolicy =
        PZM_resolveAnimationStatePolicy,

    resumeVanillaOnComplete = false,

    onStart = PZM_onRushStart,
    onCancel = PZM_onRushCancel,

    phases = {
        [SkitterActions.PhaseId.ACTIVE] = {
            -- Persistent actions do not consume this duration.
            -- A positive value is retained for the existing action-state timeline contract.
            durationTicks = 1,

            movement = MutantAction.MovementPolicy.KEEP,
            facing = MutantAction.FacingPolicy.KEEP,

            next = nil,
        },
    },
}

---@param runtime PZMMutantRuntime
---@param deltaTicks number
local function PZM_updateIdle(runtime, deltaTicks)
    local stateEligible =
        MutantAction.isActionStartStateEligible(
            runtime,
            SkitterActions.ActionId.RUSH
        )

    if not stateEligible then
        return
    end

    MutantAction.startAction(
        runtime,
        SkitterActions.ActionId.RUSH,
        nil,
        nil
    )
end

---@type PZMMutantController
local Controller = {
    idleUpdateIntervalTicks = SkitterActions.Config.IDLE_UPDATE_INTERVAL_TICKS,

    actions = {
        [SkitterActions.ActionId.RUSH] =
            RushActionDefinition,
    },

    updateIdle = PZM_updateIdle,
}

SkitterActions.Controller = Controller
SkitterActions.RushActionDefinition =
    RushActionDefinition

---@return PZMMutantController
function SkitterActions.getController()
    return Controller
end
