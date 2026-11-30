-- The settlement window, in tabs: members (with orders), relationships, territory
-- (co-owners, the base, what it lacks), stores, supply runs (forks, people trapped
-- out there, rumors, reports), the journal (with an unread count) and the guide
-- (first steps, the hints seen, the player's switches). Each tab is a list (where
-- there is something to pick), a text and a row of buttons.

require "ISUI/ISCollapsableWindow"
require "ISUI/ISPanel"
require "ISUI/ISTabPanel"
require "ISUI/ISButton"
require "ISUI/ISScrollingListBox"
require "ISUI/ISRichTextPanel"
require "ISUI/ISModalDialog"
require "ISUI/ISTextBox"
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_ClientCache"
require "ZondreSettlement/ZS_ContextMenu"
require "ZondreSettlement/ZS_Map"
require "ZondreSettlement/ZS_Guide"
require "ZondreSettlement/ZS_Hud"

local ZS = ZondreSettlement
local State = ZS.State
local Client = ZS.Client
local Panel = ZS.Panel or { instance = nil }
ZS.Panel = Panel

local function t(key, fallback, vars) return ZS.text("UI_ZS_" .. key, fallback, vars) end
local function send(command, args) ZS.Net.toServer(command, args or {}) end

if ISCollapsableWindow == nil then return Panel end

local Window = ISCollapsableWindow:derive("ZSSettlementWindow")
Panel.Window = Window

Panel.TABS = { "Members", "Relations", "Territory", "Stores", "Runs", "Journal", "Guide" }

-- text sizes from the game (the player's font size setting changes them)
function Panel.fontHeight(font)
    local h
    pcall(function() h = getTextManager():getFontHeight(font) end)
    return tonumber(h) or 16
end

function Panel.textWidth(font, text)
    local w
    pcall(function() w = getTextManager():MeasureStringX(font, tostring(text)) end)
    return tonumber(w) or (#tostring(text) * 8)
end

local function setRect(element, x, y, w, h)
    if element.setX ~= nil then element:setX(x) else element.x = x end
    if element.setY ~= nil then element:setY(y) else element.y = y end
    if element.setWidth ~= nil then element:setWidth(w) else element.width = w end
    if element.setHeight ~= nil then element:setHeight(h) else element.height = h end
end
local LISTS = { Members = true, Relations = true, Territory = true }
local BUTTONS
local STATUS = { active = "present", away = "on a supply run" }

-- yes / no and text prompts (vanilla modals, guarded) ------------------------------------

function Panel.confirm(text, fn)
    local ok = pcall(function()
        local w, h = 360, 140
        local x, y = getCore():getScreenWidth() / 2 - w / 2, getCore():getScreenHeight() / 2 - h / 2
        local modal = ISModalDialog:new(x, y, w, h, text, true, nil, function(_, button)
            if button.internal == "YES" then fn() end
        end, 0)
        modal:initialise()
        modal:addToUIManager()
    end)
    return ok
end

function Panel.prompt(text, fn)
    local ok = pcall(function()
        local w, h = 320, 150
        local x, y = getCore():getScreenWidth() / 2 - w / 2, getCore():getScreenHeight() / 2 - h / 2
        local modal = ISTextBox:new(x, y, w, h, text, "", nil, function(_, button)
            if button.internal == "OK" then
                local value = button.parent.entry:getText()
                if value ~= nil and value ~= "" then fn(value) end
            end
        end, 0)
        modal:initialise()
        modal:addToUIManager()
    end)
    return ok
end

-- one tab ------------------------------------------------------------------------------------

local View = ISPanel ~= nil and ISPanel:derive("ZSSettlementView") or nil
Panel.View = View

if View ~= nil then
    function View:new(x, y, w, h, window, tab)
        local o = ISPanel.new(self, x, y, w, h)
        o.window, o.tab = window, tab
        o.background = false
        o.buttons = {}
        o.order = {}
        return o
    end

    -- the buttons first (sized to the widest title they can have, wrapped into
    -- rows), then the list and the text fill what is left above them
    function View:createChildren()
        local font = UIFont.Small
        local buttonH = Panel.fontHeight(font) + 10
        local x, row, maxW = 6, 0, self.width - 12
        local placed = {}
        for _, spec in ipairs(BUTTONS[self.tab] or {}) do
            local title = t(spec[2], spec[3])
            local w = Panel.textWidth(font, title)
            for _, alt in ipairs(spec.alts or {}) do w = math.max(w, Panel.textWidth(font, t(alt[1], alt[2]))) end
            w = w + 24
            if x > 6 and x + w > maxW then x, row = 6, row + 1 end
            placed[#placed + 1] = { spec = spec, title = title, x = x, row = row, w = w }
            x = x + w + 6
        end
        local rows = #placed > 0 and (row + 1) or 0
        local bottom = rows * (buttonH + 4) + 8
        for _, p in ipairs(placed) do
            local button = ISButton:new(p.x, self.height - bottom + 4 + p.row * (buttonH + 4), p.w, buttonH, p.title,
                self.window, Window.onAction)
            button.internal = p.spec[1]
            button.tab = self.tab
            button:initialise()
            self:addChild(button)
            self.buttons[p.spec[1]] = button
            self.order[#self.order + 1] = button
        end
        local height = self.height - bottom - 8
        local listW = LISTS[self.tab] and (self.tab == "Members" and 280 or 240) or 0
        if listW > 0 then
            self.list = ISScrollingListBox:new(6, 4, listW, height)
            self.list:initialise()
            self.list:instantiate()
            self.list.font = UIFont.Medium
            self.list.itemheight = Panel.fontHeight(UIFont.Medium) + 8
            self.list.drawBorder = true
            self.list.target = self
            self.list.onmousedown = function(target, item) target.window:onSelect(target.tab, item) end
            if self.tab == "Members" then
                -- two lines a settler: name and orders, then what is up with them
                self.list.itemheight = Panel.fontHeight(UIFont.Medium) + Panel.fontHeight(UIFont.Small) + 12
                self.list.tagsByUid = {}
                self.list.doDrawItem = Panel.drawMemberRow
            end
            self:addChild(self.list)
        end
        local left = listW > 0 and (listW + 14) or 6
        self.text = ISRichTextPanel:new(left, 4, self.width - left - 6, height)
        self.text:initialise()
        self.text.autosetheight = false
        self.text.clip = true
        self.text.marginLeft, self.text.marginRight = 8, 8
        self.text:addScrollBars()
        self:addChild(self.text)
    end
end

-- the window ------------------------------------------------------------------------------------

-- big enough for every tab title and readable text, never bigger than the screen
function Panel.windowSize()
    local screenW, screenH = 1920, 1080
    pcall(function() screenW, screenH = getCore():getScreenWidth(), getCore():getScreenHeight() end)
    local tabs = 60
    for _, tab in ipairs(Panel.TABS) do tabs = tabs + Panel.textWidth(UIFont.Small, t("Tab" .. tab, tab)) + 24 end
    local w = math.max(920, tabs + 40)
    local h = math.max(600, math.floor(Panel.fontHeight(UIFont.Medium) * 30))
    return math.min(w, screenW - 40), math.min(h, screenH - 80)
end

function Window:new(x, y)
    local w, h = Panel.windowSize()
    local o = ISCollapsableWindow.new(self, x, y, w, h)
    o.title = t("PanelTitle", "Settlement")
    o.resizable = false
    o.tab = "Members"
    o.selected = {}
    return o
end

-- { id, title key, fallback, alts = other titles it may show (sized to the widest) }
BUTTONS = {
    Members = { { "follow", "Role_follow", "Follow me" }, { "idle", "Role_idle", "Free time" },
        { "orders", "OrdersButton", "Orders..." }, { "find", "FindOnMap", "Find on the map" },
        { "runPoint", "RunToPoint", "Run to a map point..." },
        { "repeat", "RepeatOn", "Repeat runs: on", alts = { { "RepeatOff", "Repeat runs: off" } } },
        { "dismiss", "Dismiss", "Send away" } },
    Relations = { { "mediate", "MediateButton", "Make peace" } },
    Territory = { { "addOwner", "AddOwner", "Add co-owner..." }, { "removeOwner", "RemoveOwner", "Remove co-owner" },
        { "leave", "LeaveSettlement", "Leave the settlement", alts = { { "AbandonSettlement", "Abandon the settlement" } } },
        { "borders", "ShowBorders", "Show the borders" }, { "markArea", "ToolBtnArea", "Mark an area" },
        { "editAreas", "ToolBtnEdit", "Change areas" }, { "markFarm", "ToolBtnFarm", "Farm plot" },
        { "markDump", "ToolBtnDump", "Dump for bodies" } },
    Runs = { { "map", "ShowOnMap", "Show on the map" } },
    Guide = { { "hints", "HintsOn", "Hints: on", alts = { { "HintsOff", "Hints: off" } } },
        { "popups", "Popups_important", "Pop-ups: important only",
            alts = { { "Popups_all", "Pop-ups: everything" }, { "Popups_none", "Pop-ups: none" } } },
        { "hud", "HudOn", "Button on screen: shown", alts = { { "HudOff", "Button on screen: hidden" } } },
        { "resetHints", "ResetHints", "Show hints again" } },
}

function Window:createChildren()
    ISCollapsableWindow.createChildren(self)
    local th = self:titleBarHeight()
    self.tabs = ISTabPanel:new(0, th, self.width, self.height - th)
    self.tabs:initialise()
    self:addChild(self.tabs)
    local tabH = tonumber(self.tabs.tabHeight) or 24
    self.views = {}
    for _, tab in ipairs(Panel.TABS) do
        local view = View:new(0, tabH, self.width, self.height - th - tabH, self, tab)
        view:initialise()
        view:instantiate()
        self.tabs:addView(t("Tab" .. tab, tab), view)
        self.views[tab] = view
    end
    self:refresh()
end

-- the tab panel switches views itself; we notice the switch here
function Window:prerender()
    ISCollapsableWindow.prerender(self)
    local active
    pcall(function() active = self.tabs:getActiveView() end)
    if active ~= nil and active.tab ~= nil and active.tab ~= self.tab then self:onTab(active.tab) end
end

function Window:onTab(tab)
    self.tab = tab
    if tab == "Stores" or tab == "Members" or tab == "Relations" then send("detail") end
    self:refresh()
end

function Window:onSelect(tab, item)
    self.selected[tab] = item
    self:refresh()
end

function Window:selectedMember()
    local uid = self.selected.Members
    return uid ~= nil and State.member(uid) or nil, uid
end

function Window:onAction(button)
    local id = button.internal
    if button.tab == "Guide" then return self:onGuideAction(id) end
    local view, uid = self:selectedMember()
    local territory = State.territory(State.settlementOf(Client.localPlayer()))
    if button.tab == "Members" then
        if view == nil then return end
        if id == "dismiss" then
            Panel.confirm(t("ConfirmDismiss", "Send {name} away for good?", { name = view.name or "?" }), function()
                send("dismiss", { uid = uid })
            end)
        elseif id == "orders" then
            if ISContextMenu == nil then return end
            local menu = ISContextMenu.get(0, getMouseX(), getMouseY())
            ZS.ContextMenu.fillRoles(menu, uid, view, State.territory(view.sid))
        elseif id == "find" then
            ZS.Map.find(uid)
        elseif id == "runPoint" then
            ZS.Map.pickRun(uid)
        elseif id == "repeat" then
            send("runRepeat", { uid = uid, on = not Panel.repeats(view) })
        else
            send("setRole", { uid = uid, role = id, params = {} })
        end
    elseif button.tab == "Relations" then
        local pair = self.selected.Relations
        if id == "mediate" and pair ~= nil then send("mediate", { uid = pair.a, other = pair.b }) end
    elseif button.tab == "Territory" and territory ~= nil then
        if id == "addOwner" then
            Panel.prompt(t("AddOwnerPrompt", "Username of the new co-owner:"), function(name)
                send("addOwner", { name = name })
            end)
        elseif id == "removeOwner" then
            local name = self.selected.Territory
            if name ~= nil then send("removeOwner", { name = name }) end
        elseif id == "leave" then
            if Panel.isFounder(territory) then
                Panel.confirm(t("ConfirmAbandon", "Abandon the settlement? Everyone living here leaves."), function()
                    send("abandon")
                end)
            else
                Panel.confirm(t("ConfirmLeave", "Leave this settlement?"), function() send("leaveSettlement") end)
            end
        elseif id == "borders" then
            if ZS.ClaimTool ~= nil then ZS.ClaimTool.showMine() end
        elseif id == "markArea" or id == "editAreas" or id == "markFarm" or id == "markDump" then
            local mode = id == "markArea" and "area" or id == "editAreas" and "edit" or id == "markDump" and "dump" or "farm"
            if ZS.ClaimTool ~= nil then ZS.ClaimTool.start(mode) end
        end
    elseif button.tab == "Runs" and territory ~= nil then
        local c = ZS.Territory.center(territory.rects or {})
        ZS.Map.open(c and c.x, c and c.y)
    end
end

local POPUP_NEXT = { important = "all", all = "none", none = "important" }

function Window:onGuideAction(id)
    local prefs = Client.prefs()
    if id == "hints" then
        ZS.Guide.setHints(prefs.hintsOff == true)
    elseif id == "popups" then
        prefs.popups = POPUP_NEXT[Client.popupMode()]
    elseif id == "hud" then
        ZS.Hud.setButton(prefs.hideButton == true)
    elseif id == "resetHints" then
        ZS.Guide.reset()
    end
    self:refresh()
end

function Panel.isFounder(territory)
    local player = Client.localPlayer()
    return territory ~= nil and player ~= nil and territory.founder ~= nil and territory.founder == ZS.ownerKey(player)
end

-- does this supply runner go out again by themselves?
function Panel.repeats(view)
    return view ~= nil and not (view.params ~= nil and view.params.repeatRuns == false)
end

local function membersOf(sid)
    local result = {}
    for _, uid in ipairs(ZS.keys(State.members)) do
        local view = State.members[uid]
        if view.sid == sid then result[#result + 1] = view end
    end
    table.sort(result, function(a, b) return tostring(a.name) < tostring(b.name) end)
    return result
end

local function moodText(mood)
    return t("Mood_" .. tostring(mood), ({ good = "content", ok = "uneasy", bad = "miserable" })[mood] or "?")
end

local function detailOf(uid)
    local detail = Client.detail
    if detail == nil then return nil end
    for _, row in ipairs(detail.members or {}) do if row.uid == uid then return row end end
    return nil
end

function Window:memberText(view)
    local lines = {}
    lines[#lines + 1] = " <SIZE:large> " .. tostring(view.name) .. " <LINE> <SIZE:medium> "
    local role = ZS.ContextMenu.roleLabel(view.role or "idle")
    if view.role == "scavenger" and view.params and view.params.supply then
        role = role .. " (" .. ZS.ContextMenu.supplyLabel(view.params.supply) .. ")"
    end
    lines[#lines + 1] = t("Role", "Orders") .. ": " .. role .. " <LINE> "
    if view.smart then
        lines[#lines + 1] = t("SmartMode", "Laya: smart settlement mode") .. " <LINE> "
        local info = view.smartInfo or {}
        local context = view.contextPlan or view.contextLast
        if context then lines[#lines+1] = t('Context','Nearby reasoning') .. ': '
            .. t('Context_' .. context.action,context.action) .. ' <LINE> ' end
        local mind = info.mind or {}
        if mind.intent then
            lines[#lines + 1] = t("MindIntent", "Personal intention") .. ": "
                .. t("Mind_" .. mind.intent.kind, mind.intent.kind) .. " - "
                .. t("MindStep_" .. mind.intent.step, mind.intent.step) .. " <LINE> "
        end
        for _, belief in ipairs(mind.knowledge or {}) do
            lines[#lines + 1] = t("MindKnowledge", "Known report") .. ": "
                .. t("Rumor_" .. tostring(belief.topic), belief.topic or "?") .. "; "
                .. t("MindBasis_" .. tostring(belief.basis), belief.basis or "?") .. "; "
                .. tostring(belief.confidence or 0) .. "% <LINE> "
        end
        lines[#lines + 1] = t("SmartState", "Planner") .. ": " .. t("SmartState_" .. tostring(info.state), info.state or "?")
            .. " - " .. t("SmartReason_" .. tostring(info.reason), info.reason or "?") .. " <LINE> "
        if info.task then
            local task = info.task
            lines[#lines + 1] = t("SmartTask", "Task") .. ": " .. t("SmartTask_" .. task.kind, task.kind)
                .. " (" .. tostring(task.done or 0) .. "/" .. tostring(task.goal or 1) .. ") <LINE> "
            lines[#lines + 1] = t("SmartBasis", "Task basis") .. ": " .. t("SmartReason_" .. task.reason, task.reason)
                .. "; " .. t("SmartPriority", "priority") .. " " .. task.priority .. " <LINE> "
        end
        if info.last then
            lines[#lines + 1] = t("SmartLast", "Last result") .. ": " .. t("SmartTask_" .. info.last.kind, info.last.kind)
                .. " - " .. t("SmartResult_" .. info.last.result, info.last.result)
                .. (info.last.goal and (" " .. tostring(info.last.done or 0) .. "/" .. info.last.goal) or "")
                .. " (" .. t("SmartReason_" .. info.last.reason, info.last.reason) .. ") <LINE> "
        end
    end
    lines[#lines + 1] = t("Status", "Status") .. ": " .. t("Status_" .. tostring(view.status),
        STATUS[view.status] or tostring(view.status)) .. " <LINE> "
    if view.run ~= nil and view.run.state ~= nil then
        lines[#lines + 1] = t("Run", "Supply run") .. ": " .. t("Run_" .. view.run.state, view.run.state) .. " <LINE> "
        if view.run.fork ~= nil then
            lines[#lines + 1] = " <RGB:1,0.8,0.4> " .. ZS.ContextMenu.forkText(view) .. " <RGB:1,1,1> <LINE> "
        elseif view.run.state == "trapped" then
            lines[#lines + 1] = " <RGB:1,0.4,0.4> " .. ZS.ContextMenu.trappedText(view) .. " <RGB:1,1,1> <LINE> "
        end
    end
    lines[#lines + 1] = t("Mood", "Mood") .. ": " .. moodText(view.mood) .. " <LINE> "
    if view.exhausted or view.tired == "exhausted" then
        lines[#lines + 1] = " <RGB:1,0.5,0.4> " .. t("Exhausted", "Worn out: sleeping it off, work waits.") .. " <RGB:1,1,1> <LINE> "
    elseif view.tired == "tired" then
        lines[#lines + 1] = " <RGB:1,0.8,0.4> " .. t("Tired", "Tired: works worse, give them a rest.") .. " <RGB:1,1,1> <LINE> "
    end
    if view.formerLeader then
        lines[#lines + 1] = t("FormerLeader", "Used to lead their own group.") .. " <LINE> "
    end
    local detail = detailOf(view.uid)
    if detail ~= nil then
        lines[#lines + 1] = t("Morale", "Morale") .. ": " .. tostring(detail.morale) .. "  "
            .. t("Loyalty", "Loyalty") .. ": " .. tostring(detail.loyalty) .. " <LINE> "
        local needs = detail.needs or {}
        lines[#lines + 1] = t("Food", "Food") .. ": " .. ZS.round(needs.food or 0) .. "  "
            .. t("Water", "Water") .. ": " .. ZS.round(needs.water or 0) .. "  "
            .. t("Rest", "Rest") .. ": " .. ZS.round(needs.rest or 0) .. " <LINE> "
        if detail.skills ~= nil and #detail.skills > 0 then
            local parts = {}
            for index, row in ipairs(detail.skills) do
                if index > 3 then break end
                parts[#parts + 1] = Panel.skillLabel(row.name) .. " " .. tostring(row.v)
                    .. " (" .. t("SkillLevel_" .. tostring(row.level), row.level) .. ")"
            end
            lines[#lines + 1] = t("Skills", "Good at") .. ": " .. table.concat(parts, ", ") .. " <LINE> "
        end
        if detail.memories ~= nil and #detail.memories > 0 then
            -- one colour a line: the rich text eats the spaces around a colour change
            local lang = ZS.clientLanguage()
            local good, bad = {}, {}
            for index, row in ipairs(detail.memories) do
                if index > 4 then break end
                local text = ZS.Lines.pick(lang, "m_" .. tostring(row.k), { name = row.name or "?" }, 0) or row.k
                local list = row.v >= 0 and good or bad
                list[#list + 1] = text
            end
            if #good > 0 then
                lines[#lines + 1] = " <RGB:0.6,1,0.6> " .. t("MemoriesGood", "Glad about") .. ": " .. table.concat(good, ", ")
                    .. " <RGB:1,1,1> <LINE> "
            end
            if #bad > 0 then
                lines[#lines + 1] = " <RGB:1,0.6,0.6> " .. t("MemoriesBad", "Weighs on them") .. ": " .. table.concat(bad, ", ")
                    .. " <RGB:1,1,1> <LINE> "
            end
        end
        if detail.traits ~= nil and #detail.traits > 0 then
            local words = {}
            for _, word in ipairs(detail.traits) do words[#words + 1] = t("Trait_" .. word, word) end
            lines[#lines + 1] = t("Traits", "Seems") .. ": " .. table.concat(words, ", ") .. " <LINE> "
        end
        if detail.exact ~= nil then
            local e = detail.exact
            lines[#lines + 1] = " <RGB:1,0.6,0.6> [admin] motive=" .. tostring(e.motive) .. " phase="
                .. tostring(e.plan and e.plan.phase) .. " plan=" .. tostring(e.plan and ZS.round(e.plan.progress or 0))
                .. " <LINE> "
        end
    end
    if view.deal ~= nil then
        lines[#lines + 1] = " <RGB:1,0.6,0.3> " .. t("DealPending", "Offers a deal: their crew's hideout for their freedom.")
            .. " <RGB:1,1,1> <LINE> "
    elseif view.suspect then
        lines[#lines + 1] = " <RGB:1,0.8,0.4> " .. t("Suspect", "Something about them feels off.") .. " "
            .. t("Evidence", "Evidence: {n}", { n = view.evidence or 0 }) .. " <RGB:1,1,1> <LINE> "
    end
    lines[#lines + 1] = self:lifeText(view, detail)
    return table.concat(lines)
end

local BOND_COLOUR = { couple = "1,0.7,0.85", family = "1,0.7,0.85", friends = "0.6,1,0.6", warm = "0.8,1,0.8",
    tense = "1,0.8,0.6", rivals = "1,0.5,0.5" }

-- bites, requests, who they love and who they cannot stand
function Window:lifeText(view, detail)
    local lines = {}
    if view.bitten then
        lines[#lines + 1] = " <RGB:1,0.3,0.3> " .. t("Bitten", "Bitten. There is no cure.") .. " <RGB:1,1,1> <LINE> "
    elseif view.sick then
        lines[#lines + 1] = " <RGB:1,0.7,0.4> " .. t("Sick", "Looks unwell.") .. " <RGB:1,1,1> <LINE> "
    end
    if view.deputy then lines[#lines + 1] = t("Deputy", "Has a say in how things are run.") .. " <LINE> " end
    local territory = State.territory(view.sid)
    if territory ~= nil and territory.challenge ~= nil and territory.challenge.uid == view.uid then
        lines[#lines + 1] = " <RGB:1,0.8,0.4> " .. t("Challenger", "Wants to lead the settlement.") .. " <RGB:1,1,1> <LINE> "
    end
    if view.request ~= nil then
        lines[#lines + 1] = t("Request", "Request") .. ": " .. ZS.ContextMenu.requestText(view.request) .. " <LINE> "
    end
    if detail ~= nil and detail.bonds ~= nil and #detail.bonds > 0 then
        local close, odds = {}, {}
        for _, row in ipairs(detail.bonds) do
            local list = (row.kind == "tense" or row.kind == "rivals") and odds or close
            list[#list + 1] = tostring(row.name) .. " (" .. t("Bond_" .. row.kind, row.kind) .. ")"
        end
        if #close > 0 then
            lines[#lines + 1] = " <RGB:" .. BOND_COLOUR.friends .. "> " .. t("BondsClose", "Close to") .. ": "
                .. table.concat(close, ", ") .. " <RGB:1,1,1> <LINE> "
        end
        if #odds > 0 then
            lines[#lines + 1] = " <RGB:" .. BOND_COLOUR.rivals .. "> " .. t("BondsOdds", "At odds with") .. ": "
                .. table.concat(odds, ", ") .. " <RGB:1,1,1> <LINE> "
        end
    end
    return table.concat(lines)
end

function Window:territoryText(territory)
    local lines = { " <SIZE:large> " .. tostring(territory.name or "") .. " <LINE> <SIZE:medium> " }
    lines[#lines + 1] = Panel.missingText(territory, membersOf(territory.sid)) .. " <LINE> "
    if territory.smartBoard then
        lines[#lines + 1] = t("SmartNeeds", "Shared priorities") .. ": <LINE> "
        for _, plan in ipairs(territory.smartBoard.priorities or {}) do
            lines[#lines + 1] = t("SmartTask_" .. plan.kind, plan.kind) .. " - " .. plan.priority .. " <LINE> "
        end
        lines[#lines + 1] = t("SmartReserved", "Reserved targets") .. ": " .. tostring(territory.smartBoard.reserved or 0) .. " <LINE> "
        for _, role in ipairs(ZS.keys(territory.smartBoard.blocked or {})) do
            local reason = territory.smartBoard.blocked[role]
            lines[#lines + 1] = ZS.ContextMenu.roleLabel(role) .. ": " .. t("SmartReason_" .. reason, reason) .. " <LINE> "
        end
    end
    lines[#lines + 1] = t("Owners", "Owners") .. ": " .. table.concat(ZS.keys(territory.owners), ", ") .. " <LINE> "
    local tier = ZS.Lines.pick(ZS.clientLanguage(), "fame_" .. tostring(territory.fameTier or "unknown"), nil, 0) or ""
    lines[#lines + 1] = t("Fame", "Fame") .. ": " .. tier .. " (" .. tostring(territory.fame or 0) .. ") <LINE> "
    if territory.alert == "raid" then
        lines[#lines + 1] = " <RGB:1,0.4,0.4> " .. t("AlertRaid", "Under attack!") .. " <RGB:1,1,1> <LINE> "
    elseif territory.alert == "watchers" then
        lines[#lines + 1] = " <RGB:1,0.8,0.4> " .. t("AlertWatchers", "Strangers are watching the settlement.")
            .. " <RGB:1,1,1> <LINE> "
    end
    local ultimatum = territory.ultimatum
    if ultimatum ~= nil then
        lines[#lines + 1] = " <RGB:1,0.6,0.4> " .. t("Ultimatum", "{from}: either {against} goes or I do!",
            { from = ultimatum.fromName or "?", against = ultimatum.againstName or "?" }) .. " <RGB:1,1,1> <LINE> "
    end
    local challenge = territory.challenge
    if challenge ~= nil then
        lines[#lines + 1] = " <RGB:1,0.8,0.4> " .. t("Challenge_" .. tostring(challenge.stage), "{name} wants to lead.",
            { name = challenge.name or "?" }) .. " <RGB:1,1,1> <LINE> "
    end
    local guests = {}
    for _, uid in ipairs(ZS.keys(State.visitors)) do
        local guest = State.visitors[uid]
        if guest.sid == territory.sid then
            guests[#guests + 1] = t("Visitor_" .. tostring(guest.kind), "Stranger")
                .. " " .. tostring(guest.name or "?")
        end
    end
    if #guests > 0 then lines[#lines + 1] = t("Guests", "At the gate") .. ": " .. table.concat(guests, ", ") .. " <LINE> " end
    lines[#lines + 1] = t("AreaUsage", "Size: {area} of {max} tiles, areas: {n} of {m}", {
        area = territory.area or ZS.Territory.unionArea(territory.rects or {}),
        max = territory.maxArea or ZS.getNumber("MaxTerritoryArea"),
        n = #(territory.rects or {}), m = territory.maxRects or ZS.getNumber("MaxRects") }) .. " <LINE> "
    for index, rect in ipairs(territory.rects or {}) do
        lines[#lines + 1] = t("Area", "Area") .. " " .. index .. ": " .. rect.x1 .. "," .. rect.y1 .. " - "
            .. rect.x2 .. "," .. rect.y2 .. " (" .. (rect.x2 - rect.x1 + 1) .. " x " .. (rect.y2 - rect.y1 + 1) .. ") <LINE> "
    end
    lines[#lines + 1] = Panel.buildingsText(territory.buildings)
    lines[#lines + 1] = t("Posts", "Guard posts") .. ": " .. #(territory.posts or {}) .. " <LINE> "
    lines[#lines + 1] = t("StorageCount", "Storage containers") .. ": " .. #(territory.storage or {}) .. " <LINE> "
    local containers = territory.buildings and tonumber(territory.buildings.containers)
    if containers ~= nil then
        lines[#lines + 1] = t("StorageAll", "Containers on the territory") .. ": " .. containers .. " <LINE> "
    end
    lines[#lines + 1] = t("FarmPlots", "Farm plots") .. ": " .. #(territory.farmPlots or {}) .. " <LINE> "
    local dump = territory.dump
    if dump ~= nil then
        lines[#lines + 1] = t("DumpSet", "Dump for bodies") .. ": " .. dump.x1 .. "," .. dump.y1 .. " - " .. dump.x2 .. ","
            .. dump.y2 .. " <LINE> "
    end
    if territory.quarantine ~= nil then lines[#lines + 1] = t("QuarantineSet", "Quarantine spot: marked") .. " <LINE> " end
    lines[#lines + 1] = " <LINE> " .. t("HelpTerritory",
        "Right-click the ground or a container for the Settlement menu.") .. " <LINE> "
    lines[#lines + 1] = t("HelpExpand",
        "To make the settlement bigger, right-click the ground outside it: Settlement > Expand the settlement to here. Inside, the same menu moves the nearest edge.")
        .. " <LINE> "
    return table.concat(lines)
end

function Window:storesText()
    local detail = Client.detail
    if detail == nil then return t("Loading", "Loading...") end
    local e = detail.economy or {}
    local lines = {}
    lines[#lines + 1] = t("FoodDays", "Food left (days)") .. ": " .. string.format("%.1f", tonumber(e.foodDays) or 0) .. " <LINE> "
    lines[#lines + 1] = t("WaterDays", "Water left (days)") .. ": " .. string.format("%.1f", tonumber(e.waterDays) or 0) .. " <LINE> "
    if (tonumber(e.foodDebt) or 0) > 0 or (tonumber(e.waterDebt) or 0) > 0 then
        lines[#lines + 1] = " <RGB:1,0.6,0.4> " .. t("Debt", "Unpaid meals (storage out of reach)") .. ": "
            .. ZS.round(e.foodDebt or 0) .. " / " .. string.format("%.1f", tonumber(e.waterDebt) or 0) .. " <LINE> "
    end
    lines[#lines + 1] = t("Beds", "Beds") .. ": " .. tostring(detail.beds or 0) .. " <LINE> "
    if e.frozen then lines[#lines + 1] = t("Frozen", "Life is on hold while every owner is away.") .. " <LINE> " end
    return table.concat(lines)
end

function Panel.skillLabel(name)
    return ZS.Lines.label(ZS.clientLanguage(), "skill", name)
end

-- what the base is built of and what it gives (ZS_Buildings)
function Panel.buildingsText(b)
    if b == nil then return "" end
    -- what is there in green, what is not in grey: one colour a line (the rich text
    -- eats the spaces around a colour change)
    local have, lack = {}, {}
    local function mark(count, label)
        count = tonumber(count) or 0
        if count > 0 then
            have[#have + 1] = label .. (count > 1 and (" x" .. count) or "")
        else
            lack[#lack + 1] = label
        end
    end
    mark(b.beds, t("B_beds", "beds"))
    mark(b.stoves, t("B_stove", "kitchen"))
    mark(b.generatorsOn, t("B_generator", "generator running"))
    mark(b.collectors, t("B_collectors", "rain collectors"))
    -- a well is rare: shown when there is one, never as missing
    if (tonumber(b.wells) or 0) > 0 then mark(b.wells, t("B_well", "well")) end
    mark(b.radios, t("B_radio", "radio"))
    mark(b.workbenches, t("B_workbench", "workbench"))
    mark(b.infirmary and 1 or 0, t("B_infirmary", "infirmary"))
    local lines = {}
    if #have > 0 then
        lines[#lines + 1] = " <RGB:0.6,1,0.6> " .. t("Buildings", "The base") .. ": " .. table.concat(have, ", ")
            .. " <RGB:1,1,1> <LINE> "
    end
    if #lack > 0 then
        lines[#lines + 1] = " <RGB:0.7,0.7,0.7> " .. t("BuildingsLack", "Not yet") .. ": " .. table.concat(lack, ", ")
            .. " <RGB:1,1,1> <LINE> "
    end
    lines[#lines + 1] = t("Fence", "Fence around it") .. ": " .. tostring(b.fence or 0) .. "%  "
        .. t("Boarded", "Windows boarded") .. ": " .. tostring(b.boarded or 0) .. "/" .. tostring(b.windows or 0) .. " <LINE> "
    local mess = b.mess
    if type(mess) == "table" and (tonumber(mess.total) or 0) > 0 then
        lines[#lines + 1] = t("Mess", "To clean up: bodies {bodies}, stains {stains}, trash {trash}, graffiti {graffiti}",
            { bodies = mess.corpses or 0, stains = mess.stains or 0, trash = mess.trash or 0, graffiti = mess.graffiti or 0 })
            .. " <LINE> "
    end
    return table.concat(lines)
end

local function stamp(hours)
    local day = math.floor((tonumber(hours) or 0) / 24)
    local hour = math.floor((tonumber(hours) or 0) % 24)
    return string.format("%s %d, %02d:00", t("Day", "Day"), day, hour)
end

-- what needs an answer, who is waiting for help, what people heard, how the runs went
function Window:runsText(territory)
    local Menu = ZS.ContextMenu
    local lang = ZS.clientLanguage()
    local lines = {}
    local forks, trapped, out = {}, {}, {}
    for _, view in ipairs(Menu.settlersOf(territory.sid)) do
        local run = view.run
        if run ~= nil and run.fork ~= nil then forks[#forks + 1] = view end
        if run ~= nil and run.state == "trapped" then trapped[#trapped + 1] = view end
        if run ~= nil and run.state ~= "idle" and run.state ~= "cooldown" and run.state ~= "trapped" then
            out[#out + 1] = view
        end
    end
    if #forks > 0 then
        lines[#lines + 1] = " <RGB:1,0.8,0.4> <SIZE:large> " .. t("Forks", "Waiting for your answer") .. " <SIZE:medium> <RGB:1,1,1> <LINE> "
        for _, view in ipairs(forks) do lines[#lines + 1] = " - " .. Menu.forkText(view) .. " <LINE> " end
    end
    if #trapped > 0 then
        lines[#lines + 1] = " <RGB:1,0.4,0.4> <SIZE:large> " .. t("TrappedTitle", "Trapped out there") .. " <SIZE:medium> <RGB:1,1,1> <LINE> "
        for _, view in ipairs(trapped) do lines[#lines + 1] = " - " .. Menu.trappedText(view) .. " <LINE> " end
    end
    if #forks > 0 or #trapped > 0 then
        lines[#lines + 1] = t("HelpRuns", "Answer and send help: right-click the ground, Settlement > Supply runs.") .. " <LINE> "
    end
    if #out > 0 then
        local parts = {}
        for _, view in ipairs(out) do
            local state = t("Run_" .. view.run.state, view.run.state)
            if view.run.rumor ~= nil then state = state .. ", " .. t("RunRumor", "after a rumor") end
            if view.run.rescue ~= nil then state = state .. ", " .. t("RunRescue", "to rescue {name}", { name = view.run.rescue }) end
            parts[#parts + 1] = tostring(view.name) .. " (" .. state .. ")"
        end
        lines[#lines + 1] = t("OutNow", "Out now") .. ": " .. table.concat(parts, ", ") .. " <LINE> "
    end
    local rumors = territory.rumors or {}
    if #rumors > 0 then
        lines[#lines + 1] = " <LINE> <SIZE:large> " .. t("Rumors", "Rumors") .. " <SIZE:medium> <LINE> "
        for _, rumor in ipairs(rumors) do
            local from = rumor.from and (" (" .. tostring(rumor.from) .. ")") or ""
            lines[#lines + 1] = " - " .. Menu.rumorText(rumor) .. from .. " <LINE> "
        end
    end
    local reports = territory.reports or {}
    if #reports > 0 then
        lines[#lines + 1] = " <LINE> <SIZE:large> " .. t("Reports", "Run reports") .. " <SIZE:medium> <LINE> "
        for i = #reports, 1, -1 do
            local report = reports[i]
            lines[#lines + 1] = " <RGB:0.8,0.9,1> " .. stamp(report.h) .. "  " .. tostring(report.name) .. " <RGB:1,1,1> <LINE> "
            for _, row in ipairs(report.lines or {}) do
                lines[#lines + 1] = "   " .. (ZS.Lines.pick(lang, row.k, row.v or {}, 0) or tostring(row.k)) .. " <LINE> "
            end
        end
    end
    if #lines == 0 then return t("RunsEmpty", "No runs to report yet. Give someone the Supply runs order.") end
    return table.concat(lines)
end

function Window:journalText(sid)
    local entries = Client.journal[sid] or {}
    local lines = {}
    for i = #entries, math.max(1, #entries - 40), -1 do
        local entry = entries[i]
        local day = math.floor((tonumber(entry.h) or 0) / 24)
        local hour = math.floor((tonumber(entry.h) or 0) % 24)
        lines[#lines + 1] = string.format("%s %d, %02d:00  ", t("Day", "Day"), day, hour) .. Client.renderEntry(entry) .. " <LINE> "
    end
    if #lines == 0 then return t("JournalEmpty", "Nothing has happened yet.") end
    return table.concat(lines)
end

function Window:fillList(tab, rows)
    local view = self.views and self.views[tab]
    if view == nil or view.list == nil then return end
    view.list:clear()
    for _, row in ipairs(rows) do view.list:addItem(row.label, row.item) end
end

local function setText(view, text)
    if view == nil or view.text == nil then return end
    view.text.text = " <SIZE:medium> " .. text
    view.text:paginate()
end

local function enable(button, on)
    if button == nil then return end
    if button.setEnable ~= nil then button:setEnable(on) else button.enable = on end
end

function Window:refresh()
    if self.views == nil then return end
    local player = Client.localPlayer()
    local sid = State.settlementOf(player)
    local territory = sid and State.territory(sid)
    local view = self.views[self.tab]
    self:updateTitles(sid)
    if self.tab == "Guide" then
        for _, button in pairs(view.buttons) do button:setVisible(true) end
        self:refreshGuide(view)
        return
    end
    if territory == nil then
        for _, tab in ipairs(Panel.TABS) do
            if tab ~= "Guide" then
                setText(self.views[tab], t("NoSettlement",
                    "You have no settlement. Right-click a building: Settlement > Found a settlement, or right-click the ground: "
                    .. "Settlement > Found a settlement: mark an area with the mouse.")
                    .. " <LINE> <LINE> " .. t("SeeGuide", "The Guide tab has the first steps."))
                for _, button in pairs(self.views[tab].buttons) do button:setVisible(false) end
            end
        end
        return
    end
    for _, button in pairs(view.buttons) do button:setVisible(true) end
    if self.tab == "Members" then
        local members = membersOf(sid)
        local rows = {}
        local tags = view.list and view.list.tagsByUid or {}
        for _, member in ipairs(members) do
            tags[member.uid] = Panel.memberTags(member, territory)
            local label = tostring(member.name) .. "  -  " .. ZS.ContextMenu.roleLabel(member.role or "idle")
            rows[#rows + 1] = { label = label, item = member.uid }
        end
        self:fillList("Members", rows)
        local selected = self:selectedMember()
        if selected == nil and #members > 0 then
            self.selected.Members = members[1].uid
            selected = members[1]
        end
        setText(view, selected and self:memberText(selected)
            or t("NoMembers", "Nobody lives here yet. Talk to survivors to invite them."))
        for id, button in pairs(view.buttons) do button:setVisible(selected ~= nil) end
        local runner = selected ~= nil and selected.role == "scavenger"
        if view.buttons["repeat"] ~= nil then
            view.buttons["repeat"]:setVisible(runner)
            view.buttons["repeat"].title = Panel.repeats(selected) and t("RepeatOn", "Repeat runs: on")
                or t("RepeatOff", "Repeat runs: off")
        end
    elseif self.tab == "Relations" then
        local pairsList = Panel.relationPairs(Client.detail, sid)
        local rows = {}
        for _, pair in ipairs(pairsList) do
            rows[#rows + 1] = { label = pair.an .. " - " .. pair.bn .. ": " .. t("Bond_" .. pair.kind, pair.kind), item = pair }
        end
        self:fillList("Relations", rows)
        local pick = self.selected.Relations
        setText(view, Panel.relationsText(pairsList, pick, territory))
        enable(view.buttons.mediate, pick ~= nil and pick.kind == "rivals")
    elseif self.tab == "Territory" then
        local rows = {}
        for _, row in ipairs(Panel.owners(territory)) do rows[#rows + 1] = { label = row.label, item = row.name } end
        self:fillList("Territory", rows)
        setText(view, self:territoryText(territory))
        local name = self.selected.Territory
        local removable = name ~= nil and name ~= territory.founder and not (territory.safehouseOwners or {})[name]
        enable(view.buttons.removeOwner, removable == true)
        if view.buttons.leave ~= nil then
            view.buttons.leave.title = Panel.isFounder(territory) and t("AbandonSettlement", "Abandon the settlement")
                or t("LeaveSettlement", "Leave the settlement")
        end
    elseif self.tab == "Stores" then
        setText(view, self:storesText())
    elseif self.tab == "Runs" then
        setText(view, self:runsText(territory))
    else
        setText(view, self:journalText(sid))
        Client.markRead(sid)
    end
end

-- the Journal tab counts what has not been read
function Window:updateTitles(sid)
    if self.tabs == nil or self.views == nil then return end
    local unread = Client.unreadOf(sid)
    local title = t("TabJournal", "Journal")
    if unread > 0 and self.tab ~= "Journal" then title = title .. " (" .. unread .. ")" end
    Panel.setTabTitle(self.tabs, self.views.Journal, title)
end

function Panel.setTabTitle(tabs, view, title)
    for _, row in ipairs(tabs.viewList or tabs.views or {}) do
        if row.view == view and row.name ~= title then
            row.name = title
            pcall(function()
                row.tabWidth = getTextManager():MeasureStringX(tabs.tabFont or UIFont.Small, title) + (tabs.tabPadX or 20)
            end)
        end
    end
end

function Window:refreshGuide(view)
    local prefs = Client.prefs()
    local b = view.buttons
    if b.hints ~= nil then b.hints.title = prefs.hintsOff and t("HintsOff", "Hints: off") or t("HintsOn", "Hints: on") end
    if b.popups ~= nil then
        local mode = Client.popupMode()
        b.popups.title = t("Popups_" .. mode, ({ important = "Pop-ups: important only", all = "Pop-ups: everything",
            none = "Pop-ups: none" })[mode])
    end
    if b.hud ~= nil then
        b.hud.title = prefs.hideButton and t("HudOff", "Button on screen: hidden") or t("HudOn", "Button on screen: shown")
    end
    setText(view, Panel.guideText())
end

-- first steps, the switches, every hint seen so far
function Panel.guideText()
    local Guide = ZS.Guide
    local lines = {}
    local current = Guide.updateSteps()
    lines[#lines + 1] = " <SIZE:large> " .. t("FirstSteps", "First steps") .. " <SIZE:medium> <LINE> "
    for _, step in ipairs(Guide.STEPS) do
        if Guide.stepDone(step.id) then
            lines[#lines + 1] = " <RGB:0.6,1,0.6> [x] " .. Guide.stepTitle(step.id) .. " <RGB:1,1,1> <LINE> "
        elseif step.id == current then
            lines[#lines + 1] = " <RGB:1,0.85,0.5> [ ] " .. Guide.stepTitle(step.id) .. " <RGB:1,1,1> <LINE> "
            lines[#lines + 1] = " <INDENT:24> " .. Guide.text("step_" .. step.id) .. " <INDENT:0> <LINE> "
        else
            lines[#lines + 1] = " <RGB:0.7,0.7,0.7> [ ] " .. Guide.stepTitle(step.id) .. " <RGB:1,1,1> <LINE> "
        end
    end
    if current == nil then lines[#lines + 1] = Guide.text("steps_done") .. " <LINE> " end
    lines[#lines + 1] = " <LINE> " .. t("GuideKey", "This window: {key}, or the house button on the left.",
        { key = Guide.keyName() }) .. " <LINE> "
    if ZS.get("Tutorial") == false then
        lines[#lines + 1] = " <RGB:0.7,0.7,0.7> " .. t("HintsServerOff", "Hints are turned off on this server.")
            .. " <RGB:1,1,1> <LINE> "
    end
    local seen = Guide.seenList()
    if #seen > 0 then
        lines[#lines + 1] = " <LINE> <SIZE:large> " .. t("HintsSeen", "Hints so far") .. " <SIZE:medium> <LINE> "
        for i = #seen, 1, -1 do
            lines[#lines + 1] = " - " .. Guide.text(seen[i]) .. " <LINE> "
        end
    end
    return table.concat(lines)
end

-- what is up with a settler, as short coloured words under their name
Panel.TAGS = {
    trapped = { "trapped", { 1, 0.35, 0.35 } }, fork = { "needs an answer", { 1, 0.75, 0.3 } },
    bitten = { "bitten", { 1, 0.35, 0.35 } }, sick = { "unwell", { 1, 0.7, 0.4 } }, hurt = { "hurt", { 1, 0.5, 0.4 } },
    deal = { "offers a deal", { 1, 0.6, 0.3 } }, challenger = { "wants to lead", { 1, 0.75, 0.3 } },
    request = { "asks for something", { 0.85, 0.6, 1 } }, suspect = { "suspicious", { 1, 0.8, 0.4 } },
    exhausted = { "worn out", { 1, 0.6, 0.4 } }, tired = { "tired", { 1, 0.85, 0.4 } },
    away = { "on a run", { 0.6, 0.8, 1 } }, unhappy = { "unhappy", { 1, 0.6, 0.6 } },
    riding = { "in the car", { 0.6, 0.8, 1 } },
}

function Panel.memberTags(view, territory)
    local keys = {}
    local run = view.run
    if run ~= nil and run.state == "trapped" then keys[#keys + 1] = "trapped" end
    if run ~= nil and run.fork ~= nil then keys[#keys + 1] = "fork" end
    if view.bitten then keys[#keys + 1] = "bitten" elseif view.sick then keys[#keys + 1] = "sick" end
    if view.hurt then keys[#keys + 1] = "hurt" end
    if view.deal ~= nil then keys[#keys + 1] = "deal" end
    if territory ~= nil and territory.challenge ~= nil and territory.challenge.uid == view.uid then
        keys[#keys + 1] = "challenger"
    end
    if view.request ~= nil then keys[#keys + 1] = "request" end
    if view.suspect and view.deal == nil then keys[#keys + 1] = "suspect" end
    if view.exhausted or view.tired == "exhausted" then
        keys[#keys + 1] = "exhausted"
    elseif view.tired == "tired" then
        keys[#keys + 1] = "tired"
    end
    if view.status == "away" or (run ~= nil and run.state ~= nil and run.state ~= "idle" and run.state ~= "cooldown"
            and run.state ~= "trapped") then
        keys[#keys + 1] = "away"
    end
    if view.riding then keys[#keys + 1] = "riding" end
    if view.mood == "bad" then keys[#keys + 1] = "unhappy" end
    local result = {}
    for _, key in ipairs(keys) do
        local tag = Panel.TAGS[key]
        result[#result + 1] = { key = key, text = t("Tag_" .. key, tag[1]), color = tag[2] }
    end
    return result
end

function Panel.drawMemberRow(list, y, item, alt)
    local h = list.itemheight
    local ok, err = pcall(Panel.drawMemberLines, list, y, item, h)
    if not ok and not Panel.drawError then
        Panel.drawError = true
        ZS.log("members list draw failed:", err)
    end
    return y + h
end

function Panel.drawMemberLines(list, y, item, h)
    local w = list:getWidth()
    if list.selected == item.index then list:drawRect(0, y, w, h - 1, 0.3, 0.7, 0.35, 0.15) end
    list:drawRectBorder(0, y, w, h, 0.15, 1, 1, 1)
    list:drawText(tostring(item.text), 8, y + 4, 1, 1, 1, 1, UIFont.Medium)
    local x, tagY = 8, y + 6 + Panel.fontHeight(UIFont.Medium)
    for _, tag in ipairs(list.tagsByUid and list.tagsByUid[item.item] or {}) do
        local c = tag.color
        list:drawText(tag.text, x, tagY, c[1], c[2], c[3], 1, UIFont.Small)
        x = x + Panel.textWidth(UIFont.Small, tag.text) + 10
        if x > w - 20 then break end
    end
end

-- what the base still lacks (the Territory tab): { text, urgent }
function Panel.missing(territory, members)
    local result = {}
    local count = #(members or {})
    local function add(key, fallback, vars, urgent) result[#result + 1] = { key = key, text = t("Missing_" .. key, fallback, vars), urgent = urgent } end
    if territory.depot == nil and #(territory.storage or {}) == 0 then
        add("storage", "No storage: settlers have nothing to eat from, runners nowhere to bring their finds.", nil, true)
    end
    if territory.hearth == nil then add("hearth", "No home spot: settlers have nowhere to rest and eat.", nil, true) end
    if count > 0 and #(territory.posts or {}) == 0 then add("posts", "No guard post: guards have nowhere to stand.") end
    if territory.dump == nil then
        for _, member in ipairs(members or {}) do
            if member.role == "cleaner" then
                add("dump", "No dump: cleaners have nowhere to carry the bodies.")
                break
            end
        end
    end
    local b = territory.buildings
    if count > 0 and b ~= nil and b.beds ~= nil and (tonumber(b.beds) or 0) < count then
        add("beds", "Beds: {beds} for {n} people.", { beds = b.beds, n = count })
    end
    local food, water = tonumber(territory.foodDays), tonumber(territory.waterDays)
    if count > 0 and food ~= nil and food < 2 then
        add("food", "Food left for {days} days.", { days = string.format("%.1f", food) }, food < 1)
    end
    if count > 0 and water ~= nil and water < 2 then
        add("water", "Water left for {days} days.", { days = string.format("%.1f", water) }, water < 1)
    end
    return result
end

function Panel.missingText(territory, members)
    local list = Panel.missing(territory, members)
    if #list == 0 then
        return " <RGB:0.6,1,0.6> " .. t("NothingMissing", "Nothing urgent is missing.") .. " <RGB:1,1,1> <LINE> "
    end
    local lines = { " <RGB:1,0.85,0.5> " .. t("MissingTitle", "What the settlement lacks") .. ": <RGB:1,1,1> <LINE> " }
    for _, row in ipairs(list) do
        lines[#lines + 1] = (row.urgent and " <RGB:1,0.5,0.4> " or " <RGB:1,0.85,0.5> ") .. " - " .. row.text
            .. " <RGB:1,1,1> <LINE> "
    end
    return table.concat(lines)
end

-- co-owners: the founder, those added by name, those of the safehouse
function Panel.owners(territory)
    local rows = {}
    for _, name in ipairs(ZS.keys(territory.owners or {})) do
        local label = name
        if name == territory.founder then
            label = label .. " (" .. t("Founder", "founder") .. ")"
        elseif (territory.safehouseOwners or {})[name] then
            label = label .. " (" .. t("SafehouseOwner", "safehouse") .. ")"
        end
        rows[#rows + 1] = { name = name, label = label }
    end
    return rows
end

local KIND_ORDER = { couple = 1, family = 2, friends = 3, rivals = 4, tense = 5, warm = 6 }

-- every pair once, from the detail the server sent: { a, b, an, bn, kind }
function Panel.relationPairs(detail, sid)
    local result, seen = {}, {}
    if detail == nil or detail.sid ~= sid then return result end
    for _, row in ipairs(detail.members or {}) do
        local me = State.member(row.uid)
        for _, bond in ipairs(row.bonds or {}) do
            local a, b = row.uid, bond.uid
            if tostring(b) < tostring(a) then a, b = b, a end
            local key = tostring(a) .. "|" .. tostring(b)
            if not seen[key] then
                seen[key] = true
                local va, vb = State.member(a), State.member(b)
                result[#result + 1] = { a = a, b = b, kind = bond.kind,
                    an = tostring(va and va.name or (a == row.uid and me and me.name) or "?"),
                    bn = tostring(vb and vb.name or bond.name or "?") }
            end
        end
    end
    table.sort(result, function(x, y)
        local ox, oy = KIND_ORDER[x.kind] or 9, KIND_ORDER[y.kind] or 9
        if ox ~= oy then return ox < oy end
        return x.an .. x.bn < y.an .. y.bn
    end)
    return result
end

local KIND_HELP = {
    couple = "They are together. Each lifts the other's mood; losing one breaks the other.",
    family = "Family. They stand by each other.",
    friends = "Friends: better company, and grief if one of them is lost.",
    warm = "They get along.",
    tense = "Things are tense between them.",
    rivals = "They cannot stand each other: quarrels, fights, ultimatums. Try to make peace.",
}

function Panel.relationsText(pairsList, pick, territory)
    if Client.detail == nil then return t("Loading", "Loading...") end
    local lines = {}
    if pick ~= nil then
        lines[#lines + 1] = " <SIZE:large> " .. pick.an .. " - " .. pick.bn .. " <SIZE:medium> <LINE> "
        lines[#lines + 1] = t("Bond_" .. pick.kind, pick.kind) .. ". " .. t("BondHelp_" .. pick.kind, KIND_HELP[pick.kind] or "")
            .. " <LINE> <LINE> "
    end
    local ultimatum = territory and territory.ultimatum
    if ultimatum ~= nil then
        lines[#lines + 1] = " <RGB:1,0.6,0.4> " .. t("Ultimatum", "{from}: either {against} goes or I do!",
            { from = ultimatum.fromName or "?", against = ultimatum.againstName or "?" }) .. " <RGB:1,1,1> <LINE> <LINE> "
    end
    if #pairsList == 0 then
        lines[#lines + 1] = t("NoBonds", "Nobody here is close or at odds yet.")
        return table.concat(lines)
    end
    local counts = {}
    for _, pair in ipairs(pairsList) do counts[pair.kind] = (counts[pair.kind] or 0) + 1 end
    local parts = {}
    for _, kind in ipairs({ "couple", "family", "friends", "warm", "tense", "rivals" }) do
        if counts[kind] then parts[#parts + 1] = t("Bond_" .. kind, kind) .. ": " .. counts[kind] end
    end
    lines[#lines + 1] = t("BondsSummary", "In the settlement") .. ": " .. table.concat(parts, ", ") .. " <LINE> "
    if pick == nil then lines[#lines + 1] = t("PickPair", "Pick a pair on the left.") .. " <LINE> " end
    return table.concat(lines)
end

function Window:close()
    ISCollapsableWindow.close(self)
    self:removeFromUIManager()
    Panel.instance = nil
end

function Panel.toggle()
    if Panel.instance ~= nil then
        Panel.instance:close()
        return
    end
    local window = Window:new(120, 120)
    window:initialise()
    window:addToUIManager()
    Panel.instance = window
    send("detail")
    if State.settlementOf(Client.localPlayer()) == nil then Panel.show("Guide") end
end

-- opens the window (if closed) on this tab
function Panel.open(tab)
    if Panel.instance == nil then Panel.toggle() end
    Panel.show(tab)
end

function Panel.show(tab)
    local window = Panel.instance
    if window == nil or window.views == nil or window.views[tab] == nil then return end
    pcall(function()
        for _, row in ipairs(window.tabs.viewList or window.tabs.views or {}) do
            if row.view == window.views[tab] then window.tabs:activateView(row.name) end
        end
    end)
    window:onTab(tab)
end

Client.onChange(function()
    if Panel.instance ~= nil then pcall(Panel.instance.refresh, Panel.instance) end
end)

return Panel
