--[[
    PZM_ClientNetwork.lua
    Author: SiaCatty

    Client-side Mutant network synchronization.
]]

require "PZTheMutants/PZM_Identity"
require "PZTheMutants/PZM_MutantVisuals"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_NetworkProtocol"

PZTheMutants.ClientNetwork = PZTheMutants.ClientNetwork or {}
PZTheMutants.PendingAssignments = PZTheMutants.PendingAssignments or {}
PZTheMutants.ClientActionStates = PZTheMutants.ClientActionStates or {}
PZTheMutants.PendingActionStates = PZTheMutants.PendingActionStates or {}
PZTheMutants.ClientActionOrders = PZTheMutants.ClientActionOrders or {}
PZTheMutants.ClientPlayerEffectStates = PZTheMutants.ClientPlayerEffectStates or {}
PZTheMutants.ClientZombiesByOnlineId = PZTheMutants.ClientZombiesByOnlineId or {}

local ClientNetwork = PZTheMutants.ClientNetwork
local PendingAssignments = PZTheMutants.PendingAssignments
local ClientActionStates = PZTheMutants.ClientActionStates
local PendingActionStates = PZTheMutants.PendingActionStates
local ClientActionOrders = PZTheMutants.ClientActionOrders
local ClientPlayerEffectStates = PZTheMutants.ClientPlayerEffectStates
local MutantVisuals = PZTheMutants.MutantVisuals
local Identity = PZTheMutants.Identity
local MUTANT_TYPE_VARIABLE = "PZTheMutants_MutantType"
local Logger = PZTheMutants.Logger
local Protocol = PZTheMutants.NetworkProtocol
local ClientZombiesByOnlineId = PZTheMutants.ClientZombiesByOnlineId

local LOG_SOURCE = "ClientNetwork"
local ASSIGNMENT_TTL_MS = 10000
local ACTION_PENDING_TTL_MS = 10000
local ACTION_TOMBSTONE_TTL_MS = 30000
local SNAPSHOT_REQUEST_INTERVAL_MS = 1000
local MAX_SHORT_STRING_LENGTH = 96
local MAX_TERMINAL_REASON_LENGTH = 160
local MIN_ONLINE_ID = -32768
local MAX_ONLINE_ID = 32767
local MAX_HIT_REGION_CELLS = 128
local MIN_WORLD_COORDINATE = -2147483648
local MAX_WORLD_COORDINATE = 2147483647
local MIN_DIRECTION_LENGTH_SQUARED = 0.000001
local MAX_DIRECTION_LENGTH_SQUARED = 1.21

ClientNetwork.started = ClientNetwork.started or false
ClientNetwork.actionListeners = ClientNetwork.actionListeners or {}
ClientNetwork.playerEffectListeners = ClientNetwork.playerEffectListeners or {}
ClientNetwork.identityListeners = ClientNetwork.identityListeners or {}
ClientNetwork.lastSnapshotRequestAt = ClientNetwork.lastSnapshotRequestAt or nil

ClientNetwork.Event = ClientNetwork.Event or {}
ClientNetwork.Event.ACTION_STATE = "action-state"
ClientNetwork.Event.ACTION_STOP = "action-stop"
ClientNetwork.Event.PLAYER_EFFECT_STATE = "player-effect-state"
ClientNetwork.Event.PLAYER_EFFECT_STOP = "player-effect-stop"

local ActionListeners = ClientNetwork.actionListeners
local PlayerEffectListeners = ClientNetwork.playerEffectListeners
local IdentityListeners = ClientNetwork.identityListeners

local VALID_MOVEMENT_POLICIES = {
    ["keep"] = true,
    ["locked"] = true,
}

local VALID_FACING_POLICIES = {
    ["keep"] = true,
    ["track-target"] = true,
    ["lock-on-enter"] = true,
}

local VALID_TERMINAL_TYPES = {
    ["action-completed"] = true,
    ["action-cancelled"] = true,
    ["action-failed"] = true,
    ["action-removed"] = true,
}

---@param value unknown
---@return boolean
local function PZM_isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

---@param value unknown
---@return integer|nil
local function PZM_getInteger(value)
    if not PZM_isFiniteNumber(value) then
        return nil
    end

    local integerValue = math.floor(value)

    if integerValue ~= value then
        return nil
    end

    return integerValue
end

---@param value unknown
---@param maximumLength integer
---@return boolean
local function PZM_isBoundedString(value, maximumLength)
    return type(value) == "string"
        and value ~= ""
        and #value <= maximumLength
end

---@param mutantType unknown
---@return boolean
local function PZM_isKnownMutantType(mutantType)
    if type(mutantType) ~= "string"
        or type(PZTheMutants.MutantTypes) ~= "table" then
        return false
    end

    for _, knownType in pairs(PZTheMutants.MutantTypes) do
        if knownType == mutantType then
            return true
        end
    end

    return false
end

local function PZM_parseZombieOnlineId(value)
    local parsed = PZM_getInteger(value)

    if parsed == nil
        or parsed < MIN_ONLINE_ID
        or parsed > MAX_ONLINE_ID
        or parsed == -1 then
        return nil
    end

    return parsed
end

local function PZM_parsePlayerOnlineId(value)
    local parsed = PZM_getInteger(value)

    if parsed == nil
        or parsed < 0
        or parsed > MAX_ONLINE_ID then
        return nil
    end

    return parsed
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

---Looks up a zombie only while processing a packet or a reconciliation.
---@param onlineId integer
---@return IsoZombie|nil
local function PZM_scanZombieByOnlineId(onlineId)
    local cell = getCell()

    if cell == nil then
        return nil
    end

    local zombies = cell:getZombieList()

    if zombies == nil then
        return nil
    end

    for index = 0, zombies:size() - 1 do
        local zombie = zombies:get(index)

        if zombie ~= nil and zombie:getOnlineID() == onlineId then
            return zombie
        end
    end

    return nil
end

---@param onlineId integer
---@return IsoZombie|nil
local function PZM_findCachedZombieByOnlineId(onlineId)
    local zombie = ClientZombiesByOnlineId[onlineId]

    if zombie == nil then
        return nil
    end

    if zombie:isDead()
        or zombie:getOnlineID() ~= onlineId
        or not zombie:isExistInTheWorld() then
        ClientZombiesByOnlineId[onlineId] = nil
        return nil
    end

    return zombie
end

---@param zombie IsoZombie
---@return boolean
function ClientNetwork.cacheZombie(zombie)
    if zombie == nil then
        return false
    end

    local onlineId = PZM_parseZombieOnlineId(zombie:getOnlineID())

    if onlineId == nil then
        return false
    end

    ClientZombiesByOnlineId[onlineId] = zombie
    return true
end

---@param zombie IsoZombie
function ClientNetwork.uncacheZombie(zombie)
    if zombie == nil then
        return
    end

    --Only called on create/dead.
    for onlineId, cachedZombie in pairs(ClientZombiesByOnlineId) do
        if cachedZombie == zombie then
            ClientZombiesByOnlineId[onlineId] = nil
        end
    end
end

---Public packet/reconciliation lookup. Callers must not use this per tick.
---Now uses cache to find among mutants only. Fallback original scannning logic then cache.
---@param onlineId integer
---@return IsoZombie|nil
function ClientNetwork.findZombieByOnlineId(onlineId)
    local parsedOnlineId = PZM_parseZombieOnlineId(onlineId)

    if parsedOnlineId == nil then
        return nil
    end

    local zombie = PZM_findCachedZombieByOnlineId(parsedOnlineId)

    if zombie ~= nil then
        return zombie
    end

    zombie = PZM_scanZombieByOnlineId(parsedOnlineId)

    if zombie ~= nil then
        ClientNetwork.cacheZombie(zombie)
    end

    return zombie
end

---@param args table
---@return table|nil
local function PZM_parseAssignment(args)
    if type(args) ~= "table" then
        return nil
    end

    local onlineId = PZM_parseZombieOnlineId(args.onlineId)
    local persistentOutfitID = PZM_getInteger(args.persistentOutfitID)

    if onlineId == nil
        or persistentOutfitID == nil
        or persistentOutfitID == 0
        or persistentOutfitID < -2147483648
        or persistentOutfitID > 2147483647
        or not PZM_isKnownMutantType(args.mutantType) then
        return nil
    end

    return {
        onlineId = onlineId,
        mutantType = args.mutantType,
        persistentOutfitID = persistentOutfitID,
        expiresAt = getTimestampMs() + ASSIGNMENT_TTL_MS,
    }
end

---@param value unknown
---@return table|nil
---@return boolean
local function PZM_parseHitRegion(value)
    if value == nil then
        return nil, true
    end

    if type(value) ~= "table"
        or value.kind ~= "cells"
        or type(value.cells) ~= "table" then
        return nil, false
    end

    local cells = value.cells
    local valueCount = #cells

    if valueCount == 0
        or valueCount % 3 ~= 0
        or valueCount / 3 > MAX_HIT_REGION_CELLS then
        return nil, false
    end

    local parsedCells = {}

    for index = 1, valueCount do
        local coordinate = PZM_getInteger(cells[index])

        if coordinate == nil
            or coordinate < MIN_WORLD_COORDINATE
            or coordinate > MAX_WORLD_COORDINATE then
            return nil, false
        end

        parsedCells[index] = coordinate
    end

    return {
        kind = "cells",
        cells = parsedCells,
    }, true
end

---@param args table
---@return table|nil
local function PZM_parseActionState(args)
    if type(args) ~= "table" then
        return nil
    end

    local onlineId = PZM_parseZombieOnlineId(args.onlineId)
    local runtimeId = PZM_getInteger(args.runtimeId)
    local actionSequence = PZM_getInteger(args.actionSequence)
    local transitionSequence = PZM_getInteger(args.transitionSequence)
    local hitRegion, hitRegionValid =
        PZM_parseHitRegion(args.hitRegion)
    local targetOnlineId = nil

    if args.targetOnlineId ~= nil then
        targetOnlineId = PZM_parsePlayerOnlineId(args.targetOnlineId)

        if targetOnlineId == nil then
            return nil
        end
    end

    if not hitRegionValid
        or onlineId == nil
        or runtimeId == nil or runtimeId < 0
        or actionSequence == nil or actionSequence < 0
        or transitionSequence == nil or transitionSequence < 0
        or not PZM_isKnownMutantType(args.mutantType)
        or not PZM_isBoundedString(args.actionId, MAX_SHORT_STRING_LENGTH)
        or not PZM_isBoundedString(args.phaseId, MAX_SHORT_STRING_LENGTH)
        or not PZM_isFiniteNumber(args.actionStartedAtTicks)
        or not PZM_isFiniteNumber(args.actionElapsedTicks)
        or not PZM_isFiniteNumber(args.actionDurationTicks)
        or args.actionDurationTicks <= 0
        or args.actionElapsedTicks < 0
        or args.actionElapsedTicks > args.actionDurationTicks
        or not PZM_isFiniteNumber(args.phaseStartedAtTicks)
        or not PZM_isFiniteNumber(args.serverClockTicks)
        or not PZM_isFiniteNumber(args.phaseElapsedTicks)
        or not PZM_isFiniteNumber(args.durationTicks)
        or args.durationTicks <= 0
        or args.phaseElapsedTicks < 0
        or args.phaseElapsedTicks > args.durationTicks
        or not VALID_MOVEMENT_POLICIES[args.movementPolicy]
        or not VALID_FACING_POLICIES[args.facingPolicy]
        or not PZM_isFiniteNumber(args.sentAtWorldAgeHours)
        or not PZM_isFiniteNumber(args.actionTicksPerWorldHour)
        or args.actionTicksPerWorldHour <= 0 then
        return nil
    end

    local facingX = args.facingX
    local facingY = args.facingY

    if (facingX == nil) ~= (facingY == nil) then
        return nil
    end

    if facingX ~= nil then
        if not PZM_isFiniteNumber(facingX)
            or not PZM_isFiniteNumber(facingY) then
            return nil
        end

        local lengthSquared = facingX * facingX + facingY * facingY

        if lengthSquared < MIN_DIRECTION_LENGTH_SQUARED
            or lengthSquared > MAX_DIRECTION_LENGTH_SQUARED then
            return nil
        end
    end

    return {
        onlineId = onlineId,
        runtimeId = runtimeId,
        mutantType = args.mutantType,
        actionId = args.actionId,
        actionSequence = actionSequence,
        transitionSequence = transitionSequence,
        phaseId = args.phaseId,
        actionStartedAtTicks = args.actionStartedAtTicks,
        actionElapsedTicks = args.actionElapsedTicks,
        actionDurationTicks = args.actionDurationTicks,
        phaseStartedAtTicks = args.phaseStartedAtTicks,
        serverClockTicks = args.serverClockTicks,
        phaseElapsedTicks = args.phaseElapsedTicks,
        durationTicks = args.durationTicks,
        movementPolicy = args.movementPolicy,
        facingPolicy = args.facingPolicy,
        targetOnlineId = targetOnlineId,
        facingX = facingX,
        facingY = facingY,
        hitRegion = hitRegion,
        sentAtWorldAgeHours = args.sentAtWorldAgeHours,
        actionTicksPerWorldHour = args.actionTicksPerWorldHour,
        receivedAt = getTimestampMs(),
    }
end

---@param args table
---@return table|nil
local function PZM_parseActionStop(args)
    if type(args) ~= "table" then
        return nil
    end

    local onlineId = PZM_parseZombieOnlineId(args.onlineId)
    local runtimeId = PZM_getInteger(args.runtimeId)
    local actionSequence = PZM_getInteger(args.actionSequence)
    local transitionSequence = PZM_getInteger(args.transitionSequence)

    if onlineId == nil
        or runtimeId == nil or runtimeId < 0
        or actionSequence == nil or actionSequence < 0
        or transitionSequence == nil or transitionSequence < 0
        or not PZM_isKnownMutantType(args.mutantType)
        or not PZM_isBoundedString(args.actionId, MAX_SHORT_STRING_LENGTH)
        or not VALID_TERMINAL_TYPES[args.terminalType]
        or not PZM_isFiniteNumber(args.serverClockTicks) then
        return nil
    end

    if args.phaseId ~= nil
        and not PZM_isBoundedString(args.phaseId, MAX_SHORT_STRING_LENGTH) then
        return nil
    end

    local reason = args.reason

    if type(reason) ~= "string"
        or #reason > MAX_TERMINAL_REASON_LENGTH then
        return nil
    end

    return {
        onlineId = onlineId,
        runtimeId = runtimeId,
        mutantType = args.mutantType,
        actionId = args.actionId,
        actionSequence = actionSequence,
        transitionSequence = transitionSequence,
        phaseId = args.phaseId,
        terminalType = args.terminalType,
        reason = reason,
        serverClockTicks = args.serverClockTicks,
        receivedAt = getTimestampMs(),
    }
end

---@param args table
---@return table|nil
local function PZM_parsePlayerEffectState(args)
    if type(args) ~= "table" then
        return nil
    end

    local playerOnlineId = PZM_parsePlayerOnlineId(args.playerOnlineId)
    local level = PZM_getInteger(args.level)

    if playerOnlineId == nil
        or not PZM_isBoundedString(args.effectId, MAX_SHORT_STRING_LENGTH)
        or level == nil
        or level < 1
        or level > 4 then
        return nil
    end

    return {
        playerOnlineId = playerOnlineId,
        effectId = args.effectId,
        level = level,
    }
end

---@param args table
---@return table|nil
local function PZM_parsePlayerEffectStop(args)
    if type(args) ~= "table" then
        return nil
    end

    local playerOnlineId = PZM_parsePlayerOnlineId(args.playerOnlineId)

    if playerOnlineId == nil
        or not PZM_isBoundedString(args.effectId, MAX_SHORT_STRING_LENGTH) then
        return nil
    end

    return {
        playerOnlineId = playerOnlineId,
        effectId = args.effectId,
    }
end

---@param left table
---@param right table
---@return integer
local function PZM_compareOrder(left, right)
    if left.runtimeId ~= right.runtimeId then
        return left.runtimeId < right.runtimeId and -1 or 1
    end

    if left.actionSequence ~= right.actionSequence then
        return left.actionSequence < right.actionSequence and -1 or 1
    end

    if left.transitionSequence ~= right.transitionSequence then
        return left.transitionSequence < right.transitionSequence and -1 or 1
    end

    return 0
end

---@param packet table
---@param terminal boolean
---@return boolean
local function PZM_acceptActionOrder(packet, terminal)
    local current = ClientActionOrders[packet.onlineId]

    if current ~= nil then
        local comparison = PZM_compareOrder(packet, current)

        if comparison < 0 then
            return false
        end

        if comparison == 0 then
            if current.terminal then
                return false
            end

            if not terminal
                and packet.serverClockTicks < current.serverClockTicks then
                return false
            end
        end
    end

    ClientActionOrders[packet.onlineId] = {
        runtimeId = packet.runtimeId,
        actionSequence = packet.actionSequence,
        transitionSequence = packet.transitionSequence,
        serverClockTicks = packet.serverClockTicks,
        terminal = terminal,
        expiresAt = terminal
            and getTimestampMs() + ACTION_TOMBSTONE_TTL_MS
            or nil,
    }

    return true
end

---@param event table
local function PZM_notifyActionListeners(event)
    for name, callback in pairs(ActionListeners) do
        local succeeded, errorMessage = pcall(callback, event)

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "Action listener failed: listener=%s event=%s error=%s",
                tostring(name),
                tostring(event.type),
                tostring(errorMessage)
            )
        end
    end
end

---@param name string
---@param callback function
---@return boolean
function ClientNetwork.addActionListener(name, callback)
    if not PZM_isBoundedString(name, MAX_SHORT_STRING_LENGTH)
        or type(callback) ~= "function" then
        return false
    end

    ActionListeners[name] = callback
    return true
end

---@param name string
---@return boolean
function ClientNetwork.removeActionListener(name)
    if ActionListeners[name] == nil then
        return false
    end

    ActionListeners[name] = nil
    return true
end

---@param event table
local function PZM_notifyPlayerEffectListeners(event)
    for name, callback in pairs(PlayerEffectListeners) do
        local succeeded, errorMessage = pcall(callback, event)

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "Player-effect listener failed: listener=%s event=%s error=%s",
                tostring(name),
                tostring(event.type),
                tostring(errorMessage)
            )
        end
    end
end

---@param name string
---@param callback function
---@return boolean
function ClientNetwork.addPlayerEffectListener(name, callback)
    if not PZM_isBoundedString(name, MAX_SHORT_STRING_LENGTH)
        or type(callback) ~= "function" then
        return false
    end

    PlayerEffectListeners[name] = callback
    return true
end

---@param name string
---@return boolean
function ClientNetwork.removePlayerEffectListener(name)
    if PlayerEffectListeners[name] == nil then
        return false
    end

    PlayerEffectListeners[name] = nil
    return true
end

---@param zombie IsoZombie
---@param mutantType string
---@param source string
function ClientNetwork.notifyIdentity(zombie, mutantType, source)
    if zombie == nil
        or not PZM_isKnownMutantType(mutantType) then
        return
    end

    for name, callback in pairs(IdentityListeners) do
        local succeeded, errorMessage = pcall(
            callback,
            zombie,
            mutantType,
            source
        )

        if not succeeded then
            Logger.error(
                LOG_SOURCE,
                "Identity listener failed: listener=%s mutantType=%s source=%s error=%s",
                tostring(name),
                tostring(mutantType),
                tostring(source),
                tostring(errorMessage)
            )
        end
    end
end

---@param name string
---@param callback function
---@return boolean
function ClientNetwork.addIdentityListener(name, callback)
    if not PZM_isBoundedString(name, MAX_SHORT_STRING_LENGTH)
        or type(callback) ~= "function" then
        return false
    end

    IdentityListeners[name] = callback
    return true
end

---@param name string
---@return boolean
function ClientNetwork.removeIdentityListener(name)
    if IdentityListeners[name] == nil then
        return false
    end

    IdentityListeners[name] = nil
    return true
end

---@param zombie IsoZombie
---@param assignment table
---@return boolean
function ClientNetwork.applyAssignment(zombie, assignment)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return false end
    if zombie == nil or assignment == nil then
        return false
    end

    if zombie:getOnlineID() ~= assignment.onlineId then
        Logger.warn(
            LOG_SOURCE,
            "Assignment onlineId does not match zombie: assignmentId=%s %s",
            tostring(assignment.onlineId),
            PZM_getZombieLabel(zombie)
        )

        return false
    end

    zombie:dressInPersistentOutfitID(
        assignment.persistentOutfitID
    )

    if not Identity.matchesMutantType(zombie, assignment.mutantType) then
        Logger.warn(
            LOG_SOURCE,
            "Client assignment failed identity validation: mutantType=%s persistentOutfitID=%s %s",
            tostring(assignment.mutantType),
            tostring(assignment.persistentOutfitID),
            PZM_getZombieLabel(zombie)
        )

        return false
    end

    MutantVisuals.clearVanillaBodyVisuals(zombie)

    zombie:setVariable(MUTANT_TYPE_VARIABLE, assignment.mutantType)
    ClientNetwork.notifyIdentity(
        zombie,
        assignment.mutantType,
        "assignment"
    )

    Logger.debug(
        LOG_SOURCE,
        "Applied AssignMutant: mutantType=%s persistentOutfitID=%s %s",
        tostring(assignment.mutantType),
        tostring(assignment.persistentOutfitID),
        PZM_getZombieLabel(zombie)
    )

    return true
end

---@param zombie IsoZombie
---@return boolean
function ClientNetwork.consumePendingAssignment(zombie)
    if zombie == nil then
        return false
    end

    local onlineId = zombie:getOnlineID()
    local assignment = PendingAssignments[onlineId]

    if onlineId == -1 or assignment == nil then
        return false
    end

    PendingAssignments[onlineId] = nil

    if assignment.expiresAt <= getTimestampMs() then
        return false
    end

    return ClientNetwork.applyAssignment(zombie, assignment)
end

---@param assignment table
local function PZM_handleAssignment(assignment)
    local zombie = PZM_scanZombieByOnlineId(assignment.onlineId)

    if zombie ~= nil then
        ClientNetwork.applyAssignment(zombie, assignment)
        return
    end

    PendingAssignments[assignment.onlineId] = assignment

    Logger.debug(
        LOG_SOURCE,
        "Stored pending AssignMutant: onlineId=%s mutantType=%s",
        tostring(assignment.onlineId),
        tostring(assignment.mutantType)
    )
end

---@param state table
local function PZM_handleActionState(state)
    if not PZM_acceptActionOrder(state, false) then
        Logger.trace(
            LOG_SOURCE,
            "Ignored stale ActionState: onlineId=%s runtimeId=%s actionSequence=%s transitionSequence=%s",
            tostring(state.onlineId),
            tostring(state.runtimeId),
            tostring(state.actionSequence),
            tostring(state.transitionSequence)
        )
        return
    end

    ClientActionStates[state.onlineId] = state

    local zombie = ClientNetwork.findZombieByOnlineId(state.onlineId)

    if zombie == nil then
        PendingActionStates[state.onlineId] = {
            state = state,
            expiresAt = getTimestampMs() + ACTION_PENDING_TTL_MS,
        }
    else
        PendingActionStates[state.onlineId] = nil
    end

    PZM_notifyActionListeners({
        type = ClientNetwork.Event.ACTION_STATE,
        onlineId = state.onlineId,
        zombie = zombie,
        state = state,
    })
end

---@param stop table
local function PZM_handleActionStop(stop)
    if not PZM_acceptActionOrder(stop, true) then
        Logger.trace(
            LOG_SOURCE,
            "Ignored stale ActionStop: onlineId=%s runtimeId=%s actionSequence=%s transitionSequence=%s",
            tostring(stop.onlineId),
            tostring(stop.runtimeId),
            tostring(stop.actionSequence),
            tostring(stop.transitionSequence)
        )
        return
    end

    ClientActionStates[stop.onlineId] = nil
    PendingActionStates[stop.onlineId] = nil
    ClientZombiesByOnlineId[stop.onlineId] = nil

    PZM_notifyActionListeners({
        type = ClientNetwork.Event.ACTION_STOP,
        onlineId = stop.onlineId,
        stop = stop,
    })
end

---@param state table
local function PZM_handlePlayerEffectState(state)
    local effects = ClientPlayerEffectStates[state.playerOnlineId]

    if effects == nil then
        effects = {}
        ClientPlayerEffectStates[state.playerOnlineId] = effects
    end

    effects[state.effectId] = state.level

    PZM_notifyPlayerEffectListeners({
        type = ClientNetwork.Event.PLAYER_EFFECT_STATE,
        playerOnlineId = state.playerOnlineId,
        effectId = state.effectId,
        level = state.level,
    })
end

---@param stop table
local function PZM_handlePlayerEffectStop(stop)
    local effects = ClientPlayerEffectStates[stop.playerOnlineId]

    if effects ~= nil then
        effects[stop.effectId] = nil

        if table.isempty(effects) then
            ClientPlayerEffectStates[stop.playerOnlineId] = nil
        end
    end

    PZM_notifyPlayerEffectListeners({
        type = ClientNetwork.Event.PLAYER_EFFECT_STOP,
        playerOnlineId = stop.playerOnlineId,
        effectId = stop.effectId,
    })
end

---@param module string
---@param command string
---@param args table
local function PZM_onServerCommand(module, command, args)
    if module ~= Protocol.MODULE then
        return
    end

    if command == Protocol.Commands.ASSIGN_MUTANT then
        local assignment = PZM_parseAssignment(args)

        if assignment == nil then
            Logger.warn(LOG_SOURCE, "Rejected malformed AssignMutant payload")
            return
        end

        PZM_handleAssignment(assignment)
        return
    end

    if command == Protocol.Commands.ACTION_STATE then
        local state = PZM_parseActionState(args)

        if state == nil then
            Logger.warn(LOG_SOURCE, "Rejected malformed ActionState payload")
            return
        end

        PZM_handleActionState(state)
        return
    end

    if command == Protocol.Commands.ACTION_STOP then
        local stop = PZM_parseActionStop(args)

        if stop == nil then
            Logger.warn(LOG_SOURCE, "Rejected malformed ActionStop payload")
            return
        end

        PZM_handleActionStop(stop)
        return
    end

    if command == Protocol.Commands.PLAYER_EFFECT_STATE then
        local state = PZM_parsePlayerEffectState(args)

        if state == nil then
            Logger.warn(LOG_SOURCE, "Rejected malformed PlayerEffectState payload")
            return
        end

        PZM_handlePlayerEffectState(state)
        return
    end

    if command == Protocol.Commands.PLAYER_EFFECT_STOP then
        local stop = PZM_parsePlayerEffectStop(args)

        if stop == nil then
            Logger.warn(LOG_SOURCE, "Rejected malformed PlayerEffectStop payload")
            return
        end

        PZM_handlePlayerEffectStop(stop)
        return
    end

    Logger.warn(
        LOG_SOURCE,
        "Received unknown framework command: command=%s",
        tostring(command)
    )
end

---@param playerOnlineId integer
---@param effectId string
---@return integer|nil
function ClientNetwork.getPlayerEffectLevel(playerOnlineId, effectId)
    local parsedOnlineId = PZM_parsePlayerOnlineId(playerOnlineId)

    if parsedOnlineId == nil
        or not PZM_isBoundedString(effectId, MAX_SHORT_STRING_LENGTH) then
        return nil
    end

    local effects = ClientPlayerEffectStates[parsedOnlineId]

    if effects == nil then
        return nil
    end

    return effects[effectId]
end

---@param onlineId integer
---@return table|nil
function ClientNetwork.getActionState(onlineId)
    return ClientActionStates[onlineId]
end

---@param callback function
function ClientNetwork.forEachActionState(callback)
    if type(callback) ~= "function" then
        return
    end

    for onlineId, state in pairs(ClientActionStates) do
        callback(onlineId, state)
    end
end

---Replays a stored action after its zombie object becomes available.
---@param zombie IsoZombie
---@return boolean
function ClientNetwork.reconcileActionState(zombie)
    if zombie == nil then
        return false
    end

    local onlineId = zombie:getOnlineID()

    if onlineId == -1 then
        return false
    end

    local state = ClientActionStates[onlineId]

    if state == nil then
        return false
    end

    ClientNetwork.cacheZombie(zombie)
    PendingActionStates[onlineId] = nil

    PZM_notifyActionListeners({
        type = ClientNetwork.Event.ACTION_STATE,
        onlineId = onlineId,
        zombie = zombie,
        state = state,
        reconciled = true,
    })

    return true
end

---@param reason string|nil
---@return boolean
function ClientNetwork.requestActionSnapshot(reason)
    if not isClient() then
        return false
    end

    local now = getTimestampMs()
    local previous = ClientNetwork.lastSnapshotRequestAt

    if PZM_isFiniteNumber(previous)
        and now >= previous
        and now - previous < SNAPSHOT_REQUEST_INTERVAL_MS then
        return false
    end

    local succeeded, errorMessage = pcall(function()
        sendClientCommand(
            Protocol.MODULE,
            Protocol.Commands.REQUEST_ACTION_SNAPSHOT,
            { reason = tostring(reason or "client-start") }
        )
    end)

    if not succeeded then
        Logger.warn(
            LOG_SOURCE,
            "Action snapshot request failed: error=%s",
            tostring(errorMessage)
        )
        return false
    end

    ClientNetwork.lastSnapshotRequestAt = now
    Logger.debug(
        LOG_SOURCE,
        "Requested authoritative action snapshot: reason=%s",
        tostring(reason or "client-start")
    )

    return true
end

local function PZM_onConnected()
    for playerOnlineId in pairs(ClientPlayerEffectStates) do
        ClientPlayerEffectStates[playerOnlineId] = nil
    end
    for onlineId in pairs(ClientZombiesByOnlineId) do
        ClientZombiesByOnlineId[onlineId] = nil
    end

    ClientNetwork.requestActionSnapshot("connected")
end

local function PZM_onGameStart()
    ClientNetwork.requestActionSnapshot("game-start")
end

---Expires only small packet-reorder caches; never scans all zombies.
function ClientNetwork.update()
    local now = getTimestampMs()

    for onlineId, assignment in pairs(PendingAssignments) do
        if assignment.expiresAt <= now then
            PendingAssignments[onlineId] = nil
        end
    end

    for onlineId, pending in pairs(PendingActionStates) do
        if pending.expiresAt <= now then
            PendingActionStates[onlineId] = nil

            if ClientActionStates[onlineId] == pending.state then
                ClientActionStates[onlineId] = nil
            end
        end
    end

    for onlineId, order in pairs(ClientActionOrders) do
        if order.terminal and order.expiresAt <= now then
            ClientActionOrders[onlineId] = nil
        end
    end
end

---@return boolean
function ClientNetwork.start()
    if isServer() then
        return false
    end

    if ClientNetwork.started then
        return true
    end

    local succeeded, errorMessage = pcall(function()
        Events.OnServerCommand.Add(PZM_onServerCommand)
        Events.OnConnected.Add(PZM_onConnected)
        Events.OnGameStart.Add(PZM_onGameStart)
    end)

    if not succeeded then
        Logger.error(
            LOG_SOURCE,
            "Client network event registration failed: error=%s",
            tostring(errorMessage)
        )
        return false
    end

    ClientNetwork.started = true

    if getPlayer() ~= nil then
        ClientNetwork.requestActionSnapshot("network-start")
    end

    Logger.debug(LOG_SOURCE, "Client Mutant network started")
    return true
end
