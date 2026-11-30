--[[
    PZM_Weeper.lua
    Author: SiaCatty

    Server-side composition definition for the Weeper Mutant type.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper_Actions"

PZTheMutants.MutantDefinitions =
    PZTheMutants.MutantDefinitions or {}

local WeeperActions = PZTheMutants.WeeperActions

PZTheMutants.MutantDefinitions.WEEPER = {
    mutantTypeKey = "WEEPER",
    mutantLabel = "Weeper",
    bootstrapName = "WeeperServer",
    logSource = "WeeperServer",

    controller = WeeperActions.Controller,
    getController = WeeperActions.getController,

    protectControllerCreation = false,
    protectControllerRegistration = false,
}
