-- Marking the territory with the mouse (a new area, a farm plot, the dump for
-- bodies, or dragging the edges of an area), and showing the borders.
--
-- The tool is a small window (like the vanilla animal zone tool): hold the left
-- button and drag over the world; the rectangle is filled every frame, green when
-- the server would take it and red (with the reason) when not. Releasing keeps the
-- rectangle and asks: claim (the button, or a click inside the green rectangle),
-- again (a click elsewhere), or cancel. Right-click cancels. After sending, the
-- window waits for the server's answer; a taken zone is then filled in its color
-- for a while (Claim.flash), a refused one goes back to the question with the reason.

require "ISUI/ISPanel"
require "ISUI/ISButton"
require "ISUI/ISWorldObjectContextMenu"
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Territory"

local ZS = ZondreSettlement
local Claim = ZS.ClaimTool or { flashes = {} }
ZS.ClaimTool = Claim
Claim.flashes = Claim.flashes or {}

local T = ZS.Territory
local function t(key, fallback, vars) return ZS.text("UI_ZS_" .. key, fallback, vars) end

local COLORS = {
    own = { 0.3, 0.6, 1, 0.25 }, farm = { 0.4, 1, 0.4, 0.3 }, dump = { 0.6, 0.4, 0.2, 0.35 },
    other = { 1, 0.3, 0.3, 0.3 },
    grab = { 1, 0.85, 0.3, 0.45 }, good = { 0.3, 1, 0.3, 0.5 }, bad = { 1, 0.2, 0.2, 0.5 },
    cursor = { 1, 1, 1, 0.6 },
}
-- the zones after they are taken / on "Show the borders"
local FLASH = { area = { 0.3, 0.6, 1, 0.4 }, farm = { 0.4, 1, 0.4, 0.45 }, dump = { 0.6, 0.4, 0.2, 0.55 } }
FLASH.edit = FLASH.area
Claim.FLASH = FLASH
Claim.FLASH_MS = 30000
Claim.ANSWER_MS = 5000

-- the server's answer that means the rectangle was taken, per mode
local TAKEN = { area = { ok_claimed = true, ok_founded = true }, edit = { ok_resized = true },
    farm = { ok_farm_plot = true }, dump = { ok_dump_set = true } }
Claim.COLORS = COLORS

local function localPlayer()
    local player
    pcall(function() player = getPlayer() end)
    return player
end

local function setWorldMenu(on)
    if ISWorldObjectContextMenu ~= nil then ISWorldObjectContextMenu.disableWorldMenu = not on end
end

-- the session -------------------------------------------------------------------------------
-- Claim.session = { mode = "area" | "farm" | "dump" | "edit", state = "aim" | "drag" | "confirm" | "sent",
--   anchor = {x, y}, rect, index, edges, from (edit: the area before the drag), hover = {x, y},
--   sentMs, refused = {key, vars} (the server said no) }

local function myTerritory()
    local sid = ZS.State.settlementOf(localPlayer())
    return sid and ZS.State.territory(sid), sid
end

function Claim.active() return Claim.session ~= nil end

-- mode: "area" | "farm" | "dump" | "edit"
function Claim.start(mode)
    Claim.stop()
    local player = localPlayer()
    if player == nil then return false end
    local territory = myTerritory()
    if territory == nil and mode ~= "area" then
        if ZS.Client ~= nil then ZS.Client.notify(ZS.Client.noticeText("err_no_settlement")) end
        return false
    end
    Claim.clearMarkers()
    Claim.session = { mode = mode, state = "aim", founding = territory == nil }
    setWorldMenu(false)
    -- the settlement window would sit over the world; it comes back afterwards
    local panel = ZS.Panel and ZS.Panel.instance
    if panel ~= nil and panel.visible ~= false and panel.setVisible ~= nil then
        panel:setVisible(false)
        Claim.session.panel = panel
    end
    if Claim.Window ~= nil then
        local ok, window = pcall(function() return Claim.Window:new(60, 120) end)
        if ok and window ~= nil then
            window:initialise()
            window:addToUIManager()
            Claim.session.window = window
        end
    end
    return true
end

function Claim.stop()
    local session = Claim.session
    Claim.session = nil
    setWorldMenu(true)
    if session == nil then return end
    if session.window ~= nil then
        pcall(function()
            session.window:setVisible(false)
            session.window:removeFromUIManager()
        end)
    end
    if session.panel ~= nil and ZS.Panel ~= nil and ZS.Panel.instance == session.panel then
        pcall(function() session.panel:setVisible(true) end)
    end
end

local function inside(rect, x, y)
    return rect ~= nil and x >= rect.x1 and x <= rect.x2 and y >= rect.y1 and y <= rect.y2
end

-- the left button goes down on a tile
function Claim.press(x, y)
    local s = Claim.session
    if s == nil or x == nil or s.state == "sent" then return end
    x, y = math.floor(x), math.floor(y)
    if s.state == "confirm" then
        -- a click on the green rectangle takes it; anywhere else starts over
        if inside(s.rect, x, y) and Claim.verdict() == nil then
            Claim.accept()
            return
        end
        Claim.redo()
    end
    if s.mode == "edit" then
        local territory = myTerritory()
        local index, edges = T.handleIn(territory and territory.rects, x, y, 1)
        if index == nil then return end
        s.index, s.edges, s.from = index, edges, ZS.copy(territory.rects[index])
        s.rect = T.dragEdges(s.from, edges, x, y)
    else
        s.anchor = { x = x, y = y }
        s.rect = { x1 = x, y1 = y, x2 = x, y2 = y }
    end
    s.state = "drag"
    s.hover = { x = x, y = y }
end

-- the mouse is over a tile (every frame)
function Claim.move(x, y)
    local s = Claim.session
    if s == nil or x == nil then return end
    x, y = math.floor(x), math.floor(y)
    s.hover = { x = x, y = y }
    if s.state ~= "drag" then return end
    if s.mode == "edit" then
        s.rect = T.dragEdges(s.from, s.edges, x, y)
    else
        s.rect = T.normalize({ x1 = s.anchor.x, y1 = s.anchor.y, x2 = x, y2 = y })
    end
end

function Claim.release()
    local s = Claim.session
    if s == nil or s.state ~= "drag" then return end
    s.state = "confirm"
end

function Claim.redo()
    local s = Claim.session
    if s == nil then return end
    s.state, s.rect, s.anchor, s.index, s.edges, s.from, s.refused = "aim", nil, nil, nil, nil, nil, nil
end

-- why the rectangle would be refused (nil = fine), and its numbers
function Claim.verdict()
    local s = Claim.session
    if s == nil or s.rect == nil then return nil, nil end
    local territory, sid = myTerritory()
    local rects = territory and territory.rects or {}
    if s.mode == "farm" then return T.farmProblem(rects, s.rect) end
    if s.mode == "dump" then
        local problem, vars = T.dumpProblem(rects, s.rect, territory and territory.dumpMax or ZS.getNumber("DumpMaxDistance"))
        local x, y = ZS.position(localPlayer())
        if problem == nil and x ~= nil and T.distance({ s.rect }, x, y) > ZS.tuning.claimReach then problem = "too_far" end
        return problem, vars
    end
    local others = {}
    for otherSid, view in pairs(ZS.State.territories or {}) do
        if otherSid ~= sid and type(view) == "table" then others[#others + 1] = view.rects or {} end
    end
    local from
    local x, y = ZS.position(localPlayer())
    if x ~= nil then from = { x = x, y = y } end
    local problem, vars = T.claimProblem(rects, s.rect, {
        replace = s.mode == "edit" and s.index or nil,
        maxArea = territory and tonumber(territory.maxArea) or ZS.getNumber("MaxTerritoryArea"),
        maxRects = territory and tonumber(territory.maxRects) or ZS.getNumber("MaxRects"),
        others = others, from = from, reach = ZS.tuning.claimReach,
    })
    return problem, vars
end

-- sends the rectangle (only one the server would take) and waits for the answer;
-- returns true when sent
function Claim.accept()
    local s = Claim.session
    if s == nil or s.state ~= "confirm" or s.rect == nil then return false end
    if Claim.verdict() ~= nil then return false end
    local rect = s.rect
    -- in singleplayer the answer comes back inside toServer
    s.state, s.sentMs, s.refused = "sent", ZS.nowMs(), nil
    if s.mode == "farm" then
        ZS.Net.toServer("farmPlot", rect)
    elseif s.mode == "dump" then
        ZS.Net.toServer("dumpZone", rect)
    elseif s.mode == "edit" then
        ZS.Net.toServer("setArea", { idx = s.index, x1 = rect.x1, y1 = rect.y1, x2 = rect.x2, y2 = rect.y2 })
    else
        ZS.Net.toServer("claimRect", rect)
    end
    return true
end

local function playerFloor()
    local z = 0
    pcall(function() z = math.floor(localPlayer():getZ()) end)
    return z
end

-- the rectangle was taken (or the answer is late): close and fill it for a while
function Claim.done(s)
    Claim.stop()
    Claim.flash({ s.rect }, FLASH[s.mode] or FLASH.area, Claim.FLASH_MS, true)
end

-- a notice from the server (ZS_ClientCache "toast")
function Claim.onNotice(key, vars)
    local s = Claim.session
    if s == nil or s.state ~= "sent" then return end
    key = tostring(key or "")
    if (TAKEN[s.mode] or {})[key] then return Claim.done(s) end
    if string.sub(key, 1, 4) == "err_" then
        s.state = "confirm"
        s.refused = { key = key, vars = vars }
    end
end

-- what to fill this frame: { { rect, color }, ... }
function Claim.highlights()
    local s = Claim.session
    if s == nil then return {} end
    local list = {}
    local territory, sid = myTerritory()
    local px, py = ZS.position(localPlayer())
    local grabbed
    if s.mode == "edit" then
        if s.state == "aim" and s.hover ~= nil and territory ~= nil then
            grabbed = T.handleIn(territory.rects, s.hover.x, s.hover.y, 1)
        else
            grabbed = s.index
        end
    end
    for otherSid, view in pairs(ZS.State.territories or {}) do
        if otherSid ~= sid and type(view) == "table" and (px == nil or (T.distance(view.rects, px, py) or 0) < 120) then
            for _, rect in ipairs(view.rects or {}) do list[#list + 1] = { rect = rect, color = COLORS.other } end
        end
    end
    if territory ~= nil then
        for index, rect in ipairs(territory.rects or {}) do
            if not (s.mode == "edit" and s.rect ~= nil and index == s.index) then
                list[#list + 1] = { rect = rect, color = index == grabbed and COLORS.grab or COLORS.own }
            end
        end
        for _, rect in ipairs(territory.farmPlots or {}) do list[#list + 1] = { rect = rect, color = COLORS.farm } end
        if territory.dump ~= nil and not (s.mode == "dump" and s.rect ~= nil) then
            list[#list + 1] = { rect = territory.dump, color = COLORS.dump }
        end
    end
    if s.rect ~= nil then
        local good = s.state == "sent" or (Claim.verdict() == nil and s.refused == nil)
        list[#list + 1] = { rect = s.rect, color = good and COLORS.good or COLORS.bad }
    elseif s.hover ~= nil then
        list[#list + 1] = { rect = { x1 = s.hover.x, y1 = s.hover.y, x2 = s.hover.x, y2 = s.hover.y }, color = COLORS.cursor }
    end
    return list
end

-- the lines the window shows: { { text, color }, ... }
function Claim.lines()
    local s = Claim.session
    if s == nil then return {} end
    local white, green, red = { 1, 1, 1 }, { 0.5, 1, 0.5 }, { 1, 0.4, 0.4 }
    local lines = {}
    local function add(text, color) lines[#lines + 1] = { text = text, color = color or white } end
    if s.mode == "farm" then
        add(t("ToolTitleFarm", "Mark a farm plot"))
    elseif s.mode == "dump" then
        add(t("ToolTitleDump", "Mark the dump for bodies (outside the territory)"))
    elseif s.mode == "edit" then
        add(t("ToolTitleEdit", "Change the settlement areas"))
    elseif s.founding then
        add(t("ToolTitleFound", "Found a settlement: mark the area"))
    else
        add(t("ToolTitleArea", "Add an area to the settlement"))
    end
    if s.mode == "edit" then
        add(t("ToolHowToEdit", "Grab an edge or a corner of an area and drag it. Right-click: cancel."))
    else
        add(t("ToolHowTo", "Hold the left mouse button and drag. Right-click: cancel."))
    end
    if s.rect == nil then
        if s.mode == "edit" then add(t("ToolGrab", "Point at an edge or a corner of an area.")) end
        return lines
    end
    local problem, vars = Claim.verdict()
    vars = vars or {}
    add(t("ToolSize", "{w} x {h} = {n} tiles", { w = vars.w, h = vars.h, n = (vars.w or 0) * (vars.h or 0) }))
    if s.mode == "farm" then
        add(t("ToolFarmSize", "Farm plot: {area} of {max} tiles", vars))
    elseif s.mode == "dump" then
        add(t("ToolDumpSize", "Dump: {area} of {max} tiles, at most {dist} tiles from the territory", vars))
    else
        add(t("ToolTotal", "Settlement: {area} of {max} tiles", vars))
    end
    if s.state == "sent" then
        add(t("ToolSending", "Sending..."), white)
    elseif problem ~= nil then
        local text = ZS.Client ~= nil and ZS.Client.noticeText("err_" .. problem, vars) or problem
        add(text, red)
    elseif s.refused ~= nil then
        local key = s.refused.key
        add(ZS.Client ~= nil and ZS.Client.noticeText(key, s.refused.vars) or key, red)
    elseif s.state == "confirm" then
        add(t("ToolReady", "Looks good. Click inside it (or the button below) to take it, elsewhere to start over."), green)
    else
        add(t("ToolOk", "Looks good."), green)
    end
    return lines
end

function Claim.acceptTitle()
    local s = Claim.session
    if s ~= nil and s.mode == "farm" then return t("ToolAcceptFarm", "Mark the plot") end
    if s ~= nil and s.mode == "dump" then return t("ToolAcceptDump", "Mark the dump") end
    if s ~= nil and s.mode == "edit" then return t("ToolApply", "Apply") end
    if s ~= nil and s.founding then return t("ToolAcceptFound", "Found the settlement") end
    return t("ToolAccept", "Claim")
end

-- the tile under the screen point, on the player's floor
function Claim.pick(screenX, screenY)
    local x, y, z
    pcall(function()
        z = math.floor(localPlayer():getZ())
        x = math.floor(screenToIsoX(0, screenX, screenY, z))
        y = math.floor(screenToIsoY(0, screenX, screenY, z))
    end)
    return x, y, z
end

-- the window -------------------------------------------------------------------------------

if ISPanel ~= nil then
    local Window = ISPanel:derive("ZSClaimTool")
    Claim.Window = Window

    local function fontHeight(font)
        local h
        pcall(function() h = getTextManager():getFontHeight(font) end)
        return tonumber(h) or 16
    end

    local function textWidth(font, text)
        local w
        pcall(function() w = getTextManager():MeasureStringX(font, tostring(text)) end)
        return tonumber(w) or (#tostring(text) * 8)
    end

    function Window:new(x, y)
        local o = ISPanel.new(self, x, y, 340, 160)
        o.backgroundColor = { r = 0, g = 0, b = 0, a = 0.8 }
        o.borderColor = { r = 0.4, g = 0.4, b = 0.4, a = 1 }
        o.moveWithMouse = false
        return o
    end

    function Window:createChildren()
        local h = fontHeight(UIFont.Small) + 6
        local function button(id, title, w)
            local b = ISButton:new(0, 0, w, h, title, self, Window.onButton)
            b.internal = id
            b:initialise()
            if b.instantiate ~= nil then b:instantiate() end
            self:addChild(b)
            return b
        end
        self.acceptButton = button("accept", Claim.acceptTitle(), 130)
        self.redoButton = button("redo", t("ToolRedo", "Again"), 90)
        self.cancelButton = button("cancel", t("ToolCancel", "Cancel"), 90)
    end

    function Window:onButton(button)
        if button.internal == "accept" then
            Claim.accept()
        elseif button.internal == "redo" then
            Claim.redo()
        else
            Claim.stop()
        end
    end

    local function place(b, x, y, visible, enabled)
        if b == nil then return end
        if b.setX ~= nil then b:setX(x) else b.x = x end
        if b.setY ~= nil then b:setY(y) else b.y = y end
        b:setVisible(visible)
        if b.setEnable ~= nil then b:setEnable(enabled) else b.enable = enabled end
    end

    function Window:prerender()
        local s = Claim.session
        if s == nil or localPlayer() == nil then return Claim.stop() end
        -- no answer (a lost command): close anyway, the borders show what the server has
        if s.state == "sent" and ZS.nowMs() - (s.sentMs or 0) > Claim.ANSWER_MS then return Claim.done(s) end
        local x, y, z = Claim.pick(getMouseX(), getMouseY())
        Claim.move(x, y)
        for _, item in ipairs(Claim.highlights()) do
            local r, c = item.rect, item.color
            pcall(function() addAreaHighlightForPlayer(0, r.x1, r.y1, r.x2 + 1, r.y2 + 1, z or 0, c[1], c[2], c[3], c[4]) end)
        end
        local lines = Claim.lines()
        local lineH = fontHeight(UIFont.Small) + 2
        local width = 300
        for _, line in ipairs(lines) do width = math.max(width, textWidth(UIFont.Small, line.text) + 20) end
        local buttonH = fontHeight(UIFont.Small) + 6
        local height = 10 + #lines * lineH + 10 + buttonH + 10
        if self.setWidth ~= nil then self:setWidth(width) else self.width = width end
        if self.setHeight ~= nil then self:setHeight(height) else self.height = height end
        if self.drawRect ~= nil then
            self:drawRect(0, 0, self.width, self.height, self.backgroundColor.a, self.backgroundColor.r,
                self.backgroundColor.g, self.backgroundColor.b)
            self:drawRectBorder(0, 0, self.width, self.height, self.borderColor.a, self.borderColor.r,
                self.borderColor.g, self.borderColor.b)
            for i, line in ipairs(lines) do
                local c = line.color
                self:drawText(line.text, 10, 10 + (i - 1) * lineH, c[1], c[2], c[3], 1, UIFont.Small)
            end
        end
        local confirm = s.state == "confirm"
        local by = height - 10 - buttonH
        if self.acceptButton ~= nil then self.acceptButton.title = Claim.acceptTitle() end
        place(self.acceptButton, 10, by, confirm, confirm and Claim.verdict() == nil)
        place(self.redoButton, 150, by, confirm, true)
        if self.cancelButton ~= nil then
            self.cancelButton.title = s.state == "sent" and t("ToolClose", "Close") or t("ToolCancel", "Cancel")
        end
        place(self.cancelButton, width - 100, by, true, true)
    end

    function Window:onMouseDownOutside(x, y)
        Claim.press(Claim.pick(x + self:getAbsoluteX(), y + self:getAbsoluteY()))
    end

    function Window:onMouseMoveOutside(dx, dy)
        Claim.move(Claim.pick(getMouseX(), getMouseY()))
    end

    function Window:onMouseUpOutside(x, y)
        Claim.release()
    end

    -- let go over the window itself while dragging
    function Window:onMouseUp(x, y)
        if Claim.session ~= nil and Claim.session.state == "drag" then return Claim.release() end
        if ISPanel.onMouseUp ~= nil then return ISPanel.onMouseUp(self, x, y) end
    end

    function Window:onRightMouseDownOutside(x, y)
        Claim.stop()
    end
end

-- the borders for a while (filled every frame) --------------------------------------------------

function Claim.clearFlashes() Claim.flashes = {} end
Claim.clearMarkers = Claim.clearFlashes

-- Fills rectangles on the player's floor for durationMs (keep = add to what is shown).
function Claim.flash(rects, color, durationMs, keep)
    if not keep then Claim.clearFlashes() end
    local untilMs = ZS.nowMs() + (durationMs or Claim.FLASH_MS)
    local z = playerFloor()
    for _, rect in ipairs(rects or {}) do
        Claim.flashes[#Claim.flashes + 1] = { rect = rect, color = color or FLASH.area, untilMs = untilMs, z = z }
    end
end

-- the old name: rectangles in one color
function Claim.show(rects, durationMs, color)
    Claim.flash(rects, color, durationMs)
end

function Claim.showMine()
    local sid = ZS.State.settlementOf(localPlayer())
    local territory = sid and ZS.State.territory(sid)
    if territory == nil then return end
    Claim.flash(territory.rects, FLASH.area, Claim.FLASH_MS)
    Claim.flash(territory.farmPlots, FLASH.farm, Claim.FLASH_MS, true)
    if territory.dump ~= nil then Claim.flash({ territory.dump }, FLASH.dump, Claim.FLASH_MS, true) end
end

-- every frame: the live flashes, fading out over the last 3 seconds
function Claim.renderFlashes()
    if #Claim.flashes == 0 then return end
    local now = ZS.nowMs()
    local live = {}
    for _, item in ipairs(Claim.flashes) do
        if now < item.untilMs then
            live[#live + 1] = item
            local r, c = item.rect, item.color
            local a = c[4] * math.min(1, (item.untilMs - now) / 3000)
            pcall(function() addAreaHighlightForPlayer(0, r.x1, r.y1, r.x2 + 1, r.y2 + 1, item.z or 0, c[1], c[2], c[3], a) end)
        end
    end
    Claim.flashes = live
end

if type(Events) == "table" and Events.OnRenderTick ~= nil then Events.OnRenderTick.Add(Claim.renderFlashes) end

return Claim
