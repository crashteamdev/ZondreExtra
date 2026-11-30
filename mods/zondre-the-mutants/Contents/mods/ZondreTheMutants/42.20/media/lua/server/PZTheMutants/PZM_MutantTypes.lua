--[[
    PZM_MutantTypes.lua
    Author: SiaCatty

    Central server-side manifest and bootstrap for Mutant type composition.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/PZM_ServerControllerRegistration"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker"
require "PZTheMutants/MutantTypes/Husk/PZM_Husk"
require "PZTheMutants/MutantTypes/Skitter/PZM_Skitter"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper"

PZTheMutants.MutantTypeBootstrap = PZTheMutants.MutantTypeBootstrap or {}

local MutantTypeBootstrap = PZTheMutants.MutantTypeBootstrap
local MutantDefinitions = PZTheMutants.MutantDefinitions
local ServerControllerRegistration = PZTheMutants.ServerControllerRegistration
local MutantAction = PZTheMutants.MutantAction
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "Server"

local MANIFEST = {
    MutantDefinitions.PUKER,
    MutantDefinitions.HUSK,
    MutantDefinitions.SKITTER,
    MutantDefinitions.WRECKER,
    MutantDefinitions.LEAPER,
    MutantDefinitions.WEEPER,
}

MutantTypeBootstrap.Manifest = MANIFEST

---@param definition PZMServerControllerRegistrationDefinition
---@return string|nil
local function PZM_getCanonicalMutantType(definition)
    local mutantType = PZTheMutants.MutantTypes
        and PZTheMutants.MutantTypes[definition.mutantTypeKey]
        or nil

    if type(mutantType) ~= "string" or mutantType == "" then
        return nil
    end

    return mutantType
end

---@param definition PZMServerControllerRegistrationDefinition
---@return boolean
local function PZM_isDefinitionStarted(definition)
    if not definition.owner.started then
        return false
    end

    local mutantType = PZM_getCanonicalMutantType(definition)

    return mutantType ~= nil
        and MutantAction.getController(mutantType)
            == definition.controller
end

---@param definition PZMServerControllerRegistrationDefinition
local function PZM_prepareCompatibilityBootstrap(definition)
    local bootstrap =
        PZTheMutants[definition.bootstrapName] or {}

    PZTheMutants[definition.bootstrapName] = bootstrap

    bootstrap.started = bootstrap.started or false
    bootstrap.registrationError = bootstrap.registrationError or nil

    definition.owner = bootstrap

    bootstrap.start = function()
        return ServerControllerRegistration.start(definition)
    end

    bootstrap.isStarted = function()
        return PZM_isDefinitionStarted(definition)
    end

    bootstrap.getRegistrationError = function()
        return bootstrap.registrationError
    end
end

for index = 1, #MANIFEST do
    PZM_prepareCompatibilityBootstrap(MANIFEST[index])
end

---@param definition PZMServerControllerRegistrationDefinition
---@return boolean
---@return string|nil
function MutantTypeBootstrap.startDefinition(definition)
    return ServerControllerRegistration.start(definition)
end

---@return boolean
---@return string|nil
function MutantTypeBootstrap.start()
    if isClient() then
        return false, "client-environment"
    end

    for index = 1, #MANIFEST do
        local definition = MANIFEST[index]
        local callSucceeded, started, reason =
            pcall(
                MutantTypeBootstrap.startDefinition,
                definition
            )

        if not callSucceeded then
            Logger.error(
                LOG_SOURCE,
                "Subsystem startup raised an error: subsystem=%s error=%s",
                tostring(definition.bootstrapName),
                tostring(started)
            )
        elseif started ~= true then
            Logger.error(
                LOG_SOURCE,
                "Subsystem startup failed: subsystem=%s reason=%s",
                tostring(definition.bootstrapName),
                tostring(reason or "unknown")
            )
        end
    end

    return true, nil
end
