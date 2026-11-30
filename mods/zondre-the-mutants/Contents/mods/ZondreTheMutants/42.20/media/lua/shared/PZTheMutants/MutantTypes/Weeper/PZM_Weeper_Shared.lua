--[[
    PZM_Weeper_Shared.lua
    Author: SiaCatty

    Shared Weeper gameplay constants.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_ActionStateAdapter"

PZTheMutants.WeeperShared = PZTheMutants.WeeperShared or {}

local WeeperShared = PZTheMutants.WeeperShared
local ActionStateAdapter = PZTheMutants.ActionStateAdapter

WeeperShared.State = {
    DORMANT = "sitting",
    IDLE = "idle",
}

WeeperShared.ActionId = {
    WEEP = "weep",
}

WeeperShared.PhaseId = {
    CRY = "cry",
}

WeeperShared.Config = {
    IDLE_UPDATE_INTERVAL_TICKS = 60,

    CRY_DISTANCE = 20,
    CRY_ACTION_DURATION_TICKS = 550,
    CRY_COOLDOWN_MIN_TICKS = 180,
    CRY_COOLDOWN_MAX_TICKS = 300,
    PANIC_AMOUNT = 10,
    PANIC_PULSE_COOLDOWN_TICKS = 300,
}

---@param zombie IsoZombie|nil
---@return string|nil
function WeeperShared.getAnimationStateName(zombie)
    return ActionStateAdapter.getCurrentAnimationStateName(zombie)
end

---@param zombie IsoZombie|nil
---@return boolean
function WeeperShared.isDormant(zombie)
    return zombie ~= nil and zombie:isSitAgainstWall()
end

---@param zombie IsoZombie|nil
---@return boolean
function WeeperShared.isIdle(zombie)
    return WeeperShared.getAnimationStateName(zombie)
        == WeeperShared.State.IDLE
end

---@param zombie IsoZombie|nil
---@return boolean
function WeeperShared.hasLivingPlayerTarget(zombie)
    if zombie == nil then
        return false
    end

    local target = zombie:getTarget()

    return target ~= nil
        and instanceof(target, "IsoPlayer")
        and not target:isDead()
        and target:getCurrentSquare() ~= nil
end
