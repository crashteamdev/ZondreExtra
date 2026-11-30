-- UX package: what pops up and what only goes to the journal, the unread count,
-- orders greyed out with a reason, the members list tags, what the base lacks,
-- the first steps and the one-time hints, the key and the button.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement guide", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

local function always(value) return function() return value end end

-- just enough of the vanilla UI classes to build windows and click buttons
local function fakeUI(env)
    local function class(name)
        local c = {}
        c.__index = c
        function c:derive(child)
            local d = setmetatable({}, { __index = self })
            d.__index = d
            d.Type = child
            return d
        end
        function c.new(self, x, y, w, h, ...)
            local o = setmetatable({}, self)
            o.x, o.y, o.width, o.height, o.children, o.args = x, y, w, h, {}, { ... }
            o.visible, o.enable = true, true
            return o
        end
        for _, m in ipairs({ "initialise", "removeFromUIManager", "paginate", "addScrollBars", "prerender", "close",
                "createChildren", "setImage", "setTooltip", "render" }) do
            c[m] = c[m] or function() end
        end
        local function create(self)
            if not self.created then
                self.created = true
                self:createChildren()
            end
        end
        c.instantiate, c.addToUIManager = create, create
        function c:addChild(child) table.insert(self.children, child) child.parent = self end
        function c:setVisible(v) self.visible = v end
        function c:setEnable(v) self.enable = v end
        function c:titleBarHeight() return 16 end
        function c:clear() self.items = {} end
        function c:addItem(label, item) self.items = self.items or {} table.insert(self.items, { label = label, item = item }) end
        function c:addView(name, view) self.views = self.views or {} table.insert(self.views, { name = name, view = view }) self.active = self.active or view end
        function c:getActiveView() return self.active end
        function c:activateView(name)
            for _, row in ipairs(self.views) do if row.name == name then self.active = row.view end end
        end
        c.Type = name
        return c
    end
    env.ISCollapsableWindow = class("ISCollapsableWindow")
    env.ISPanel = class("ISPanel")
    env.ISTabPanel = class("ISTabPanel")
    env.ISButton = class("ISButton")
    env.ISScrollingListBox = class("ISScrollingListBox")
    env.ISRichTextPanel = class("ISRichTextPanel")
    env.UIFont = { Small = 1, Medium = 2 }
    env.getCore = function()
        return { getScreenWidth = function() return 1920 end, getScreenHeight = function() return 1080 end,
            getKey = function() return 0 end }
    end
    env.ISContextMenu = { get = function() return { addOption = function() return {} end, addSubMenu = function() end,
        getNew = function(self) return self end } end }
    env.getMouseX = function() return 0 end
    env.getMouseY = function() return 0 end
end

-- singleplayer: server and client share the state
local function sp(opts)
    opts = opts or {}
    local t = H.boot({ mode = "sp", sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    local modData = {}
    alice.getModData = function() return modData end
    alice.isDead = function() return false end
    alice.getPlayerNum = function() return 0 end
    t.modData = modData
    local env = t.env
    env.getSpecificPlayer = function() return alice end
    env.getPlayer = function() return alice end
    if opts.ui then fakeUI(env) end
    for _, name in ipairs({ "Bonds", "Infection", "Requests", "Challenge", "Visitors", "Stories", "Raids", "Plots", "Work" }) do
        t.ZS[name].adapters.roll = always(0.99)
    end
    t.ZS.Recruitment.adapters.hungry = always(false)
    t.ZS.Buildings.adapters.scan = function() return { beds = 1 } end
    -- what popped up over the player's head
    t.popped = {}
    local Client = t.ZS.Client
    Client.notify = function(text) t.popped[#t.popped + 1] = text end
    env.require("ZondreSettlement/ZS_ClaimTool")
    env.require("ZondreSettlement/ZS_ContextMenu")
    env.require("ZondreSettlement/ZS_Guide")
    env.require("ZondreSettlement/ZS_Hud")
    env.require("ZondreSettlement/ZS_Panel")
    return t, alice
end

local function found(t, alice)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    return t.ZS.Ledger.settlementOf(alice)
end

local function settler(t, alice, name, x)
    local uid, shell = t.npc({ x = x or 106, y = 104, name = name })
    t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
    t.ZS.Recruitment.ask(alice, t.record(uid), shell)
    local member = t.ZS.Ledger.member(uid)
    member.name = name
    member.motive = "genuine"
    t.ZS.Ledger.touchMember(uid)
    return uid, shell, member
end

local function has(list, value)
    for _, item in ipairs(list) do if item == value then return true end end
    return false
end

describe("pop-ups and the journal", function()
    it("only what matters pops up; the rest is counted as unread", function()
        local t, alice = sp()
        local s = found(t, alice)
        local Client = t.ZS.Client
        local before = #t.popped
        local unread = Client.unreadOf(s.sid)
        t.ZS.Ledger.journal(s.sid, "j_skill_capable", { name = "Bob", skill = "cook" })
        assert_eq(#t.popped, before, "a skill getting better stays in the journal")
        t.ZS.Ledger.journal(s.sid, "j_hint_night", { name = "Bob" })
        assert_eq(#t.popped, before, "a clue does not shout either")
        t.ZS.Ledger.journal(s.sid, "j_raid_start", {})
        assert_eq(#t.popped, before + 1, "a raid does")
        assert_eq(Client.unreadOf(s.sid), unread + 3)
        assert_true(Client.isImportant("j_trapped"))
        assert_true(Client.isImportant("j_fork_ambush"))
        assert_false(Client.isImportant("j_medic_treated"))
        -- the player can ask for everything, or for nothing
        t.modData.ZondreSettlement.popups = "all"
        t.ZS.Ledger.journal(s.sid, "j_skill_capable", { name = "Bob", skill = "cook" })
        assert_eq(#t.popped, before + 2)
        t.modData.ZondreSettlement.popups = "none"
        t.ZS.Ledger.journal(s.sid, "j_raid_start", {})
        assert_eq(#t.popped, before + 2)
        Client.markRead(s.sid)
        assert_eq(Client.unreadOf(s.sid), 0)
    end)
end)

describe("orders that cannot work", function()
    it("are greyed out with the reason, or marked when there is nothing to work with", function()
        local t, alice = sp()
        local s = found(t, alice)
        local uid = settler(t, alice, "Bob")
        local Menu = t.ZS.ContextMenu
        local territory = t.ZS.State.territory(s.sid)
        local reason, hard = Menu.roleBlock("guard", territory)
        assert_eq(reason, "no_posts")
        assert_true(hard)
        reason, hard = Menu.roleBlock("scavenger", territory)
        assert_eq(reason, "no_depot")
        assert_true(hard)
        assert_eq(Menu.roleBlock("farmer", territory), "no_plots")
        assert_nil(Menu.roleBlock("patrol", territory))
        -- a stove and planks are counted by the building scan (and the storage)
        s.buildings = { beds = 1, stoves = 0, radios = 1, planks = 0, windows = 4, boarded = 0 }
        t.ZS.Ledger.touchTerritory(s.sid)
        territory = t.ZS.State.territory(s.sid)
        reason, hard = Menu.roleBlock("cook", territory)
        assert_eq(reason, "no_stove")
        assert_nil(hard)
        assert_nil(Menu.roleBlock("radio", territory))
        assert_eq(Menu.roleBlock("builder", territory), "no_planks")
        -- the menu itself
        local options = {}
        local menu = { addOption = function(_, label, _, fn)
            local option = { label = label, fn = fn }
            options[#options + 1] = option
            return option
        end, addSubMenu = function() end }
        t.env.ISContextMenu = { getNew = function() return menu end }
        Menu.fillRoles(menu, uid, t.ZS.State.member(uid), territory)
        local guard, cook
        for _, option in ipairs(options) do
            if option.label == Menu.roleLabel("guard") then guard = option end
            if string.find(option.label, Menu.roleLabel("cook"), 1, true) then cook = option end
        end
        assert_true(guard ~= nil and guard.notAvailable and guard.fn == nil, "guard is greyed out")
        assert_true(cook ~= nil and not cook.notAvailable and string.find(cook.label, "(!)", 1, true) ~= nil,
            "cook can be ordered but is marked")
        assert_true(string.find(Menu.blockText("no_posts"), "guard post", 1, true) ~= nil)
    end)
end)

describe("the settlement window", function()
    it("tags settlers, lists what the base lacks and counts unread entries", function()
        local t, alice = sp({ ui = true })
        local s = found(t, alice)
        local ZS = t.ZS
        local uid, _, bob = settler(t, alice, "Bob")
        bob.shellState = { health = 30, maximumHealth = 100 }
        bob.exhausted = true
        bob.request = { kind = "keepsake", untilHours = ZS.hours() + 10 }
        bob.run = { state = "trapped", dir = "e", dist = 300, untilHours = ZS.hours() + 20 }
        ZS.Ledger.touchMember(uid)
        local view = ZS.State.member(uid)
        assert_true(view.hurt == true, "a badly hurt settler is marked hurt")
        local keys = {}
        for _, tag in ipairs(ZS.Panel.memberTags(view, ZS.State.territory(s.sid))) do keys[#keys + 1] = tag.key end
        assert_eq(keys[1], "trapped", "the most urgent first")
        assert_true(has(keys, "hurt") and has(keys, "request") and has(keys, "exhausted"))
        assert_false(has(keys, "away"), "trapped is not also 'on a run'")
        -- what is missing: storage, home spot, guard post
        local missing = {}
        for _, row in ipairs(ZS.Panel.missing(ZS.State.territory(s.sid), { view })) do missing[#missing + 1] = row.key end
        assert_true(has(missing, "storage") and has(missing, "posts"))
        assert_false(has(missing, "hearth"), "the home spot is set when founding")
        ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        s.economy = s.economy or {}
        s.economy.foodDays = 0.5
        ZS.Ledger.touchTerritory(s.sid)
        local territory = ZS.State.territory(s.sid)
        assert_eq(territory.foodDays, 0.5)
        missing = {}
        for _, row in ipairs(ZS.Panel.missing(territory, { view })) do missing[row.key] = row end
        assert_nil(missing.storage)
        assert_true(missing.food ~= nil and missing.food.urgent, "half a day of food is urgent")
        -- the window: the Journal tab shows the count until it is opened
        ZS.Panel.toggle()
        local window = ZS.Panel.instance
        assert_eq(#window.tabs.views, #ZS.Panel.TABS)
        ZS.Ledger.journal(s.sid, "j_skill_capable", { name = "Bob", skill = "cook" })
        local title
        for _, row in ipairs(window.tabs.views) do if row.view == window.views.Journal then title = row.name end end
        assert_true(string.find(title, "(", 1, true) ~= nil, "unread count on the tab: " .. tostring(title))
        ZS.Panel.show("Journal")
        assert_eq(window.tab, "Journal")
        assert_eq(ZS.Client.unreadOf(s.sid), 0)
        for _, row in ipairs(window.tabs.views) do if row.view == window.views.Journal then title = row.name end end
        assert_eq(title, "Journal")
        -- the territory text starts with what is missing
        ZS.Panel.show("Territory")
        assert_true(string.find(window.views.Territory.text.text, "Food left", 1, true) ~= nil)
        ZS.Panel.toggle()
    end)

    it("opens on the guide without a settlement; the guide's switches work", function()
        local t = sp({ ui = true })
        local ZS = t.ZS
        ZS.Panel.toggle()
        local window = ZS.Panel.instance
        assert_eq(window.tab, "Guide")
        local text = window.views.Guide.text.text
        assert_true(string.find(text, "Found a settlement", 1, true) ~= nil, text)
        assert_true(string.find(text, "right-click it", 1, true) ~= nil, "the current step explains itself")
        local buttons = window.views.Guide.buttons
        window:onAction(buttons.hints)
        assert_true(t.modData.ZondreSettlement.hintsOff == true)
        assert_eq(buttons.hints.title, "Hints: off")
        window:onAction(buttons.hints)
        assert_nil(t.modData.ZondreSettlement.hintsOff)
        window:onAction(buttons.popups)
        assert_eq(ZS.Client.popupMode(), "all")
        window:onAction(buttons.popups)
        assert_eq(ZS.Client.popupMode(), "none")
        window:onAction(buttons.popups)
        assert_eq(ZS.Client.popupMode(), "important")
        window:onAction(buttons.hud)
        assert_true(t.modData.ZondreSettlement.hideButton == true)
        assert_false(ZS.Hud.visible())
        window:onAction(buttons.hud)
        assert_true(ZS.Hud.visible())
        -- other tabs point to the guide
        ZS.Panel.show("Members")
        assert_true(string.find(window.views.Members.text.text, "Guide tab", 1, true) ~= nil)
    end)
end)

describe("first steps and hints", function()
    it("follow what the player really does, one hint at a time, each once", function()
        local t, alice = sp()
        local ZS = t.ZS
        local Guide = ZS.Guide
        Guide.Window = nil -- hints become notices here
        -- the welcome waits a little after the start
        assert_nil(Guide.check(true))
        t.advanceMs(Guide.settings.welcomeAfterMs + 1)
        assert_eq(Guide.check(true), "step_found")
        assert_true(string.find(t.popped[#t.popped], "Found a settlement", 1, true) ~= nil)
        assert_nil(Guide.check(true), "shown once")
        local s = found(t, alice)
        assert_true(Guide.stepDone("found"))
        assert_eq(Guide.check(true), "step_storage")
        -- not again too soon
        ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        assert_nil(Guide.check(false))
        t.advanceMs(Guide.settings.gapMs + 1)
        assert_eq(Guide.check(false), "step_invite")
        local uid, _, bob = settler(t, alice, "Bob")
        assert_eq(Guide.check(true), "step_orders")
        -- something urgent comes before the next step
        bob.run = { state = "trapped", dir = "e", dist = 300, untilHours = ZS.hours() + 20 }
        ZS.Ledger.touchMember(uid)
        assert_eq(Guide.check(true), "trapped")
        bob.run = nil
        t.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "food" } })
        Guide.updateSteps()
        assert_true(Guide.stepDone("orders") and Guide.stepDone("run"))
        assert_eq(Guide.check(true), "step_post")
        -- steps stay done
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        Guide.updateSteps()
        assert_true(Guide.stepDone("orders"))
        ZS.TerritoryService.setPoint(alice, "post", { x = 103, y = 103, z = 0, heading = 0 })
        assert_eq(Guide.check(true), "steps_done")
        assert_eq(Guide.updateSteps(), nil)
        -- the guide keeps every hint seen, newest last
        local seen = Guide.seenList()
        assert_eq(seen[1], "step_found")
        assert_eq(seen[#seen], "steps_done")
        local _ = s
    end)

    it("do not walk a settlement that was set up before the guide through the first steps", function()
        local t, alice = sp()
        local ZS = t.ZS
        local Guide = ZS.Guide
        Guide.Window = nil
        found(t, alice)
        ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        ZS.TerritoryService.setPoint(alice, "post", { x = 103, y = 103, z = 0, heading = 0 })
        local uid = settler(t, alice, "Bob")
        t.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "food" } })
        t.modData.ZondreSettlement = nil
        t.advanceMs(Guide.settings.welcomeAfterMs + 1)
        local shown = Guide.check(true)
        assert_true(shown ~= "steps_done" and (shown == nil or string.sub(shown, 1, 5) ~= "step_"), tostring(shown))
        assert_true(Guide.seen("steps_done"))
    end)

    it("never explain the hidden parts", function()
        local t = sp()
        local words = { "thief", "traitor", "infiltrat", "insider", "motive", "spy", "deal", "steal", "%d+%%" }
        for id, text in pairs(t.ZS.Guide.TEXTS) do
            local lower = string.lower(text)
            for _, word in ipairs(words) do
                assert_nil(string.find(lower, word), id .. " gives away '" .. word .. "'")
            end
        end
    end)

    it("stay quiet when the server or the player turns them off; a reset shows them again", function()
        local t = sp({ sandbox = { Tutorial = false } })
        local Guide = t.ZS.Guide
        Guide.Window = nil
        t.advanceMs(Guide.settings.welcomeAfterMs + 1)
        assert_nil(Guide.check(true))
        local t2 = sp()
        local Guide2 = t2.ZS.Guide
        Guide2.Window = nil
        t2.advanceMs(Guide2.settings.welcomeAfterMs + 1)
        Guide2.setHints(false)
        assert_nil(Guide2.check(true))
        Guide2.setHints(true)
        assert_eq(Guide2.check(true), "step_found")
        Guide2.reset()
        assert_eq(Guide2.check(true), "step_found")
    end)

    it("open in their own small window when the vanilla classes are there", function()
        local t = sp({ ui = true })
        local Guide = t.ZS.Guide
        assert_true(Guide.Window ~= nil)
        t.advanceMs(Guide.settings.welcomeAfterMs + 1)
        local before = #t.popped
        assert_eq(Guide.check(true), "step_found")
        assert_eq(#t.popped, before, "no notice: a window")
        local window = Guide.instance
        assert_true(window ~= nil and window.offButton ~= nil)
        assert_eq(Guide.current, "step_found")
        assert_nil(Guide.check(true), "one at a time")
        window:onOff()
        assert_nil(Guide.current)
        assert_true(t.modData.ZondreSettlement.hintsOff == true)
    end)
end)

describe("the key and the button", function()
    it("the key toggles the window; the badge counts what waits", function()
        local t, alice = sp({ ui = true })
        local ZS = t.ZS
        local Hud = ZS.Hud
        assert_true(Hud.onKey(Hud.key()))
        assert_true(ZS.Panel.instance ~= nil)
        assert_true(Hud.onKey(Hud.key()))
        assert_nil(ZS.Panel.instance)
        assert_false(Hud.onKey(Hud.key() + 1))
        local s = found(t, alice)
        ZS.Client.markRead(s.sid)
        assert_eq(Hud.attention(s.sid), 0)
        local uid, _, bob = settler(t, alice, "Bob")
        ZS.Client.markRead(s.sid)
        bob.run = { state = "trapped", dir = "e", dist = 300, untilHours = ZS.hours() + 20 }
        ZS.Ledger.touchMember(uid)
        ZS.Ledger.journal(s.sid, "j_skill_capable", { name = "Bob", skill = "cook" })
        assert_eq(Hud.attention(s.sid), 2)
        -- the binding goes into the game's list once
        t.env.keyBinding = {}
        Hud.keyRegistered = false
        assert_true(Hud.registerKey())
        Hud.keyRegistered = false
        Hud.registerKey()
        assert_eq(#t.env.keyBinding, 2)
        assert_eq(t.env.keyBinding[2].value, "ZS_OpenPanel")
        -- the button opens the window too
        t.env.getTexture = function() return nil end
        local button = Hud.create()
        assert_true(button ~= nil)
        assert_eq(button.title, "ZS")
    end)
end)
