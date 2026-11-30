--[[
    PZM_Leaper.lua
    Author: SiaCatty

    Server-side composition definition for the Leaper Mutant type.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_HitClaims"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_Actions"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_Hits"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_ClimbHit"

PZTheMutants.MutantDefinitions = PZTheMutants.MutantDefinitions or {}

local LeaperActions = PZTheMutants.LeaperActions
local LeaperHits = PZTheMutants.LeaperHits
local HitClaims = PZTheMutants.HitClaims
local LeaperClimbHit = PZTheMutants.LeaperClimbHit

---@param mutantType string
---@return boolean
---@return string|nil
local function PZM_initialize(mutantType)
    local climbHitStarted, climbHitReason = LeaperClimbHit.start()

    if not climbHitStarted then
        return false,
            "Leaper climb-hit registration failed: "
                .. tostring(climbHitReason or "unknown")
    end

    local registered, reason = HitClaims.registerHandler(
        mutantType,
        LeaperActions.ActionId.POUNCE,
        LeaperHits.handleClaim
    )

    if not registered then
        return false,
            "Leaper claim handler registration failed: "
                .. tostring(reason or "unknown")
    end

    return true, nil
end

PZTheMutants.MutantDefinitions.LEAPER = {
    mutantTypeKey = "LEAPER",
    mutantLabel = "Leaper",
    bootstrapName = "LeaperServer",
    logSource = "LeaperServer",

    controller = LeaperActions.Controller,
    getController = LeaperActions.getController,
    initialize = PZM_initialize,

    protectControllerCreation = false,
    protectControllerRegistration = false,
}
