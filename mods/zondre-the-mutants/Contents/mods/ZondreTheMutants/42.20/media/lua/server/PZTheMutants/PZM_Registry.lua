--[[
    PZM_Registry.lua
    Author: SiaCatty

    Server-side runtime registry for active Mutants.
]]

require "PZTheMutants/PZM_Identity"
require "PZTheMutants/PZM_Logger"

PZTheMutants.Registry = PZTheMutants.Registry or {}
PZTheMutants.ActiveMutants = PZTheMutants.ActiveMutants or {}

local Registry = PZTheMutants.Registry
local Identity = PZTheMutants.Identity
local Logger = PZTheMutants.Logger
local ActiveMutants = PZTheMutants.ActiveMutants

local LOG_SOURCE = "Registry"

-- These values live on the module table so a Lua reload cannot immediately reuse an ID that is still owned by an existing runtime.
Registry.nextRuntimeId = Registry.nextRuntimeId or 1
Registry.unregisterListeners = Registry.unregisterListeners or {}

---@class PZMMutantRuntime
---@field zombie IsoZombie
---@field mutantType string
---@field runtimeId integer
---@field action PZMMutantActionRuntime|nil
---@field actionSequence integer
---@field transitionSequence integer
---@field customBehaviorDisabled boolean
---@field customBehaviorError string|nil
---@field controllerState table
---@field actionCallbackScope string|nil

---@alias PZMRuntimeUnregisterListener fun(runtime: PZMMutantRuntime, reason: string)

---@param zombie IsoZombie
---@return string
local function PZM_getZombieLabel(zombie)
    if zombie == nil then
        return "zombie=nil"
    end

    return string.format(
        "onlineId=%s object=%s",
        tostring(zombie:getOnlineID()),
        tostring(zombie)
    )
end

---@return integer
local function PZM_allocateRuntimeId()
    local runtimeId = Registry.nextRuntimeId

    Registry.nextRuntimeId = runtimeId + 1

    return runtimeId
end

---Adds fields introduced after a runtime was created.
---
---This keeps an existing runtime usable after a Lua hot reload without replacing its identity or subtype-owned controller state.
---@param runtime PZMMutantRuntime
---@return PZMMutantRuntime
local function PZM_prepareRuntime(runtime)
    if type(runtime.runtimeId) ~= "number" then
        runtime.runtimeId = PZM_allocateRuntimeId()
    end

    runtime.actionSequence = tonumber(runtime.actionSequence) or 0

    runtime.transitionSequence = tonumber(runtime.transitionSequence) or 0

    if type(runtime.customBehaviorDisabled) ~= "boolean" then
        runtime.customBehaviorDisabled = false
    end

    if type(runtime.controllerState) ~= "table" then
        runtime.controllerState = {}
    end

    return runtime
end

---@param listenerName string
---@param listener PZMRuntimeUnregisterListener
---@return boolean
function Registry.addUnregisterListener(
    listenerName,
    listener
)
    if type(listenerName) ~= "string"
        or listenerName == ""
        or type(listener) ~= "function" then
        return false
    end

    Registry.unregisterListeners[listenerName] = listener

    return true
end

---@param listenerName string
---@return boolean
function Registry.removeUnregisterListener(listenerName)
    if type(listenerName) ~= "string"
        or Registry.unregisterListeners[listenerName] == nil then
        return false
    end

    Registry.unregisterListeners[listenerName] = nil

    return true
end

---@param runtime PZMMutantRuntime
---@param reason string
local function PZM_notifyUnregisterListeners(runtime, reason)
    for listenerName, listener in pairs(
        Registry.unregisterListeners
    ) do
        local succeeded, errorMessage = pcall(
            listener,
            runtime,
            reason
        )

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "Runtime unregister listener failed: listener=%s reason=%s error=%s runtimeId=%s mutantType=%s",
                tostring(listenerName),
                tostring(reason),
                tostring(errorMessage),
                tostring(runtime.runtimeId),
                tostring(runtime.mutantType)
            )
        end
    end
end

---Checks whether an active runtime still points to a usable zombie.
---
---getMovingObjectIndex() is intentionally not used here. 
---During zombie creation it may still be -1 even though the zombie is already a valid member of IsoCell:getZombieList().
---@param zombie IsoZombie
---@return boolean valid
---@return string|nil reason
function Registry.isWorldValid(zombie)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then
        return false, "foreign-owner"
    end
    if zombie == nil then
        return false, "nil-zombie"
    end

    if zombie:isDead() then
        return false, "dead"
    end

    if zombie:getCurrentSquare() == nil then
        return false, "missing-square"
    end

    return true, nil
end

---@param zombie IsoZombie
---@return PZMMutantRuntime|nil
function Registry.get(zombie)
    -- Late ownership also fences packet handlers before the cleanup tick.
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return nil end
    if zombie == nil then
        return nil
    end

    return ActiveMutants[zombie]
end

---@param zombie IsoZombie
---@return boolean
function Registry.isRegistered(zombie)
    return Registry.get(zombie) ~= nil
end

---Registers a validated Mutant runtime.
---
---The persistent outfit remains the long-term identity.
---This table only represents the currently active runtime.
---@param zombie IsoZombie
---@param mutantType string
---@return PZMMutantRuntime|nil
function Registry.register(zombie, mutantType)
    local valid, reason = Registry.isWorldValid(zombie)

    if not valid then
        Logger.warn(
            LOG_SOURCE,
            "Rejected runtime registration: reason=%s %s",
            tostring(reason),
            PZM_getZombieLabel(zombie)
        )

        return nil
    end

    if not Identity.matchesMutantType(zombie, mutantType) then
        Logger.warn(
            LOG_SOURCE,
            "Rejected runtime registration due to identity mismatch: mutantType=%s %s",
            tostring(mutantType),
            PZM_getZombieLabel(zombie)
        )

        return nil
    end

    local existing = ActiveMutants[zombie]

    if existing ~= nil then
        if existing.mutantType ~= mutantType then
            Logger.warn(
                LOG_SOURCE,
                "Replacing runtime with a different Mutant type: old=%s new=%s %s",
                tostring(existing.mutantType),
                tostring(mutantType),
                PZM_getZombieLabel(zombie)
            )
        else
            return PZM_prepareRuntime(existing)
        end

        Registry.unregister(
            zombie,
            "mutant-type-replaced"
        )
    end

    ---@type PZMMutantRuntime
    local runtime = {
        zombie = zombie,
        mutantType = mutantType,
        runtimeId = PZM_allocateRuntimeId(),
        action = nil,
        actionSequence = 0,
        transitionSequence = 0,
        customBehaviorDisabled = false,
        customBehaviorError = nil,
        controllerState = {},
    }

    ActiveMutants[zombie] = runtime

    Logger.debug(
        LOG_SOURCE,
        "Registered Mutant runtime: runtimeId=%s mutantType=%s %s",
        tostring(runtime.runtimeId),
        tostring(mutantType),
        PZM_getZombieLabel(zombie)
    )

    return runtime
end

---@param zombie IsoZombie
---@param reason string|nil
---@return boolean
function Registry.unregister(zombie, reason)
    if zombie == nil then
        return false
    end

    local runtime = ActiveMutants[zombie]

    if runtime == nil then
        return false
    end

    local unregisterReason = reason or "unspecified"

    -- Remove first so listener callbacks cannot observe or recursively unregister a runtime that is already being disposed.
    ActiveMutants[zombie] = nil

    PZM_notifyUnregisterListeners(
        runtime,
        unregisterReason
    )

    Logger.debug(
        LOG_SOURCE,
        "Unregistered Mutant runtime: runtimeId=%s mutantType=%s reason=%s %s",
        tostring(runtime.runtimeId),
        tostring(runtime.mutantType),
        tostring(unregisterReason),
        PZM_getZombieLabel(zombie)
    )

    return true
end

---Removes invalid runtimes.
---
---Only ActiveMutants are scanned. Normal zombies never enter this hot path.
---@return integer removedCount
function Registry.update()
    local staleEntries = nil

    for zombie, runtime in pairs(ActiveMutants) do
        local valid, reason = Registry.isWorldValid(zombie)

        if valid and not Identity.matchesMutantType(
            zombie,
            runtime.mutantType
        ) then
            valid = false
            reason = "persistent-identity-mismatch"
        end

        if not valid then
            staleEntries = staleEntries or {}

            staleEntries[#staleEntries + 1] = {
                zombie = zombie,
                reason = reason,
            }
        end
    end

    if staleEntries == nil then
        return 0
    end

    for i = 1, #staleEntries do
        local entry = staleEntries[i]

        Registry.unregister(entry.zombie, entry.reason)
    end

    return #staleEntries
end

---@return integer
function Registry.count()
    local count = 0

    for _ in pairs(ActiveMutants) do
        count = count + 1
    end

    return count
end
