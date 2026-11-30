--[[
    PZM_Server.lua
    Author: SiaCatty

    Server-side entry point for the PZTheMutants framework.
]]

if isClient() then
    return
end

require "PZTheMutants/PZM_Classification"
require "PZTheMutants/PZM_Sandbox"
require "PZTheMutants/PZM_Registry"
require "PZTheMutants/PZM_Network"
require "PZTheMutants/PZM_HitClaims"
require "PZTheMutants/PZM_PlayerEffects"
require "PZTheMutants/PZM_Lifecycle"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_PublicAPI"
require "PZTheMutants/PZM_MutantTypes"
require "PZTheMutants/PZM_BodyLocations"
require "PZTheMutants/PZM_MutantProperties"
require "PZTheMutants/PZM_OutfitPriority"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper_Critical"

local Lifecycle = PZTheMutants.Lifecycle
local MutantAction = PZTheMutants.MutantAction
local Network = PZTheMutants.Network
local HitClaims = PZTheMutants.HitClaims
local PlayerEffects = PZTheMutants.PlayerEffects
local MutantTypeBootstrap = PZTheMutants.MutantTypeBootstrap
local Logger = PZTheMutants.Logger
local WeeperCritical = PZTheMutants.WeeperCritical
local OutfitPriority = PZTheMutants.OutfitPriority

local LOG_SOURCE = "Server"

local SUBSYSTEMS = {
    {
        name = "OutfitPriority",
        start = OutfitPriority.start,
        requireTrueResult = true,
    },
    {
        name = "WeeperCritical",
        start = WeeperCritical.start,
        requireTrueResult = true,
    },
    {
        name = "HitClaims",
        start = HitClaims.start,
        requireTrueResult = true,
    },
    {
        name = "PlayerEffects",
        start = PlayerEffects.start,
        requireTrueResult = true,
    },
    {
        name = "MutantTypes",
        start = MutantTypeBootstrap.start,
        requireTrueResult = true,
    },
    {
        name = "Network",
        start = Network.start,
        requireTrueResult = true,
    },
    {
        name = "Lifecycle",
        start = Lifecycle.start,
        requireTrueResult = false,
    },
    {
        name = "MutantAction",
        start = MutantAction.start,
        requireTrueResult = true,
    },
}

local function PZM_initializeClassification()
    Logger.debug(
        LOG_SOURCE,
        "PZM_initializeClassification called"
    )

    local slotCounts = PZTheMutants.Sandbox.getClassificationSlotCounts()

    PZTheMutants.Classification.rebuild(slotCounts)
end

---@param subsystemName string
---@param startFunction function
---@param requireTrueResult boolean
---@return boolean
local function PZM_startSubsystem(
    subsystemName,
    startFunction,
    requireTrueResult
)
    local callSucceeded, started, reason =
        pcall(startFunction)

    if not callSucceeded then
        Logger.error(
            LOG_SOURCE,
            "Subsystem startup raised an error: subsystem=%s error=%s",
            tostring(subsystemName),
            tostring(started)
        )

        return false
    end

    if requireTrueResult and started ~= true then
        Logger.error(
            LOG_SOURCE,
            "Subsystem startup failed: subsystem=%s reason=%s",
            tostring(subsystemName),
            tostring(reason or "unknown")
        )

        return false
    end

    return true
end

-- SP
Events.OnGameStart.Add(PZM_initializeClassification)
-- MP
Events.OnServerStarted.Add(PZM_initializeClassification)

for index = 1, #SUBSYSTEMS do
    local subsystem = SUBSYSTEMS[index]

    PZM_startSubsystem(
        subsystem.name,
        subsystem.start,
        subsystem.requireTrueResult
    )
end
