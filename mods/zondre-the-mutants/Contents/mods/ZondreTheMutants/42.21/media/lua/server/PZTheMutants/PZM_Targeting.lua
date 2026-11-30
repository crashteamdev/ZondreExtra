--[[
    PZM_Targeting.lua
    Author: SiaCatty

    Server-side target validation helpers shared by all Mutant types.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.Targeting = PZTheMutants.Targeting or {}

local Targeting = PZTheMutants.Targeting

local CRITERIA_VERSION = 1

---@enum PZMTargetCheckResult
Targeting.Result = {
    READY = "ready",
    INVALID_CRITERIA = "invalid-criteria",
    INVALID_SOURCE = "invalid-source",
    SOURCE_MISSING_SQUARE = "source-missing-square",
    NO_TARGET = "no-target",
    NON_PLAYER_TARGET = "non-player-target",
    TARGET_DEAD = "target-dead",
    TARGET_MISSING_SQUARE = "target-missing-square",
    DIFFERENT_LEVEL = "different-level",
    INVALID_POSITION = "invalid-position",
    TOO_CLOSE = "too-close",
    TOO_FAR = "too-far",
    NO_LINE_OF_SIGHT = "no-line-of-sight",
}

---@class PZMTargetCriteriaOptions
---@field minDistance number|nil
---@field maxDistance number
---@field requireSameLevel boolean|nil
---@field requireLineOfSight boolean|nil

---@class PZMTargetCriteria
---@field version integer
---@field minDistance number
---@field maxDistance number
---@field minDistanceSquared number
---@field maxDistanceSquared number
---@field requireSameLevel boolean
---@field requireLineOfSight boolean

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
local function PZM_isOptionalBoolean(value)
    return value == nil or type(value) == "boolean"
end

---Creates one reusable immutable-by-convention criteria table.
---Mutant-specific modules should create this once at module load, not during each idle update.
---Squared limits are pre-computed for the hot path.
---@param options PZMTargetCriteriaOptions
---@return PZMTargetCriteria|nil
---@return string|nil
function Targeting.createCriteria(options)
    if type(options) ~= "table" then
        return nil, "options must be a table"
    end

    local minDistance = options.minDistance or 0
    local maxDistance = options.maxDistance

    if not PZM_isFiniteNumber(minDistance) or minDistance < 0 then
        return nil, "minDistance must be zero or greater"
    end

    if not PZM_isFiniteNumber(maxDistance) or maxDistance <= 0 then
        return nil, "maxDistance must be greater than zero"
    end

    if minDistance > maxDistance then
        return nil, "minDistance must not exceed maxDistance"
    end

    if not PZM_isOptionalBoolean(options.requireSameLevel) then
        return nil, "requireSameLevel must be a boolean"
    end

    if not PZM_isOptionalBoolean(options.requireLineOfSight) then
        return nil, "requireLineOfSight must be a boolean"
    end

    ---@type PZMTargetCriteria
    local criteria = {
        version = CRITERIA_VERSION,
        minDistance = minDistance,
        maxDistance = maxDistance,
        minDistanceSquared = minDistance * minDistance,
        maxDistanceSquared = maxDistance * maxDistance,
        requireSameLevel = options.requireSameLevel ~= false,
        requireLineOfSight = options.requireLineOfSight == true,
    }

    return criteria, nil
end

---@param criteria PZMTargetCriteria|nil
---@return boolean
local function PZM_isValidCriteria(criteria)
    return type(criteria) == "table"
        and criteria.version == CRITERIA_VERSION
        and PZM_isFiniteNumber(criteria.minDistanceSquared)
        and PZM_isFiniteNumber(criteria.maxDistanceSquared)
        and criteria.minDistanceSquared >= 0
        and criteria.maxDistanceSquared >= criteria.minDistanceSquared
        and type(criteria.requireSameLevel) == "boolean"
        and type(criteria.requireLineOfSight) == "boolean"
end

---@param target unknown
---@return boolean
---@return PZMTargetCheckResult
local function PZM_validatePlayerTarget(target)
    if target == nil then
        return false, Targeting.Result.NO_TARGET
    end

    if not instanceof(target, "IsoPlayer") then
        return false, Targeting.Result.NON_PLAYER_TARGET
    end

    if target:isDead() then
        return false, Targeting.Result.TARGET_DEAD
    end

    if target:getCurrentSquare() == nil then
        return false, Targeting.Result.TARGET_MISSING_SQUARE
    end

    return true, Targeting.Result.READY
end

---Returns only the player currently selected by vanilla zombie AI.
---It never scans the player list, compares candidates, or changes the target.
---@param zombie IsoZombie|nil
---@return IsoPlayer|nil
---@return PZMTargetCheckResult
function Targeting.getVanillaPlayerTarget(zombie)
    if zombie == nil then
        return nil, Targeting.Result.INVALID_SOURCE
    end

    local target = zombie:getTarget()
    local valid, result = PZM_validatePlayerTarget(target)

    if not valid then
        return nil, result
    end

    return target, Targeting.Result.READY
end

---@param source IsoMovingObject|nil
---@param target IsoMovingObject|nil
---@return number|nil
function Targeting.getDistanceSquared2D(source, target)
    if source == nil or target == nil then
        return nil
    end

    local deltaX = target:getX() - source:getX()
    local deltaY = target:getY() - source:getY()
    local distanceSquared = deltaX * deltaX + deltaY * deltaY

    if not PZM_isFiniteNumber(distanceSquared) then
        return nil
    end

    return distanceSquared
end

---Uses B42.20 IsoGameCharacter.CanSee(), which performs a geometric
---LosUtil.lineClear() test. This does not ask a client for visibility data.
---@param source IsoGameCharacter|nil
---@param target IsoMovingObject|nil
---@return boolean
function Targeting.hasLineOfSight(source, target)
    if source == nil
        or target == nil
        or source:getCurrentSquare() == nil
        or target:getCurrentSquare() == nil then
        return false
    end

    return source:CanSee(target) == true
end

---Evaluates one already-known player without selecting or replacing it.
---Cheap checks deliberately run before the LOS test.
---@param source IsoGameCharacter|nil
---@param target unknown
---@param criteria PZMTargetCriteria|nil
---@return IsoPlayer|nil
---@return PZMTargetCheckResult
---@return number|nil distanceSquared
function Targeting.evaluatePlayerTarget(source, target, criteria)
    if not PZM_isValidCriteria(criteria) then
        return nil, Targeting.Result.INVALID_CRITERIA, nil
    end

    if source == nil then
        return nil, Targeting.Result.INVALID_SOURCE, nil
    end

    local sourceSquare = source:getCurrentSquare()

    if sourceSquare == nil then
        return nil, Targeting.Result.SOURCE_MISSING_SQUARE, nil
    end

    local valid, result = PZM_validatePlayerTarget(target)

    if not valid then
        return nil, result, nil
    end

    local targetSquare = target:getCurrentSquare()

    if criteria.requireSameLevel
        and sourceSquare:getZ() ~= targetSquare:getZ() then
        return nil, Targeting.Result.DIFFERENT_LEVEL, nil
    end

    local distanceSquared = Targeting.getDistanceSquared2D(source, target)

    if distanceSquared == nil then
        return nil, Targeting.Result.INVALID_POSITION, nil
    end

    if distanceSquared < criteria.minDistanceSquared then
        return nil, Targeting.Result.TOO_CLOSE, distanceSquared
    end

    if distanceSquared > criteria.maxDistanceSquared then
        return nil, Targeting.Result.TOO_FAR, distanceSquared
    end

    if criteria.requireLineOfSight
        and not Targeting.hasLineOfSight(source, target) then
        return nil, Targeting.Result.NO_LINE_OF_SIGHT, distanceSquared
    end

    return target, Targeting.Result.READY, distanceSquared
end

---Evaluates the current vanilla-selected player against reusable criteria.
---This is the intended idle-controller entry point for action triggering.
---@param zombie IsoZombie|nil
---@param criteria PZMTargetCriteria|nil
---@return IsoPlayer|nil
---@return PZMTargetCheckResult
---@return number|nil distanceSquared
function Targeting.evaluateVanillaPlayerTarget(zombie, criteria)
    if zombie == nil then
        return nil, Targeting.Result.INVALID_SOURCE, nil
    end

    return Targeting.evaluatePlayerTarget(
        zombie,
        zombie:getTarget(),
        criteria
    )
end
