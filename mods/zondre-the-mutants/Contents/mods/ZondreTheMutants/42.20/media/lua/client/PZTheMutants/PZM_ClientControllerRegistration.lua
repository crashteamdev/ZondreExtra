--[[
    PZM_ClientControllerRegistration.lua
    Author: SiaCatty

    Shared client-side registration path for Mutant presentation controllers.
]]

require "PZTheMutants/PZM_ActionPresentation"
require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"

PZTheMutants.ClientControllerRegistration = PZTheMutants.ClientControllerRegistration or {}

local ClientControllerRegistration = PZTheMutants.ClientControllerRegistration
local ActionPresentation = PZTheMutants.ActionPresentation
local Logger = PZTheMutants.Logger

---@class PZMClientControllerRegistrationDefinition
---@field owner table
---@field mutantTypeKey string
---@field mutantLabel string
---@field logSource string
---@field controller table

---@param definition PZMClientControllerRegistrationDefinition
---@return boolean
function ClientControllerRegistration.start(definition)
    if isServer() then
        return false
    end

    if definition.owner.started then
        return true
    end

    local mutantType = PZTheMutants.MutantTypes
        and PZTheMutants.MutantTypes[definition.mutantTypeKey]
        or nil

    if type(mutantType) ~= "string" or mutantType == "" then
        Logger.error(
            definition.logSource,
            "Cannot register %s presentation: mutant type is unavailable",
            definition.mutantLabel
        )
        return false
    end

    local registered, reason =
        ActionPresentation.registerController(
            mutantType,
            definition.controller
        )

    if not registered then
        Logger.error(
            definition.logSource,
            "Cannot register %s presentation: reason=%s",
            definition.mutantLabel,
            tostring(reason)
        )
        return false
    end

    definition.owner.started = true

    Logger.debug(
        definition.logSource,
        "Registered client presentation for mutantType=%s",
        tostring(mutantType)
    )

    return true
end
