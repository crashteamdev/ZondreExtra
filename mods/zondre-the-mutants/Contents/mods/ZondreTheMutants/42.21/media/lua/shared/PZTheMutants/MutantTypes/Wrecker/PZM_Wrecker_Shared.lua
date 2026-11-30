--[[
    PZM_Wrecker_Shared.lua
    Author: SiaCatty

    Shared Wrecker action identifiers and animation-state policies.
]]

require "PZTheMutants/PZM_AnimationStatePolicy"

PZTheMutants.WreckerShared = PZTheMutants.WreckerShared or {}

local WreckerShared = PZTheMutants.WreckerShared

WreckerShared.ActionId = {
    CHARGE = "charge",
}
WreckerShared.PhaseId = {
    WARN = "warn",
    SPRINT = "sprint",
    RECOVERY = "recovery",
    CRASH_RECOVERY = "crash-recovery",
}

WreckerShared.AnimationStatePolicy =
    PZTheMutants.AnimationStatePolicy

local StatePolicy = PZTheMutants.AnimationStatePolicy
local StatePolicyUtil =
    PZTheMutants.AnimationStatePolicyUtil

WreckerShared.AnimationStatePolicies = {
    [WreckerShared.ActionId.CHARGE] = {
        [WreckerShared.PhaseId.WARN] = {
            walktoward = StatePolicy.HOLD,
            lunge = StatePolicy.HOLD,
            idle = StatePolicy.HOLD,
            ["face-target"] = StatePolicy.HOLD,
            attack = StatePolicy.HOLD,
        },
        [WreckerShared.PhaseId.SPRINT] = {
            walktoward = StatePolicy.HOLD,
            lunge = StatePolicy.HOLD,
            idle = StatePolicy.HOLD,
            ["face-target"] = StatePolicy.HOLD,
            attack = StatePolicy.HOLD,
            bumped = StatePolicy.SUPPRESS,
            thump = StatePolicy.HOLD,
        },
        [WreckerShared.PhaseId.RECOVERY] = {
            walktoward = StatePolicy.HOLD,
            lunge = StatePolicy.HOLD,
            idle = StatePolicy.HOLD,
            ["face-target"] = StatePolicy.HOLD,
            attack = StatePolicy.HOLD,
            thump = StatePolicy.HOLD,
        },
        [WreckerShared.PhaseId.CRASH_RECOVERY] = {},
    },
}

WreckerShared.ContinueAnimationStates =
    StatePolicyUtil.buildContinueAnimationStates(
        WreckerShared.AnimationStatePolicies
    )

---@param actionId string|nil
---@param phaseId string|nil
---@param stateName string|nil
---@return string|nil
function WreckerShared.resolveAnimationStatePolicy(
    actionId,
    phaseId,
    stateName
)
    return StatePolicyUtil.resolve(
        WreckerShared.AnimationStatePolicies,
        actionId,
        phaseId,
        stateName
    )
end

---@param zombie IsoZombie|nil
---@param stateName string|nil
---@return boolean
function WreckerShared.suppressChargeBump(zombie, stateName)
    if zombie == nil or stateName ~= "bumped" then
        return false
    end

    zombie:setBumpDone(true)
    zombie:reportEvent("ActiveAnimFinishing")

    return true
end
