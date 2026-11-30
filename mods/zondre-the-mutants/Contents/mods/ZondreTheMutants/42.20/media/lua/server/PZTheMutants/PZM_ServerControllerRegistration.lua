--[[
    PZM_ServerControllerRegistration.lua
    Author: SiaCatty

    Shared server-side registration path for Mutant action controllers.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_MutantAction"

PZTheMutants.ServerControllerRegistration = PZTheMutants.ServerControllerRegistration or {}

local ServerControllerRegistration = PZTheMutants.ServerControllerRegistration
local MutantAction = PZTheMutants.MutantAction
local Logger = PZTheMutants.Logger

---@class PZMServerControllerRegistrationDefinition
---@field owner table
---@field mutantTypeKey string
---@field mutantLabel string
---@field logSource string
---@field getController function
---@field initialize fun(mutantType: string): boolean, string|nil
---@field protectControllerCreation boolean
---@field protectControllerRegistration boolean

---@param definition PZMServerControllerRegistrationDefinition
---@param reason string
---@param behaviorFailure boolean
---@return boolean
---@return string
local function PZM_fail(
    definition,
    reason,
    behaviorFailure
)
    definition.owner.started = false
    definition.owner.registrationError = reason

    if behaviorFailure then
        Logger.error(
            definition.logSource,
            "%s custom behavior remains disabled: %s",
            definition.mutantLabel,
            tostring(reason)
        )
    else
        Logger.error(
            definition.logSource,
            "%s",
            tostring(reason)
        )
    end

    return false, reason
end

---@param definition PZMServerControllerRegistrationDefinition
---@return table|nil
---@return string|nil
local function PZM_getController(definition)
    if not definition.protectControllerCreation then
        return definition.getController(), nil
    end

    local callSucceeded, controller, controllerError =
        pcall(definition.getController)

    if not callSucceeded then
        return nil,
            definition.mutantLabel
                .. " controller creation failed: "
                .. tostring(controller)
    end

    if controller == nil then
        return nil,
            controllerError
                or definition.mutantLabel
                    .. " controller is unavailable"
    end

    return controller, nil
end

---@param definition PZMServerControllerRegistrationDefinition
---@param mutantType string
---@param controller table
---@return boolean
---@return string|nil
local function PZM_registerController(
    definition,
    mutantType,
    controller
)
    if not definition.protectControllerRegistration then
        return MutantAction.registerController(
            mutantType,
            controller
        )
    end

    local callSucceeded, registered, registrationError =
        pcall(
            MutantAction.registerController,
            mutantType,
            controller
        )

    if not callSucceeded then
        return false,
            definition.mutantLabel
                .. " controller registration failed: "
                .. tostring(registered)
    end

    return registered, registrationError
end

---@param definition PZMServerControllerRegistrationDefinition
---@return boolean
---@return string|nil
function ServerControllerRegistration.start(definition)
    if isClient() then
        return false, "client-environment"
    end

    local mutantType = PZTheMutants.MutantTypes
        and PZTheMutants.MutantTypes[definition.mutantTypeKey]
        or nil

    if type(mutantType) ~= "string" or mutantType == "" then
        return PZM_fail(
            definition,
            "canonical "
                .. definition.mutantLabel
                .. " mutant type is unavailable",
            false
        )
    end

    if definition.initialize ~= nil then
        local prepared, preparationError =
            definition.initialize(mutantType)

        if not prepared then
            return PZM_fail(
                definition,
                preparationError
                    or "unknown registration prerequisite failure",
                false
            )
        end
    end

    local controller, controllerError =
        PZM_getController(definition)

    if controller == nil then
        return PZM_fail(
            definition,
            controllerError
                or definition.mutantLabel
                    .. " controller is unavailable",
            true
        )
    end

    if MutantAction.getController(mutantType) == controller then
        definition.owner.started = true
        definition.owner.registrationError = nil

        return true, nil
    end

    local registered, registrationError =
        PZM_registerController(
            definition,
            mutantType,
            controller
        )

    if not registered then
        local reason = registrationError
            or "unknown controller registration failure"

        return PZM_fail(
            definition,
            reason,
            true
        )
    end

    definition.owner.started = true
    definition.owner.registrationError = nil

    Logger.debug(
        definition.logSource,
        "Registered server controller for mutantType=%s",
        tostring(mutantType)
    )

    return true, nil
end
