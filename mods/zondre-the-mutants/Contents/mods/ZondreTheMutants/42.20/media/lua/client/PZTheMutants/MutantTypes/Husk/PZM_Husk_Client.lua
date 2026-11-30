--[[
    PZM_Husk_Client.lua
    Author: SiaCatty

    Client-side Husk action presentation controller.
]]

require "PZTheMutants/PZM_ClientControllerRegistration"
require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Husk/PZM_Husk_Shared"
require "PZTheMutants/MutantTypes/Husk/PZM_Husk_Armor"

PZTheMutants.HuskClient = PZTheMutants.HuskClient or {}

local HuskClient = PZTheMutants.HuskClient
local ClientControllerRegistration = PZTheMutants.ClientControllerRegistration
local HuskArmor = PZTheMutants.HuskArmor
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "HuskClient"

local VARIABLE = {
    ACTION_ACTIVE = "PZTheMutants_ActionActive",
    ACTION_ID = "PZTheMutants_ActionId",
    ACTION_PHASE = "PZTheMutants_ActionPhase",
    HUSK_ACTIVE = "PZTheMutants_HuskActive",
}

HuskClient.started = HuskClient.started or false
HuskClient.Variable = VARIABLE

---@param zombie IsoZombie
---@param state table
local function PZM_writeStateVariables(zombie, state)
    zombie:setVariable(VARIABLE.ACTION_ACTIVE, true)
    zombie:setVariable(VARIABLE.ACTION_ID, state.actionId)
    zombie:setVariable(VARIABLE.ACTION_PHASE, state.phaseId)
    zombie:setVariable(VARIABLE.HUSK_ACTIVE, true)
end

---@param zombie IsoZombie
local function PZM_clearStateVariables(zombie)
    zombie:clearVariable(VARIABLE.ACTION_ACTIVE)
    zombie:clearVariable(VARIABLE.ACTION_ID)
    zombie:clearVariable(VARIABLE.ACTION_PHASE)
    zombie:clearVariable(VARIABLE.HUSK_ACTIVE)
end

---@param zombie IsoZombie
local function PZM_ensureHeadArmor(zombie)
    local success, reason =
        HuskArmor.ensureHeadArmor(zombie)

    if not success then
        Logger.error(
            LOG_SOURCE,
            "Failed to apply Husk head armor: onlineId=%s reason=%s",
            tostring(zombie:getOnlineID()),
            tostring(reason)
        )
    end
end

---@param presentation PZMClientActionPresentation
local function PZM_onStart(presentation)
    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    PZM_ensureHeadArmor(zombie)
    PZM_writeStateVariables(zombie, presentation.state)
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

    -- Idempotent self-healing in case the local visual was lost while the authoritative defend action remained active.
    PZM_ensureHeadArmor(zombie)
    PZM_writeStateVariables(zombie, presentation.state)
end

---@param presentation PZMClientActionPresentation
---@param reason string
local function PZM_onStop(presentation, reason)
    local zombie = presentation.zombie

    if zombie ~= nil then
        HuskArmor.removeHeadArmor(zombie)
        PZM_clearStateVariables(zombie)
    end

    Logger.debug(
        LOG_SOURCE,
        "Stopped Husk presentation: onlineId=%s reason=%s",
        tostring(presentation.onlineId),
        tostring(reason)
    )
end

local Controller = {
    onStart = PZM_onStart,
    onPhaseChanged = PZM_onPhaseChanged,
    onStop = PZM_onStop,
}

HuskClient.Controller = Controller

local REGISTRATION = {
    owner = HuskClient,
    mutantTypeKey = "HUSK",
    mutantLabel = "Husk",
    logSource = LOG_SOURCE,
    controller = Controller,
}

---@return boolean
function HuskClient.start()
    return ClientControllerRegistration.start(REGISTRATION)
end
