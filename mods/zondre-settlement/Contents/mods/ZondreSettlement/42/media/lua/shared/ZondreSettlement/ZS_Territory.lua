-- Pure territory geometry. A territory is a list of axis-aligned rectangles
-- {x1, y1, x2, y2} (inclusive tile bounds); floors are not distinguished.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local T = {}
ZS.Territory = T

function T.normalize(rect)
    if type(rect) ~= "table" then return nil end
    local x1, y1 = tonumber(rect.x1), tonumber(rect.y1)
    local x2, y2 = tonumber(rect.x2), tonumber(rect.y2)
    if x1 == nil or y1 == nil or x2 == nil or y2 == nil then return nil end
    x1, y1, x2, y2 = math.floor(x1), math.floor(y1), math.floor(x2), math.floor(y2)
    if x2 < x1 then x1, x2 = x2, x1 end
    if y2 < y1 then y1, y2 = y2, y1 end
    return { x1 = x1, y1 = y1, x2 = x2, y2 = y2 }
end

function T.area(rect)
    return (rect.x2 - rect.x1 + 1) * (rect.y2 - rect.y1 + 1)
end

function T.totalArea(rects)
    local total = 0
    for _, rect in ipairs(rects or {}) do total = total + T.area(rect) end
    return total
end

function T.rectContains(rect, x, y, margin)
    margin = tonumber(margin) or 0
    return x >= rect.x1 - margin and x < rect.x2 + 1 + margin
        and y >= rect.y1 - margin and y < rect.y2 + 1 + margin
end

function T.contains(rects, x, y, margin)
    x, y = tonumber(x), tonumber(y)
    if x == nil or y == nil or type(rects) ~= "table" then return false end
    for _, rect in ipairs(rects) do
        if T.rectContains(rect, x, y, margin) then return true end
    end
    return false
end

function T.overlaps(a, b, margin)
    margin = tonumber(margin) or 0
    return a.x1 - margin <= b.x2 and b.x1 - margin <= a.x2
        and a.y1 - margin <= b.y2 and b.y1 - margin <= a.y2
end

function T.anyOverlap(rects, rect, margin)
    for _, other in ipairs(rects or {}) do
        if T.overlaps(other, rect, margin) then return true end
    end
    return false
end

function T.bounds(rects)
    local result
    for _, rect in ipairs(rects or {}) do
        if result == nil then
            result = { x1 = rect.x1, y1 = rect.y1, x2 = rect.x2, y2 = rect.y2 }
        else
            result.x1 = math.min(result.x1, rect.x1)
            result.y1 = math.min(result.y1, rect.y1)
            result.x2 = math.max(result.x2, rect.x2)
            result.y2 = math.max(result.y2, rect.y2)
        end
    end
    return result
end

function T.center(rects)
    local b = T.bounds(rects)
    if b == nil then return nil end
    return { x = math.floor((b.x1 + b.x2) / 2) + 0.5, y = math.floor((b.y1 + b.y2) / 2) + 0.5, z = 0 }
end

-- Where members of a settlement (or its public view) live: hearth, depot or the middle.
function T.anchor(area)
    if area == nil then return nil end
    local spot = area.hearth or area.depot or T.center(area.rects)
    if spot == nil then return nil end
    return { x = spot.x, y = spot.y, z = spot.z or 0 }
end

-- Tiles covered by the rectangles together (an overlap counts once).
function T.unionArea(rects)
    local xs, ys, seenX, seenY = {}, {}, {}, {}
    for _, rect in ipairs(rects or {}) do
        for _, x in ipairs({ rect.x1, rect.x2 + 1 }) do
            if not seenX[x] then seenX[x] = true; xs[#xs + 1] = x end
        end
        for _, y in ipairs({ rect.y1, rect.y2 + 1 }) do
            if not seenY[y] then seenY[y] = true; ys[#ys + 1] = y end
        end
    end
    table.sort(xs)
    table.sort(ys)
    local total = 0
    for i = 1, #xs - 1 do
        for j = 1, #ys - 1 do
            local x, y = xs[i], ys[j]
            for _, rect in ipairs(rects) do
                if x >= rect.x1 and x <= rect.x2 and y >= rect.y1 and y <= rect.y2 then
                    total = total + (xs[i + 1] - x) * (ys[j + 1] - y)
                    break
                end
            end
        end
    end
    return total
end

function T.containsRect(outer, inner)
    return inner.x1 >= outer.x1 and inner.x2 <= outer.x2 and inner.y1 >= outer.y1 and inner.y2 <= outer.y2
end

-- Drops rectangles that lie wholly inside another one (a building claimed twice).
-- Returns the new list and how many were dropped.
function T.compact(rects)
    local result, dropped = {}, 0
    for i, rect in ipairs(rects or {}) do
        local inside = false
        for j, other in ipairs(rects) do
            if i ~= j and T.containsRect(other, rect) and (not T.containsRect(rect, other) or j < i) then
                inside = true
                break
            end
        end
        if inside then dropped = dropped + 1 else result[#result + 1] = rect end
    end
    return result, dropped
end

-- The rectangle a point belongs to, or the nearest one (smallest first when
-- several hold the point).
function T.nearestIndex(rects, x, y)
    local best, bestD, bestA
    for index, rect in ipairs(rects or {}) do
        local d = T.distance({ rect }, x + 0.5, y + 0.5)
        local a = T.area(rect)
        if best == nil or d < bestD or (d == bestD and a < bestA) then best, bestD, bestA = index, d, a end
    end
    return best, bestD
end

-- A rectangle stretched to a tile: outside, it grows to take the tile in; inside,
-- its nearest edge moves to the tile. Returns the new rectangle and what was done.
function T.resize(rect, x, y)
    x, y = math.floor(x), math.floor(y)
    local result = { x1 = rect.x1, y1 = rect.y1, x2 = rect.x2, y2 = rect.y2 }
    if not T.rectContains(rect, x, y, 0) then
        result.x1, result.x2 = math.min(rect.x1, x), math.max(rect.x2, x)
        result.y1, result.y2 = math.min(rect.y1, y), math.max(rect.y2, y)
        return result, "grow"
    end
    local edges = { { "x1", x - rect.x1 }, { "x2", rect.x2 - x }, { "y1", y - rect.y1 }, { "y2", rect.y2 - y } }
    local edge = edges[1]
    for _, candidate in ipairs(edges) do
        if candidate[2] < edge[2] then edge = candidate end
    end
    result[edge[1]] = (edge[1] == "x1" or edge[1] == "x2") and x or y
    return result, "shrink"
end

-- Rectangle a building claim covers: the building footprint plus a yard.
function T.buildingRect(bx, by, bw, bh, margin)
    margin = math.max(0, math.floor(tonumber(margin) or 0))
    return T.normalize({ x1 = bx - margin, y1 = by - margin, x2 = bx + bw - 1 + margin, y2 = by + bh - 1 + margin })
end

-- Waypoints walking the inside of the bounding box (patrol route).
function T.perimeterRoute(rects, inset, z)
    local b = T.bounds(rects)
    if b == nil then return {} end
    inset = tonumber(inset) or 1
    local x1, y1 = b.x1 + inset + 0.5, b.y1 + inset + 0.5
    local x2, y2 = b.x2 - inset + 0.5, b.y2 - inset + 0.5
    if x2 < x1 then x1, x2 = (x1 + x2) / 2, (x1 + x2) / 2 end
    if y2 < y1 then y1, y2 = (y1 + y2) / 2, (y1 + y2) / 2 end
    z = tonumber(z) or 0
    return {
        { x = x1, y = y1, z = z }, { x = x2, y = y1, z = z },
        { x = x2, y = y2, z = z }, { x = x1, y = y2, z = z },
    }
end

-- Distance (tiles) from a point to the nearest rectangle edge, 0 inside.
function T.distance(rects, x, y)
    local best
    for _, rect in ipairs(rects or {}) do
        local dx = math.max(rect.x1 - x, 0, x - (rect.x2 + 1))
        local dy = math.max(rect.y1 - y, 0, y - (rect.y2 + 1))
        local d = math.sqrt(dx * dx + dy * dy)
        if best == nil or d < best then best = d end
    end
    return best
end

-- The edges of a rectangle a tile grabs (within `grab` tiles): a corner gives two,
-- an edge one, anywhere else nil. Returns e.g. { x2 = true, y1 = true }.
function T.handleAt(rect, x, y, grab)
    grab = tonumber(grab) or 1
    x, y = math.floor(x), math.floor(y)
    if x < rect.x1 - grab or x > rect.x2 + grab or y < rect.y1 - grab or y > rect.y2 + grab then return nil end
    local function pick(low, high, value, lowName, highName)
        local dLow, dHigh = math.abs(value - low), math.abs(value - high)
        if math.min(dLow, dHigh) > grab then return nil end
        if dLow < dHigh then return lowName end
        if dHigh < dLow then return highName end
        return value > (low + high) / 2 and highName or lowName
    end
    local ex = pick(rect.x1, rect.x2, x, "x1", "x2")
    local ey = pick(rect.y1, rect.y2, y, "y1", "y2")
    if ex == nil and ey == nil then return nil end
    local edges = {}
    if ex ~= nil then edges[ex] = true end
    if ey ~= nil then edges[ey] = true end
    return edges
end

-- The rectangle (index) and edges a tile grabs; the smallest rectangle wins.
function T.handleIn(rects, x, y, grab)
    local bestIndex, bestEdges, bestArea
    for index, rect in ipairs(rects or {}) do
        local edges = T.handleAt(rect, x, y, grab)
        if edges ~= nil and (bestArea == nil or T.area(rect) < bestArea) then
            bestIndex, bestEdges, bestArea = index, edges, T.area(rect)
        end
    end
    return bestIndex, bestEdges
end

-- A rectangle with the grabbed edges dragged to a tile.
function T.dragEdges(rect, edges, x, y)
    x, y = math.floor(x), math.floor(y)
    local result = { x1 = rect.x1, y1 = rect.y1, x2 = rect.x2, y2 = rect.y2 }
    if edges.x1 then result.x1 = x end
    if edges.x2 then result.x2 = x end
    if edges.y1 then result.y1 = y end
    if edges.y2 then result.y2 = y end
    return T.normalize(result)
end

-- Why a rectangle cannot become part of a territory (nil = it can). The server
-- and the client's preview use the same rules.
--   opts.replace  index of the area the rectangle replaces (nil: a new area)
--   opts.maxArea, opts.maxRects  the limits
--   opts.others   lists of rectangles of other settlements (1 tile apart)
--   opts.from, opts.reach  where the player stands and how far they may claim
-- returns reasonKey or nil, vars { w, h, area, max }, the new list of rectangles
function T.claimProblem(rects, rect, opts)
    opts = opts or {}
    rect = T.normalize(rect)
    if rect == nil then return "invalid", {} end
    local candidate
    if opts.replace ~= nil then
        candidate = {}
        for index, existing in ipairs(rects or {}) do
            candidate[index] = index == opts.replace and rect or existing
        end
        if candidate[opts.replace] == nil then return "invalid", {} end
    else
        local own = T.compact(rects or {})
        candidate = {}
        for _, existing in ipairs(own) do candidate[#candidate + 1] = existing end
        candidate[#candidate + 1] = rect
        candidate = T.compact(candidate)
    end
    local vars = { w = rect.x2 - rect.x1 + 1, h = rect.y2 - rect.y1 + 1, area = T.unionArea(candidate),
        max = tonumber(opts.maxArea) or 0 }
    local from = opts.from
    if from ~= nil and from.x ~= nil and T.distance({ rect }, from.x, from.y) > (tonumber(opts.reach) or 40) then
        return "too_far", vars, candidate
    end
    if opts.replace == nil then
        for _, existing in ipairs(rects or {}) do
            if T.containsRect(existing, rect) then return "already_claimed", vars, candidate end
        end
        if opts.maxRects ~= nil and #candidate > opts.maxRects then return "too_many_areas", vars, candidate end
    end
    if opts.maxArea ~= nil and vars.area > vars.max then return "too_large", vars, candidate end
    for _, other in ipairs(opts.others or {}) do
        if T.anyOverlap(other, rect, 1) then return "overlap_settlement", vars, candidate end
    end
    return nil, vars, candidate
end

T.FARM_MAX = 400

-- Why a rectangle cannot be a farm plot of this territory (nil = it can).
function T.farmProblem(rects, rect)
    rect = T.normalize(rect)
    if rect == nil then return "invalid", {} end
    local vars = { w = rect.x2 - rect.x1 + 1, h = rect.y2 - rect.y1 + 1, area = T.area(rect), max = T.FARM_MAX }
    if not T.contains(rects, rect.x1, rect.y1, 0) or not T.contains(rects, rect.x2, rect.y2, 0) then
        return "outside", vars
    end
    if vars.area > T.FARM_MAX then return "farm_too_large", vars end
    return nil, vars
end

T.DUMP_MAX = 100

-- Why a rectangle cannot be the dump for bodies (nil = it can): outside the
-- territory, but not too far from it.
function T.dumpProblem(rects, rect, maxDistance)
    rect = T.normalize(rect)
    if rect == nil then return "invalid", {} end
    local vars = { w = rect.x2 - rect.x1 + 1, h = rect.y2 - rect.y1 + 1, area = T.area(rect), max = T.DUMP_MAX,
        dist = tonumber(maxDistance) or 40 }
    if #(rects or {}) == 0 then return "no_settlement", vars end
    if T.anyOverlap(rects, rect, 0) then return "dump_overlap", vars end
    local near = math.min(T.distance(rects, rect.x1, rect.y1), T.distance(rects, rect.x2 + 1, rect.y2 + 1),
        T.distance(rects, rect.x1, rect.y2 + 1), T.distance(rects, rect.x2 + 1, rect.y1),
        T.distance(rects, (rect.x1 + rect.x2 + 1) / 2, (rect.y1 + rect.y2 + 1) / 2))
    if near > vars.dist then return "dump_too_far", vars end
    if vars.area > T.DUMP_MAX then return "dump_too_large", vars end
    return nil, vars
end

return T
