--[[
    PZM_Skitter_Shared.lua
    Author: SiaCatty

    Shared Skitter action identifiers and phase-aware animation-state policies.
]]

require "PZTheMutants/PZM_AnimationStatePolicy"

PZTheMutants.SkitterShared = PZTheMutants.SkitterShared or {}

local SkitterShared = PZTheMutants.SkitterShared

SkitterShared.ActionId = {
    RUSH = "rush",
}

SkitterShared.PhaseId = {
    ACTIVE = "active",
}

SkitterShared.AnimationStatePolicy =
    PZTheMutants.AnimationStatePolicy

local StatePolicy = PZTheMutants.AnimationStatePolicy
local StatePolicyUtil =
    PZTheMutants.AnimationStatePolicyUtil

SkitterShared.AnimationStatePolicies = {
    [SkitterShared.ActionId.RUSH] = {
        [SkitterShared.PhaseId.ACTIVE] = {
            walktoward = StatePolicy.HOLD,
            turn = StatePolicy.HOLD,
            attack = StatePolicy.HOLD,
        },
    },
}

SkitterShared.ContinueAnimationStates =
    StatePolicyUtil.buildContinueAnimationStates(
        SkitterShared.AnimationStatePolicies
    )

---@param actionId string|nil
---@param phaseId string|nil
---@param stateName string|nil
---@return string|nil
function SkitterShared.resolveAnimationStatePolicy(
    actionId,
    phaseId,
    stateName
)
    return StatePolicyUtil.resolve(
        SkitterShared.AnimationStatePolicies,
        actionId,
        phaseId,
        stateName
    )
end
