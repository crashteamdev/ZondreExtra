-- Claiming territory: buildings (+ yard) or two-corner rectangles, points of
-- interest (depot, storage, hearth, guard posts, farm plots) and co-owners.
-- A vanilla SafeHouse overlapping the territory makes its owner and members
-- co-owners automatically.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local TS = ZS.TerritoryService or { adapters = {} }
ZS.TerritoryService = TS

-- adapters (tests): safehouses() -> list of {x,y,w,h,owner,players}, outposts() -> list of bounds

local function safehouseList()
    if type(TS.adapters.safehouses) == "function" then return TS.adapters.safehouses() end
    local result = {}
    pcall(function()
        local list = SafeHouse.getSafehouseList()
        for i = 0, list:size() - 1 do
            local house = list:get(i)
            local entry = { x = house:getX(), y = house:getY(), w = house:getW(), h = house:getH(),
                owner = house:getOwner(), players = {} }
            pcall(function()
                local members = house:getPlayers()
                for j = 0, math.min(members:size(), 32) - 1 do entry.players[#entry.players + 1] = tostring(members:get(j)) end
            end)
            result[#result + 1] = entry
        end
    end)
    return result
end

local function outpostBounds()
    if type(TS.adapters.outposts) == "function" then return TS.adapters.outposts() end
    local result = {}
    local registry = ProjectALife and ProjectALife.OutpostRegistry
    if registry == nil or type(registry.list) ~= "function" then return result end
    local ok, sites = pcall(registry.list)
    if not ok or type(sites) ~= "table" then return result end
    for _, site in ipairs(sites) do
        local b = type(site) == "table" and site.bounds or nil
        if type(b) == "table" and site.state ~= "expired" then
            local rect = T.normalize(b)
            if rect ~= nil then result[#result + 1] = rect end
        end
    end
    return result
end

local function houseRect(house)
    return T.normalize({ x1 = house.x, y1 = house.y, x2 = house.x + house.w - 1, y2 = house.y + house.h - 1 })
end

local function houseMembers(house)
    local keys = {}
    if house.owner ~= nil then keys[#keys + 1] = tostring(house.owner) end
    for _, name in ipairs(house.players or {}) do keys[#keys + 1] = tostring(name) end
    return keys
end

-- Recomputes safehouse co-owners for one settlement.
function TS.refreshSafehouseOwners(settlement)
    local owners = {}
    for _, house in ipairs(safehouseList()) do
        local rect = houseRect(house)
        if rect ~= nil and T.anyOverlap(settlement.rects, rect, 0) then
            for _, key in ipairs(houseMembers(house)) do owners[key] = true end
        end
    end
    local changed = false
    for key in pairs(owners) do if settlement.safehouseOwners == nil or not settlement.safehouseOwners[key] then changed = true end end
    for key in pairs(settlement.safehouseOwners or {}) do if not owners[key] then changed = true end end
    settlement.safehouseOwners = owners
    return changed
end

function TS.refreshAll()
    for sid, settlement in pairs(Ledger.data().settlements) do
        local compacted = TS.compact(settlement)
        if TS.refreshSafehouseOwners(settlement) or compacted then Ledger.touchTerritory(sid) end
    end
end

-- areas lying wholly inside another one (a building claimed twice) go away
function TS.compact(settlement)
    local rects, dropped = T.compact(settlement.rects or {})
    if dropped == 0 then return false end
    settlement.rects = rects
    return true
end

-- does the territory stay within the size limit? (overlaps count once)
function TS.fits(rects)
    local area, max = T.unionArea(rects), ZS.getNumber("MaxTerritoryArea")
    if area > max then return false, { area = area, max = max } end
    return true, { area = area, max = max }
end

-- points of interest, posts, storage and farm plots outside the territory are dropped
function TS.cleanupPoints(settlement)
    local function inside(p) return p ~= nil and T.contains(settlement.rects, p.x, p.y, 1) end
    if not inside(settlement.hearth) then settlement.hearth = nil end
    if not inside(settlement.depot) then settlement.depot = nil end
    if not inside(settlement.quarantine) then settlement.quarantine = nil end
    local keep = {}
    for _, post in ipairs(settlement.posts or {}) do if inside(post) then keep[#keep + 1] = post end end
    settlement.posts = keep
    keep = {}
    for _, box in ipairs(settlement.storage or {}) do if inside(box) then keep[#keep + 1] = box end end
    settlement.storage = keep
    keep = {}
    for _, plot in ipairs(settlement.farmPlots or {}) do
        if T.contains(settlement.rects, plot.x1, plot.y1, 0) and T.contains(settlement.rects, plot.x2, plot.y2, 0) then
            keep[#keep + 1] = plot
        end
    end
    settlement.farmPlots = keep
    if settlement.dump ~= nil and T.dumpProblem(settlement.rects, settlement.dump, ZS.getNumber("DumpMaxDistance")) ~= nil then
        settlement.dump = nil
    end
    if settlement.hearth == nil then settlement.hearth = T.center(settlement.rects) end
end

-- Why a rectangle may not be claimed by this player (nil = allowed).
function TS.blocker(player, rect, settlement)
    local key = ZS.ownerKey(player)
    for sid, other in pairs(Ledger.data().settlements) do
        if (settlement == nil or other.sid ~= settlement.sid) and T.anyOverlap(other.rects, rect, 1) then
            return "overlap_settlement"
        end
    end
    for _, bounds in ipairs(outpostBounds()) do
        if T.overlaps(bounds, rect, 2) then return "overlap_outpost" end
    end
    for _, house in ipairs(safehouseList()) do
        local hr = houseRect(house)
        if hr ~= nil and T.overlaps(hr, rect, 0) then
            local mine = false
            for _, name in ipairs(houseMembers(house)) do
                if name == key or name == ZS.username(player) then mine = true end
            end
            if not mine then return "overlap_safehouse" end
        end
    end
    return nil
end

local function near(player, rect)
    local x, y = ZS.position(player)
    if x == nil then return false end
    return T.distance({ rect }, x, y) <= ZS.tuning.claimReach
end

-- Adds a rectangle to the player's settlement (founding one if needed).
-- returns ok, reasonKey, settlement
function TS.claim(player, rect, name)
    if not ZS.enabled() then return false, "disabled" end
    rect = T.normalize(rect)
    if rect == nil then return false, "invalid" end
    if player ~= nil and not near(player, rect) then return false, "too_far" end
    local key = ZS.ownerKey(player)
    if key == nil then return false, "invalid" end
    local settlement = Ledger.settlementOf(player)
    local problem, size, candidate = T.claimProblem(settlement and settlement.rects or {}, rect,
        { maxArea = ZS.getNumber("MaxTerritoryArea"), maxRects = ZS.getNumber("MaxRects") })
    if problem == "too_large" then return false, problem, nil, { area = size.area, max = size.max } end
    if problem ~= nil then return false, problem end
    size = { area = size.area, max = size.max }
    local blocked = TS.blocker(player, rect, settlement)
    if blocked ~= nil then return false, blocked end
    local founded = false
    if settlement == nil then
        local sid = Ledger.nextId("s")
        settlement = {
            sid = sid, name = name or (ZS.username(player) or key), founder = key, createdAtHours = ZS.hours(),
            owners = { [key] = true }, safehouseOwners = {}, rects = {}, posts = {}, storage = {}, farmPlots = {},
            economy = {}, journal = {},
        }
        Ledger.data().settlements[sid] = settlement
        founded = true
    end
    settlement.rects = founded and { rect } or candidate
    TS.refreshSafehouseOwners(settlement)
    if settlement.hearth == nil then
        local c = T.center(settlement.rects)
        local _, _, pz = ZS.position(player)
        if c ~= nil then settlement.hearth = { x = c.x, y = c.y, z = math.floor(pz or 0) } end
    end
    Ledger.touchTerritory(settlement.sid)
    if founded then Ledger.journal(settlement.sid, "j_founded", { player = ZS.username(player) or key }) end
    TS.resyncMembers(settlement)
    return true, founded and "founded" or "claimed", settlement, size
end

-- the territory takes its new shape; what fell outside is dropped
local function applyRects(settlement, rects)
    settlement.rects = rects
    TS.compact(settlement)
    TS.cleanupPoints(settlement)
    TS.refreshSafehouseOwners(settlement)
    Ledger.touchTerritory(settlement.sid)
    TS.resyncMembers(settlement)
end

-- Moves the edge of an area to a tile: outside the area it grows to take the tile
-- in, inside the nearest edge comes to it (index nil: the nearest area).
-- returns ok, reasonKey, vars
function TS.resize(player, index, point)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    local x, y = math.floor(tonumber(point.x) or 0), math.floor(tonumber(point.y) or 0)
    local px, py = ZS.position(player)
    if px ~= nil and ZS.dist2(px, py, x + 0.5, y + 0.5) > ZS.tuning.claimReach ^ 2 then return false, "too_far" end
    TS.compact(settlement)
    index = tonumber(index) and math.floor(tonumber(index)) or T.nearestIndex(settlement.rects, x, y)
    local rect = index and settlement.rects[index]
    if rect == nil then return false, "invalid" end
    local resized = T.resize(rect, x, y)
    local candidate = ZS.copy(settlement.rects)
    candidate[index] = resized
    local fits, size = TS.fits(candidate)
    if not fits then return false, "too_large", size end
    local blocked = TS.blocker(player, resized, settlement)
    if blocked ~= nil then return false, blocked end
    applyRects(settlement, candidate)
    size.w, size.h = resized.x2 - resized.x1 + 1, resized.y2 - resized.y1 + 1
    return true, "resized", size
end

-- Puts a new rectangle in place of an area (dragging its edges with the mouse).
-- returns ok, reasonKey, vars
function TS.replace(player, index, rect)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    rect = T.normalize(rect)
    if rect == nil then return false, "invalid" end
    if player ~= nil and not near(player, rect) then return false, "too_far" end
    TS.compact(settlement)
    index = math.floor(tonumber(index) or 0)
    if settlement.rects[index] == nil then return false, "invalid" end
    local problem, size, candidate = T.claimProblem(settlement.rects, rect,
        { replace = index, maxArea = ZS.getNumber("MaxTerritoryArea") })
    if problem ~= nil then return false, problem, size end
    local blocked = TS.blocker(player, rect, settlement)
    if blocked ~= nil then return false, blocked end
    applyRects(settlement, candidate)
    size.area = T.unionArea(settlement.rects)
    return true, "resized", size
end

-- Claims the building under a square (server reads the building def; the client's
-- numbers are a fallback when the server cannot resolve it).
function TS.claimBuilding(player, point, clientDef)
    local def
    pcall(function()
        local square = getCell():getGridSquare(math.floor(point.x), math.floor(point.y), point.z or 0)
        local building = square and square:getBuilding()
        local d = building and building:getDef()
        if d ~= nil then def = { x = d:getX(), y = d:getY(), w = d:getW(), h = d:getH() } end
    end)
    if def == nil and type(clientDef) == "table" then
        local w, h = tonumber(clientDef.w), tonumber(clientDef.h)
        if w ~= nil and h ~= nil and w > 0 and h > 0 and w <= 80 and h <= 80 then
            def = { x = tonumber(clientDef.x), y = tonumber(clientDef.y), w = w, h = h }
        end
    end
    if def == nil or def.x == nil then return false, "no_building" end
    local rect = T.buildingRect(def.x, def.y, def.w, def.h, ZS.getNumber("YardMargin"))
    return TS.claim(player, rect)
end

function TS.unclaim(player, index)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    index = math.floor(tonumber(index) or 0)
    if settlement.rects[index] == nil then return false, "invalid" end
    table.remove(settlement.rects, index)
    if #settlement.rects == 0 then return TS.abandon(player) end
    TS.cleanupPoints(settlement)
    TS.refreshSafehouseOwners(settlement)
    Ledger.touchTerritory(settlement.sid)
    TS.resyncMembers(settlement)
    return true, "unclaimed"
end

-- Abandoning a settlement releases every member.
function TS.abandon(player)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    -- only the founder (co-owners leave instead, TS.leave)
    if settlement.founder ~= ZS.ownerKey(player) and not ZS.isAdmin(player) then return false, "not_founder" end
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if ZS.Members ~= nil then ZS.Members.leave(member, "left", nil) end
    end
    local sid = settlement.sid
    Ledger.data().settlements[sid] = nil
    ZS.State.setTerritory(sid, nil)
    if ZS.Sync ~= nil then ZS.Sync.queue("territory", sid, nil) end
    return true, "abandoned"
end

local function inside(settlement, point)
    return T.contains(settlement.rects, point.x, point.y, 0)
end

-- kind: depot | hearth | post | storage | unpost | unstorage
function TS.setPoint(player, kind, point, heading)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    local px, py = ZS.position(player)
    if px ~= nil and ZS.dist2(px, py, point.x, point.y) > ZS.tuning.claimReach ^ 2 then return false, "too_far" end
    if kind ~= "unpost" and kind ~= "unstorage" and not inside(settlement, point) then return false, "outside" end
    local spot = { x = math.floor(point.x) + 0.5, y = math.floor(point.y) + 0.5, z = point.z or 0 }
    local function nearestIndex(list)
        local best, bestD
        for i, p in ipairs(list or {}) do
            local d = ZS.dist2(p.x, p.y, point.x, point.y)
            if bestD == nil or d < bestD then best, bestD = i, d end
        end
        if bestD ~= nil and bestD <= 9 then return best end
        return nil
    end
    if kind == "depot" then
        settlement.depot = spot
    elseif kind == "hearth" then
        settlement.hearth = spot
    elseif kind == "quarantine" then
        settlement.quarantine = spot
    elseif kind == "post" then
        if #(settlement.posts or {}) >= 12 then return false, "too_many_posts" end
        spot.heading = tonumber(heading)
        settlement.posts = settlement.posts or {}
        settlement.posts[#settlement.posts + 1] = spot
    elseif kind == "storage" then
        settlement.storage = settlement.storage or {}
        if nearestIndex(settlement.storage) ~= nil then return false, "already" end
        if #settlement.storage >= 24 then return false, "too_many_storage" end
        settlement.storage[#settlement.storage + 1] = { x = math.floor(point.x), y = math.floor(point.y), z = point.z or 0 }
        if settlement.depot == nil then settlement.depot = spot end
    elseif kind == "unpost" then
        local index = nearestIndex(settlement.posts)
        if index == nil then return false, "invalid" end
        table.remove(settlement.posts, index)
    elseif kind == "unstorage" then
        local index = nearestIndex(settlement.storage)
        if index == nil then return false, "invalid" end
        table.remove(settlement.storage, index)
    else
        return false, "invalid"
    end
    Ledger.touchTerritory(settlement.sid)
    TS.resyncMembers(settlement)
    return true, "point_" .. kind
end

function TS.addFarmPlot(player, rect)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    rect = T.normalize(rect)
    if rect == nil then return false, "invalid" end
    local problem = T.farmProblem(settlement.rects, rect)
    if problem ~= nil then return false, problem end
    settlement.farmPlots = settlement.farmPlots or {}
    if #settlement.farmPlots >= 8 then table.remove(settlement.farmPlots, 1) end
    settlement.farmPlots[#settlement.farmPlots + 1] = rect
    Ledger.touchTerritory(settlement.sid)
    TS.resyncMembers(settlement)
    return true, "farm_plot"
end

-- the dump for bodies (ZS_Clean): one zone outside the territory, nil clears it
function TS.setDump(player, rect)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    if rect == nil then
        if settlement.dump == nil then return false, "invalid" end
        settlement.dump = nil
        Ledger.touchTerritory(settlement.sid)
        return true, "dump_cleared"
    end
    rect = T.normalize(rect)
    if rect == nil then return false, "invalid" end
    local px, py = ZS.position(player)
    if px ~= nil and T.distance({ rect }, px, py) > ZS.tuning.claimReach then return false, "too_far" end
    local problem, vars = T.dumpProblem(settlement.rects, rect, ZS.getNumber("DumpMaxDistance"))
    if problem ~= nil then return false, problem, vars end
    settlement.dump = rect
    Ledger.touchTerritory(settlement.sid)
    return true, "dump_set"
end

function TS.setOwner(player, name, add)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    if name == nil or name == "" then return false, "invalid" end
    if add then
        if settlement.owners[name] == true then return false, "already" end
        -- someone else's settlement: one place per player
        local other = Ledger.settlementOf(name)
        if other ~= nil and other.sid ~= settlement.sid then return false, "owner_elsewhere" end
        settlement.owners[name] = true
    else
        if name == settlement.founder then return false, "not_founder" end
        if settlement.owners[name] ~= true then
            -- safehouse members come and go with the safehouse
            if (settlement.safehouseOwners or {})[name] then return false, "safehouse_owner" end
            return false, "not_owner_name"
        end
        settlement.owners[name] = nil
    end
    Ledger.touchTerritory(settlement.sid)
    TS.resyncMembers(settlement)
    return true, add and "owner_added" or "owner_removed"
end

-- A co-owner walks away from the settlement (the founder abandons it instead).
function TS.leave(player)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return false, "no_settlement" end
    local key = ZS.ownerKey(player)
    if key == settlement.founder then return false, "founder_abandon" end
    if settlement.owners[key] ~= true then
        local name = ZS.username(player)
        if name ~= nil and settlement.owners[name] == true then
            key = name
        else
            return false, "safehouse_owner"
        end
    end
    settlement.owners[key] = nil
    -- followers who followed them stay home
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.role == "follow" and member.leader == key and ZS.Members ~= nil then
            ZS.Members.setRole(member, "idle", {}, nil)
        end
    end
    Ledger.journal(settlement.sid, "j_owner_left", { name = ZS.username(player) or key })
    Ledger.touchTerritory(settlement.sid)
    TS.resyncMembers(settlement)
    return true, "left_settlement"
end

-- Anchors and posts moved: every member's A-Life memory follows.
function TS.resyncMembers(settlement)
    if ZS.Members == nil then return end
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        pcall(ZS.Members.sync, member)
    end
end

return TS
