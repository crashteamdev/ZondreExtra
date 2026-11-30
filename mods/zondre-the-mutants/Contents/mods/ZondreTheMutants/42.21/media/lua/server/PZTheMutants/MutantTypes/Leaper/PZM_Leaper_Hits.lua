--[[
    PZM_Leaper_Hits.lua
    Author: SiaCatty

    Server handling for Leaper target-collision claims.
]]

require "PZTheMutants/PZM_HitClaims"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_Actions"

PZTheMutants.LeaperHits = PZTheMutants.LeaperHits or {}

local LeaperHits = PZTheMutants.LeaperHits
local LeaperActions = PZTheMutants.LeaperActions
local HitClaims = PZTheMutants.HitClaims

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param player IsoPlayer
---@param claim PZMHitClaim
---@return boolean
---@return string|nil
function LeaperHits.handleClaim(runtime, action, player, claim)
    if claim.claimKind ~= HitClaims.ClaimKind.HIT then
        return false, "unsupported-claim-kind"
    end

    -- No Leaper-specific positional or target validation by design. (Client authoritative)
    return LeaperActions.requestPounceSuccess(
        runtime,
        "client-target-collision"
    )
end
