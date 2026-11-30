-- First steps and one-time hints for new players.
--   * The first steps: found, storage, invite, orders, a guard post, a supply run
--     (the home spot is set when the settlement is founded). Each is ticked off by what the player really did (and stays ticked).
--     When one is done, the next one is shown once as a hint.
--   * Hints for firsts: the first guest at the gate, the first watchers, the first
--     answer a runner needs... One sentence on where to look - never how the hidden
--     parts work (motives, deals, how a bite shows, numbers).
-- Everything is per character (player modData, ZS.Client.prefs), every hint shows
-- once, one at a time; the sandbox option Tutorial and the player's own switch turn
-- the hints off. The Guide tab of the panel keeps the list and every hint seen.

require "ISUI/ISPanel"
require "ISUI/ISButton"
require "ISUI/ISRichTextPanel"
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_ClientCache"

local ZS = ZondreSettlement
local State = ZS.State
local Client = ZS.Client
local Guide = ZS.Guide or { current = nil, lastShownMs = -1e12, lastCheckMs = -1e12, startedMs = nil,
    metrics = { shown = 0 } }
ZS.Guide = Guide

Guide.settings = { checkEveryMs = 2000, gapMs = 20000, welcomeAfterMs = 15000, foodDays = 1.5 }

local function t(key, fallback, vars) return ZS.text("UI_ZS_" .. key, fallback, vars) end

-- the situation the steps and hints look at -----------------------------------------------

function Guide.context()
    local player = Client.localPlayer()
    local sid = player ~= nil and State.settlementOf(player) or nil
    local territory = sid ~= nil and State.territory(sid) or nil
    local members, visitors = {}, {}
    if sid ~= nil then
        for _, uid in ipairs(ZS.keys(State.members)) do
            local view = State.members[uid]
            if view.sid == sid then members[#members + 1] = view end
        end
        for _, uid in ipairs(ZS.keys(State.visitors or {})) do
            local guest = State.visitors[uid]
            if guest.sid == sid then visitors[#visitors + 1] = guest end
        end
    end
    return { player = player, sid = sid, territory = territory, members = members, visitors = visitors }
end

local function any(list, fn)
    for _, item in ipairs(list) do if fn(item) then return true end end
    return false
end

-- the first steps -----------------------------------------------------------------------------

local function markSeen(id)
    local prefs = Client.prefs()
    prefs.seen = type(prefs.seen) == "table" and prefs.seen or {}
    prefs.seenOrder = type(prefs.seenOrder) == "table" and prefs.seenOrder or {}
    if prefs.seen[id] == nil then
        prefs.seen[id] = true
        prefs.seenOrder[#prefs.seenOrder + 1] = id
    end
end

Guide.STEPS = {
    { id = "found", done = function(c) return c.territory ~= nil end },
    { id = "storage", done = function(c)
        return c.territory ~= nil and (c.territory.depot ~= nil or #(c.territory.storage or {}) > 0)
    end },
    { id = "invite", done = function(c) return #c.members > 0 end },
    { id = "orders", done = function(c)
        return any(c.members, function(v) return v.role ~= nil and v.role ~= "follow" and v.role ~= "idle" end)
    end },
    { id = "post", done = function(c) return c.territory ~= nil and #(c.territory.posts or {}) > 0 end },
    { id = "run", done = function(c)
        return any(c.members, function(v) return v.role == "scavenger" end)
            or (c.territory ~= nil and #(c.territory.reports or {}) > 0)
    end },
}

Guide.STEP_TITLES = {
    found = "Found a settlement", storage = "Mark the storage",
    invite = "Invite a survivor", orders = "Give someone work", post = "Mark a guard post",
    run = "Send someone on a supply run",
}

-- ticks off what is done (for good) and returns the first step still open
function Guide.updateSteps(c)
    c = c or Guide.context()
    local prefs = Client.prefs()
    local fresh = type(prefs.steps) ~= "table"
    prefs.steps = type(prefs.steps) == "table" and prefs.steps or {}
    local current
    for _, step in ipairs(Guide.STEPS) do
        if not prefs.steps[step.id] then
            local ok, done = pcall(step.done, c)
            if ok and done then prefs.steps[step.id] = true end
        end
        if current == nil and not prefs.steps[step.id] then current = step.id end
    end
    -- someone who had it all set up before the guide existed is not congratulated
    if fresh and current == nil then markSeen("steps_done") end
    return current
end

function Guide.stepDone(id)
    Guide.updateSteps()
    local steps = Client.prefs().steps
    return type(steps) == "table" and steps[id] == true
end

-- hints ------------------------------------------------------------------------------------------

-- in order of urgency; a step hint fires when that step is the next one
Guide.HINTS = {
    { id = "raid", when = function(c) return c.territory ~= nil and c.territory.alert == "raid" end },
    { id = "trapped", when = function(c)
        return any(c.members, function(v) return v.run ~= nil and v.run.state == "trapped" end)
    end },
    { id = "fork", when = function(c) return any(c.members, function(v) return v.run ~= nil and v.run.fork ~= nil end) end },
    { id = "watchers", when = function(c) return c.territory ~= nil and c.territory.alert == "watchers" end },
    { id = "guest", when = function(c) return #c.visitors > 0 end },
    { id = "ultimatum", when = function(c) return c.territory ~= nil and c.territory.ultimatum ~= nil end },
    { id = "step_found", step = "found" },
    { id = "step_storage", step = "storage" },
    { id = "step_invite", step = "invite" },
    { id = "step_orders", step = "orders" },
    { id = "step_post", step = "post" },
    { id = "step_run", step = "run" },
    { id = "steps_done", step = false },
    { id = "food", when = function(c)
        local days = c.territory ~= nil and tonumber(c.territory.foodDays) or nil
        return #c.members > 0 and days ~= nil and days < Guide.settings.foodDays
    end },
    { id = "beds", when = function(c)
        local b = c.territory ~= nil and c.territory.buildings or nil
        return b ~= nil and b.beds ~= nil and #c.members > (tonumber(b.beds) or 0)
    end },
    { id = "hurt", when = function(c) return any(c.members, function(v) return v.hurt == true end) end },
    { id = "sick", when = function(c) return any(c.members, function(v) return v.sick or v.bitten end) end },
    { id = "tired", when = function(c) return any(c.members, function(v) return v.tired ~= nil or v.exhausted end) end },
    { id = "mess", when = function(c)
        local b = c.territory ~= nil and c.territory.buildings or nil
        local mess = b ~= nil and b.mess or nil
        return #c.members > 0 and type(mess) == "table" and (tonumber(mess.corpses) or 0) > 0
            and not any(c.members, function(v) return v.role == "cleaner" end)
    end },
    { id = "request", when = function(c) return any(c.members, function(v) return v.request ~= nil end) end },
    { id = "rivals", when = function(c)
        return any(c.members, function(v) return type(v.rivals) == "table" and #v.rivals > 0 end)
    end },
    { id = "suspect", when = function(c) return any(c.members, function(v) return v.suspect == true end) end },
    { id = "challenge", when = function(c) return c.territory ~= nil and c.territory.challenge ~= nil end },
    { id = "quiet", when = function() return (Client.quiet or 0) > 0 end },
}

-- English fallbacks (UI_ZS_Hint_<id> in Translate/*/UI.json wins). {key} is the panel key.
Guide.TEXTS = {
    step_found = "Here you can make a home and gather survivors into a settlement. Start with a building: right-click it, Settlement > Found a settlement. Or right-click the ground and mark the area with the mouse. The settlement window opens with {key} or the house button on the left of the screen.",
    step_storage = "Mark the storage: right-click a container inside the territory, Settlement > Use this container as settlement storage. Runners bring their finds there. Settlers eat and drink from it first, then from every container, barrel and well on the territory. They rest in the middle of the house; Settlement > Home spot moves that place.",
    step_invite = "Now find people. Talk to a survivor and offer: Come live at our settlement (or just say it), or right-click them: Survivor > Invite to the settlement. Not everyone says yes at once: help, gifts and time change minds.",
    step_orders = "Someone lives here now. Give them work: right-click them, or the Members tab of the settlement window. People who are worn out or unhappy work worse.",
    step_post = "Mark a guard post: right-click the ground, Settlement > Guard post here. Guards need a place to stand.",
    step_run = "Send someone on a supply run: Orders > Supply runs, and pick what to look for. Far from you the run plays out on its own, and the road is never quite safe.",
    steps_done = "The first steps are done. From here the settlement lives its own life: keep an eye on the journal.",
    raid = "The settlement is under attack. Settlers fight back; guards, a fence and boarded windows help.",
    trapped = "Someone is stuck out there and waits for help. Go yourself, or send someone: the Runs tab or Settlement > Supply runs. They will not wait forever.",
    fork = "A runner needs your answer. Answer in the Runs tab or Settlement > Supply runs before time runs out.",
    watchers = "Someone is watching the settlement. Watchful eyes at home notice more.",
    guest = "Someone came to the gate. Right-click them to talk, invite, trade or send them away. You only know what they tell you.",
    ultimatum = "A settler wants someone else gone. Decide before they do it for you.",
    food = "Food is running low. Put food in the storage or send runners for food.",
    beds = "There are more people than beds. Nobody sleeps well on the floor.",
    hurt = "A settler is badly hurt. Rest heals; someone who treats wounds heals faster.",
    sick = "Someone looks unwell. You can examine them from their menu.",
    tired = "People get tired. Free time and rest bring them back; nobody works forever.",
    mess = "Bodies are lying around the settlement. A cleaner carries them to a dump you mark outside (Settlement > Mark the dump) and washes the blood off with bleach and a mop from the storage.",
    request = "A settler asked you for something. Doing it means a lot to them; so does ignoring it.",
    rivals = "Two settlers cannot stand each other. The Relationships tab shows who is close and who is at odds.",
    suspect = "Something about a settler feels off. The journal keeps what people saw; an accusation is not taken back.",
    challenge = "A settler wants a say in how things are run. Talk it out or give them a say: right-click them.",
    quiet = "Not everything pops up on screen. The Journal tab keeps the rest; the number on it counts what you have not read.",
}

function Guide.keyName()
    local name
    pcall(function()
        local key = getCore():getKey("ZS_OpenPanel")
        if key ~= nil and key > 0 then name = getKeyName(key) end
    end)
    return name or ";"
end

function Guide.text(id)
    return t("Hint_" .. id, Guide.TEXTS[id] or id, { key = Guide.keyName() })
end

function Guide.stepTitle(id)
    return t("Step_" .. id, Guide.STEP_TITLES[id] or id)
end

-- on unless the server or the player turned them off
function Guide.enabled()
    if ZS.get("Tutorial") == false or not ZS.enabled() then return false end
    return Client.prefs().hintsOff ~= true
end

function Guide.seen(id)
    local seen = Client.prefs().seen
    return type(seen) == "table" and seen[id] ~= nil
end

-- the hint due now, or nil
function Guide.due(c, now)
    c = c or Guide.context()
    local current = Guide.updateSteps(c)
    for _, hint in ipairs(Guide.HINTS) do
        if not Guide.seen(hint.id) then
            local fire = false
            if hint.step == false then
                fire = current == nil
            elseif hint.step ~= nil then
                fire = current == hint.step
                -- the very first hint waits for the player to look around
                if hint.step == "found" and Guide.startedMs ~= nil and now ~= nil
                        and now - Guide.startedMs < Guide.settings.welcomeAfterMs then
                    fire = false
                end
            else
                local ok, result = pcall(hint.when, c)
                fire = ok and result == true
            end
            if fire then return hint.id end
        end
    end
    return nil
end

function Guide.check(force)
    local now = ZS.nowMs()
    if not force and now - Guide.lastCheckMs < Guide.settings.checkEveryMs then return nil end
    Guide.lastCheckMs = now
    local c = Guide.context()
    if c.player == nil then return nil end
    -- in multiplayer nothing is known before the server's snapshot
    if ZS.isMPClient() and not Client.synced then return nil end
    if not Guide.enabled() then
        Guide.updateSteps(c)
        return nil
    end
    if Guide.current ~= nil then return nil end
    if not force and now - Guide.lastShownMs < Guide.settings.gapMs then return nil end
    local id = Guide.due(c, now)
    if id ~= nil then Guide.show(id) end
    return id
end

-- showing a hint ---------------------------------------------------------------------------------

function Guide.show(id)
    markSeen(id)
    Guide.lastShownMs = ZS.nowMs()
    Guide.metrics.shown = Guide.metrics.shown + 1
    local text = Guide.text(id)
    local window = Guide.Window ~= nil and Guide.openWindow(text) or nil
    if window ~= nil then
        Guide.current = id
    else
        Client.notify(text)
    end
    Client.changed("guide")
    return text
end

function Guide.closed()
    Guide.current = nil
    Guide.lastShownMs = ZS.nowMs()
end

-- the player's switches (the Guide tab)
function Guide.setHints(on)
    Client.prefs().hintsOff = not on or nil
    if not on and Guide.instance ~= nil then Guide.instance:close() end
    Client.changed("guide")
end

-- every hint once more
function Guide.reset()
    local prefs = Client.prefs()
    prefs.seen, prefs.seenOrder, prefs.hintsOff = {}, {}, nil
    Guide.lastShownMs = -1e12
    Client.changed("guide")
end

function Guide.seenList()
    local order = Client.prefs().seenOrder
    return type(order) == "table" and order or {}
end

-- the hint window (vanilla classes, guarded: without them a hint is a notice) ---------------------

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

if ISPanel ~= nil and ISButton ~= nil and ISRichTextPanel ~= nil then
    local Window = ISPanel:derive("ZSGuideWindow")
    Guide.Window = Window

    function Window:new(x, y, w, h, text)
        local o = ISPanel.new(self, x, y, w, h)
        o.hintText = text
        o.moveWithMouse = true
        o.backgroundColor = { r = 0.08, g = 0.07, b = 0.05, a = 0.95 }
        o.borderColor = { r = 1, g = 0.75, b = 0.35, a = 1 }
        return o
    end

    -- the text in a readable size; the window grows to fit it
    function Window:createChildren()
        ISPanel.createChildren(self)
        local pad = 14
        self.text = ISRichTextPanel:new(pad, pad, self.width - pad * 2, 40)
        self.text:initialise()
        self.text.autosetheight = true
        self.text.background = false
        self.text.text = " <SIZE:large> <RGB:1,0.8,0.4> " .. t("GuideTitle", "Settlement") .. " <LINE> <SIZE:medium> <RGB:1,1,1> "
            .. self.hintText
        self:addChild(self.text)
        self.text:paginate()
        local textH = tonumber(self.text.height) or 80
        pcall(function() textH = self.text:getHeight() end)
        local font = UIFont.Small
        local buttonH = fontHeight(font) + 12
        local y = pad + textH + 10
        local x = pad
        local function button(label, fn, right)
            local w = textWidth(font, label) + 28
            local bx = right and (self.width - pad - w) or x
            local b = ISButton:new(bx, y, w, buttonH, label, self, fn)
            b:initialise()
            self:addChild(b)
            if not right then x = x + w + 8 end
            return b
        end
        self.okButton = button(t("GuideOk", "Got it"), Window.onOk)
        self.guideButton = button(t("GuideOpen", "Open the guide"), Window.onGuide)
        self.offButton = button(t("GuideOff", "No more hints"), Window.onOff, true)
        local height = y + buttonH + pad
        if self.setHeight ~= nil then self:setHeight(height) else self.height = height end
    end

    -- a thicker frame than the vanilla one, so the hint is noticed
    function Window:prerender()
        ISPanel.prerender(self)
        local c = self.borderColor
        if self.drawRectBorder ~= nil then
            self:drawRectBorder(1, 1, self.width - 2, self.height - 2, c.a, c.r, c.g, c.b)
        end
    end

    function Window:onOk() self:close() end

    function Window:onGuide()
        self:close()
        if ZS.Panel ~= nil then ZS.Panel.open("Guide") end
    end

    function Window:onOff()
        Guide.setHints(false)
        self:close()
    end

    function Window:close()
        self:setVisible(false)
        self:removeFromUIManager()
        Guide.instance = nil
        Guide.closed()
    end
end

function Guide.openWindow(text)
    local window
    local ok = pcall(function()
        local screenW = getCore():getScreenWidth()
        local w = math.max(480, math.min(680, math.floor(screenW * 0.34)))
        window = Guide.Window:new(screenW / 2 - w / 2, 90, w, 160, text)
        window:initialise()
        window:addToUIManager()
    end)
    if not ok then return nil end
    Guide.instance = window
    return window
end

-- wiring -------------------------------------------------------------------------------------

-- the welcome waits a little after the game starts
if Guide.startedMs == nil then Guide.startedMs = ZS.nowMs() end

Client.onChange(function(what)
    if what == "guide" then return end
    pcall(Guide.check, false)
end)

if type(Events) == "table" then
    if Events.OnTick ~= nil then Events.OnTick.Add(function() pcall(Guide.check, false) end) end
    if Events.OnGameStart ~= nil then Events.OnGameStart.Add(function() Guide.startedMs = ZS.nowMs() end) end
end

return Guide
