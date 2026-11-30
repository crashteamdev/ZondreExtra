--[[
    PZM_Weeper_Critical.lua
    Author: SiaCatty

    Victim-scoped Weeper combat protection.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Identity"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper_Shared"

PZTheMutants.WeeperCritical = PZTheMutants.WeeperCritical or {}

local WeeperCritical = PZTheMutants.WeeperCritical
local Identity = PZTheMutants.Identity
local Logger = PZTheMutants.Logger
local WeeperShared = PZTheMutants.WeeperShared

local LOG_SOURCE = "WeeperCritical"
local MELEE_RESTORE_CARRY_MS = 250

---@class PZMWeeperPendingCriticalRestore
---@field critical boolean
---@field expiresAt number

---@type table<IsoGameCharacter, PZMWeeperPendingCriticalRestore>
local pendingMeleeRestore = {}

local restoreTickRegistered = false
local PZM_onRestoreTick

WeeperCritical.started = WeeperCritical.started or false

---@param target IsoGameCharacter|nil
---@return boolean
local function PZM_isWeeper(target)
    if target == nil
        or not instanceof(target, "IsoZombie") then
        return false
    end

    return Identity.matchesMutantType(
        target,
        PZTheMutants.MutantTypes.WEEPER
    )
end

---@param wielder IsoGameCharacter|nil
---@param requireFresh boolean
local function PZM_restorePendingMeleeCritical(
    wielder,
    requireFresh
)
    if wielder == nil then
        return
    end

    local pending = pendingMeleeRestore[wielder]

    if pending == nil then
        return
    end

    pendingMeleeRestore[wielder] = nil

    if requireFresh and pending.expiresAt < getTimestampMs() then
        return
    end

    wielder:setCriticalHit(pending.critical)
end

local function PZM_scheduleRestoreTick()
    if restoreTickRegistered then
        return
    end

    Events.OnTick.Add(PZM_onRestoreTick)
    restoreTickRegistered = true
end

PZM_onRestoreTick = function()
    for wielder in pairs(pendingMeleeRestore) do
        PZM_restorePendingMeleeCritical(
            wielder,
            false
        )
    end

    Events.OnTick.Remove(PZM_onRestoreTick)
    restoreTickRegistered = false
end

---@param wielder IsoGameCharacter
---@param weapon HandWeapon
local function PZM_onWeaponSwing(wielder, weapon)
    pendingMeleeRestore[wielder] = nil
end

---@param wielder IsoGameCharacter
---@param target IsoGameCharacter
---@param weapon HandWeapon
---@param damageSplit number
local function PZM_onWeaponHitCharacter(
    wielder,
    target,
    weapon,
    damageSplit
)
    if wielder == nil or weapon == nil then
        return
    end

    local isRanged = weapon:isRanged()

    if not isRanged then
        PZM_restorePendingMeleeCritical(wielder, true)
    else
        pendingMeleeRestore[wielder] = nil
    end

    if not PZM_isWeeper(target) then
        return
    end

    -- A hit on a Dormant Weeper is used only as a wake-up stimulus.
    -- AvoidDamage makes the current Hit() return before damage, hitConsequences, wasHit, and the sitting hit-reaction/knockdown path.
    if WeeperShared.isDormant(target) then
        target:setAvoidDamage(true)

        -- AvoidDamage returns before vanilla Hit() calls setAttackedBy().
        -- Give the zombie an explicit target so vanilla sitting AI can wake and transition through its normal get-up path.
        target:setTarget(wielder)
        target:pathToCharacter(wielder)

        return
    end

    if not wielder:isCriticalHit() then
        return
    end

    if not isRanged then
        pendingMeleeRestore[wielder] = {
            critical = true,
            expiresAt = getTimestampMs()
                + MELEE_RESTORE_CARRY_MS,
        }
        PZM_scheduleRestoreTick()
    end

    -- Active Weeper:
    -- remove only the critical contribution.
    -- Independent firearm knockdown behavior remains vanilla.
    wielder:setCriticalHit(false)
end

---@return boolean
function WeeperCritical.start()
    if WeeperCritical.started then
        return true
    end

    Events.OnWeaponSwing.Add(PZM_onWeaponSwing)
    Events.OnWeaponHitCharacter.Add(PZM_onWeaponHitCharacter)

    WeeperCritical.started = true

    Logger.debug(
        LOG_SOURCE,
        "Started Weeper combat protection"
    )

    return true
end
