--[[
    PZM_Puker.lua
    Author: SiaCatty

    Server-side composition definition for the Puker Mutant type.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_HitClaims"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Actions"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Effects"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Hits"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Decals"

PZTheMutants.MutantDefinitions = PZTheMutants.MutantDefinitions or {}

local PukerActions = PZTheMutants.PukerActions
local PukerEffects = PZTheMutants.PukerEffects
local PukerHits = PZTheMutants.PukerHits
local HitClaims = PZTheMutants.HitClaims
local PukerDecals = PZTheMutants.PukerDecals

---@param mutantType string
---@return boolean
---@return string|nil
local function PZM_initialize(mutantType)
    local effectRegistered, effectRegistrationError =
        PukerEffects.register()
    
    if not effectRegistered then
        return false,
            "Puked effect registration failed: "
                .. tostring(effectRegistrationError or "unknown")
    end

    PukerDecals.start()

    local hitHandlerRegistered, hitHandlerError =
        HitClaims.registerHandler(
            mutantType,
            PukerActions.ActionId.PUKE,
            PukerHits.handleClaim
        )

    if not hitHandlerRegistered then
        return false,
            "Puker hit handler registration failed: "
                .. tostring(hitHandlerError or "unknown")
    end

    return true, nil
end

PZTheMutants.MutantDefinitions.PUKER = {
    mutantTypeKey = "PUKER",
    mutantLabel = "Puker",
    bootstrapName = "PukerServer",
    logSource = "PukerServer",

    controller = PukerActions.Controller,
    getController = PukerActions.getController,
    initialize = PZM_initialize,

    protectControllerCreation = true,
    protectControllerRegistration = true,
}
