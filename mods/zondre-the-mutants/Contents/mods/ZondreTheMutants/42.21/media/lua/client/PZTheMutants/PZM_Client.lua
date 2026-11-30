--[[
    PZM_Client.lua
    Author: SiaCatty

    Client-side framework entry point.
]]

require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_PublicAPI"
require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/PZM_ActionPresentation"
require "PZTheMutants/PZM_ClientHitDetection"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Client"
require "PZTheMutants/MutantTypes/Husk/PZM_Husk_Client"
require "PZTheMutants/MutantTypes/Skitter/PZM_Skitter_Client"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker_Client"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_Client"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper_Client"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper_Critical"
require "PZTheMutants/MutantTypes/Puker/PZM_Puker_Moodle"
require "PZTheMutants/PZM_SingleplayerPresentation"
require "PZTheMutants/PZM_ClientLifecycle"
require "PZTheMutants/PZM_BodyLocations"
require "PZTheMutants/ZTM_ALifeBridge"

local Logger = PZTheMutants.Logger
local ClientNetwork = PZTheMutants.ClientNetwork
local ActionPresentation = PZTheMutants.ActionPresentation
local ClientHitDetection = PZTheMutants.ClientHitDetection
local PukerClient = PZTheMutants.PukerClient
local HuskClient = PZTheMutants.HuskClient
local SkitterClient = PZTheMutants.SkitterClient
local WreckerClient = PZTheMutants.WreckerClient
local LeaperClient = PZTheMutants.LeaperClient
local WeeperClient = PZTheMutants.WeeperClient
local WeeperCritical = PZTheMutants.WeeperCritical
local PukerMoodle = PZTheMutants.PukerMoodle
local SingleplayerPresentation = PZTheMutants.SingleplayerPresentation
local ClientLifecycle = PZTheMutants.ClientLifecycle

local LOG_SOURCE = "Client"

local SUBSYSTEMS = {
    { name = "WeeperCritical", start = WeeperCritical.start },
    { name = "PukerClient", start = PukerClient.start },
    { name = "HuskClient", start = HuskClient.start },
    { name = "SkitterClient", start = SkitterClient.start },
    { name = "WreckerClient", start = WreckerClient.start },
    { name = "LeaperClient", start = LeaperClient.start },
    { name = "WeeperClient", start = WeeperClient.start },
    { name = "PukerMoodle", start = PukerMoodle.start },
    {
        name = "ActionPresentation",
        start = ActionPresentation.start,
    },
    {
        name = "ClientHitDetection",
        start = ClientHitDetection.start,
    },
    {
        name = "SingleplayerPresentation",
        start = SingleplayerPresentation.start,
    },
    { name = "ClientNetwork", start = ClientNetwork.start },
    { name = "ClientLifecycle", start = ClientLifecycle.start },
}

---@param subsystemName string
---@param startFunction function
---@return boolean
local function PZM_startSubsystem(subsystemName, startFunction)
    local succeeded, started, reason = pcall(startFunction)

    if not succeeded then
        Logger.error(
            LOG_SOURCE,
            "Client subsystem startup raised an error: subsystem=%s error=%s",
            tostring(subsystemName),
            tostring(started)
        )
        return false
    end

    if started ~= true then
        Logger.error(
            LOG_SOURCE,
            "Client subsystem startup failed: subsystem=%s reason=%s",
            tostring(subsystemName),
            tostring(reason or "unknown")
        )
        return false
    end

    return true
end

-- Controller registration must precede packet reception. Otherwise a state arriving during startup could be valid but have no presentation owner.
for index = 1, #SUBSYSTEMS do
    local subsystem = SUBSYSTEMS[index]

    PZM_startSubsystem(
        subsystem.name,
        subsystem.start
    )
end

Logger.debug(
    LOG_SOURCE,
    "PZTheMutants client framework initialized"
)
