--[[
    PZM_ActionStateAdapter.lua
    Author: SiaCatty

    Shared Lua-only bridge between Mutant actions and vanilla zombie AI states.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.ActionStateAdapter =
    PZTheMutants.ActionStateAdapter or {}

local ActionStateAdapter = PZTheMutants.ActionStateAdapter

-- IMPORTANT!!! : B42.20 registers this ActionContext name to GenericDefaultState for every zombie: including crawlers and MP remote zombies.
-- GenericDefaultState has no enter/execute/exit behavior and its default isMoving() result is false.
local HOLD_STATE_NAME = "attackvehicle-network"

ActionStateAdapter.HOLD_STATE_NAME = HOLD_STATE_NAME

---@class PZMActionStateLease
---@field holdState State

---Returns the canonical base name used by action animation eligibility.
---@param stateName string|nil
---@return string|nil
function ActionStateAdapter.normalizeAnimationStateName(stateName)
    if type(stateName) ~= "string" or stateName == "" then
        return nil
    end

    local normalizedName = string.lower(stateName)
    normalizedName = string.gsub(normalizedName, "\\", "/")
    normalizedName = string.match(normalizedName, "([^/]+)$")

    if normalizedName == nil or normalizedName == "" then
        return nil
    end

    normalizedName = string.gsub(
        normalizedName,
        "%-network$",
        ""
    )

    return normalizedName
end

---Returns the zombie's current authoritative animation-state base name.
---@param zombie IsoZombie|nil
---@return string|nil
function ActionStateAdapter.getCurrentAnimationStateName(zombie)
    if zombie == nil then
        return nil
    end

    if isServer() and zombie:getOwner() ~= nil then
        local replicatedStateName =
            ActionStateAdapter.normalizeAnimationStateName(
                zombie:getRealState()
            )

        if replicatedStateName ~= nil then
            return replicatedStateName
        end
    end

    return ActionStateAdapter.normalizeAnimationStateName(
        zombie:getCurrentActionContextStateName()
    )
end

---@param zombie IsoZombie
---@return PZMActionStateLease|nil
---@return string|nil
function ActionStateAdapter.acquire(zombie)
    if zombie == nil then
        return nil, "zombie-is-nil"
    end

    local holdState = zombie:tryGetAIState(HOLD_STATE_NAME)

    if holdState == nil then
        return nil, "vanilla-hold-state-unavailable"
    end

    ---@type PZMActionStateLease
    local lease = {
        holdState = holdState
    }

    return lease, nil
end

---Applies the borrowed no-op state. Action eligibility is owned by the caller;
---this adapter only applies a lease that has already been authorized.
---@param zombie IsoZombie
---@param lease PZMActionStateLease
---@return boolean
---@return string|nil
function ActionStateAdapter.apply(zombie, lease)
    if zombie == nil or lease == nil or lease.holdState == nil then
        return false, "invalid-hold-lease"
    end

    if zombie:getCurrentState() ~= lease.holdState then
        zombie:changeState(lease.holdState)
    end

    -- zombie:setVariable("bMoving", false)

    return true, nil
end

---Applies the borrowed no-op state for client presentation.
---
---The server has already decided that the Mutant action is active. 
---The client controller decides whether its local state is presentation-compatible before calling this function. 
---This adapter therefore validates only the lease.
---@param zombie IsoZombie
---@param lease PZMActionStateLease
---@return boolean
---@return string|nil
function ActionStateAdapter.applyPresentation(zombie, lease)
    if zombie == nil or lease == nil or lease.holdState == nil then
        return false, "invalid-hold-lease"
    end

    if zombie:getCurrentState() ~= lease.holdState then
        zombie:changeState(lease.holdState)
    end

    return true, nil
end

---@param zombie IsoZombie
---@return State|nil
function ActionStateAdapter.getVanillaResumeState(zombie)
    if zombie == nil then
        return nil
    end

    local actionStateName =
        zombie:getCurrentActionContextStateName()

    if type(actionStateName) ~= "string"
        or actionStateName == "" then
        return nil
    end

    return zombie:tryGetAIState(actionStateName)
end


local function PZM_cancelCurrentPath(zombie)
    local pathFindBehavior = zombie:getPathFindBehavior2()

    if pathFindBehavior ~= nil then
        pathFindBehavior:cancel()
    end

    zombie:setPath2(nil)
end


local function PZM_releaseLocalState(
    zombie,
    lease,
    resumeVanilla
)
    if zombie == nil
        or lease == nil
        or resumeVanilla == false then
        return
    end

    local currentAnimationStateName =
        ActionStateAdapter.getCurrentAnimationStateName(zombie)

    -- Uses the raw ActionContext name internally, preserving "-network".
    local resumeState =
        ActionStateAdapter.getVanillaResumeState(zombie)

    local target = zombie:getTarget()

    local hasValidPlayerTarget =
        target ~= nil
        and instanceof(target, "IsoPlayer")
        and not target:isDead()
        and target:getCurrentSquare() ~= nil

    -- WalkTowardState requires a valid path/movement goal before entry.
    if currentAnimationStateName == "walktoward" then
        if hasValidPlayerTarget and resumeState ~= nil then
            zombie:pathToCharacter(target)
            zombie:changeState(resumeState)
            return
        end

        zombie:changeState(ZombieIdleState.instance())
        return
    end

    -- Holding the zombie may have allowed the ActionContext to fall back to idle despite retaining a valid player target.
    if currentAnimationStateName == "idle"
        and hasValidPlayerTarget then
        zombie:pathToCharacter(target)
        zombie:changeState(WalkTowardState.instance())
        return
    end

    -- Attack, lunge, face-target and their network variants are resolved through IsoZombie's vanilla AI-state registry.
    if resumeState ~= nil then
        zombie:changeState(resumeState)
        return
    end

    -- Defensive fallback for an unknown or unmapped ActionContext state.
    if hasValidPlayerTarget then
        zombie:pathToCharacter(target)
        zombie:changeState(WalkTowardState.instance())
        return
    end

    zombie:changeState(ZombieIdleState.instance())
end


---Releases an authoritative movement hold.
---
---A client-owned MP zombie is normally simulated by its owning client.
---The server's GenericDefaultState is only its remote representation,
---so it must not force the replicated zombie into a local vanilla state.
function ActionStateAdapter.releaseAuthority(
    zombie,
    lease,
    resumeVanilla
)
    if zombie == nil
        or lease == nil
        or resumeVanilla == false then
        return
    end

    if isServer() and zombie:getOwner() ~= nil then
        return
    end

    PZM_releaseLocalState(
        zombie,
        lease,
        true
    )
end

---Releases the local client presentation hold.
---
---The server has already authorized the action termination.
---This only restores the client's local vanilla simulation/presentation.
function ActionStateAdapter.releasePresentation(
    zombie,
    lease,
    resumeVanilla
)
    PZM_releaseLocalState(
        zombie,
        lease,
        resumeVanilla
    )
end
