--[[
    PZM_Leaper_Client.lua
    Author: SiaCatty

    Client presentation and local target-collision reporting for Leaper Pounce.
]]

require "PZTheMutants/PZM_ActionPresentation"
require "PZTheMutants/PZM_ActionStateAdapter"
require "PZTheMutants/PZM_ClientControllerRegistration"
require "PZTheMutants/PZM_ClientHitDetection"
require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_Shared"
require "PZTheMutants/MutantTypes/Leaper/PZM_Leaper_ClimbHit"

PZTheMutants.LeaperClient = PZTheMutants.LeaperClient or {}

local LeaperClient = PZTheMutants.LeaperClient
local ActionPresentation = PZTheMutants.ActionPresentation
local ActionStateAdapter = PZTheMutants.ActionStateAdapter
local ClientControllerRegistration = PZTheMutants.ClientControllerRegistration
local ClientHitDetection = PZTheMutants.ClientHitDetection
local ClientNetwork = PZTheMutants.ClientNetwork
local LeaperShared = PZTheMutants.LeaperShared
local LeaperClimbHit = PZTheMutants.LeaperClimbHit
local Logger = PZTheMutants.Logger
local AnimationStatePolicy = LeaperShared.AnimationStatePolicy

local LOG_SOURCE = "LeaperClient"
local MOVEMENT_LOCKED = "locked"
local FACING_TRACK_TARGET = "track-target"
local FACING_LOCK_ON_ENTER = "lock-on-enter"
local MIN_DIRECTION_LENGTH_SQUARED = 0.000001

local VARIABLE = {
    ACTION_ACTIVE = "PZTheMutants_ActionActive",
    ACTION_ID = "PZTheMutants_ActionId",
    ACTION_PHASE = "PZTheMutants_ActionPhase",
    LEAPER_ACTIVE = "PZTheMutants_LeaperActive",
}

local PRESENTATION = {
    actions = {
        [LeaperShared.ActionId.POUNCE] = {
            phases = {
                [LeaperShared.PhaseId.WINDUP] = { sound = nil },
                [LeaperShared.PhaseId.JUMP] = { sound = nil },
                [LeaperShared.PhaseId.RECOVERY] = { sound = nil },
            },
        },
    },
}

LeaperClient.started = LeaperClient.started or false
LeaperClient.collisionListenerStarted = LeaperClient.collisionListenerStarted or false
LeaperClient.claimedPlayers = LeaperClient.claimedPlayers or setmetatable({}, { __mode = "k" })
LeaperClient.Variable = VARIABLE

local ClaimedPlayers = LeaperClient.claimedPlayers

---@param zombie IsoZombie
---@param state table
local function PZM_writeStateVariables(zombie, state)
    zombie:setVariable(VARIABLE.ACTION_ACTIVE, true)
    zombie:setVariable(VARIABLE.ACTION_ID, state.actionId)
    zombie:setVariable(VARIABLE.ACTION_PHASE, state.phaseId)
    zombie:setVariable(VARIABLE.LEAPER_ACTIVE, true)
end

---@param zombie IsoZombie
local function PZM_clearStateVariables(zombie)
    zombie:clearVariable(VARIABLE.ACTION_ACTIVE)
    zombie:clearVariable(VARIABLE.ACTION_ID)
    zombie:clearVariable(VARIABLE.ACTION_PHASE)
    zombie:clearVariable(VARIABLE.LEAPER_ACTIVE)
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
    local stateName = ActionStateAdapter.getCurrentAnimationStateName(zombie)

    return LeaperShared.resolveAnimationStatePolicy(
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
                    "Cannot acquire Leaper movement hold: onlineId=%s reason=%s",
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
            "Cannot apply Leaper movement hold: onlineId=%s reason=%s",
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
local function PZM_captureJumpFacing(presentation)
    presentation.clientJumpFacingX = nil
    presentation.clientJumpFacingY = nil

    local state = presentation.state
    local zombie = presentation.zombie

    -- SP already uses the authoritative Windup-end snapshot directly.
    -- In MP, the locally simulating owner gets the same one-shot correction Wrecker uses so launch direction can reflect the owner's current local positions.
    if state == nil
        or zombie == nil
        or state.phaseId ~= LeaperShared.PhaseId.JUMP
        or not isClient()
        or zombie:isRemoteZombie() then
        return
    end

    local forward = zombie:getForwardDirection()
    local directionX = state.facingX or (forward and forward:getX() or nil)
    local directionY = state.facingY or (forward and forward:getY() or nil)
    local target = zombie:getTarget()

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

    presentation.clientJumpFacingX = directionX
    presentation.clientJumpFacingY = directionY
    PZM_applyDirection(zombie, directionX, directionY)
end

---@param presentation PZMClientActionPresentation
---@param statePolicy string|nil
local function PZM_applyPresentationPolicies(
    presentation,
    statePolicy
)
    local state = presentation.state

    if state.phaseId == LeaperShared.PhaseId.JUMP
        and presentation.clientJumpFacingX ~= nil then
        PZM_applyDirection(
            presentation.zombie,
            presentation.clientJumpFacingX,
            presentation.clientJumpFacingY
        )
    end

    -- In SP the authoritative FSM and presentation share the same zombie.
    if state.localAuthority == true then
        return
    end

    local shouldHold = statePolicy == AnimationStatePolicy.HOLD

    presentation.presentationHoldYielded = not shouldHold

    if shouldHold and state.movementPolicy == MOVEMENT_LOCKED then
        PZM_holdMovement(presentation)
    else
        -- SUPPRESS and undefined states must first enter their vanilla state.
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

            if state.phaseId == LeaperShared.PhaseId.JUMP
                and presentation.clientJumpFacingX ~= nil then
                directionX = presentation.clientJumpFacingX
                directionY = presentation.clientJumpFacingY
            end

            PZM_applyDirection(
                presentation.zombie,
                directionX,
                directionY
            )
        end
    end
end

---@param presentation PZMClientActionPresentation
local function PZM_onStart(presentation)
    presentation.holdFailureLogged = false
    presentation.presentationHoldYielded = false
    presentation.movementOverrideActive = false
    presentation.movementStateLease = nil
    presentation.clientJumpFacingX = nil
    presentation.clientJumpFacingY = nil

    PZM_writeStateVariables(
        presentation.zombie,
        presentation.state
    )
    PZM_captureJumpFacing(presentation)

    local statePolicy = PZM_getPresentationStatePolicy(presentation)

    PZM_applyPresentationPolicies(presentation, statePolicy)
end

---@param zombie IsoZombie
---@param stateName string|nil
local function PZM_suppressPounceBump(zombie, stateName)
    if zombie == nil
        or (isClient() and zombie:isRemoteZombie()) then
        return
    end

    if stateName == nil then
        stateName = ActionStateAdapter.getCurrentAnimationStateName(zombie)
    end

    LeaperShared.suppressPounceBump(zombie, stateName)
end

---@param presentation PZMClientActionPresentation
local function PZM_onPhaseChanged(presentation)
    local zombie = presentation.zombie

    PZM_writeStateVariables(
        zombie,
        presentation.state
    )
    PZM_captureJumpFacing(presentation)

    local statePolicy = PZM_getPresentationStatePolicy(presentation)

    PZM_applyPresentationPolicies(presentation, statePolicy)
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
        -- Let BumpedState enter/reset first, then finish it immediately.
        PZM_restoreMovement(presentation, true)
        PZM_suppressPounceBump(
            presentation.zombie,
            stateName
        )
    else
        PZM_applyPresentationPolicies(
            presentation,
            statePolicy
        )
    end

    -- Phase clips run naturally. Do not seek animation time here: Jump's
    -- Translation_Data must be consumed frame-to-frame as real deferred movement.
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

    presentation.clientJumpFacingX = nil
    presentation.clientJumpFacingY = nil

    PZM_clearStateVariables(zombie)

    Logger.debug(
        LOG_SOURCE,
        "Stopped Leaper presentation: onlineId=%s reason=%s",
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

LeaperClient.Controller = Controller

local REGISTRATION = {
    owner = LeaperClient,
    mutantTypeKey = "LEAPER",
    mutantLabel = "Leaper",
    logSource = LOG_SOURCE,
    controller = Controller,
}

---@param zombie IsoZombie
---@return table|nil
local function PZM_getPounceState(zombie)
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
---@param leaper IsoZombie
local function PZM_applyGuaranteedBumpFall(player, leaper)
    if player:isBumped() or player:isOnFloor() then
        return
    end
    player:clearVariable("BumpFallType")
    player:setBumpType("stagger")
    player:setBumpDone(false)
    player:setBumpFall(true)
    player:setBumpedChr(leaper)

    if leaper:isBehind(player) then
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
    local leaper = nil

    if instanceof(first, "IsoPlayer")
        and instanceof(second, "IsoZombie") then
        player = first
        leaper = second
    elseif instanceof(second, "IsoPlayer")
        and instanceof(first, "IsoZombie") then
        player = second
        leaper = first
    else
        return
    end

    local state = PZM_getPounceState(leaper)
    local leaperType = PZTheMutants.MutantTypes
        and PZTheMutants.MutantTypes.LEAPER
        or nil

    if type(state) ~= "table"
        or state.mutantType ~= leaperType
        or state.actionId ~= LeaperShared.ActionId.POUNCE
        or state.phaseId ~= LeaperShared.PhaseId.JUMP then
        return
    end

    if not player:isLocalPlayer()
        or player:isDead()
        or player:getVehicle() ~= nil
        or PZM_wasPlayerClaimed(player, state) then
        return
    end

    -- Collision is only meaningful while this exact player remains the Leaper's current vanilla player target.
    -- If the target disappeared or changed to any non-player/other player, stop checking this contact.
    local currentTarget = leaper:getTarget()

    if currentTarget == nil
        or not instanceof(currentTarget, "IsoPlayer")
        or currentTarget ~= player
        or currentTarget:isDead()
        or currentTarget:getCurrentSquare() == nil then
        return
    end

    local square = player:getCurrentSquare()

    if square == nil then
        return
    end

    PZM_applyGuaranteedBumpFall(player, leaper)

    if ClientHitDetection.submitActionClaim(
        player,
        state,
        square
    ) then
        PZM_markPlayerClaimed(player, state)
    else
        Logger.debug(
            LOG_SOURCE,
            "Failed to submit Leaper target collision: runtimeId=%s player=%s",
            tostring(state.runtimeId),
            tostring(player:getUsername())
        )
    end
end

---@return boolean
---@return string|nil
function LeaperClient.start()
    local climbHitStarted, climbHitReason = LeaperClimbHit.start()

    if not climbHitStarted then
        return false,
            "Leaper climb-hit registration failed: "
                .. tostring(climbHitReason or "unknown")
    end

    local registered =
        ClientControllerRegistration.start(REGISTRATION)

    if not registered then
        return false, "presentation-controller-registration-failed"
    end

    if LeaperClient.collisionListenerStarted then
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

    LeaperClient.collisionListenerStarted = true

    return true, nil
end
