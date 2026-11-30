--[[
    PZM_Network.lua
    Author: SiaCatty

    Server-side Mutant network synchronization.
]]

require "PZTheMutants/PZM_Identity"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_MutantAction"
require "PZTheMutants/PZM_NetworkProtocol"
require "PZTheMutants/PZM_Registry"

PZTheMutants.Network = PZTheMutants.Network or {}

local Network = PZTheMutants.Network
local Identity = PZTheMutants.Identity
local Logger = PZTheMutants.Logger
local MutantAction = PZTheMutants.MutantAction
local Protocol = PZTheMutants.NetworkProtocol
local Registry = PZTheMutants.Registry
local ActiveMutants = PZTheMutants.ActiveMutants

local LOG_SOURCE = "Network"
local MUTANT_TYPE_VARIABLE = "PZTheMutants_MutantType"
local ACTION_LISTENER_NAME = "ActionReplication"
local SNAPSHOT_REQUEST_INTERVAL_MS = 2000
local ACTION_TICKS_PER_WORLD_HOUR_FACTOR = 150
local MAX_TERMINAL_REASON_LENGTH = 160
local MAX_HIT_REGION_CELLS = 128
local MIN_WORLD_COORDINATE = -2147483648
local MAX_WORLD_COORDINATE = 2147483647

Network.started = Network.started or false
Network.snapshotRequestTimes =
    Network.snapshotRequestTimes or {}

local SnapshotRequestTimes = Network.snapshotRequestTimes

---@param value unknown
---@return boolean
local function PZM_isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

---@param value unknown
---@return boolean
local function PZM_isNonEmptyString(value)
    return type(value) == "string" and value ~= ""
end

---@param value unknown
---@return boolean
local function PZM_isInteger(value)
    return PZM_isFiniteNumber(value)
        and math.floor(value) == value
end

---@param hitRegion table|nil
---@return table|nil
---@return string|nil
local function PZM_buildHitRegionPayload(hitRegion)
    if hitRegion == nil then
        return nil, nil
    end

    if type(hitRegion) ~= "table"
        or hitRegion.kind ~= "cells"
        or type(hitRegion.cells) ~= "table" then
        return nil, "hit region is invalid"
    end

    local cells = hitRegion.cells
    local valueCount = #cells

    if valueCount == 0
        or valueCount % 3 ~= 0
        or valueCount / 3 > MAX_HIT_REGION_CELLS then
        return nil, "hit region cell count is invalid"
    end

    local payloadCells = {}

    for index = 1, valueCount do
        local value = cells[index]

        if not PZM_isInteger(value)
            or value < MIN_WORLD_COORDINATE
            or value > MAX_WORLD_COORDINATE then
            return nil, "hit region contains an invalid coordinate"
        end

        payloadCells[index] = value
    end

    return {
        kind = "cells",
        cells = payloadCells,
    }, nil
end

---@param value number
---@param minimum number
---@param maximum number
---@return number
local function PZM_clamp(value, minimum, maximum)
    return math.max(minimum, math.min(value, maximum))
end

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

---@param player IsoPlayer|nil
---@return string
local function PZM_getPlayerLabel(player)
    if player == nil then
        return "broadcast"
    end

    return string.format(
        "username=%s onlineId=%s",
        tostring(player:getUsername()),
        tostring(player:getOnlineID())
    )
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@return integer|nil
local function PZM_resolveZombieOnlineId(runtime, action)
    local onlineId = tonumber(action.zombieOnlineId)

    if PZM_isFiniteNumber(onlineId) and onlineId ~= -1 then
        return onlineId
    end

    local zombie = runtime.zombie

    if zombie ~= nil then
        local succeeded, currentOnlineId = pcall(function()
            return zombie:getOnlineID()
        end)

        if succeeded
            and PZM_isFiniteNumber(currentOnlineId)
            and currentOnlineId ~= -1 then
            return currentOnlineId
        end
    end

    return nil
end

---@param action PZMMutantActionRuntime
---@return integer|nil
local function PZM_getTargetOnlineId(action)
    local target = action.target

    if target == nil or not instanceof(target, "IsoPlayer") then
        return nil
    end

    local succeeded, onlineId = pcall(function()
        return target:getOnlineID()
    end)

    if not succeeded
        or not PZM_isFiniteNumber(onlineId)
        or onlineId == -1 then
        return nil
    end

    return onlineId
end

---Returns a shared GameTime timestamp and the conversion rate used by the
---action clock. In B42.20, one world hour equals minutesPerDay * 150 action
---ticks. Comparing this timestamp on the client accounts for network delay,
---pause, and time acceleration without using unsynchronized wall clocks.
---@return number|nil worldAgeHours
---@return number|nil actionTicksPerWorldHour
local function PZM_getTimelineSnapshot()
    local gameTime = getGameTime()

    if gameTime == nil then
        return nil, nil
    end

    local worldAgeHours = gameTime:getWorldAgeHours()
    local minutesPerDay = gameTime:getMinutesPerDay()

    if not PZM_isFiniteNumber(worldAgeHours)
        or not PZM_isFiniteNumber(minutesPerDay)
        or minutesPerDay <= 0 then
        return nil, nil
    end

    return worldAgeHours,
        minutesPerDay * ACTION_TICKS_PER_WORLD_HOUR_FACTOR
end

---@param command string
---@param payload table
---@param player IsoPlayer|nil
---@return boolean
local function PZM_sendCommand(command, payload, player)
    if not isServer() then
        return false
    end

    if not PZM_isNonEmptyString(command)
        or type(payload) ~= "table" then
        Logger.error(
            LOG_SOURCE,
            "Rejected invalid outgoing command: command=%s payloadType=%s",
            tostring(command),
            type(payload)
        )

        return false
    end

    if player ~= nil and not instanceof(player, "IsoPlayer") then
        Logger.warn(
            LOG_SOURCE,
            "Rejected command with an invalid recipient: command=%s recipient=%s",
            tostring(command),
            tostring(player)
        )

        return false
    end

    local succeeded, errorMessage = pcall(function()
        if player ~= nil then
            sendServerCommand(
                player,
                Protocol.MODULE,
                command,
                payload
            )
        else
            sendServerCommand(
                Protocol.MODULE,
                command,
                payload
            )
        end
    end)

    if not succeeded then
        Logger.error(
            LOG_SOURCE,
            "Failed to send command: command=%s recipient=%s error=%s",
            tostring(command),
            PZM_getPlayerLabel(player),
            tostring(errorMessage)
        )

        return false
    end

    return true
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@return table|nil
---@return string|nil
local function PZM_buildActionStatePayload(runtime, action)
    if type(runtime) ~= "table" or type(action) ~= "table" then
        return nil, "runtime and action must be tables"
    end

    local onlineId = PZM_resolveZombieOnlineId(runtime, action)
    local runtimeId = tonumber(runtime.runtimeId)
    local actionSequence = tonumber(action.sequence)
    local transitionSequence = tonumber(runtime.transitionSequence)
    local actionStartedAtTicks = tonumber(action.startedAtTicks)
    local actionDurationTicks = tonumber(action.totalDurationTicks)
    local phaseStartedAtTicks = tonumber(action.phaseStartedAtTicks)
    local durationTicks = tonumber(action.durationTicks)
    local serverClockTicks = tonumber(MutantAction.clockTicks)

    if onlineId == nil then
        return nil, "action has no valid zombie onlineId"
    end

    if not PZM_isFiniteNumber(runtimeId) or runtimeId < 0 then
        return nil, "runtimeId is invalid"
    end

    if not PZM_isNonEmptyString(runtime.mutantType) then
        return nil, "mutantType is invalid"
    end

    if not PZM_isNonEmptyString(action.id)
        or not PZM_isNonEmptyString(action.phaseId) then
        return nil, "actionId or phaseId is invalid"
    end

    if not PZM_isFiniteNumber(actionSequence)
        or actionSequence < 0
        or not PZM_isFiniteNumber(transitionSequence)
        or transitionSequence < 0 then
        return nil, "action sequence data is invalid"
    end

    if not PZM_isFiniteNumber(actionStartedAtTicks)
        or not PZM_isFiniteNumber(actionDurationTicks)
        or actionDurationTicks <= 0
        or not PZM_isFiniteNumber(phaseStartedAtTicks)
        or not PZM_isFiniteNumber(durationTicks)
        or durationTicks <= 0
        or not PZM_isFiniteNumber(serverClockTicks) then
        return nil, "action timeline data is invalid"
    end

    local phaseElapsedTicks = PZM_clamp(
        serverClockTicks - phaseStartedAtTicks,
        0,
        durationTicks
    )
    local actionElapsedTicks = PZM_clamp(
        serverClockTicks - actionStartedAtTicks,
        0,
        actionDurationTicks
    )

    local phase = action.phase
    local movementPolicy = MutantAction.MovementPolicy.KEEP
    local facingPolicy = MutantAction.FacingPolicy.KEEP

    if type(phase) == "table" then
        movementPolicy = phase.movement or movementPolicy
        facingPolicy = phase.facing or facingPolicy
    end

    local worldAgeHours, actionTicksPerWorldHour =
        PZM_getTimelineSnapshot()

    local payload = {
        onlineId = onlineId,
        runtimeId = runtimeId,
        mutantType = runtime.mutantType,
        actionId = action.id,
        actionSequence = actionSequence,
        transitionSequence = transitionSequence,
        phaseId = action.phaseId,
        actionStartedAtTicks = actionStartedAtTicks,
        actionElapsedTicks = actionElapsedTicks,
        actionDurationTicks = actionDurationTicks,
        phaseStartedAtTicks = phaseStartedAtTicks,
        serverClockTicks = serverClockTicks,
        phaseElapsedTicks = phaseElapsedTicks,
        durationTicks = durationTicks,
        movementPolicy = movementPolicy,
        facingPolicy = facingPolicy,
        sentAtWorldAgeHours = worldAgeHours,
        actionTicksPerWorldHour = actionTicksPerWorldHour,
    }

    local targetOnlineId = PZM_getTargetOnlineId(action)

    if targetOnlineId ~= nil then
        payload.targetOnlineId = targetOnlineId
    end

    if PZM_isFiniteNumber(action.lockedFacingX)
        and PZM_isFiniteNumber(action.lockedFacingY) then
        payload.facingX = action.lockedFacingX
        payload.facingY = action.lockedFacingY
    end

    local hitRegion, hitRegionError =
        PZM_buildHitRegionPayload(action.clientHitRegion)

    if hitRegionError ~= nil then
        return nil, hitRegionError
    end

    if hitRegion ~= nil then
        payload.hitRegion = hitRegion
    end

    return payload, nil
end

---@param reason unknown
---@param terminalType PZMActionLifecycleEventType
---@return string
local function PZM_sanitizeTerminalReason(reason, terminalType)
    if terminalType == MutantAction.Event.ACTION_FAILED then
        return "internal-error"
    end

    local reasonText = tostring(reason or terminalType)

    if #reasonText > MAX_TERMINAL_REASON_LENGTH then
        return string.sub(
            reasonText,
            1,
            MAX_TERMINAL_REASON_LENGTH
        )
    end

    return reasonText
end

---@param event PZMActionLifecycleEvent
---@return table|nil
---@return string|nil
local function PZM_buildActionStopPayload(event)
    if type(event) ~= "table" then
        return nil, "event must be a table"
    end

    local onlineId = nil

    if type(event.runtime) == "table"
        and type(event.action) == "table" then
        onlineId = PZM_resolveZombieOnlineId(
            event.runtime,
            event.action
        )
    end

    if onlineId == nil then
        onlineId = tonumber(event.zombieOnlineId)
    end
    local runtimeId = tonumber(event.runtimeId)
    local actionSequence = tonumber(event.actionSequence)
    local transitionSequence = tonumber(event.transitionSequence)
    local serverClockTicks = tonumber(MutantAction.clockTicks)

    if not PZM_isFiniteNumber(onlineId) or onlineId == -1 then
        return nil, "terminal event has no valid zombie onlineId"
    end

    if not PZM_isFiniteNumber(runtimeId)
        or not PZM_isFiniteNumber(actionSequence)
        or not PZM_isFiniteNumber(transitionSequence)
        or not PZM_isFiniteNumber(serverClockTicks) then
        return nil, "terminal sequence data is invalid"
    end

    if not PZM_isNonEmptyString(event.mutantType)
        or not PZM_isNonEmptyString(event.actionId)
        or not PZM_isNonEmptyString(event.type) then
        return nil, "terminal identity data is invalid"
    end

    return {
        onlineId = onlineId,
        runtimeId = runtimeId,
        mutantType = event.mutantType,
        actionId = event.actionId,
        actionSequence = actionSequence,
        transitionSequence = transitionSequence,
        phaseId = event.phaseId,
        terminalType = event.type,
        reason = PZM_sanitizeTerminalReason(
            event.reason,
            event.type
        ),
        serverClockTicks = serverClockTicks,
    }, nil
end

---Sends a one-shot canonical Mutant identity correction.
---
---This is only needed when the server converts a normal zombie after
---the client may already have received its original vanilla identity.
---@param zombie IsoZombie
---@param mutantType string
---@return boolean
function Network.sendAssignMutant(zombie, mutantType)
    if isClient() then
        Logger.warn(
            LOG_SOURCE,
            "Rejected AssignMutant send from client context"
        )

        return false
    end

    if zombie == nil then
        Logger.warn(
            LOG_SOURCE,
            "Cannot send AssignMutant for a nil zombie"
        )

        return false
    end

    if not Identity.matchesMutantType(zombie, mutantType) then
        Logger.warn(
            LOG_SOURCE,
            "Cannot send unverified Mutant identity: mutantType=%s %s",
            tostring(mutantType),
            PZM_getZombieLabel(zombie)
        )

        return false
    end

    -- Singleplayer does not need a packet, but newly classified Mutants can finish authoritative assignment after ClientLifecycle has already reconciled the same IsoZombie as normal.
    -- The authoritative object is also the locally rendered object, so correct the persistent subtype AnimSet identity variable here just as an MP AssignMutant packet would.
    if not isServer() then
        zombie:setVariable(MUTANT_TYPE_VARIABLE, mutantType)
        return true
    end

    local onlineId = zombie:getOnlineID()

    if onlineId == -1 then
        Logger.warn(
            LOG_SOURCE,
            "Cannot send AssignMutant without a valid onlineId: mutantType=%s %s",
            tostring(mutantType),
            PZM_getZombieLabel(zombie)
        )

        return false
    end

    local persistentOutfitID = zombie:getPersistentOutfitID()

    if persistentOutfitID == 0 then
        Logger.warn(
            LOG_SOURCE,
            "Cannot send AssignMutant with persistentOutfitID=0: mutantType=%s %s",
            tostring(mutantType),
            PZM_getZombieLabel(zombie)
        )

        return false
    end

    local payload = {
        onlineId = onlineId,
        mutantType = mutantType,
        persistentOutfitID = persistentOutfitID,
    }

    if not PZM_sendCommand(
        Protocol.Commands.ASSIGN_MUTANT,
        payload,
        nil
    ) then
        return false
    end

    Logger.debug(
        LOG_SOURCE,
        "Sent AssignMutant: mutantType=%s persistentOutfitID=%s %s",
        tostring(mutantType),
        tostring(persistentOutfitID),
        PZM_getZombieLabel(zombie)
    )

    return true
end

---Sends presentation state for one authoritative player effect to its owner.
---The payload contains no gameplay parameters beyond the display level.
---@param player IsoPlayer
---@param effectId string
---@param level integer
---@return boolean
function Network.sendPlayerEffectState(player, effectId, level)
    if isClient() then
        return false
    end

    -- Singleplayer shares the authoritative player ModData locally; the
    -- client Moodle bridge reconciles it without fake network traffic.
    if not isServer() then
        return true
    end

    if player == nil
        or not instanceof(player, "IsoPlayer")
        or type(effectId) ~= "string"
        or effectId == ""
        or #effectId > 96
        or not PZM_isInteger(level)
        or level < 1
        or level > 4 then
        Logger.warn(
            LOG_SOURCE,
            "Rejected invalid PlayerEffectState: player=%s effectId=%s level=%s",
            PZM_getPlayerLabel(player),
            tostring(effectId),
            tostring(level)
        )
        return false
    end

    local playerOnlineId = player:getOnlineID()

    if not PZM_isInteger(playerOnlineId) or playerOnlineId < 0 then
        return false
    end

    return PZM_sendCommand(
        Protocol.Commands.PLAYER_EFFECT_STATE,
        {
            playerOnlineId = playerOnlineId,
            effectId = effectId,
            level = level,
        },
        player
    )
end

---Clears presentation for one authoritative player effect on its owner.
---@param player IsoPlayer
---@param effectId string
---@return boolean
function Network.sendPlayerEffectStop(player, effectId)
    if isClient() then
        return false
    end

    if not isServer() then
        return true
    end

    if player == nil
        or not instanceof(player, "IsoPlayer")
        or type(effectId) ~= "string"
        or effectId == ""
        or #effectId > 96 then
        Logger.warn(
            LOG_SOURCE,
            "Rejected invalid PlayerEffectStop: player=%s effectId=%s",
            PZM_getPlayerLabel(player),
            tostring(effectId)
        )
        return false
    end

    local playerOnlineId = player:getOnlineID()

    if not PZM_isInteger(playerOnlineId) or playerOnlineId < 0 then
        return false
    end

    return PZM_sendCommand(
        Protocol.Commands.PLAYER_EFFECT_STOP,
        {
            playerOnlineId = playerOnlineId,
            effectId = effectId,
        },
        player
    )
end

---Sends one complete authoritative action/phase state.
---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param player IsoPlayer|nil nil broadcasts to all clients
---@return boolean
function Network.sendActionState(runtime, action, player)
    if isClient() then
        return false
    end

    if not isServer() then
        return true
    end

    local payload, payloadError =
        PZM_buildActionStatePayload(runtime, action)

    if payload == nil then
        Logger.warn(
            LOG_SOURCE,
            "Cannot send ActionState: reason=%s runtimeId=%s mutantType=%s",
            tostring(payloadError),
            tostring(runtime and runtime.runtimeId),
            tostring(runtime and runtime.mutantType)
        )

        return false
    end

    local sent = PZM_sendCommand(
        Protocol.Commands.ACTION_STATE,
        payload,
        player
    )

    if sent then
        Logger.debug(
            LOG_SOURCE,
            "Sent ActionState: recipient=%s onlineId=%s runtimeId=%s action=%s actionSequence=%s transitionSequence=%s phase=%s elapsed=%s duration=%s",
            PZM_getPlayerLabel(player),
            tostring(payload.onlineId),
            tostring(payload.runtimeId),
            tostring(payload.actionId),
            tostring(payload.actionSequence),
            tostring(payload.transitionSequence),
            tostring(payload.phaseId),
            tostring(payload.phaseElapsedTicks),
            tostring(payload.durationTicks)
        )
    end

    return sent
end

---Sends one terminal action state used to release client presentation.
---@param event PZMActionLifecycleEvent
---@param player IsoPlayer|nil nil broadcasts to all clients
---@return boolean
function Network.sendActionStop(event, player)
    if isClient() then
        return false
    end

    if not isServer() then
        return true
    end

    local payload, payloadError =
        PZM_buildActionStopPayload(event)

    if payload == nil then
        Logger.warn(
            LOG_SOURCE,
            "Cannot send ActionStop: reason=%s event=%s runtimeId=%s mutantType=%s",
            tostring(payloadError),
            tostring(event and event.type),
            tostring(event and event.runtimeId),
            tostring(event and event.mutantType)
        )

        return false
    end

    local sent = PZM_sendCommand(
        Protocol.Commands.ACTION_STOP,
        payload,
        player
    )

    if sent then
        Logger.debug(
            LOG_SOURCE,
            "Sent ActionStop: recipient=%s onlineId=%s runtimeId=%s action=%s actionSequence=%s transitionSequence=%s terminal=%s reason=%s",
            PZM_getPlayerLabel(player),
            tostring(payload.onlineId),
            tostring(payload.runtimeId),
            tostring(payload.actionId),
            tostring(payload.actionSequence),
            tostring(payload.transitionSequence),
            tostring(payload.terminalType),
            tostring(payload.reason)
        )
    end

    return sent
end

---@param event PZMActionLifecycleEvent
local function PZM_onActionLifecycle(event)
    local eventType = event and event.type

    if eventType == MutantAction.Event.ACTION_STARTED
        or eventType == MutantAction.Event.PHASE_CHANGED then
        Network.sendActionState(
            event.runtime,
            event.action,
            nil
        )

        return
    end

    if eventType == MutantAction.Event.ACTION_COMPLETED
        or eventType == MutantAction.Event.ACTION_CANCELLED
        or eventType == MutantAction.Event.ACTION_FAILED
        or eventType == MutantAction.Event.ACTION_REMOVED then
        Network.sendActionStop(event, nil)
    end
end

---Sends every currently active action to one requesting client.
---This is an explicit recovery path and never runs as a per-tick scan.
---@param player IsoPlayer
---@return boolean
function Network.sendActionSnapshot(player)
    if not isServer()
        or player == nil
        or not instanceof(player, "IsoPlayer") then
        return false
    end

    local sentCount = 0
    local failedCount = 0

    for zombie, runtime in pairs(ActiveMutants) do
        local action = runtime.action

        if Registry.get(zombie) == runtime
            and action ~= nil
            and action.lifecycleStarted then
            if Network.sendActionState(runtime, action, player) then
                sentCount = sentCount + 1
            else
                failedCount = failedCount + 1
            end
        end
    end

    Logger.debug(
        LOG_SOURCE,
        "Sent action snapshot: recipient=%s sent=%s failed=%s",
        PZM_getPlayerLabel(player),
        tostring(sentCount),
        tostring(failedCount)
    )

    return failedCount == 0
end

---@param player IsoPlayer
---@return boolean
local function PZM_acceptSnapshotRequest(player)
    if player == nil or not instanceof(player, "IsoPlayer") then
        return false
    end

    local onlineId = player:getOnlineID()

    if not PZM_isFiniteNumber(onlineId) or onlineId < 0 then
        return false
    end

    local now = getTimestampMs()
    local previous = SnapshotRequestTimes[onlineId]

    if PZM_isFiniteNumber(previous)
        and now >= previous
        and now - previous < SNAPSHOT_REQUEST_INTERVAL_MS then
        return false
    end

    SnapshotRequestTimes[onlineId] = now

    return true
end

---@param module string
---@param command string
---@param player IsoPlayer
---@param args table|nil
local function PZM_onClientCommand(module, command, player, args)
    if not isServer()
        or module ~= Protocol.MODULE
        or command ~= Protocol.Commands.REQUEST_ACTION_SNAPSHOT then
        return
    end

    if not PZM_acceptSnapshotRequest(player) then
        return
    end

    Network.sendActionSnapshot(player)
end

---Connects the server network bridge to action lifecycle and client commands.
---The authoritative entry point must call this once after requiring modules.
---@return boolean
function Network.start()
    if isClient() then
        return false
    end

    -- Singleplayer has no remote presentation to synchronize.
    if not isServer() then
        return true
    end

    if Network.started then
        return true
    end

    local listenerRegistered =
        MutantAction.addLifecycleListener(
            ACTION_LISTENER_NAME,
            PZM_onActionLifecycle
        )

    if not listenerRegistered then
        Logger.error(
            LOG_SOURCE,
            "Failed to register the action lifecycle network listener"
        )

        return false
    end

    local eventRegistered, errorMessage = pcall(function()
        Events.OnClientCommand.Add(PZM_onClientCommand)
    end)

    if not eventRegistered then
        MutantAction.removeLifecycleListener(
            ACTION_LISTENER_NAME
        )

        Logger.error(
            LOG_SOURCE,
            "Failed to register OnClientCommand: error=%s",
            tostring(errorMessage)
        )

        return false
    end

    Network.started = true

    Logger.debug(
        LOG_SOURCE,
        "Server Mutant action network bridge started"
    )

    return true
end
