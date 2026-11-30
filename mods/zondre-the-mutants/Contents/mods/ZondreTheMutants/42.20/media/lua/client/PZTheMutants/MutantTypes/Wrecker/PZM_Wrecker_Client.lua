--[[
    PZM_Wrecker_Client.lua
    Author: SiaCatty

    Client presentation and local collision reporting for Wrecker Charge.
]]

require "PZTheMutants/PZM_ActionPresentation"
require "PZTheMutants/PZM_ActionStateAdapter"
require "PZTheMutants/PZM_ClientControllerRegistration"
require "PZTheMutants/PZM_ClientHitDetection"
require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker_Shared"

PZTheMutants.WreckerClient = PZTheMutants.WreckerClient or {}

local WreckerClient = PZTheMutants.WreckerClient
local ActionPresentation = PZTheMutants.ActionPresentation
local ActionStateAdapter = PZTheMutants.ActionStateAdapter
local ClientControllerRegistration = PZTheMutants.ClientControllerRegistration
local ClientHitDetection = PZTheMutants.ClientHitDetection
local ClientNetwork = PZTheMutants.ClientNetwork
local WreckerShared = PZTheMutants.WreckerShared
local Logger = PZTheMutants.Logger
local AnimationStatePolicy = WreckerShared.AnimationStatePolicy

local LOG_SOURCE = "WreckerClient"
local MOVEMENT_LOCKED = "locked"
local FACING_TRACK_TARGET = "track-target"
local FACING_LOCK_ON_ENTER = "lock-on-enter"
local MIN_DIRECTION_LENGTH_SQUARED = 0.000001
local COLLISION_CHECK_INTERVAL_TICKS = 3
local WORLD_COLLISION_CLAIM_KIND = "world-collision"

local VARIABLE = {
    ACTION_ACTIVE = "PZTheMutants_ActionActive",
    ACTION_ID = "PZTheMutants_ActionId",
    ACTION_PHASE = "PZTheMutants_ActionPhase",
    ACTION_PROGRESS = "PZTheMutants_ActionProgress",
    WRECKER_ACTIVE = "PZTheMutants_WreckerActive",
}

local PRESENTATION = {
    actions = {
        [WreckerShared.ActionId.CHARGE] = {
            phases = {
                [WreckerShared.PhaseId.WARN] = { sound = "PZTheMutants_Wrecker_ChargeWarn" },
                [WreckerShared.PhaseId.SPRINT] = { sound = nil },
                [WreckerShared.PhaseId.RECOVERY] = { sound = nil },
                [WreckerShared.PhaseId.CRASH_RECOVERY] = {
                    sound = nil,
                },
            },
        },
    },
}

WreckerClient.started = WreckerClient.started or false
WreckerClient.collisionListenerStarted = WreckerClient.collisionListenerStarted or false
WreckerClient.claimedPlayers = WreckerClient.claimedPlayers or setmetatable({}, { __mode = "k" })
WreckerClient.Variable = VARIABLE

local ClaimedPlayers = WreckerClient.claimedPlayers

---@param zombie IsoZombie
---@param state table
local function PZM_writeStateVariables(zombie, state)
    zombie:setVariable(VARIABLE.ACTION_ACTIVE, true)
    zombie:setVariable(VARIABLE.ACTION_ID, state.actionId)
    zombie:setVariable(VARIABLE.ACTION_PHASE, state.phaseId)
    zombie:setVariable(VARIABLE.WRECKER_ACTIVE, true)
end

---@param zombie IsoZombie
local function PZM_clearStateVariables(zombie)
    zombie:clearVariable(VARIABLE.ACTION_ACTIVE)
    zombie:clearVariable(VARIABLE.ACTION_ID)
    zombie:clearVariable(VARIABLE.ACTION_PHASE)
    zombie:clearVariable(VARIABLE.ACTION_PROGRESS)
    zombie:clearVariable(VARIABLE.WRECKER_ACTIVE)
end

---@param presentation PZMClientActionPresentation
---@return string|nil
---@return string|nil
local function PZM_getPresentationStatePolicy(presentation)
    local zombie = presentation.zombie

    if zombie == nil then
        return nil, nil
    end

    local state = presentation.state
    local stateName =
        ActionStateAdapter.getCurrentAnimationStateName(zombie)

    return WreckerShared.resolveAnimationStatePolicy(
        state and state.actionId or nil,
        state and state.phaseId or nil,
        stateName
    ), stateName
end

---@param presentation PZMClientActionPresentation
---@return boolean
local function PZM_holdMovement(presentation)
    local zombie = presentation.zombie

    if not presentation.movementOverrideActive then
        local lease, reason = ActionStateAdapter.acquire(zombie)

        if lease == nil then
            if not presentation.holdFailureLogged then
                presentation.holdFailureLogged = true
                Logger.error(
                    LOG_SOURCE,
                    "Cannot acquire Wrecker movement hold: onlineId=%s reason=%s",
                    tostring(presentation.onlineId),
                    tostring(reason)
                )
            end

            return false
        end

        presentation.movementOverrideActive = true
        presentation.movementStateLease = lease
    end

    local applied, reason = ActionStateAdapter.applyPresentation(
        zombie,
        presentation.movementStateLease
    )

    if not applied and not presentation.holdFailureLogged then
        presentation.holdFailureLogged = true
        Logger.error(
            LOG_SOURCE,
            "Cannot apply Wrecker movement hold: onlineId=%s reason=%s",
            tostring(presentation.onlineId),
            tostring(reason)
        )
    end

    return applied
end

---@param presentation PZMClientActionPresentation
---@param resumeVanilla boolean|nil
local function PZM_restoreMovement(presentation, resumeVanilla)
    if not presentation.movementOverrideActive then
        return
    end

    presentation.movementOverrideActive = false

    if presentation.zombie ~= nil then
        ActionStateAdapter.releasePresentation(
            presentation.zombie,
            presentation.movementStateLease,
            resumeVanilla
        )
    end

    presentation.movementStateLease = nil
end

---@param zombie IsoZombie
---@param directionX number
---@param directionY number
---@return number|nil
---@return number|nil
local function PZM_normalizeDirection(directionX, directionY)
    if type(directionX) ~= "number"
        or type(directionY) ~= "number" then
        return nil, nil
    end

    local lengthSquared = directionX * directionX
        + directionY * directionY

    if lengthSquared <= MIN_DIRECTION_LENGTH_SQUARED then
        return nil, nil
    end

    local inverseLength = 1 / math.sqrt(lengthSquared)

    return directionX * inverseLength, directionY * inverseLength
end

---@param zombie IsoZombie
---@param directionX number
---@param directionY number
---@return boolean
local function PZM_applyDirection(zombie, directionX, directionY)
    local normalizedX, normalizedY = PZM_normalizeDirection(
        directionX,
        directionY
    )

    if normalizedX == nil then
        return false
    end

    zombie:setTargetAndCurrentDirection(
        normalizedX,
        normalizedY
    )

    return true
end

---@param presentation PZMClientActionPresentation
local function PZM_captureSprintFacing(presentation)
    presentation.clientSprintFacingX = nil
    presentation.clientSprintFacingY = nil

    local state = presentation.state
    local zombie = presentation.zombie

    if state == nil
        or zombie == nil
        or state.phaseId ~= WreckerShared.PhaseId.SPRINT
        or zombie:isRemoteZombie() then
        return
    end

    local forward = zombie:getForwardDirection()
    local directionX = state.facingX
        or (forward and forward:getX() or nil)
    local directionY = state.facingY
        or (forward and forward:getY() or nil)
    local target = zombie:getTarget()

    -- This lookup intentionally uses the locally simulated zombie's target.
    -- When it is still a live player at Sprint entry, refresh the one-shot charge heading from this client's current positions.  
    -- If it is absent, keep the server-provided LOCK_ON_ENTER direction exactly as before.
    if target ~= nil
        and instanceof(target, "IsoPlayer")
        and not target:isDead()
        and target:getCurrentSquare() ~= nil then
        local targetDirectionX, targetDirectionY =
            PZM_normalizeDirection(
                target:getX() - zombie:getX(),
                target:getY() - zombie:getY()
            )

        if targetDirectionX ~= nil then
            directionX = targetDirectionX
            directionY = targetDirectionY
        end
    end

    directionX, directionY = PZM_normalizeDirection(
        directionX,
        directionY
    )

    if directionX == nil then
        return
    end

    presentation.clientSprintFacingX = directionX
    presentation.clientSprintFacingY = directionY
    PZM_applyDirection(zombie, directionX, directionY)
end

---@param zombie IsoZombie
---@param targetOnlineId integer|nil
---@return boolean
local function PZM_faceTarget(zombie, targetOnlineId)
    if type(targetOnlineId) ~= "number" then
        return false
    end

    local target = getPlayerByOnlineID(targetOnlineId)

    if target == nil
        or target:isDead()
        or target:getCurrentSquare() == nil then
        return false
    end

    return PZM_applyDirection(
        zombie,
        target:getX() - zombie:getX(),
        target:getY() - zombie:getY()
    )
end

---@param presentation PZMClientActionPresentation
---@param statePolicy string|nil
local function PZM_applyPresentationPolicies(
    presentation,
    statePolicy
)
    local state = presentation.state

    -- Reapply the client-calculated one-shot Sprint heading.  The vector is captured only on Sprint entry. 
    -- This does not track a moving target.
    if state.phaseId == WreckerShared.PhaseId.SPRINT
        and presentation.clientSprintFacingX ~= nil then
        PZM_applyDirection(
            presentation.zombie,
            presentation.clientSprintFacingX,
            presentation.clientSprintFacingY
        )
    end

    if state.localAuthority == true then
        return
    end

    local shouldHold = statePolicy == AnimationStatePolicy.HOLD

    presentation.presentationHoldYielded = not shouldHold

    if shouldHold and state.movementPolicy == MOVEMENT_LOCKED then
        PZM_holdMovement(presentation)
    else
        -- SUPPRESS, TRANSITION and undefined states must enter their vanilla
        -- Java state before Wrecker-specific handling or vanilla ownership.
        PZM_restoreMovement(presentation, true)
    end

    if shouldHold then
        if state.facingPolicy == FACING_TRACK_TARGET then
            PZM_faceTarget(
                presentation.zombie,
                state.targetOnlineId
            )
        elseif state.facingPolicy == FACING_LOCK_ON_ENTER then
            local directionX = state.facingX
            local directionY = state.facingY

            if state.phaseId == WreckerShared.PhaseId.SPRINT
                and presentation.clientSprintFacingX ~= nil then
                directionX = presentation.clientSprintFacingX
                directionY = presentation.clientSprintFacingY
            end

            PZM_applyDirection(
                presentation.zombie,
                directionX,
                directionY
            )
        end
    end
end

---@param state table
---@param actionElapsedTicks number
---@return number
local function PZM_getPhaseProgress(state, actionElapsedTicks)
    local elapsedSincePacket = math.max(
        0,
        actionElapsedTicks - state.actionElapsedTicks
    )
    local phaseElapsedTicks = math.min(
        state.durationTicks,
        state.phaseElapsedTicks + elapsedSincePacket
    )

    return math.max(
        0,
        math.min(1, phaseElapsedTicks / state.durationTicks)
    )
end

---@param presentation PZMClientActionPresentation
---@return IsoPlayer|nil
local function PZM_getClaimReporter(presentation)
    local playerCount = getNumActivePlayers()

    for playerIndex = 0, playerCount - 1 do
        local player = getSpecificPlayer(playerIndex)

        if player ~= nil and not player:isDead() then
            return player
        end
    end

    return getSpecificPlayer(0)
end

---@param zombie IsoZombie
---@return string|nil
local function PZM_getImpactDirection(zombie)
    local forward = zombie:getForwardDirection()
    local forwardX = forward and forward:getX() or 0
    local forwardY = forward and forward:getY() or 0
    local candidates = {
        { active = zombie:isCollidedN(), name = "N", score = -forwardY },
        { active = zombie:isCollidedS(), name = "S", score = forwardY },
        { active = zombie:isCollidedE(), name = "E", score = forwardX },
        { active = zombie:isCollidedW(), name = "W", score = -forwardX },
    }
    local bestName = nil
    local bestScore = -math.huge

    for index = 1, #candidates do
        local candidate = candidates[index]

        if candidate.active and candidate.score > bestScore then
            bestName = candidate.name
            bestScore = candidate.score
        end
    end

    return bestName
end

---@param presentation PZMClientActionPresentation
---@return boolean
local function PZM_knockDownLocalWrecker(presentation)
    local zombie = presentation
        and presentation.zombie
        or nil

    if zombie == nil
        or zombie:isRemoteZombie()
        or zombie:isDead() then
        return false
    end

    if not zombie:isOnFloor()
        and not zombie:isKnockedDown() then
        presentation.localCrashKnockdown = true

        zombie:setIgnoreMovement(false)
        zombie:setFallOnFront(false)
        zombie:knockDown(false)
    end

    return true
end

---@param presentation PZMClientActionPresentation
---@param actionElapsedTicks number
local function PZM_checkWorldCollision(
    presentation,
    actionElapsedTicks,
    statePolicy
)
    local state = presentation.state
    local zombie = presentation.zombie

    if state.phaseId ~= WreckerShared.PhaseId.SPRINT
        or presentation.worldCollisionClaimed
        or (isClient() and zombie:isRemoteZombie()) then
        return
    end
    -- MP owner clients and the SP local presentation both report through the same authoritative claim path.
    -- Undefined states (including vanilla climbwindow/climbfence) yield before they can become crash claims.
    if (not isClient() and state.localAuthority ~= true)
        or statePolicy ~= AnimationStatePolicy.HOLD then
        return
    end

    local phaseProgress = PZM_getPhaseProgress(
        state,
        actionElapsedTicks
    )
    local phaseElapsedTicks = phaseProgress * state.durationTicks
    local nextCheck = presentation.nextCollisionCheckAtTicks
        or COLLISION_CHECK_INTERVAL_TICKS

    if phaseElapsedTicks < nextCheck then
        return
    end

    repeat
        nextCheck = nextCheck + COLLISION_CHECK_INTERVAL_TICKS
    until nextCheck > phaseElapsedTicks

    presentation.nextCollisionCheckAtTicks = nextCheck

    if not zombie:isCollidedThisFrame()
        and not zombie:isCollidedWithVehicle() then
        return
    end
    Logger.debug(
        LOG_SOURCE,
        "Wrecker collision detected: onlineId=%s",
        tostring(presentation.onlineId)
    )
    local reporter = PZM_getClaimReporter(presentation)
    local square = zombie:getCurrentSquare()
    local impactDirection = PZM_getImpactDirection(zombie)

    if reporter ~= nil
        and square ~= nil
        and ClientHitDetection.submitActionClaim(
            reporter,
            state,
            square,
            WORLD_COLLISION_CLAIM_KIND,
            { impactDir = impactDirection }
        ) then
        presentation.worldCollisionClaimed = true
        -- In MP, wait for the accepted crash-recovery phase before calling knockDown().
        -- Doing it here can replicate staggerback to the server before the claim arrives
    end
end

---@param presentation PZMClientActionPresentation
local function PZM_onStart(presentation)
    presentation.holdFailureLogged = false
    presentation.presentationHoldYielded = false
    presentation.movementOverrideActive = false
    presentation.movementStateLease = nil
    presentation.worldCollisionClaimed = false
    presentation.nextCollisionCheckAtTicks = COLLISION_CHECK_INTERVAL_TICKS

    PZM_writeStateVariables(
        presentation.zombie,
        presentation.state
    )
    PZM_captureSprintFacing(presentation)

    local statePolicy = PZM_getPresentationStatePolicy(presentation)

    PZM_applyPresentationPolicies(presentation, statePolicy)
    presentation.zombie:setVariable(
        VARIABLE.ACTION_PROGRESS,
        PZM_getPhaseProgress(
            presentation.state,
            presentation.elapsedTicks
        )
    )
end

---@param zombie IsoZombie
---@param stateName string|nil
local function PZM_suppressChargeBump(zombie, stateName)
    if zombie == nil or zombie:isRemoteZombie() then
        return
    end

    if stateName == nil then
        stateName =
            ActionStateAdapter.getCurrentAnimationStateName(zombie)
    end

    WreckerShared.suppressChargeBump(zombie, stateName)
end

---@param presentation PZMClientActionPresentation
local function PZM_onPhaseChanged(presentation)
    presentation.nextCollisionCheckAtTicks =
        COLLISION_CHECK_INTERVAL_TICKS

    if presentation.state.phaseId
        ~= WreckerShared.PhaseId.SPRINT then
        presentation.worldCollisionClaimed = false
    end

    local zombie = presentation.zombie

    PZM_writeStateVariables(
        zombie,
        presentation.state
    )
    PZM_captureSprintFacing(presentation)

    if presentation.state.phaseId == WreckerShared.PhaseId.CRASH_RECOVERY then
        PZM_restoreMovement(presentation, true)
        PZM_knockDownLocalWrecker(presentation)
    end

    zombie:setVariable(
        VARIABLE.ACTION_PROGRESS,
        PZM_getPhaseProgress(
            presentation.state,
            presentation.elapsedTicks
        )
    )
    if presentation.state.phaseId
        ~= WreckerShared.PhaseId.CRASH_RECOVERY then
        local statePolicy =
            PZM_getPresentationStatePolicy(presentation)

        PZM_applyPresentationPolicies(presentation, statePolicy)
    end
end

---@param presentation PZMClientActionPresentation
---@param normalizedProgress number
---@param elapsedTicks number
local function PZM_onUpdate(
    presentation,
    normalizedProgress,
    elapsedTicks
)
    local statePolicy, stateName =
        PZM_getPresentationStatePolicy(presentation)

    if presentation.state.localAuthority ~= true
        and statePolicy == AnimationStatePolicy.SUPPRESS then
        -- Re-enter BumpedState first so its enter() reset happens before the Wrecker clears BumpDone and posts ActiveAnimFinishing.
        PZM_restoreMovement(presentation, true)
        PZM_suppressChargeBump(
            presentation.zombie,
            stateName
        )
    else
        PZM_applyPresentationPolicies(
            presentation,
            statePolicy
        )
    end

    PZM_checkWorldCollision(
        presentation,
        elapsedTicks,
        statePolicy
    )

    presentation.zombie:setVariable(
        VARIABLE.ACTION_PROGRESS,
        PZM_getPhaseProgress(presentation.state, elapsedTicks)
    )
end

---@param presentation PZMClientActionPresentation
---@param reason string
local function PZM_onStop(presentation, reason)
    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    if presentation.state.localAuthority ~= true then
        PZM_restoreMovement(presentation, true)
    end

    presentation.clientSprintFacingX = nil
    presentation.clientSprintFacingY = nil

    PZM_clearStateVariables(zombie)

    Logger.debug(
        LOG_SOURCE,
        "Stopped Wrecker presentation: onlineId=%s reason=%s",
        tostring(presentation.onlineId),
        tostring(reason)
    )
end

local Controller = {
    onStart = PZM_onStart,
    onPhaseChanged = PZM_onPhaseChanged,
    onUpdate = PZM_onUpdate,
    onStop = PZM_onStop,
    presentation = PRESENTATION,
}

WreckerClient.Controller = Controller

local REGISTRATION = {
    owner = WreckerClient,
    mutantTypeKey = "WRECKER",
    mutantLabel = "Wrecker",
    logSource = LOG_SOURCE,
    controller = Controller,
}

---@param zombie IsoZombie
---@return table|nil
local function PZM_getChargeState(zombie)
    if isClient() then
        return ClientNetwork.getActionState(zombie:getOnlineID())
    end

    local presentation = ActionPresentation.active[zombie]

    return presentation and presentation.state or nil
end

---@param state table
---@return string
local function PZM_getClaimKey(state)
    return tostring(state.runtimeId)
        .. ":" .. tostring(state.actionSequence)
        .. ":" .. tostring(state.transitionSequence)
end

---@param player IsoPlayer
---@param state table
---@return boolean
local function PZM_wasPlayerClaimed(player, state)
    return ClaimedPlayers[player] == PZM_getClaimKey(state)
end

---@param player IsoPlayer
---@param state table
local function PZM_markPlayerClaimed(player, state)
    ClaimedPlayers[player] = PZM_getClaimKey(state)
end

---@param player IsoPlayer
---@param wrecker IsoZombie
local function PZM_applyGuaranteedBumpFall(player, wrecker)
    if player:isBumped() or player:isOnFloor() then
        return
    end
    player:clearVariable("BumpFallType")
    player:setBumpType("stagger")
    player:setBumpDone(false)
    player:setBumpFall(true)
    player:setBumpedChr(wrecker)

    if wrecker:isBehind(player) then
        player:setBumpFallType("pushedBehind")
    else
        player:setBumpFallType("pushedFront")
    end

    player:reportEvent("wasBumped")
end

---@param first IsoGameCharacter
---@param second IsoGameCharacter
local function PZM_onCharacterCollide(first, second)
    local player = nil
    local wrecker = nil

    if instanceof(first, "IsoPlayer")
        and instanceof(second, "IsoZombie") then
        player = first
        wrecker = second
    elseif instanceof(second, "IsoPlayer")
        and instanceof(first, "IsoZombie") then
        player = second
        wrecker = first
    else
        return
    end

    local state = PZM_getChargeState(wrecker)
    local wreckerType = PZTheMutants.MutantTypes
        and PZTheMutants.MutantTypes.WRECKER
        or nil

    if type(state) ~= "table"
        or state.mutantType ~= wreckerType
        or state.actionId ~= WreckerShared.ActionId.CHARGE
        or state.phaseId ~= WreckerShared.PhaseId.SPRINT then
        return
    end

    if not player:isLocalPlayer()
        or player:isDead()
        or player:getVehicle() ~= nil
        or PZM_wasPlayerClaimed(player, state) then
        return
    end

    local square = player:getCurrentSquare()

    if square == nil then
        return
    end

    PZM_applyGuaranteedBumpFall(player, wrecker)

    if ClientHitDetection.submitActionClaim(
        player,
        state,
        square
    ) then
        PZM_markPlayerClaimed(player, state)
    else
        Logger.warn(
            LOG_SOURCE,
            "Failed to submit Wrecker player collision: runtimeId=%s player=%s",
            tostring(state.runtimeId),
            tostring(player:getUsername())
        )
    end
end

---@return boolean
---@return string|nil
function WreckerClient.start()
    local registered =
        ClientControllerRegistration.start(REGISTRATION)

    if not registered then
        return false, "presentation-controller-registration-failed"
    end

    if WreckerClient.collisionListenerStarted then
        return true, nil
    end

    local succeeded, errorMessage = pcall(function()
        Events.OnCharacterCollide.Add(PZM_onCharacterCollide)
    end)

    if not succeeded then
        return false,
            "failed to register OnCharacterCollide: "
                .. tostring(errorMessage)
    end

    WreckerClient.collisionListenerStarted = true

    return true, nil
end
