--[[
    PZM_Husk_Shared.lua
    Author: SiaCatty

    Shared Husk action identifiers and phase-aware animation-state policies.
]]

require "PZTheMutants/PZM_AnimationStatePolicy"

PZTheMutants.HuskShared = PZTheMutants.HuskShared or {}

local HuskShared = PZTheMutants.HuskShared

HuskShared.ActionId = {
    DEFEND = "defend",
}

HuskShared.PhaseId = {
    ACTIVE = "active",
}

HuskShared.AnimationStatePolicy =
    PZTheMutants.AnimationStatePolicy

local StatePolicy = PZTheMutants.AnimationStatePolicy
local StatePolicyUtil =
    PZTheMutants.AnimationStatePolicyUtil

HuskShared.AnimationStatePolicies = {
    [HuskShared.ActionId.DEFEND] = {
        [HuskShared.PhaseId.ACTIVE] = {
            walktoward = StatePolicy.HOLD,
            lunge = StatePolicy.HOLD,
        },
    },
}

HuskShared.ContinueAnimationStates =
    StatePolicyUtil.buildContinueAnimationStates(
        HuskShared.AnimationStatePolicies
    )

---@param actionId string|nil
---@param phaseId string|nil
---@param stateName string|nil
---@return string|nil
function HuskShared.resolveAnimationStatePolicy(
    actionId,
    phaseId,
    stateName
)
    return StatePolicyUtil.resolve(
        HuskShared.AnimationStatePolicies,
        actionId,
        phaseId,
        stateName
    )
end
