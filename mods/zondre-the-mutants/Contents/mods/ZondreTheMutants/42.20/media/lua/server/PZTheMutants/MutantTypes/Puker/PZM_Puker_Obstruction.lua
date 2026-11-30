--[[
    PZM_Puker_Obstruction.lua
    Author: SiaCatty

    Server-side obstruction filtering for the Puker release footprint.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.PukerObstruction = PZTheMutants.PukerObstruction or {}

local PukerObstruction = PZTheMutants.PukerObstruction


---@param fromSquare IsoGridSquare
---@param toSquare IsoGridSquare
---@return boolean
local function PZM_canPukeCrossEdge(fromSquare, toSquare)
    if not fromSquare:isBlockedTo(toSquare) then
        return true
    end

    if fromSquare:isHoppableTo(toSquare) then
        return true
    end

    return fromSquare:getTransparentWallTo(toSquare) ~= nil
end


---@param cell IsoCell
---@param sourceSquare IsoGridSquare
---@param targetSquare IsoGridSquare
---@return boolean
local function PZM_isPathClear(
    cell,
    sourceSquare,
    targetSquare
)
    if sourceSquare == targetSquare then
        return true
    end

    local z = sourceSquare:getZ()

    if targetSquare:getZ() ~= z then
        return false
    end

    local x = sourceSquare:getX()
    local y = sourceSquare:getY()

    local targetX = targetSquare:getX()
    local targetY = targetSquare:getY()

    local deltaX = targetX - x
    local deltaY = targetY - y

    local absDeltaX = math.abs(deltaX)
    local absDeltaY = math.abs(deltaY)

    local stepX = 0
    local stepY = 0

    if deltaX > 0 then
        stepX = 1
    elseif deltaX < 0 then
        stepX = -1
    end

    if deltaY > 0 then
        stepY = 1
    elseif deltaY < 0 then
        stepY = -1
    end

    -- Equivalent to PolygonalMap2.supercover() when tracing from one grid-square center to another.
    local error =
        (absDeltaY - absDeltaX) * 0.5

    local stepCount =
        absDeltaX + absDeltaY

    local currentSquare = sourceSquare

    for _ = 1, stepCount do
        if error > 0 then
            y = y + stepY
            error = error - absDeltaX
        else
            x = x + stepX
            error = error + absDeltaY
        end

        local nextSquare =
            cell:getGridSquare(x, y, z)

        if nextSquare == nil then
            return false
        end

        if not PZM_canPukeCrossEdge(
            currentSquare,
            nextSquare
        ) then
            return false
        end

        currentSquare = nextSquare
    end

    return true
end


---@param zombie IsoZombie
---@param coneCells table<IsoGridSquare, any>
---@return table<IsoGridSquare, any> affectedCells
---@return integer affectedCount
function PukerObstruction.filterConeCells(
    zombie,
    coneCells
)
    local affectedCells = {}

    if zombie == nil
        or type(coneCells) ~= "table" then
        return affectedCells, 0
    end

    local sourceSquare =
        zombie:getCurrentSquare()

    local cell =
        zombie:getCell()

    if sourceSquare == nil
        or cell == nil then
        return affectedCells, 0
    end

    local affectedCount = 0

    for targetSquare, coneData in pairs(coneCells) do
        if targetSquare ~= nil
            and PZM_isPathClear(
                cell,
                sourceSquare,
                targetSquare
            ) then

            -- Preserve Geometry metadata such as coverage/isEdge.
            affectedCells[targetSquare] = coneData
            affectedCount = affectedCount + 1
        end
    end

    return affectedCells, affectedCount
end