--[[
    PZM_Leaper_Shared.lua
    Author: SiaCatty

    Shared Leaper Pounce identifiers and phase-aware animation-state policies.
]]

require "PZTheMutants/PZM_AnimationStatePolicy"

PZTheMutants.LeaperShared = PZTheMutants.LeaperShared or {}

local LeaperShared = PZTheMutants.LeaperShared

LeaperShared.ActionId = {
    POUNCE = "pounce",
}

LeaperShared.PhaseId = {
    WINDUP = "windup",
    JUMP = "jump",
    RECOVERY = "recovery",
}

LeaperShared.AnimationStatePolicy =
    PZTheMutants.AnimationStatePolicy

local StatePolicy = PZTheMutants.AnimationStatePolicy
local StatePolicyUtil =
    PZTheMutants.AnimationStatePolicyUtil

LeaperShared.AnimationStatePolicies = {
    [LeaperShared.ActionId.POUNCE] = {
        [LeaperShared.PhaseId.WINDUP] = {
            walktoward = StatePolicy.HOLD,
            lunge = StatePolicy.HOLD,
            idle = StatePolicy.HOLD,
            ["face-target"] = StatePolicy.HOLD,
            attack = StatePolicy.HOLD,
        },
        [LeaperShared.PhaseId.JUMP] = {
            walktoward = StatePolicy.HOLD,
            lunge = StatePolicy.HOLD,
            idle = StatePolicy.HOLD,
            ["face-target"] = StatePolicy.HOLD,
            attack = StatePolicy.HOLD,
            bumped = StatePolicy.SUPPRESS,
        },
        [LeaperShared.PhaseId.RECOVERY] = {
            walktoward = StatePolicy.HOLD,
            lunge = StatePolicy.HOLD,
            idle = StatePolicy.HOLD,
            ["face-target"] = StatePolicy.HOLD,
            attack = StatePolicy.HOLD,
        },
    },
}

LeaperShared.ContinueAnimationStates =
    StatePolicyUtil.buildContinueAnimationStates(
        LeaperShared.AnimationStatePolicies
    )

---@param actionId string|nil
---@param phaseId string|nil
---@param stateName string|nil
---@return string|nil
function LeaperShared.resolveAnimationStatePolicy(
    actionId,
    phaseId,
    stateName
)
    return StatePolicyUtil.resolve(
        LeaperShared.AnimationStatePolicies,
        actionId,
        phaseId,
        stateName
    )
end

---@param zombie IsoZombie|nil
---@param stateName string|nil
---@return boolean
function LeaperShared.suppressPounceBump(zombie, stateName)
    if zombie == nil or stateName ~= "bumped" then
        return false
    end

    zombie:setBumpDone(true)
    zombie:reportEvent("ActiveAnimFinishing")

    return true
end
