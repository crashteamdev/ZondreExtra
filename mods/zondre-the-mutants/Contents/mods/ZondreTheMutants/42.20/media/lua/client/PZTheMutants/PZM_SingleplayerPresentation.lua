--[[
    PZM_SingleplayerPresentation.lua
    Author: SiaCatty

    Direct singleplayer bridge from the authoritative Mutant action FSM to the local
    presentation FSM.
]]

require "PZTheMutants/PZM_ActionPresentation"
require "PZTheMutants/PZM_Logger"

PZTheMutants.SingleplayerPresentation = PZTheMutants.SingleplayerPresentation or {}

local SingleplayerPresentation = PZTheMutants.SingleplayerPresentation
local ActionPresentation = PZTheMutants.ActionPresentation
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "SingleplayerPresentation"
local ACTION_LISTENER_NAME = "SingleplayerPresentation"
local ACTION_TICKS_PER_WORLD_HOUR_FACTOR = 150

SingleplayerPresentation.started = SingleplayerPresentation.started or false

---@param value unknown
---@return boolean
local function PZM_isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

---@param value number
---@param minimum number
---@param maximum number
---@return number
local function PZM_clamp(value, minimum, maximum)
    return math.max(minimum, math.min(value, maximum))
end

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

---@param event PZMActionLifecycleEvent
---@param mutantAction table
---@return table|nil
---@return string|nil
local function PZM_buildPresentationState(event, mutantAction)
    if type(event) ~= "table"
        or type(event.runtime) ~= "table"
        or type(event.action) ~= "table" then
        return nil, "lifecycle event is incomplete"
    end

    local runtime = event.runtime
    local action = event.action
    local zombie = event.zombie or runtime.zombie
    local phase = action.phase
    local actionStartedAtTicks = tonumber(action.startedAtTicks)
    local actionDurationTicks = tonumber(action.totalDurationTicks)
    local durationTicks = tonumber(action.durationTicks)
    local phaseStartedAtTicks = tonumber(action.phaseStartedAtTicks)
    local serverClockTicks = tonumber(mutantAction.clockTicks)

    if zombie == nil then
        return nil, "lifecycle event has no zombie"
    end

    if type(phase) ~= "table" then
        return nil, "action phase is unavailable"
    end

    if not PZM_isFiniteNumber(actionStartedAtTicks)
        or not PZM_isFiniteNumber(actionDurationTicks)
        or actionDurationTicks <= 0
        or not PZM_isFiniteNumber(durationTicks)
        or durationTicks <= 0
        or not PZM_isFiniteNumber(phaseStartedAtTicks)
        or not PZM_isFiniteNumber(serverClockTicks) then
        return nil, "action timeline is invalid"
    end

    local worldAgeHours, actionTicksPerWorldHour =
        PZM_getTimelineSnapshot()

    if worldAgeHours == nil
        or actionTicksPerWorldHour == nil then
        return nil, "GameTime timeline is unavailable"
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

    local state = {
        onlineId = zombie:getOnlineID(),
        runtimeId = runtime.runtimeId,
        mutantType = runtime.mutantType,
        actionId = action.id,
        actionSequence = action.sequence,
        transitionSequence = runtime.transitionSequence,
        phaseId = action.phaseId,
        actionStartedAtTicks = actionStartedAtTicks,
        actionElapsedTicks = actionElapsedTicks,
        actionDurationTicks = actionDurationTicks,
        phaseStartedAtTicks = phaseStartedAtTicks,
        serverClockTicks = serverClockTicks,
        phaseElapsedTicks = phaseElapsedTicks,
        durationTicks = durationTicks,
        movementPolicy = phase.movement or mutantAction.MovementPolicy.KEEP,
        facingPolicy = phase.facing or mutantAction.FacingPolicy.KEEP,
        sentAtWorldAgeHours = worldAgeHours,
        actionTicksPerWorldHour = actionTicksPerWorldHour,
        localAuthority = true,
    }

    if PZM_isFiniteNumber(action.lockedFacingX)
        and PZM_isFiniteNumber(action.lockedFacingY) then
        state.facingX = action.lockedFacingX
        state.facingY = action.lockedFacingY
    end

    return state, nil
end

---@param event PZMActionLifecycleEvent
local function PZM_onActionLifecycle(event)
    local MutantAction = PZTheMutants.MutantAction
    local eventType = event and event.type

    if MutantAction == nil then
        return
    end

    if eventType == MutantAction.Event.ACTION_STARTED
        or eventType == MutantAction.Event.PHASE_CHANGED then
        local state, reason = PZM_buildPresentationState(
            event,
            MutantAction
        )

        if state == nil then
            Logger.warn(
                LOG_SOURCE,
                "Skipped singleplayer presentation state: event=%s runtimeId=%s reason=%s",
                tostring(eventType),
                tostring(event and event.runtimeId),
                tostring(reason)
            )
            return
        end

        if not ActionPresentation.applySingleplayerState(
            event.zombie,
            state
        ) then
            Logger.warn(
                LOG_SOURCE,
                "Failed to apply singleplayer presentation state: event=%s runtimeId=%s phase=%s",
                tostring(eventType),
                tostring(event.runtimeId),
                tostring(event.phaseId)
            )
        end

        return
    end

    if eventType == MutantAction.Event.ACTION_COMPLETED
        or eventType == MutantAction.Event.ACTION_CANCELLED
        or eventType == MutantAction.Event.ACTION_FAILED
        or eventType == MutantAction.Event.ACTION_REMOVED then
        ActionPresentation.stopSingleplayerState(
            event.zombie,
            tostring(eventType)
                .. ":"
                .. tostring(event.reason or "none")
        )
    end
end

SingleplayerPresentation.registrationScheduled = SingleplayerPresentation.registrationScheduled or false

---@return boolean
local function PZM_registerLifecycleListener()
    if SingleplayerPresentation.started then
        return true
    end

    -- By OnGameStart, server Lua files have finished loading in SP.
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
        PZM_onActionLifecycle
    ) then
        Logger.error(
            LOG_SOURCE,
            "Cannot register the singleplayer action lifecycle listener"
        )

        return false
    end

    SingleplayerPresentation.started = true

    Logger.debug(
        LOG_SOURCE,
        "Singleplayer action presentation bridge started"
    )

    return true
end

local function PZM_onGameStart()
    PZM_registerLifecycleListener()
end

---@return boolean
function SingleplayerPresentation.start()
    -- MP clients use packets. Hosted/dedicated server processes do not render.
    if isClient() or isServer() then
        return true
    end

    if SingleplayerPresentation.started or SingleplayerPresentation.registrationScheduled then
        return true
    end

    -- Client Lua loads before server Lua in SP. Defer registration until all client/shared/server files have finished loading.
    SingleplayerPresentation.registrationScheduled = true

    Events.OnGameStart.Add(PZM_onGameStart)

    Logger.debug(
        LOG_SOURCE,
        "Scheduled singleplayer presentation registration for OnGameStart"
    )

    return true
end
