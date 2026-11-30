--[[
    PZM_HitClaims.lua
    Author: SiaCatty

    Server-authoritative validation and dispatch for client-reported Mutant action hits.
]]

require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_NetworkProtocol"
require "PZTheMutants/PZM_Registry"

PZTheMutants.HitClaims = PZTheMutants.HitClaims or {}

local HitClaims = PZTheMutants.HitClaims
local Logger = PZTheMutants.Logger
local Protocol = PZTheMutants.NetworkProtocol
local Registry = PZTheMutants.Registry
local ActiveMutants = PZTheMutants.ActiveMutants

local LOG_SOURCE = "HitClaims"
local MAX_SHORT_STRING_LENGTH = 96
local MIN_ONLINE_ID = -32768
local MAX_ONLINE_ID = 32767
local MIN_WORLD_COORDINATE = -2147483648
local MAX_WORLD_COORDINATE = 2147483647

HitClaims.started = HitClaims.started or false
HitClaims.handlers = HitClaims.handlers or {}
HitClaims.ClaimKind = HitClaims.ClaimKind or {
    HIT = "hit",
    WORLD_COLLISION = "world-collision",
}

local Handlers = HitClaims.handlers
local ClaimKind = HitClaims.ClaimKind
local VALID_CLAIM_KINDS = {
    [ClaimKind.HIT] = true,
    [ClaimKind.WORLD_COLLISION] = true,
}
local VALID_IMPACT_DIRECTIONS = {
    N = true,
    S = true,
    E = true,
    W = true,
}

---@class PZMHitClaim
---@field onlineId integer
---@field runtimeId integer
---@field actionId string
---@field actionSequence integer
---@field transitionSequence integer
---@field hitX integer
---@field hitY integer
---@field hitZ integer
---@field claimKind string
---@field impactDir string|nil

---@alias PZMHitClaimHandler fun(runtime: PZMMutantRuntime, action: PZMMutantActionRuntime, player: IsoPlayer, claim: PZMHitClaim): boolean, string|nil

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
---@return boolean
local function PZM_isShortString(value)
    return type(value) == "string"
        and value ~= ""
        and #value <= MAX_SHORT_STRING_LENGTH
end

---@param args table
---@return PZMHitClaim|nil
---@return string|nil
local function PZM_parseClaim(args)
    if type(args) ~= "table" then
        return nil, "claim-is-not-a-table"
    end

    local onlineId = PZM_getInteger(args.onlineId)
    local runtimeId = PZM_getInteger(args.runtimeId)
    local actionSequence = PZM_getInteger(args.actionSequence)
    local transitionSequence = PZM_getInteger(args.transitionSequence)
    local hitX = PZM_getInteger(args.hitX)
    local hitY = PZM_getInteger(args.hitY)
    local hitZ = PZM_getInteger(args.hitZ)
    local claimKind = args.claimKind or ClaimKind.HIT
    local impactDir = args.impactDir

    if onlineId == nil
        or onlineId < MIN_ONLINE_ID
        or onlineId > MAX_ONLINE_ID then
        return nil, "onlineId-is-invalid"
    end

    if runtimeId == nil or runtimeId < 0 then
        return nil, "runtimeId-is-invalid"
    end

    if actionSequence == nil or actionSequence < 0 then
        return nil, "actionSequence-is-invalid"
    end

    if transitionSequence == nil or transitionSequence < 0 then
        return nil, "transitionSequence-is-invalid"
    end

    if not PZM_isShortString(args.actionId) then
        return nil, "actionId-is-invalid"
    end

    if not VALID_CLAIM_KINDS[claimKind] then
        return nil, "claimKind-is-invalid"
    end

    if impactDir ~= nil then
        if claimKind ~= ClaimKind.WORLD_COLLISION
            or type(impactDir) ~= "string"
            or not VALID_IMPACT_DIRECTIONS[impactDir] then
            return nil, "impact-direction-is-invalid"
        end
    end

    if hitX == nil or hitY == nil or hitZ == nil
        or hitX < MIN_WORLD_COORDINATE
        or hitX > MAX_WORLD_COORDINATE
        or hitY < MIN_WORLD_COORDINATE
        or hitY > MAX_WORLD_COORDINATE
        or hitZ < MIN_WORLD_COORDINATE
        or hitZ > MAX_WORLD_COORDINATE then
        return nil, "hit-square-is-invalid"
    end

    return {
        onlineId = onlineId,
        runtimeId = runtimeId,
        actionId = args.actionId,
        actionSequence = actionSequence,
        transitionSequence = transitionSequence,
        hitX = hitX,
        hitY = hitY,
        hitZ = hitZ,
        claimKind = claimKind,
        impactDir = impactDir,
    }, nil
end

---@param claim PZMHitClaim
---@return PZMMutantRuntime|nil
local function PZM_findRuntime(claim)
    for zombie, runtime in pairs(ActiveMutants) do
        if Registry.get(zombie) == runtime
            and runtime.runtimeId == claim.runtimeId then
            if isServer()
                and claim.onlineId ~= -1
                and zombie:getOnlineID() ~= claim.onlineId then
                return nil
            end

            return runtime
        end
    end

    return nil
end

---@param mutantType string
---@param actionId string
---@return PZMHitClaimHandler|nil
local function PZM_getHandler(mutantType, actionId)
    local mutantHandlers = Handlers[mutantType]

    if type(mutantHandlers) ~= "table" then
        return nil
    end

    return mutantHandlers[actionId]
end

---@param action PZMMutantActionRuntime
---@param transitionSequence integer
---@param player IsoPlayer
---@return boolean
local function PZM_wasAlreadyAccepted(
    action,
    transitionSequence,
    player,
    claimKind
)
    local byTransition = action.hitClaimedPlayersByTransition

    if type(byTransition) ~= "table" then
        return false
    end

    local claimKey = claimKind == ClaimKind.HIT
        and transitionSequence
        or claimKind .. ":" .. tostring(transitionSequence)
    local players = byTransition[claimKey]

    return type(players) == "table"
        and players[player] == true
end

---@param action PZMMutantActionRuntime
---@param transitionSequence integer
---@param player IsoPlayer
local function PZM_markAccepted(
    action,
    transitionSequence,
    player,
    claimKind
)
    if type(action.hitClaimedPlayersByTransition) ~= "table" then
        action.hitClaimedPlayersByTransition = {}
    end

    local byTransition = action.hitClaimedPlayersByTransition
    local claimKey = claimKind == ClaimKind.HIT
        and transitionSequence
        or claimKind .. ":" .. tostring(transitionSequence)
    local players = byTransition[claimKey]

    if type(players) ~= "table" then
        players = {}
        byTransition[claimKey] = players
    end

    players[player] = true
end

---@param player IsoPlayer
---@param args table
---@return boolean
---@return string|nil
function HitClaims.handleClaim(player, args)
    if player == nil or not instanceof(player, "IsoPlayer") then
        return false, "player-is-invalid"
    end

    local claim, parseError = PZM_parseClaim(args)

    if claim == nil then
        return false, parseError
    end

    if claim.claimKind == ClaimKind.HIT and player:isDead() then
        return false, "player-is-dead"
    end

    if isServer() and claim.onlineId == -1 then
        return false, "onlineId-is-invalid-for-multiplayer"
    end

    local runtime = PZM_findRuntime(claim)

    if runtime == nil then
        return false, "runtime-not-found"
    end

    local action = runtime.action

    if type(action) ~= "table" then
        return false, "action-not-active"
    end

    if action.id ~= claim.actionId
        or action.sequence ~= claim.actionSequence then
        return false, "action-does-not-match"
    end

    if claim.transitionSequence > runtime.transitionSequence then
        return false, "transition-is-from-the-future"
    end

    local handler = PZM_getHandler(
        runtime.mutantType,
        action.id
    )

    if type(handler) ~= "function" then
        return false, "no-hit-handler"
    end

    if PZM_wasAlreadyAccepted(
        action,
        claim.transitionSequence,
        player,
        claim.claimKind
    ) then
        return false, "duplicate-hit-claim"
    end

    local callSucceeded, accepted, reason = pcall(
        handler,
        runtime,
        action,
        player,
        claim
    )

    if not callSucceeded then
        Logger.error(
            LOG_SOURCE,
            "Hit handler raised an error: runtimeId=%s mutantType=%s action=%s player=%s error=%s",
            tostring(runtime.runtimeId),
            tostring(runtime.mutantType),
            tostring(action.id),
            tostring(player:getUsername()),
            tostring(accepted)
        )
        return false, "hit-handler-error"
    end

    if accepted ~= true then
        return false, tostring(reason or "hit-handler-rejected")
    end

    PZM_markAccepted(
        action,
        claim.transitionSequence,
        player,
        claim.claimKind
    )

    Logger.debug(
        LOG_SOURCE,
        "Accepted action claim: kind=%s runtimeId=%s mutantType=%s action=%s actionSequence=%s transitionSequence=%s player=%s square=(%s,%s,%s) impactDir=%s",
        tostring(claim.claimKind),
        tostring(runtime.runtimeId),
        tostring(runtime.mutantType),
        tostring(action.id),
        tostring(action.sequence),
        tostring(claim.transitionSequence),
        tostring(player:getUsername()),
        tostring(claim.hitX),
        tostring(claim.hitY),
        tostring(claim.hitZ),
        tostring(claim.impactDir)
    )

    return true, nil
end

---@param player IsoPlayer
---@param args table
---@return boolean
---@return string|nil
function HitClaims.submitLocalClaim(player, args)
    if isClient() or isServer() then
        return false, "not-singleplayer-authority"
    end

    return HitClaims.handleClaim(player, args)
end

---@param mutantType string
---@param actionId string
---@param handler PZMHitClaimHandler
---@return boolean
---@return string|nil
function HitClaims.registerHandler(mutantType, actionId, handler)
    if not PZM_isShortString(mutantType) then
        return false, "mutantType-is-invalid"
    end

    if not PZM_isShortString(actionId) then
        return false, "actionId-is-invalid"
    end

    if type(handler) ~= "function" then
        return false, "handler-is-invalid"
    end

    local mutantHandlers = Handlers[mutantType]

    if type(mutantHandlers) ~= "table" then
        mutantHandlers = {}
        Handlers[mutantType] = mutantHandlers
    end

    mutantHandlers[actionId] = handler

    return true, nil
end

---@param mutantType string
---@param actionId string
---@return boolean
function HitClaims.unregisterHandler(mutantType, actionId)
    local mutantHandlers = Handlers[mutantType]

    if type(mutantHandlers) ~= "table"
        or mutantHandlers[actionId] == nil then
        return false
    end

    mutantHandlers[actionId] = nil
    return true
end

---@param module string
---@param command string
---@param player IsoPlayer
---@param args table|nil
local function PZM_onClientCommand(module, command, player, args)
    if not isServer()
        or module ~= Protocol.MODULE
        or command ~= Protocol.Commands.HIT_CLAIM then
        return
    end

    local accepted, reason = HitClaims.handleClaim(
        player,
        args
    )

    if not accepted then
        Logger.trace(
            LOG_SOURCE,
            "Rejected hit claim: player=%s reason=%s",
            tostring(player and player:getUsername()),
            tostring(reason)
        )
    end
end

---@return boolean
---@return string|nil
function HitClaims.start()
    if isClient() then
        return false, "client-environment"
    end

    if HitClaims.started then
        return true, nil
    end

    if isServer() then
        local succeeded, errorMessage = pcall(function()
            Events.OnClientCommand.Add(PZM_onClientCommand)
        end)

        if not succeeded then
            return false,
                "failed to register OnClientCommand: "
                .. tostring(errorMessage)
        end
    end

    HitClaims.started = true

    Logger.debug(
        LOG_SOURCE,
        isServer()
            and "Server hit-claim validator started"
            or "Singleplayer hit-claim validator started"
    )

    return true, nil
end
