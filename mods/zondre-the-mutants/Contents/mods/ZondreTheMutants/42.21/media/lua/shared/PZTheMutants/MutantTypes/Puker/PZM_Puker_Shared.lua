--[[
    PZM_Puker_Shared.lua
    Author: SiaCatty

    Shared Puker action identifiers and phase-aware animation-state policies.
]]

require "PZTheMutants/PZM_AnimationStatePolicy"

PZTheMutants.PukerShared = PZTheMutants.PukerShared or {}

local PukerShared = PZTheMutants.PukerShared

PukerShared.ActionId = {
    PUKE = "puke",
}
PukerShared.PhaseId = {
    WINDUP = "windup",
    RELEASE = "release",
    RECOVERY = "recovery",
}

PukerShared.EffectId = {
    PUKED = "Puked",
}

PukerShared.AnimationStatePolicy =
    PZTheMutants.AnimationStatePolicy

local StatePolicy = PZTheMutants.AnimationStatePolicy
local StatePolicyUtil =
    PZTheMutants.AnimationStatePolicyUtil

local function PZM_buildHoldStates()
    return {
        walktoward = StatePolicy.HOLD,
        lunge = StatePolicy.HOLD,
        idle = StatePolicy.HOLD,
        ["face-target"] = StatePolicy.HOLD,
        attack = StatePolicy.HOLD,
    }
end

PukerShared.AnimationStatePolicies = {
    [PukerShared.ActionId.PUKE] = {
        [PukerShared.PhaseId.WINDUP] = PZM_buildHoldStates(),
        [PukerShared.PhaseId.RELEASE] = PZM_buildHoldStates(),
        [PukerShared.PhaseId.RECOVERY] = PZM_buildHoldStates(),
    },
}

-- Compatibility union retained for framework definition validation and start/continue state queries.
-- The resolver remains phase-specific.
PukerShared.ContinueAnimationStates =
    StatePolicyUtil.buildContinueAnimationStates(
        PukerShared.AnimationStatePolicies
    )

---@param actionId string|nil
---@param phaseId string|nil
---@param stateName string|nil
---@return string|nil
function PukerShared.resolveAnimationStatePolicy(
    actionId,
    phaseId,
    stateName
)
    return StatePolicyUtil.resolve(
        PukerShared.AnimationStatePolicies,
        actionId,
        phaseId,
        stateName
    )
end
