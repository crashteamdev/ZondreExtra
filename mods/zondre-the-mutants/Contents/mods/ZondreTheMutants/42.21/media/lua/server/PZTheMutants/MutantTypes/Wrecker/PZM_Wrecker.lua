--[[
    PZM_Wrecker.lua
    Author: SiaCatty

    Server-side composition definition for the Wrecker Mutant type.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_HitClaims"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker_Actions"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker_Hits"

PZTheMutants.MutantDefinitions = PZTheMutants.MutantDefinitions or {}

local WreckerActions = PZTheMutants.WreckerActions
local WreckerHits = PZTheMutants.WreckerHits
local HitClaims = PZTheMutants.HitClaims

---@param mutantType string
---@return boolean
---@return string|nil
local function PZM_initialize(mutantType)
    local registered, reason = HitClaims.registerHandler(
        mutantType,
        WreckerActions.ActionId.CHARGE,
        WreckerHits.handleClaim
    )

    if not registered then
        return false,
            "Wrecker claim handler registration failed: "
                .. tostring(reason or "unknown")
    end

    return true, nil
end

PZTheMutants.MutantDefinitions.WRECKER = {
    mutantTypeKey = "WRECKER",
    mutantLabel = "Wrecker",
    bootstrapName = "WreckerServer",
    logSource = "WreckerServer",

    controller = WreckerActions.Controller,
    getController = WreckerActions.getController,
    initialize = PZM_initialize,

    protectControllerCreation = false,
    protectControllerRegistration = false,
}
