--[[
    PZM_Husk.lua
    Author: SiaCatty

    Server-side composition definition for the Husk Mutant type.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/MutantTypes/Husk/PZM_Husk_Actions"

PZTheMutants.MutantDefinitions = PZTheMutants.MutantDefinitions or {}

local HuskActions = PZTheMutants.HuskActions

PZTheMutants.MutantDefinitions.HUSK = {
    mutantTypeKey = "HUSK",
    mutantLabel = "Husk",
    bootstrapName = "HuskServer",
    logSource = "HuskServer",

    controller = HuskActions.Controller,
    getController = HuskActions.getController,

    protectControllerCreation = false,
    protectControllerRegistration = false,
}
