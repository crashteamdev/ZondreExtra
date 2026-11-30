--[[
    PZM_AnimationStatePolicy.lua
    Author: SiaCatty

    Shared phase-aware animation-state policy primitives.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.AnimationStatePolicy = PZTheMutants.AnimationStatePolicy or {}
PZTheMutants.AnimationStatePolicyUtil = PZTheMutants.AnimationStatePolicyUtil or {}

local AnimationStatePolicy = PZTheMutants.AnimationStatePolicy
local AnimationStatePolicyUtil = PZTheMutants.AnimationStatePolicyUtil

AnimationStatePolicy.HOLD = "hold"
AnimationStatePolicy.SUPPRESS = "suppress"
AnimationStatePolicy.TRANSITION = "transition"

---@param animationStatePolicies table<string, table<string, table<string, string>>>
---@return table<string, table<string, boolean>>
function AnimationStatePolicyUtil.buildContinueAnimationStates(
    animationStatePolicies
)
    local continueAnimationStates = {}

    for actionId, phasePolicies in pairs(
        animationStatePolicies
    ) do
        local continueStates = {}

        for _, statePolicies in pairs(phasePolicies) do
            for stateName in pairs(statePolicies) do
                continueStates[stateName] = true
            end
        end

        continueAnimationStates[actionId] = continueStates
    end

    return continueAnimationStates
end

---@param animationStatePolicies table<string, table<string, table<string, string>>>
---@param actionId string|nil
---@param phaseId string|nil
---@param stateName string|nil
---@return string|nil
function AnimationStatePolicyUtil.resolve(
    animationStatePolicies,
    actionId,
    phaseId,
    stateName
)
    local actionPolicies = animationStatePolicies[actionId]
    local phasePolicies = actionPolicies
        and actionPolicies[phaseId]
        or nil

    return phasePolicies and phasePolicies[stateName] or nil
end
