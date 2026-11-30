--[[
    PZM_Skitter_Client.lua
    Author: SiaCatty

    Client-side Skitter action presentation controller.
]]

require "PZTheMutants/PZM_ClientControllerRegistration"
require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Skitter/PZM_Skitter_Shared"

PZTheMutants.SkitterClient = PZTheMutants.SkitterClient or {}

local SkitterClient = PZTheMutants.SkitterClient
local ClientControllerRegistration = PZTheMutants.ClientControllerRegistration
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "SkitterClient"

local DEFAULT_TURN_DELTA = 1.0
local RUSH_TURN_DELTA = 10.0

local VARIABLE = {
    ACTION_ACTIVE = "PZTheMutants_ActionActive",
    ACTION_ID = "PZTheMutants_ActionId",
    ACTION_PHASE = "PZTheMutants_ActionPhase",
    SKITTER_ACTIVE = "PZTheMutants_SkitterActive",
}

SkitterClient.started = SkitterClient.started or false
SkitterClient.Variable = VARIABLE

---@param zombie IsoZombie
---@param state table
local function PZM_writeStateVariables(zombie, state)
    zombie:setVariable(VARIABLE.ACTION_ACTIVE, true)
    zombie:setVariable(VARIABLE.ACTION_ID, state.actionId)
    zombie:setVariable(VARIABLE.ACTION_PHASE, state.phaseId)
    zombie:setVariable(VARIABLE.SKITTER_ACTIVE, true)
end

---@param zombie IsoZombie
local function PZM_clearStateVariables(zombie)
    zombie:clearVariable(VARIABLE.ACTION_ACTIVE)
    zombie:clearVariable(VARIABLE.ACTION_ID)
    zombie:clearVariable(VARIABLE.ACTION_PHASE)
    zombie:clearVariable(VARIABLE.SKITTER_ACTIVE)
end

---@param presentation PZMClientActionPresentation
local function PZM_onStart(presentation)
    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    PZM_writeStateVariables(zombie, presentation.state)
    zombie:setTurnDelta(RUSH_TURN_DELTA)
end

---@param presentation PZMClientActionPresentation
---@param previousState table
local function PZM_onPhaseChanged(
    presentation,
    previousState
)
    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    PZM_writeStateVariables(zombie, presentation.state)
end

---@param presentation PZMClientActionPresentation
---@param reason string
local function PZM_onStop(presentation, reason)
    local zombie = presentation.zombie

    if zombie ~= nil then
        zombie:setTurnDelta(DEFAULT_TURN_DELTA)
        PZM_clearStateVariables(zombie)
    end

    Logger.debug(
        LOG_SOURCE,
        "Stopped Skitter presentation: onlineId=%s reason=%s",
        tostring(presentation.onlineId),
        tostring(reason)
    )
end

local Controller = {
    onStart = PZM_onStart,
    onPhaseChanged = PZM_onPhaseChanged,
    onStop = PZM_onStop,
}

SkitterClient.Controller = Controller

local REGISTRATION = {
    owner = SkitterClient,
    mutantTypeKey = "SKITTER",
    mutantLabel = "Skitter",
    logSource = LOG_SOURCE,
    controller = Controller,
}

---@return boolean
function SkitterClient.start()
    return ClientControllerRegistration.start(REGISTRATION)
end
