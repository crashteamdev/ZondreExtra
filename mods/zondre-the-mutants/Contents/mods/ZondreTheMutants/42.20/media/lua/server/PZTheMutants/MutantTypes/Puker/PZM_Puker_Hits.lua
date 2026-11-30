--[[
    PZM_Puker_Hits.lua
    Author: SiaCatty

    Server-authoritative Puker hit-claim validation.
]]

require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_HitClaims"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Shared"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Effects"

PZTheMutants.PukerHits = PZTheMutants.PukerHits or {}

local PukerHits = PZTheMutants.PukerHits
local PukerShared = PZTheMutants.PukerShared
local PukerEffects = PZTheMutants.PukerEffects
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "PukerHits"

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param player IsoPlayer
---@param claim PZMHitClaim
---@return boolean
---@return string|nil
function PukerHits.handleClaim(runtime, action, player, claim)
    if claim.claimKind ~= PZTheMutants.HitClaims.ClaimKind.HIT then
        return false, "unsupported-claim-kind"
    end

    local context = action.context

    if type(context) ~= "table"
        or type(context.affectedCells) ~= "table" then
        return false, "affected-cells-unavailable"
    end

    if claim.transitionSequence
        ~= context.releaseHitTransitionSequence then
        return false, "release-transition-does-not-match"
    end

    if action.phaseId ~= PukerShared.PhaseId.RELEASE
        and action.phaseId ~= PukerShared.PhaseId.RECOVERY then
        return false, "release-hit-window-expired"
    end

    local cell = getCell()

    if cell == nil then
        return false, "server-cell-unavailable"
    end

    local square = cell:getGridSquare(
        claim.hitX,
        claim.hitY,
        claim.hitZ
    )

    if square == nil
        or context.affectedCells[square] == nil then
        return false, "claimed-square-not-affected"
    end

    local effectApplied, effectError =
        PukerEffects.applyPuked(player)

    if not effectApplied then
        Logger.error(
            LOG_SOURCE,
            "Puker hit effect application failed: runtimeId=%s player=%s reason=%s",
            tostring(runtime.runtimeId),
            tostring(player:getUsername()),
            tostring(effectError or "unknown")
        )

        return false, "puked-effect-application-failed"
    end

    Logger.debug(
        LOG_SOURCE,
        "Puker hit accepted: runtimeId=%s actionSequence=%s transitionSequence=%s player=%s square=(%s,%s,%s)",
        tostring(runtime.runtimeId),
        tostring(action.sequence),
        tostring(claim.transitionSequence),
        tostring(player:getUsername()),
        tostring(claim.hitX),
        tostring(claim.hitY),
        tostring(claim.hitZ)
    )

    return true, nil
end
