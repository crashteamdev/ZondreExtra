--[[
    PZM_ClientHitDetection.lua
    Author: SiaCatty

    Client-side local-player hit detection for authoritative Mutant action regions.
]]

require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_NetworkProtocol"

PZTheMutants.ClientHitDetection = PZTheMutants.ClientHitDetection or {}

local ClientHitDetection = PZTheMutants.ClientHitDetection
local ClientNetwork = PZTheMutants.ClientNetwork
local Logger = PZTheMutants.Logger
local Protocol = PZTheMutants.NetworkProtocol

local LOG_SOURCE = "ClientHitDetection"
local NETWORK_LISTENER_NAME = "ClientHitDetection"
local ACTION_LISTENER_NAME = "ClientHitDetectionSP"

ClientHitDetection.started = ClientHitDetection.started or false
ClientHitDetection.registrationScheduled = ClientHitDetection.registrationScheduled or false
ClientHitDetection.activeWindows = ClientHitDetection.activeWindows or {}

local ActiveWindows = ClientHitDetection.activeWindows

---@class PZMClientHitWindow
---@field runtimeId integer
---@field onlineId integer
---@field mutantType string
---@field actionId string
---@field actionSequence integer
---@field transitionSequence integer
---@field cellLookup table<integer, table<integer, table<integer, boolean>>>
---@field claimedPlayers table<IsoPlayer, boolean>

---@param hitRegion table
---@return table<integer, table<integer, table<integer, boolean>>>|nil
local function PZM_buildCellLookup(hitRegion)
    if type(hitRegion) ~= "table"
        or hitRegion.kind ~= "cells"
        or type(hitRegion.cells) ~= "table" then
        return nil
    end

    local cells = hitRegion.cells
    local lookup = {}

    for index = 1, #cells, 3 do
        local x = cells[index]
        local y = cells[index + 1]
        local z = cells[index + 2]

        if x == nil or y == nil or z == nil then
            return nil
        end

        local byZ = lookup[z]

        if byZ == nil then
            byZ = {}
            lookup[z] = byZ
        end

        local byX = byZ[x]

        if byX == nil then
            byX = {}
            byZ[x] = byX
        end

        byX[y] = true
    end

    return lookup
end

---@param window PZMClientHitWindow
---@param square IsoGridSquare
---@return boolean
local function PZM_containsSquare(window, square)
    local byZ = window.cellLookup[square:getZ()]

    if byZ == nil then
        return false
    end

    local byX = byZ[square:getX()]

    return byX ~= nil and byX[square:getY()] == true
end

---@param state table
local function PZM_removeWindowForState(state)
    if type(state) ~= "table" then
        return
    end

    local runtimeId = state.runtimeId
    local window = ActiveWindows[runtimeId]

    if window == nil then
        return
    end

    if window.actionSequence == state.actionSequence then
        ActiveWindows[runtimeId] = nil
    end
end

---@param state table
local function PZM_applyActionState(state)
    if type(state) ~= "table" then
        return
    end

    local hitRegion = state.hitRegion

    if hitRegion == nil then
        PZM_removeWindowForState(state)
        return
    end

    local cellLookup = PZM_buildCellLookup(hitRegion)

    if cellLookup == nil then
        Logger.warn(
            LOG_SOURCE,
            "Ignored invalid local hit region: runtimeId=%s action=%s transitionSequence=%s",
            tostring(state.runtimeId),
            tostring(state.actionId),
            tostring(state.transitionSequence)
        )
        return
    end

    local current = ActiveWindows[state.runtimeId]

    if current ~= nil
        and current.actionSequence == state.actionSequence
        and current.transitionSequence == state.transitionSequence then
        current.cellLookup = cellLookup
        return
    end

    ---@type PZMClientHitWindow
    local window = {
        runtimeId = state.runtimeId,
        onlineId = state.onlineId,
        mutantType = state.mutantType,
        actionId = state.actionId,
        actionSequence = state.actionSequence,
        transitionSequence = state.transitionSequence,
        cellLookup = cellLookup,
        claimedPlayers = {},
    }

    ActiveWindows[state.runtimeId] = window

    Logger.debug(
        LOG_SOURCE,
        "Activated client hit window: runtimeId=%s action=%s actionSequence=%s transitionSequence=%s",
        tostring(window.runtimeId),
        tostring(window.actionId),
        tostring(window.actionSequence),
        tostring(window.transitionSequence)
    )
end

---@param runtimeId integer
---@param actionSequence integer|nil
local function PZM_removeWindow(runtimeId, actionSequence)
    local window = ActiveWindows[runtimeId]

    if window == nil then
        return
    end

    if actionSequence ~= nil
        and window.actionSequence ~= actionSequence then
        return
    end

    ActiveWindows[runtimeId] = nil
end

---@param player IsoPlayer
---@param actionState table
---@param square IsoGridSquare
---@param claimKind string|nil
---@param claimData table|nil
---@return boolean
function ClientHitDetection.submitActionClaim(
    player,
    actionState,
    square,
    claimKind,
    claimData
)
    if player == nil
        or type(actionState) ~= "table"
        or square == nil then
        return false
    end

    local claim = {
        onlineId = actionState.onlineId,
        runtimeId = actionState.runtimeId,
        actionId = actionState.actionId,
        actionSequence = actionState.actionSequence,
        transitionSequence = actionState.transitionSequence,
        hitX = square:getX(),
        hitY = square:getY(),
        hitZ = square:getZ(),
    }

    if claimKind ~= nil then
        claim.claimKind = claimKind
    end

    if type(claimData) == "table"
        and claimData.impactDir ~= nil then
        claim.impactDir = claimData.impactDir
    end

    if isClient() then
        local succeeded, errorMessage = pcall(function()
            sendClientCommand(
                player,
                Protocol.MODULE,
                Protocol.Commands.HIT_CLAIM,
                claim
            )
        end)

        if not succeeded then
            Logger.warn(
                LOG_SOURCE,
                "Failed to send hit claim: runtimeId=%s action=%s error=%s",
                tostring(actionState.runtimeId),
                tostring(actionState.actionId),
                tostring(errorMessage)
            )
            return false
        end

        return true
    end

    -- In SP the authoritative server Lua environment shares the same process.
    -- Use the exact same validator without emulating a network packet.
    local HitClaims = PZTheMutants.HitClaims

    if HitClaims == nil
        or type(HitClaims.submitLocalClaim) ~= "function" then
        Logger.warn(
            LOG_SOURCE,
            "Singleplayer HitClaims validator is unavailable: runtimeId=%s action=%s",
            tostring(actionState.runtimeId),
            tostring(actionState.actionId)
        )
        return false
    end

    local accepted, reason = HitClaims.submitLocalClaim(
        player,
        claim
    )

    if not accepted then
        Logger.trace(
            LOG_SOURCE,
            "Singleplayer hit claim rejected: runtimeId=%s action=%s reason=%s",
            tostring(actionState.runtimeId),
            tostring(actionState.actionId),
            tostring(reason)
        )
    end

    return accepted
end

local function PZM_onTick()
    if table.isempty(ActiveWindows) then
        return
    end

    local playerCount = getNumActivePlayers()

    for _, window in pairs(ActiveWindows) do
        for playerIndex = 0, playerCount - 1 do
            local player = getSpecificPlayer(playerIndex)

            if player ~= nil
                and not player:isDead()
                and player:getVehicle() == nil
                and window.claimedPlayers[player] ~= true then
                local square = player:getCurrentSquare()

                if square ~= nil
                    and PZM_containsSquare(window, square)
                    and ClientHitDetection.submitActionClaim(
                        player,
                        window,
                        square
                    ) then
                    window.claimedPlayers[player] = true

                    Logger.debug(
                        LOG_SOURCE,
                        "Submitted local hit claim: runtimeId=%s action=%s actionSequence=%s transitionSequence=%s player=%s square=(%s,%s,%s)",
                        tostring(window.runtimeId),
                        tostring(window.actionId),
                        tostring(window.actionSequence),
                        tostring(window.transitionSequence),
                        tostring(player:getUsername()),
                        tostring(square:getX()),
                        tostring(square:getY()),
                        tostring(square:getZ())
                    )
                end
            end
        end
    end
end

---@param event table
local function PZM_onNetworkActionEvent(event)
    if event == nil then
        return
    end

    if event.type == ClientNetwork.Event.ACTION_STATE then
        PZM_applyActionState(event.state)
        return
    end

    if event.type == ClientNetwork.Event.ACTION_STOP
        and type(event.stop) == "table" then
        PZM_removeWindow(
            event.stop.runtimeId,
            event.stop.actionSequence
        )
    end
end

---@param event PZMActionLifecycleEvent
local function PZM_onSingleplayerActionLifecycle(event)
    if type(event) ~= "table" then
        return
    end

    local MutantAction = PZTheMutants.MutantAction

    if MutantAction == nil then
        return
    end

    local eventType = event.type

    if eventType == MutantAction.Event.ACTION_STARTED
        or eventType == MutantAction.Event.PHASE_CHANGED then
        local action = event.action

        if type(action) ~= "table" then
            return
        end

        PZM_applyActionState({
            onlineId = event.zombieOnlineId,
            runtimeId = event.runtimeId,
            mutantType = event.mutantType,
            actionId = event.actionId,
            actionSequence = event.actionSequence,
            transitionSequence = event.transitionSequence,
            phaseId = event.phaseId,
            hitRegion = action.clientHitRegion,
        })
        return
    end

    if eventType == MutantAction.Event.ACTION_COMPLETED
        or eventType == MutantAction.Event.ACTION_CANCELLED
        or eventType == MutantAction.Event.ACTION_FAILED
        or eventType == MutantAction.Event.ACTION_REMOVED then
        PZM_removeWindow(
            event.runtimeId,
            event.actionSequence
        )
    end
end

---@return boolean
local function PZM_registerSingleplayerListener()
    if ClientHitDetection.started then
        return true
    end

    local MutantAction = PZTheMutants.MutantAction

    if MutantAction == nil
        or type(MutantAction.addLifecycleListener) ~= "function" then
        Logger.error(
            LOG_SOURCE,
            "Authoritative MutantAction FSM is unavailable during OnGameStart"
        )
        return false
    end

    if not MutantAction.addLifecycleListener(
        ACTION_LISTENER_NAME,
        PZM_onSingleplayerActionLifecycle
    ) then
        Logger.error(
            LOG_SOURCE,
            "Cannot register the singleplayer hit-detection lifecycle listener"
        )
        return false
    end

    ClientHitDetection.started = true

    Logger.debug(
        LOG_SOURCE,
        "Singleplayer client hit detection started"
    )

    return true
end

local function PZM_onGameStart()
    PZM_registerSingleplayerListener()
end

---@return boolean
---@return string|nil
function ClientHitDetection.start()
    if isServer() then
        return false, "server-environment"
    end

    if ClientHitDetection.started or ClientHitDetection.registrationScheduled then
        return true, nil
    end

    local tickRegistered, tickError = pcall(function()
        Events.OnTick.Add(PZM_onTick)
    end)

    if not tickRegistered then
        return false,
            "failed to register hit-detection tick: "
            .. tostring(tickError)
    end

    if isClient() then
        if not ClientNetwork.addActionListener(
            NETWORK_LISTENER_NAME,
            PZM_onNetworkActionEvent
        ) then
            return false,
                "failed to register client action listener"
        end

        ClientHitDetection.started = true

        Logger.debug(
            LOG_SOURCE,
            "Multiplayer client hit detection started"
        )

        return true, nil
    end

    -- Client Lua loads before server Lua in SP. Register the authoritative
    -- lifecycle listener after all Lua environments have finished loading.
    ClientHitDetection.registrationScheduled = true
    Events.OnGameStart.Add(PZM_onGameStart)

    Logger.debug(
        LOG_SOURCE,
        "Scheduled singleplayer hit detection for OnGameStart"
    )

    return true, nil
end
