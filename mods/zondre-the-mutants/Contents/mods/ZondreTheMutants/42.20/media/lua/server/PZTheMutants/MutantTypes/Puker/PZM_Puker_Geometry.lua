--[[
    PZM_Puker_Geometry.lua
    Author: SiaCatty

    Server-side geometric rasterization for the Puker release footprint.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.PukerGeometry = PZTheMutants.PukerGeometry or {}

local PukerGeometry = PZTheMutants.PukerGeometry

local EPSILON = 0.000001
local RASTER_OVERLAP_THRESHOLD = 0.5
local EDGE_COVERAGE_THRESHOLD = 0.85

---@param value unknown
---@return boolean
local function PZM_isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

---@param value number
---@return integer
local function PZM_roundNearest(value)
    if value >= 0 then
        return math.floor(value + 0.5)
    end

    return math.ceil(value - 0.5)
end

---@class PZMPukerGeometryPoint
---@field [1] number
---@field [2] number

---@class PZMPukerConeCell
---@field coverage number
---@field isEdge boolean

---@param slice integer
---@param range integer
---@return integer
local function PZM_getHalfWidthForSlice(slice, range)
    local progress = slice / range

    -- Canonical stepped profile.
    -- At range 8 this produces: 1, 1, 3, 3, 3, 3, 5, 5
    if progress <= 0.25 then
        return 0
    elseif progress <= 0.75 then
        return 1
    end

    return 2
end

---@param polygon PZMPukerGeometryPoint[]
---@return number
local function PZM_getPolygonArea(polygon)
    local count = #polygon

    if count < 3 then
        return 0
    end

    local sum = 0

    for i = 1, count do
        local current = polygon[i]
        local nextPoint = polygon[(i % count) + 1]

        sum = sum
            + current[1] * nextPoint[2]
            - nextPoint[1] * current[2]
    end

    return math.abs(sum) * 0.5
end

---@param polygon PZMPukerGeometryPoint[]
---@param axis integer 1 for X, 2 for Y
---@param boundary number
---@param keepGreater boolean
---@return PZMPukerGeometryPoint[]
local function PZM_clipPolygon(
    polygon,
    axis,
    boundary,
    keepGreater
)
    local result = {}
    local count = #polygon

    if count == 0 then
        return result
    end

    ---@param point PZMPukerGeometryPoint
    ---@return boolean
    local function isInside(point)
        if keepGreater then
            return point[axis] >= boundary - EPSILON
        end

        return point[axis] <= boundary + EPSILON
    end

    ---@param from PZMPukerGeometryPoint
    ---@param to PZMPukerGeometryPoint
    ---@return PZMPukerGeometryPoint
    local function intersect(from, to)
        local axisDelta = to[axis] - from[axis]

        if math.abs(axisDelta) < EPSILON then
            return { from[1], from[2] }
        end

        local t = (boundary - from[axis]) / axisDelta

        return {
            from[1] + (to[1] - from[1]) * t,
            from[2] + (to[2] - from[2]) * t,
        }
    end

    local previous = polygon[count]
    local previousInside = isInside(previous)

    for i = 1, count do
        local current = polygon[i]
        local currentInside = isInside(current)

        if currentInside then
            if not previousInside then
                result[#result + 1] = intersect(previous, current)
            end

            result[#result + 1] = current
        elseif previousInside then
            result[#result + 1] = intersect(previous, current)
        end

        previous = current
        previousInside = currentInside
    end

    return result
end

---@param polygon PZMPukerGeometryPoint[]
---@param cellX integer
---@param cellY integer
---@return number
local function PZM_getOverlapArea(polygon, cellX, cellY)
    -- A world cell occupies [x, x + 1] x [y, y + 1].
    local clipped = polygon

    clipped = PZM_clipPolygon(clipped, 1, cellX, true)
    clipped = PZM_clipPolygon(clipped, 1, cellX + 1, false)
    clipped = PZM_clipPolygon(clipped, 2, cellY, true)
    clipped = PZM_clipPolygon(clipped, 2, cellY + 1, false)

    return PZM_getPolygonArea(clipped)
end


---@param cellX integer
---@param cellY integer
---@param originX number
---@param originY number
---@param forwardX number
---@param forwardY number
---@param sideX number
---@param sideY number
---@param rangeCells integer
---@param coverage number
---@return boolean
local function PZM_isEdgeCell(
    cellX,
    cellY,
    originX,
    originY,
    forwardX,
    forwardY,
    sideX,
    sideY,
    rangeCells,
    coverage
)
    if coverage + EPSILON < EDGE_COVERAGE_THRESHOLD then
        return true
    end

    local centerX = cellX + 0.5
    local centerY = cellY + 0.5

    local offsetX = centerX - originX
    local offsetY = centerY - originY

    local forwardDistance =
        offsetX * forwardX
        + offsetY * forwardY

    local sideDistance =
        offsetX * sideX
        + offsetY * sideY

    local slice =
        PZM_roundNearest(forwardDistance)

    slice = math.max(
        1,
        math.min(rangeCells, slice)
    )

    local halfWidth =
        PZM_getHalfWidthForSlice(
            slice,
            rangeCells
        )

    if halfWidth <= 0 then
        return false
    end

    local lane =
        PZM_roundNearest(sideDistance)

    return math.abs(lane) >= halfWidth
end

---@param zombie IsoZombie
---@param directionX number Unit direction is preferred; normalized internally.
---@param directionY number Unit direction is preferred; normalized internally.
---@param range number Center-line range in cells.
---@return table<IsoGridSquare, PZMPukerConeCell> coneCells
---@return integer cellCount
function PukerGeometry.buildConeCells(
    zombie,
    directionX,
    directionY,
    range
)
    local coneCells = {}

    if zombie == nil
        or not PZM_isFiniteNumber(directionX)
        or not PZM_isFiniteNumber(directionY)
        or not PZM_isFiniteNumber(range)
        or range <= 0 then
        return coneCells, 0
    end

    local sourceSquare = zombie:getCurrentSquare()

    if sourceSquare == nil then
        return coneCells, 0
    end

    local directionLengthSquared =
        directionX * directionX
        + directionY * directionY

    if directionLengthSquared <= EPSILON then
        return coneCells, 0
    end

    local inverseDirectionLength =
        1 / math.sqrt(directionLengthSquared)

    local forwardX = directionX * inverseDirectionLength
    local forwardY = directionY * inverseDirectionLength

    -- Perpendicular unit vector. Positive lane values are on this side.
    local sideX = -forwardY
    local sideY = forwardX

    -- Anchor the rasterized footprint on the center of the source cell.
    -- This guarantees clean symmetry for cardinal/grid-symmetry directions.
    local originX = sourceSquare:getX() + 0.5
    local originY = sourceSquare:getY() + 0.5
    local z = sourceSquare:getZ()

    local rangeCells = math.max(1, math.floor(range + 0.5))

    ---@type table<integer, table<integer, number>>
    local overlapByX = {}

    for slice = 1, rangeCells do
        local halfWidth =
            PZM_getHalfWidthForSlice(slice, rangeCells)

        for lane = -halfWidth, halfWidth do
            -- Canonical local 1x1 cell centered on (slice, lane).
            local localMinX = slice - 0.5
            local localMaxX = slice + 0.5
            local localMinY = lane - 0.5
            local localMaxY = lane + 0.5

            local localCorners = {
                { localMinX, localMinY },
                { localMaxX, localMinY },
                { localMaxX, localMaxY },
                { localMinX, localMaxY },
            }

            ---@type PZMPukerGeometryPoint[]
            local rotated = {}

            local minWorldX = math.huge
            local maxWorldX = -math.huge
            local minWorldY = math.huge
            local maxWorldY = -math.huge

            for i = 1, 4 do
                local localX = localCorners[i][1]
                local localY = localCorners[i][2]

                local worldX =
                    originX
                    + forwardX * localX
                    + sideX * localY

                local worldY =
                    originY
                    + forwardY * localX
                    + sideY * localY

                rotated[i] = { worldX, worldY }

                minWorldX = math.min(minWorldX, worldX)
                maxWorldX = math.max(maxWorldX, worldX)
                minWorldY = math.min(minWorldY, worldY)
                maxWorldY = math.max(maxWorldY, worldY)
            end

            local minCellX = math.floor(minWorldX)
            local maxCellX = math.floor(maxWorldX)
            local minCellY = math.floor(minWorldY)
            local maxCellY = math.floor(maxWorldY)

            for cellX = minCellX, maxCellX do
                for cellY = minCellY, maxCellY do
                    local overlap =
                        PZM_getOverlapArea(rotated, cellX, cellY)

                    if overlap > EPSILON then
                        local column = overlapByX[cellX]

                        if column == nil then
                            column = {}
                            overlapByX[cellX] = column
                        end

                        local total =
                            (column[cellY] or 0) + overlap

                        column[cellY] = math.min(total, 1)
                    end
                end
            end
        end
    end

    local cell = zombie:getCell()

    if cell == nil then
        return coneCells, 0
    end

    local cellCount = 0

    for cellX, column in pairs(overlapByX) do
        for cellY, overlap in pairs(column) do
            if overlap + EPSILON >= RASTER_OVERLAP_THRESHOLD then
                local square = cell:getGridSquare(cellX, cellY, z)

                if square ~= nil and not square:hasWater() then
                    coneCells[square] = {
                        coverage = overlap,
                        isEdge = PZM_isEdgeCell(
                            cellX,
                            cellY,
                            originX,
                            originY,
                            forwardX,
                            forwardY,
                            sideX,
                            sideY,
                            rangeCells,
                            overlap
                        ),
                    }

                    cellCount = cellCount + 1
                end
            end
        end
    end

    return coneCells, cellCount
end
