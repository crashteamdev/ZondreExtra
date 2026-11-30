--[[
    PZM_Weeper_Actions.lua
    Author: SiaCatty

    Server-side Weeper runtime controller.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper_Shared"

PZTheMutants.WeeperActions = PZTheMutants.WeeperActions or {}

local WeeperActions = PZTheMutants.WeeperActions
local WeeperShared = PZTheMutants.WeeperShared
local Logger = PZTheMutants.Logger
local MutantAction = PZTheMutants.MutantAction

local LOG_SOURCE = "WeeperActions"

---@param zombie IsoZombie
---@return boolean
---@return string|nil
local function PZM_enterSitting(zombie)
    if zombie == nil then
        return false, "zombie-is-nil"
    end

    local square = zombie:getCurrentSquare()

    if square == nil then
        return false, "missing-square"
    end

    -- Do not force ZombieSittingState/OnFloor/KnockedDown from Lua.
    -- Vanilla ZombiePopulationManager.sitAgainstWall() only positions the zombie, sets SitAgainstWall, and aligns its facing to the square wall.
    -- The normal zombie animation/state machinery owns the transition from there.
    if zombie:isSitAgainstWall() then
        return true, nil
    end

    local succeeded, errorMessage = pcall(function()
        zombie:setX(square:getX() + 0.5)
        zombie:setY(square:getY() + 0.5)
        zombie:setSitAgainstWall(true)

        local wallType = square:getWallType()

        if wallType == 0 then
            return
        end

        local directions = {}

        local hasSouth = wallType % 2 >= 1
        local hasNorth = math.floor(wallType / 2) % 2 >= 1
        local hasEast = math.floor(wallType / 4) % 2 >= 1
        local hasWest = math.floor(wallType / 8) % 2 >= 1

        -- Preserve vanilla ZombiePopulationManager.sitAgainstWall() ordering.
        if hasSouth and hasEast then directions[#directions + 1] = IsoDirections.SE end
        if hasSouth and hasWest then directions[#directions + 1] = IsoDirections.SW end
        if hasNorth and hasEast then directions[#directions + 1] = IsoDirections.NE end
        if hasNorth and hasWest then directions[#directions + 1] = IsoDirections.NW end
        if hasSouth then directions[#directions + 1] = IsoDirections.S end
        if hasNorth then directions[#directions + 1] = IsoDirections.N end
        if hasEast then directions[#directions + 1] = IsoDirections.E end
        if hasWest then directions[#directions + 1] = IsoDirections.W end

        if #directions == 0 then
            return
        end

        local direction = directions[ZombRand(#directions) + 1]
        zombie:setDir(direction)
        zombie:setForwardDirection(direction:ToVector())
    end)

    if not succeeded then
        return false, tostring(errorMessage)
    end

    return true, nil
end

---@param runtime PZMMutantRuntime
---@return table
local function PZM_getControllerState(runtime)
    local state = runtime.controllerState
    state.weeper = state.weeper or {}

    local weeperState = state.weeper

    if type(weeperState.cooldownUntilTicks) ~= "number" then
        weeperState.cooldownUntilTicks = 0
    end

    return weeperState
end

---@param zombie IsoZombie
---@param player IsoPlayer
---@param maxDistanceSquared number
---@return boolean
local function PZM_isPlayerWithinCryRange(
    zombie,
    player,
    maxDistanceSquared
)
    if player == nil
        or player:isDead()
        or player:getCurrentSquare() == nil
        or math.floor(player:getZ()) ~= math.floor(zombie:getZ()) then
        return false
    end

    local dx = player:getX() - zombie:getX()
    local dy = player:getY() - zombie:getY()

    return dx * dx + dy * dy <= maxDistanceSquared
end

---@param zombie IsoZombie
---@return boolean
local function PZM_hasLivingPlayerInCryRange(zombie)
    local distance = WeeperShared.Config.CRY_DISTANCE
    local maxDistanceSquared = distance * distance

    if isServer() then
        local players = getOnlinePlayers()

        for index = 0, players:size() - 1 do
            if PZM_isPlayerWithinCryRange(
                zombie,
                players:get(index),
                maxDistanceSquared
            ) then
                return true
            end
        end

        return false
    end

    for index = 0, getNumActivePlayers() - 1 do
        if PZM_isPlayerWithinCryRange(
            zombie,
            getSpecificPlayer(index),
            maxDistanceSquared
        ) then
            return true
        end
    end

    return false
end

---@return number
local function PZM_rollCryCooldownTicks()
    local minimum = WeeperShared.Config.CRY_COOLDOWN_MIN_TICKS
    local maximum = WeeperShared.Config.CRY_COOLDOWN_MAX_TICKS

    return ZombRand(minimum, maximum + 1)
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
local function PZM_onWeepStart(runtime, action)
    local state = PZM_getControllerState(runtime)

    state.cooldownUntilTicks = MutantAction.clockTicks
        + PZM_rollCryCooldownTicks()
end

local WeepStartAnimationStates = {
    [WeeperShared.State.DORMANT] = true,
}

---@type PZMMutantActionDefinition
local WeepActionDefinition = {
    id = WeeperShared.ActionId.WEEP,
    oneTime = true,
    allowCrawler = false,
    allowOnFloor = true,
    targetPolicy = nil,

    initialPhase = WeeperShared.PhaseId.CRY,

    startAnimationStates = WeepStartAnimationStates,
    continueAnimationStates = WeepStartAnimationStates,

    -- The action does not take movement/facing ownership, so completion must
    -- not replay or otherwise alter the still-valid vanilla sitting state.
    resumeVanillaOnComplete = false,

    onStart = PZM_onWeepStart,

    phases = {
        [WeeperShared.PhaseId.CRY] = {
            durationTicks =
                WeeperShared.Config.CRY_ACTION_DURATION_TICKS,
            movement = MutantAction.MovementPolicy.KEEP,
            facing = MutantAction.FacingPolicy.KEEP,
            next = nil,
        },
    },
}

---@param runtime PZMMutantRuntime
---@param deltaTicks number
local function PZM_updateIdle(runtime, deltaTicks)
    local zombie = runtime.zombie

    if zombie == nil or zombie:isDead() then
        return
    end

    local weeperState = PZM_getControllerState(runtime)

    -- Every realization starts Dormant, even if vanilla happened to acquire a target during the creation window.
    -- Vanilla may immediately wake it again on the following state update if that stimulus is still valid.
    if not weeperState.sittingAppliedForRealization then
        if isServer() and zombie:getOnlineID() == -1 then
            return
        end
        local entered, reason = PZM_enterSitting(zombie)

        if entered then
            weeperState.sittingAppliedForRealization = true
        else
            Logger.warn(
                LOG_SOURCE,
                "Failed initial Weeper sitting application: runtimeId=%s onlineId=%s reason=%s",
                tostring(runtime.runtimeId),
                tostring(zombie:getOnlineID()),
                tostring(reason)
            )
        end

        return
    end

    -- Idle is occasionally used by vanilla as a transient transition even while a player target is still held. 
    -- Re-dormancy therefore requires both vanilla idle and no valid target player.
    if WeeperShared.isIdle(zombie) then
        if not WeeperShared.hasLivingPlayerTarget(zombie) then
            local entered, reason = PZM_enterSitting(zombie)

            if not entered then
                Logger.warn(
                    LOG_SOURCE,
                    "Failed Weeper re-dormancy sitting application: runtimeId=%s onlineId=%s reason=%s",
                    tostring(runtime.runtimeId),
                    tostring(zombie:getOnlineID()),
                    tostring(reason)
                )
            end
        end

        return
    end

    if not WeeperShared.isDormant(zombie) then
        return
    end

    if MutantAction.clockTicks < weeperState.cooldownUntilTicks then
        return
    end

    if not PZM_hasLivingPlayerInCryRange(zombie) then
        return
    end

    local started, reason = MutantAction.startAction(
        runtime,
        WeeperShared.ActionId.WEEP,
        nil,
        nil
    )

    if not started then
        Logger.debug(
            LOG_SOURCE,
            "Weeper cry action did not start: runtimeId=%s onlineId=%s reason=%s",
            tostring(runtime.runtimeId),
            tostring(zombie:getOnlineID()),
            tostring(reason)
        )
    end
end

---@type PZMMutantController
local Controller = {
    actions = {
        [WeeperShared.ActionId.WEEP] = WeepActionDefinition,
    },
    idleUpdateIntervalTicks =
        WeeperShared.Config.IDLE_UPDATE_INTERVAL_TICKS,
    updateIdle = PZM_updateIdle,
}

WeeperActions.ActionId = WeeperShared.ActionId
WeeperActions.PhaseId = WeeperShared.PhaseId
WeeperActions.WeepActionDefinition = WeepActionDefinition
WeeperActions.Controller = Controller
WeeperActions.enterSitting = PZM_enterSitting

---@return PZMMutantController
function WeeperActions.getController()
    return Controller
end
