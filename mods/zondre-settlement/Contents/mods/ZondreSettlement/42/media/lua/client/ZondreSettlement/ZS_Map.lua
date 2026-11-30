-- The settlement on the world map: drawn over the vanilla map each frame (no map
-- symbols are added, so nothing is left behind in the player's own map):
--   * the territory, where the settlers are (asked from the server while the map
--     is open), where runners went, who is trapped and waits for help, rumors, the
--     places personal requests point to;
--   * a pick mode: "send on a supply run to a point" - the next click on the map
--     is the destination.
-- The vanilla map (ISWorldMap and its mapAPI) is wrapped with guards: if 42.21
-- names things differently the map simply shows nothing extra.

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_ClientCache"

local ZS = ZondreSettlement
local State = ZS.State
local Client = ZS.Client
local Map = ZS.Map or { picking = nil, lastLocateMs = -1e12, status = "not_installed", metrics = { drawn = 0, picks = 0 } }
ZS.Map = Map

Map.settings = { locateEveryMs = 10000, locationsFreshHours = 1 }

Map.colors = {
    territory = { 0.3, 0.9, 0.3 }, settler = { 0.4, 0.7, 1 }, settlerOld = { 0.6, 0.6, 0.6 },
    run = { 1, 0.7, 0.2 }, trapped = { 1, 0.3, 0.3 }, rumor = { 1, 0.95, 0.4 }, request = { 0.85, 0.5, 1 },
    dump = { 0.6, 0.4, 0.2 },
}

local function t(key, fallback, vars) return ZS.text("UI_ZS_" .. key, fallback, vars) end

local function line(key, vars)
    return ZS.Lines.pick(ZS.clientLanguage(), key, vars, 0) or key
end

local function settlers(sid)
    local result = {}
    for _, uid in ipairs(ZS.keys(State.members)) do
        local view = State.members[uid]
        if view.sid == sid then result[#result + 1] = view end
    end
    return result
end

-- Everything worth a mark for this settlement: { kind, x, y, label, color, rect }
function Map.markers(sid)
    local territory = State.territory(sid)
    local result = {}
    if territory == nil then return result end
    for _, rect in ipairs(territory.rects or {}) do
        result[#result + 1] = { kind = "territory", rect = rect, x = (rect.x1 + rect.x2) / 2,
            y = (rect.y1 + rect.y2) / 2, label = tostring(territory.name or ""), color = Map.colors.territory }
    end
    local dump = territory.dump
    if dump ~= nil then
        result[#result + 1] = { kind = "dump", rect = dump, x = (dump.x1 + dump.x2) / 2, y = (dump.y1 + dump.y2) / 2,
            label = t("MapDump", "Dump"), color = Map.colors.dump }
    end
    local located = Client.locations
    local fresh = located ~= nil and located.sid == sid
        and ZS.hours() - (tonumber(located.at) or -100) <= Map.settings.locationsFreshHours
    for _, view in ipairs(settlers(sid)) do
        local spot = located ~= nil and located.sid == sid and located.m and located.m[view.uid] or nil
        if spot ~= nil then
            result[#result + 1] = { kind = "settler", uid = view.uid, x = spot.x, y = spot.y, label = tostring(view.name),
                color = fresh and Map.colors.settler or Map.colors.settlerOld }
        end
        local run = view.run
        if run ~= nil and run.state == "trapped" and run.x ~= nil then
            result[#result + 1] = { kind = "trapped", uid = view.uid, x = run.x, y = run.y,
                label = t("MapTrapped", "{name} waits for help", { name = view.name or "?" }), color = Map.colors.trapped }
        elseif run ~= nil and run.dest ~= nil then
            result[#result + 1] = { kind = "run", uid = view.uid, x = run.dest.x, y = run.dest.y,
                label = t("MapRun", "{name}: supply run", { name = view.name or "?" }), color = Map.colors.run }
        end
        local request = view.request
        if request ~= nil and request.x ~= nil and request.y ~= nil then
            result[#result + 1] = { kind = "request", uid = view.uid, x = request.x, y = request.y,
                label = t("MapRequest", "{name}'s request", { name = view.name or "?" }), color = Map.colors.request }
        end
    end
    for _, rumor in ipairs(territory.rumors or {}) do
        if rumor.x ~= nil and rumor.y ~= nil then
            result[#result + 1] = { kind = "rumor", id = rumor.id, x = rumor.x, y = rumor.y,
                label = line("u_" .. tostring(rumor.kind), { cat = rumor.cat, dist = rumor.dist, dir = rumor.dir,
                    town = rumor.town or "?" }), color = Map.colors.rumor }
        end
    end
    return result
end

-- drawing -------------------------------------------------------------------------------

local function api(map) return map and map.mapAPI end

function Map.toUI(map, x, y)
    local a = api(map)
    if a == nil then return nil end
    local ux, uy
    local ok = pcall(function() ux, uy = a:worldToUIX(x, y), a:worldToUIY(x, y) end)
    if not ok then return nil end
    return ux, uy
end

function Map.toWorld(map, ux, uy)
    local a = api(map)
    if a == nil then return nil end
    local x, y
    local ok = pcall(function() x, y = a:uiToWorldX(ux, uy), a:uiToWorldY(ux, uy) end)
    if not ok or x == nil then return nil end
    return math.floor(x), math.floor(y)
end

local function font()
    return UIFont ~= nil and UIFont.Small or nil
end

-- A world rectangle on the map is a quadrilateral: the map may be isometric, where
-- a rectangle turns into a diamond. Its four corners on screen, or nil.
function Map.quad(map, rect)
    local corners = {}
    for _, p in ipairs({ { rect.x1, rect.y1 }, { rect.x2 + 1, rect.y1 }, { rect.x2 + 1, rect.y2 + 1 }, { rect.x1, rect.y2 + 1 } }) do
        local ux, uy = Map.toUI(map, p[1], p[2])
        if ux == nil then return nil end
        corners[#corners + 1] = { x = ux, y = uy }
    end
    return corners
end

-- Horizontal strips filling a convex polygon: { y, x1, x2, h } (pure, for drawRect).
function Map.spans(corners, maxStrips)
    local minY, maxY
    for _, c in ipairs(corners) do
        if minY == nil or c.y < minY then minY = c.y end
        if maxY == nil or c.y > maxY then maxY = c.y end
    end
    local result = {}
    if minY == nil or maxY - minY < 1 then return result end
    local step = math.max(2, (maxY - minY) / (maxStrips or 400))
    local y = minY
    while y < maxY do
        local mid = y + step / 2
        local left, right
        for i, a in ipairs(corners) do
            local b = corners[i % #corners + 1]
            local low, high = math.min(a.y, b.y), math.max(a.y, b.y)
            if a.y ~= b.y and mid >= low and mid < high then
                local x = a.x + (mid - a.y) * (b.x - a.x) / (b.y - a.y)
                if left == nil or x < left then left = x end
                if right == nil or x > right then right = x end
            end
        end
        if left ~= nil and right > left then result[#result + 1] = { y = y, x1 = left, x2 = right, h = step } end
        y = y + step
    end
    return result
end

-- the outline as dots along each edge
function Map.outline(corners, spacing)
    local result = {}
    spacing = spacing or 3
    for i, a in ipairs(corners) do
        local b = corners[i % #corners + 1]
        local length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
        local n = math.min(600, math.max(1, math.ceil(length / spacing)))
        for k = 0, n - 1 do
            result[#result + 1] = { x = a.x + (b.x - a.x) * k / n, y = a.y + (b.y - a.y) * k / n }
        end
    end
    return result
end

function Map.drawArea(map, rect, c)
    local corners = Map.quad(map, rect)
    if corners == nil then return false end
    for _, span in ipairs(Map.spans(corners)) do
        map:drawRect(span.x1, span.y, span.x2 - span.x1, span.h, 0.15, c[1], c[2], c[3])
    end
    for _, dot in ipairs(Map.outline(corners)) do
        map:drawRect(dot.x - 1, dot.y - 1, 2, 2, 0.9, c[1], c[2], c[3])
    end
    return true
end

function Map.draw(map)
    local player = Client.localPlayer()
    local sid = player and State.settlementOf(player)
    if sid ~= nil then
        Map.locateIfDue()
        for _, mark in ipairs(Map.markers(sid)) do
            local c = mark.color
            if mark.rect ~= nil then
                Map.drawArea(map, mark.rect, c)
            else
                local ux, uy = Map.toUI(map, mark.x, mark.y)
                if ux ~= nil then
                    map:drawRect(ux - 4, uy - 4, 8, 8, 0.95, c[1], c[2], c[3])
                    map:drawRectBorder(ux - 5, uy - 5, 10, 10, 1, 0, 0, 0)
                    map:drawText(mark.label, ux + 7, uy - 7, c[1], c[2], c[3], 1, font())
                end
            end
            Map.metrics.drawn = Map.metrics.drawn + 1
        end
    end
    if Map.picking ~= nil then
        local text = t("MapPick", "Click where {name} should go. Right-click to cancel.",
            { name = Map.picking.name or "?" })
        map:drawText(text, 20, 50, 1, 0.9, 0.4, 1, UIFont ~= nil and UIFont.Medium or font())
    end
end

-- ask the server where everyone is, now and then, while the map is open
function Map.locateIfDue(force)
    local now = ZS.nowMs()
    if not force and now - Map.lastLocateMs < Map.settings.locateEveryMs then return false end
    Map.lastLocateMs = now
    ZS.Net.toServer("locate", {})
    return true
end

-- opening the map --------------------------------------------------------------------------

function Map.instance()
    local found
    pcall(function() found = ISWorldMap_instance end)
    return found
end

function Map.open(x, y)
    local player = Client.localPlayer()
    if player == nil then return false end
    local ok = pcall(function()
        local num = player:getPlayerNum()
        local current = Map.instance()
        if current == nil or not current:isVisible() then ISWorldMap.ShowWorldMap(num) end
    end)
    if ok and x ~= nil then
        pcall(function()
            local map = Map.instance()
            map.mapAPI:centerOn(x, y)
            map.mapAPI:setZoom(18)
        end)
    end
    return ok
end

-- "where is ...": the server answers with locations and the uid to focus on
function Map.find(uid)
    Map.focus = uid
    Map.lastLocateMs = ZS.nowMs()
    ZS.Net.toServer("locate", { uid = uid })
end

Client.onChange(function(what)
    if what ~= "locations" then return end
    local focus = Client.locations and Client.locations.focus
    if focus == nil or focus ~= Map.focus then return end
    Map.focus = nil
    local spot = Client.locations.m and Client.locations.m[focus]
    if spot == nil then
        Client.notify(t("MapNotFound", "Nobody knows where they are right now."))
        return
    end
    Map.open(spot.x, spot.y)
end)

-- the next click on the map sends this settler there on a supply run
function Map.pickRun(uid)
    local view = State.member(uid)
    if view == nil then return false end
    Map.picking = { uid = uid, name = view.name, supply = view.params and view.params.supply or "any" }
    local territory = State.territory(view.sid)
    local c = territory and ZS.Territory.center(territory.rects or {})
    Map.open(c and c.x, c and c.y)
    return true
end

function Map.onClick(map, ux, uy)
    local pick = Map.picking
    if pick == nil then return false end
    local x, y = Map.toWorld(map, ux, uy)
    if x == nil then return false end
    Map.picking = nil
    Map.metrics.picks = Map.metrics.picks + 1
    ZS.Net.toServer("setRole", { uid = pick.uid, role = "scavenger",
        params = { supply = pick.supply, dest = { x = x, y = y, z = 0 } } })
    Client.notify(t("MapPicked", "{name} will head there.", { name = pick.name or "?" }))
    return true
end

function Map.cancelPick()
    if Map.picking == nil then return false end
    Map.picking = nil
    return true
end

-- the vanilla map ----------------------------------------------------------------------------

function Map.install()
    if Map.installed then return true end
    local class
    pcall(function() require "ISUI/Maps/ISWorldMap" end)
    pcall(function() class = ISWorldMap end)
    if type(class) ~= "table" or type(class.render) ~= "function" then
        Map.status = "missing"
        return false
    end
    local render, down, rightDown = class.render, class.onMouseDown, class.onRightMouseDown
    class.render = function(self, ...)
        local result = render(self, ...)
        local ok, err = pcall(Map.draw, self)
        if not ok and not Map.drawError then
            Map.drawError = true
            ZS.log("map draw failed:", err)
        end
        return result
    end
    if type(down) == "function" then
        class.onMouseDown = function(self, x, y, ...)
            local ok, used = pcall(Map.onClick, self, x, y)
            if ok and used then return true end
            return down(self, x, y, ...)
        end
    end
    if type(rightDown) == "function" then
        class.onRightMouseDown = function(self, x, y, ...)
            if Map.cancelPick() then return true end
            return rightDown(self, x, y, ...)
        end
    end
    Map.installed = true
    Map.status = "ok"
    return true
end

if type(Events) == "table" and Events.OnGameStart ~= nil then
    Events.OnGameStart.Add(function()
        local ok = pcall(Map.install)
        ZS.log("map", ok and Map.status or "failed")
    end)
end

return Map
