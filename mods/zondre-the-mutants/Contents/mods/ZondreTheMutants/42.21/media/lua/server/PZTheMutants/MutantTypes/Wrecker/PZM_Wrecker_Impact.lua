--[[
    PZM_Wrecker_Impact.lua
    Author: SiaCatty

    Resolves Wrecker charge impacts and world destruction on the server.
]]

require "PZTheMutants/PZM_Logger"

PZTheMutants.WreckerImpact = PZTheMutants.WreckerImpact or {}

local WreckerImpact = PZTheMutants.WreckerImpact
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "WreckerImpact"
local FORCE_THUMP_COUNT = 30000
local MAX_DESTROY_PASSES = 32

local DIRECTION = {
    N = {
        dx = 0, dy = -1, iso = IsoDirections.N, north = true,
        edgeFacing = GridSquareEdgeFacingDirection.NORTH_SOUTH,
    },
    S = {
        dx = 0, dy = 1, iso = IsoDirections.S, north = true,
        edgeFacing = GridSquareEdgeFacingDirection.NORTH_SOUTH,
    },
    E = {
        dx = 1, dy = 0, iso = IsoDirections.E, north = false,
        edgeFacing = GridSquareEdgeFacingDirection.EAST_WEST,
    },
    W = {
        dx = -1, dy = 0, iso = IsoDirections.W, north = false,
        edgeFacing = GridSquareEdgeFacingDirection.EAST_WEST,
    },
}

WreckerImpact.Config = {
    FORCE_THUMP_COUNT = FORCE_THUMP_COUNT,
    MAX_DESTROY_PASSES = MAX_DESTROY_PASSES,
}

---@class PZMWreckerImpactFace
---@field impactSquare IsoGridSquare
---@field oppositeSquare IsoGridSquare|nil
---@field boundarySquare IsoGridSquare|nil
---@field direction table|nil

---@param runtime PZMMutantRuntime
---@param claim PZMHitClaim
---@return PZMWreckerImpactFace|nil
---@return string|nil
function WreckerImpact.resolveClaimFace(runtime, claim)
    if isClient() then
        return nil, "client-is-not-authoritative"
    end

    local zombie = runtime and runtime.zombie or nil
    local zombieSquare = zombie and zombie:getCurrentSquare() or nil

    if zombieSquare == nil then
        return nil, "wrecker-square-unavailable"
    end

    if claim.hitZ ~= zombieSquare:getZ() then
        return nil, "impact-square-too-far-from-wrecker"
    end

    local cell = zombie:getCell()
    local impactSquare = cell and cell:getGridSquare(
        claim.hitX,
        claim.hitY,
        claim.hitZ
    ) or nil

    if impactSquare == nil then
        return nil, "impact-square-unloaded"
    end

    local direction = DIRECTION[claim.impactDir]

    -- Vehicle collisions may have no cardinal world face.
    -- They still cause Crash Recovery, but intentionally do not select a world object.
    if direction == nil then
        return {
            impactSquare = impactSquare,
            oppositeSquare = nil,
            boundarySquare = nil,
            direction = nil,
        }, nil
    end

    local oppositeSquare = cell:getGridSquare(
        claim.hitX + direction.dx,
        claim.hitY + direction.dy,
        claim.hitZ
    )

    if oppositeSquare == nil then
        return nil, "opposite-square-unloaded"
    end

    -- PZ stores north/west faces on the origin tile and south/east faces on the adjacent tile.
    local boundarySquare = impactSquare

    if claim.impactDir == "S" or claim.impactDir == "E" then
        boundarySquare = oppositeSquare
    end

    return {
        impactSquare = impactSquare,
        oppositeSquare = oppositeSquare,
        boundarySquare = boundarySquare,
        direction = direction,
    }, nil
end

---@param candidates table
---@param seen table
---@param object IsoObject|nil
local function PZM_addCandidate(candidates, seen, object)
    if object == nil or seen[object] then
        return
    end

    seen[object] = true
    candidates[#candidates + 1] = object
end

---@param object IsoObject
---@param north boolean
---@return boolean
local function PZM_isObjectOnFace(object, north)
    local properties = object:getProperties()

    if properties == nil then
        return false
    end

    if north then
        return properties:has(IsoFlagType.collideN)
            or properties:has(IsoFlagType.HoppableN)
            or properties:has(IsoFlagType.TallHoppableN)
    end

    return properties:has(IsoFlagType.collideW)
        or properties:has(IsoFlagType.HoppableW)
        or properties:has(IsoFlagType.TallHoppableW)
end

---@param object IsoObject
---@return boolean
local function PZM_isSolidTileObject(object)
    local properties = object:getProperties()

    if properties == nil then
        return false
    end

    return properties:has(IsoFlagType.solid)
        or properties:has(IsoFlagType.solidtrans)
        or object:isMovedThumpable()
        or instanceof(object, "IsoCompost")
end

---@param face PZMWreckerImpactFace
---@return table
local function PZM_collectCandidates(face)
    local candidates = {}
    local seen = {}
    local impactSquare = face.impactSquare
    local oppositeSquare = face.oppositeSquare
    local boundarySquare = face.boundarySquare
    local north = face.direction.north

    -- Mirror the vanilla face-aware helpers. Preserve vanilla barricade priority through getThumpableFor(zombie).
    PZM_addCandidate(
        candidates,
        seen,
        impactSquare:getDoorTo(oppositeSquare)
    )
    PZM_addCandidate(
        candidates,
        seen,
        impactSquare:getWindowTo(oppositeSquare)
    )
    PZM_addCandidate(
        candidates,
        seen,
        impactSquare:getWindowThumpableTo(oppositeSquare)
    )
    PZM_addCandidate(
        candidates,
        seen,
        impactSquare:getHoppableThumpableTo(oppositeSquare)
    )
    PZM_addCandidate(
        candidates,
        seen,
        impactSquare:getHoppableTo(oppositeSquare)
    )
    PZM_addCandidate(
        candidates,
        seen,
        boundarySquare:getThumpable(north)
    )
    PZM_addCandidate(
        candidates,
        seen,
        boundarySquare:getThumpableWall(north)
    )
    PZM_addCandidate(
        candidates,
        seen,
        boundarySquare:getHoppableWall(north)
    )

    -- Static IsoObject bendable fences are not necessarily IsoThumpable. Include every object attached to the claimed face before filtering.
    local boundaryObjects = boundarySquare:getObjects()

    for index = 0, boundaryObjects:size() - 1 do
        local object = boundaryObjects:get(index)

        if PZM_isObjectOnFace(object, north) then
            PZM_addCandidate(candidates, seen, object)
        end
    end

    -- Solid/moved thumpables occupy the destination tile instead of a face.
    local oppositeObjects = oppositeSquare:getObjects()

    for index = 0, oppositeObjects:size() - 1 do
        local object = oppositeObjects:get(index)

        if PZM_isSolidTileObject(object) then
            PZM_addCandidate(candidates, seen, object)
        end
    end

    return candidates
end

---@param face PZMWreckerImpactFace
---@param zombie IsoZombie
---@return IsoObject|nil
local function PZM_resolveTopThumpable(face, zombie)
    local candidates = PZM_collectCandidates(face)
    local bentFences = BentFences.getInstance()

    for index = 1, #candidates do
        local candidate = candidates[index]

        if candidate:getObjectIndex() ~= -1 then
            -- Bendable fences have an IsoObject Thump path gated by nearby zombie count.
            -- Keep them as the target for the vehicle-style bend/smash exception below.
            if bentFences:isBentObject(candidate)
                or bentFences:isUnbentObject(
                    candidate,
                    face.direction.edgeFacing
                ) then
                return candidate
            end

            local target = candidate:getThumpableFor(zombie)

            if target ~= nil then
                return target
            end
        end
    end

    return nil
end

---@param target IsoObject
---@param zombie IsoZombie
---@param direction table
---@return string
local function PZM_destroyOneTarget(target, zombie, direction)
    local bentFences = BentFences.getInstance()

    -- A partially bent object satisfies both predicates, so test it first.
    if bentFences:isBentObject(target) then
        bentFences:smashFence(target, direction.iso)
        return "smash-fence"
    end

    if bentFences:isUnbentObject(target, direction.edgeFacing) then
        bentFences:bendFence(target, direction.iso)
        return "bend-fence"
    end

    if instanceof(target, "IsoDoor") then
        target:setHealth(0)
        target:Thump(zombie, 1)
        return "door"
    end

    -- All remaining targets stay on their own vanilla Thump implementation.
    -- 30000 is intentionally huge but remains below signed-short overflow.
    target:Thump(zombie, FORCE_THUMP_COUNT)
    return "thump"
end

---@param runtime PZMMutantRuntime
---@param face PZMWreckerImpactFace
---@return boolean
---@return string|nil
---@return integer
function WreckerImpact.destroyClaimedFace(runtime, face)
    if face.direction == nil then
        return true, nil, 0
    end

    local zombie = runtime.zombie
    local bentFences = BentFences.getInstance()
    local destroyedCount = 0

    for pass = 1, MAX_DESTROY_PASSES do
        local target = PZM_resolveTopThumpable(face, zombie)

        if target == nil then
            return true, nil, destroyedCount
        end

        local succeeded, mutationKind = pcall(
            PZM_destroyOneTarget,
            target,
            zombie,
            face.direction
        )

        if not succeeded then
            return false,
                "target-destruction-error:" .. tostring(mutationKind),
                destroyedCount
        end

        -- Bendable fences are intentionally single-step per collision claim.
        -- An unbent fence bends and stops here; an already-bent fence smashes and also stops here.
        -- Never continue into another destruction pass for the same Wrecker impact.
        if mutationKind == "bend-fence" then
            if target:getObjectIndex() ~= -1
                and not bentFences:isBentObject(target) then
                return false, "bend-fence-made-no-progress", destroyedCount
            end

            destroyedCount = destroyedCount + 1
            return true, nil, destroyedCount
        end

        if mutationKind == "smash-fence" then
            destroyedCount = destroyedCount + 1
            return true, nil, destroyedCount
        end

        local nextTarget = PZM_resolveTopThumpable(face, zombie)

        if mutationKind == "door"
            and target:getObjectIndex() ~= -1
            and not target:isDestroyed() then
            return false, "door-did-not-destroy", destroyedCount
        end

        -- Doors and ordinary Thump targets may continue peeling stacked layers, but resolving the exact same object means no progress.
        if nextTarget == target then
            return false, "target-made-no-progress", destroyedCount
        end

        destroyedCount = destroyedCount + 1
    end

    Logger.warn(
        LOG_SOURCE,
        "Stopped Wrecker face destruction at safety limit: runtimeId=%s passes=%s",
        tostring(runtime.runtimeId),
        tostring(MAX_DESTROY_PASSES)
    )

    return false, "destroy-pass-limit-reached", destroyedCount
end

return WreckerImpact
