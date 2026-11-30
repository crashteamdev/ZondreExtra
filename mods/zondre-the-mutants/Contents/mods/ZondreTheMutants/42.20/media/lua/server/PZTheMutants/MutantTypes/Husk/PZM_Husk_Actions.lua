--[[
    PZM_Husk_Actions.lua
    Author: SiaCatty

    Server-authoritative Husk action definition.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/MutantTypes/Husk/PZM_Husk_Shared"
require "PZTheMutants/MutantTypes/Husk/PZM_Husk_Armor"

PZTheMutants.HuskActions = PZTheMutants.HuskActions or {}

local HuskActions = PZTheMutants.HuskActions
local MutantAction = PZTheMutants.MutantAction
local HuskShared = PZTheMutants.HuskShared
local HuskArmor = PZTheMutants.HuskArmor

HuskActions.ActionId = HuskShared.ActionId
HuskActions.PhaseId = HuskShared.PhaseId

HuskActions.StartAnimationStates = {
    [HuskActions.ActionId.DEFEND] = {
        walktoward = true,
        lunge = true,
    },
}

HuskActions.ContinueAnimationStates =
    HuskShared.ContinueAnimationStates

HuskActions.Config = {
    IDLE_UPDATE_INTERVAL_TICKS = 6,
}

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onDefendStart(runtime, action)
    local success, reason =
        HuskArmor.ensureHeadArmor(runtime.zombie)

    if not success then
        error(
            "Failed to apply Husk head armor: "
                .. tostring(reason)
        )
    end
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param reason string
local function PZM_onDefendCancel(runtime, action, reason)
    HuskArmor.removeHeadArmor(runtime.zombie)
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
    return HuskShared.resolveAnimationStatePolicy(
        action.id,
        action.phaseId,
        stateName
    )
end

---@type PZMMutantActionDefinition
local DefendActionDefinition = {
    id = HuskActions.ActionId.DEFEND,
    oneTime = false,
    allowCrawler = false,
    targetPolicy = MutantAction.TargetPolicy.FOLLOW_VANILLA_PLAYER,

    initialPhase = HuskActions.PhaseId.ACTIVE,

    startAnimationStates =
        HuskActions.StartAnimationStates[
            HuskActions.ActionId.DEFEND
        ],

    continueAnimationStates =
        HuskActions.ContinueAnimationStates[
            HuskActions.ActionId.DEFEND
        ],

    resolveAnimationStatePolicy =
        PZM_resolveAnimationStatePolicy,

    resumeVanillaOnComplete = false,

    onStart = PZM_onDefendStart,
    onCancel = PZM_onDefendCancel,

    phases = {
        [HuskActions.PhaseId.ACTIVE] = {
            -- Persistent actions do not consume this duration.
            -- A positive value is retained for the existing
            -- action-state timeline contract.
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
            HuskActions.ActionId.DEFEND
        )

    if not stateEligible then
        return
    end

    MutantAction.startAction(
        runtime,
        HuskActions.ActionId.DEFEND,
        nil,
        nil
    )
end

---@type PZMMutantController
local Controller = {
    idleUpdateIntervalTicks =
        HuskActions.Config.IDLE_UPDATE_INTERVAL_TICKS,

    actions = {
        [HuskActions.ActionId.DEFEND] =
            DefendActionDefinition,
    },

    updateIdle = PZM_updateIdle,
}

HuskActions.Controller = Controller
HuskActions.DefendActionDefinition =
    DefendActionDefinition

---@return PZMMutantController
function HuskActions.getController()
    return Controller
end
