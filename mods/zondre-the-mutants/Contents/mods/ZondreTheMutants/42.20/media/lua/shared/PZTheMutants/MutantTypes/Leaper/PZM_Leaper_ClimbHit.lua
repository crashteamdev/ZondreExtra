--[[
    PZM_Leaper_ClimbHit.lua
    Author: SiaCatty

    Keeps Leaper fence/window hits on the normal standing hit-reaction path.
]]

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Identity"

PZTheMutants.LeaperClimbHit = PZTheMutants.LeaperClimbHit or {}

local LeaperClimbHit = PZTheMutants.LeaperClimbHit
local Identity = PZTheMutants.Identity

local pendingFinish = LeaperClimbHit.pendingFinish or {}
local finishTickRegistered = false
local PZM_onTick

LeaperClimbHit.pendingFinish = pendingFinish
LeaperClimbHit.started = LeaperClimbHit.started or false

local CLIMB_FENCE = "fence"
local CLIMB_WINDOW = "window"

PZM_onTick = function()
    for zombie, climbKind in pairs(pendingFinish) do
        pendingFinish[zombie] = nil

        if zombie ~= nil and not zombie:isDead() then
            if climbKind == CLIMB_FENCE
                and zombie:isCurrentState(ClimbOverFenceState.instance()) then
                zombie:setVariable("ClimbFenceStarted", false)
                zombie:setVariable("ClimbFenceFinished", true)
            elseif climbKind == CLIMB_WINDOW
                and zombie:isCurrentState(ClimbThroughWindowState.instance()) then
                zombie:setVariable("ClimbWindowStarted", false)
                zombie:setVariable("ClimbWindowFinished", true)
            end
        end
    end

    Events.OnTick.Remove(PZM_onTick)
    finishTickRegistered = false
end


---@param dir IsoDirections
---@return integer|nil
---@return integer|nil
local function PZM_getDirectionDelta(dir)
    if dir == IsoDirections.N then
        return 0, -1
    elseif dir == IsoDirections.S then
        return 0, 1
    elseif dir == IsoDirections.W then
        return -1, 0
    elseif dir == IsoDirections.E then
        return 1, 0
    end

    return nil, nil
end

---@param zombie IsoZombie
---@param climbKind string
---@return integer|nil
---@return integer|nil
local function PZM_getEndFromStateParams(zombie, climbKind)
    if climbKind ~= CLIMB_FENCE then
        return nil, nil
    end

    local succeeded, endX, endY = pcall(function()
        return zombie:get(ClimbOverFenceState.END_X),
            zombie:get(ClimbOverFenceState.END_Y)
    end)

    if succeeded
        and type(endX) == "number"
        and type(endY) == "number" then
        return endX, endY
    end

    return nil, nil
end

---@param zombie IsoZombie
---@param climbKind string
---@return integer|nil
---@return integer|nil
local function PZM_findEndFromPortalGeometry(zombie, climbKind)
    local square = zombie:getCurrentSquare()

    if square == nil then
        return nil, nil
    end

    local dir = zombie:getDir()
    local dx, dy = PZM_getDirectionDelta(dir)

    if dx == nil then
        return nil, nil
    end

    local cell = getCell()

    if cell == nil then
        return nil, nil
    end

    local currentX = square:getX()
    local currentY = square:getY()
    local z = square:getZ()
    local bestEndX = nil
    local bestEndY = nil
    local bestDistance = math.huge

    -- Window obstacle climbs can place the zombie two squares beyond the
    -- portal, so inspect the current square and up to two squares behind it.
    local maxBacktrack = climbKind == CLIMB_WINDOW and 2 or 1

    for backtrack = 0, maxBacktrack do
        local startX = currentX - dx * backtrack
        local startY = currentY - dy * backtrack
        local endX = startX + dx
        local endY = startY + dy
        local startSquare = cell:getGridSquare(startX, startY, z)
        local endSquare = cell:getGridSquare(endX, endY, z)

        if startSquare ~= nil and endSquare ~= nil then
            local portal = nil

            if climbKind == CLIMB_FENCE then
                portal = startSquare:getHoppableTo(endSquare)
            else
                portal = startSquare:getWindowTo(endSquare)
                    or startSquare:getWindowThumpableTo(endSquare)
                    or startSquare:getHoppableTo(endSquare)
            end

            if portal ~= nil then
                local boundaryX = startX + (dx > 0 and 1 or 0)
                local boundaryY = startY + (dy > 0 and 1 or 0)
                local distance

                if dx ~= 0 then
                    distance = math.abs(zombie:getX() - boundaryX)
                else
                    distance = math.abs(zombie:getY() - boundaryY)
                end

                if distance < bestDistance then
                    bestDistance = distance
                    bestEndX = endX
                    bestEndY = endY
                end
            end
        end
    end

    if bestEndX == nil then
        return nil, nil
    end

    if climbKind == CLIMB_WINDOW
        and (zombie:isVariable("ClimbWindowOutcome", "obstacle")
            or zombie:isVariable("ClimbWindowOutcome", "obstacleEnd")) then
        bestEndX = bestEndX + dx
        bestEndY = bestEndY + dy
    end

    return bestEndX, bestEndY
end

---@param zombie IsoZombie
---@param climbKind string
---@return boolean
local function PZM_snapToFarSide(zombie, climbKind)
    local endX, endY = PZM_getEndFromStateParams(zombie, climbKind)

    if endX == nil then
        endX, endY = PZM_findEndFromPortalGeometry(zombie, climbKind)
    end

    if endX == nil then
        return false
    end

    local dir = zombie:getDir()

    if dir == IsoDirections.W then
        zombie:setX(endX + 0.9)
        zombie:setLastX(zombie:getX())
    elseif dir == IsoDirections.E then
        zombie:setX(endX + 0.1)
        zombie:setLastX(zombie:getX())
    elseif dir == IsoDirections.N then
        zombie:setY(endY + 0.9)
        zombie:setLastY(zombie:getY())
    elseif dir == IsoDirections.S then
        zombie:setY(endY + 0.1)
        zombie:setLastY(zombie:getY())
    else
        return false
    end

    return true
end

---@param zombie IsoZombie
---@return string|nil
local function PZM_getActiveClimbKind(zombie)
    if zombie:isOnFloor() then
        return nil
    end

    if zombie:isCurrentState(ClimbOverFenceState.instance())
        and zombie:getVariableBoolean("ClimbFenceStarted")
        and not zombie:isVariable("ClimbFenceOutcome", "fall")
        and not zombie:getVariableBoolean("ClimbFenceFlopped") then
        return CLIMB_FENCE
    end

    if zombie:isCurrentState(ClimbThroughWindowState.instance())
        and zombie:getVariableBoolean("ClimbWindowStarted")
        and not zombie:isVariable("ClimbWindowOutcome", "fall")
        and not zombie:getVariableBoolean("ClimbWindowFlopped") then
        return CLIMB_WINDOW
    end

    return nil
end

---@param wielder IsoGameCharacter
---@param target IsoGameCharacter
local function PZM_onWeaponHitCharacter(wielder, target)
    if target == nil
        or not instanceof(target, "IsoZombie")
        or not Identity.matchesMutantType(
            target,
            PZTheMutants.MutantTypes.LEAPER
        ) then
        return
    end

    local climbKind = PZM_getActiveClimbKind(target)

    if climbKind == nil or not PZM_snapToFarSide(target, climbKind) then
        return
    end

    -- checkClimbOverFenceHit()/checkClimbThroughWindowHit() run later in the same Hit() call.
    -- Clearing Started prevents the vanilla FenceWindow override while leaving CombatManager's normal standing hit reaction intact.
    if climbKind == CLIMB_FENCE then
        target:setVariable("ClimbFenceStarted", false)
    else
        target:setVariable("ClimbWindowStarted", false)
    end

    pendingFinish[target] = climbKind
    if not finishTickRegistered then
        Events.OnTick.Add(PZM_onTick)
        finishTickRegistered = true
    end
end

---@return boolean
---@return string|nil
function LeaperClimbHit.start()
    if LeaperClimbHit.started then
        return true, nil
    end

    local succeeded, errorMessage = pcall(function()
        Events.OnWeaponHitCharacter.Add(PZM_onWeaponHitCharacter)
    end)

    if not succeeded then
        return false,
            "failed to register Leaper climb-hit handlers: "
                .. tostring(errorMessage)
    end

    LeaperClimbHit.started = true

    return true, nil
end
