--[[
    PZM_Skitter.lua
    Author: SiaCatty

    Server-side composition definition for the Skitter Mutant type.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/MutantTypes/Skitter/PZM_Skitter_Actions"

PZTheMutants.MutantDefinitions = PZTheMutants.MutantDefinitions or {}

local SkitterActions = PZTheMutants.SkitterActions

PZTheMutants.MutantDefinitions.SKITTER = {
    mutantTypeKey = "SKITTER",
    mutantLabel = "Skitter",
    bootstrapName = "SkitterServer",
    logSource = "SkitterServer",

    controller = SkitterActions.Controller,
    getController = SkitterActions.getController,

    protectControllerCreation = false,
    protectControllerRegistration = false,
}
