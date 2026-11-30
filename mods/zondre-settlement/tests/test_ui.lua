-- UI package: co-owners and leaving, "find on the map", the map overlay and the
-- run-to-a-point pick, repeat runs, the Relationships tab, Russian typed text.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement UI", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

local function always(value) return function() return value end end

-- singleplayer: server and client share the state; client files loaded on demand
local function sp(opts)
    opts = opts or {}
    local t = H.boot({ mode = "sp", sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
    local box = H.container({})
    t.ZS.Storage.adapters.containers = function() return { box } end
    t.ZS.Storage.adapters.loaded = function() return true end
    t.ZS.Buildings.adapters.scan = function() return { beds = 4 } end
    for _, name in ipairs({ "Bonds", "Infection", "Requests", "Challenge", "Visitors", "Stories", "Raids", "Plots", "Work" }) do
        t.ZS[name].adapters.roll = always(0.99)
    end
    t.ZS.Recruitment.adapters.hungry = always(false)
    local env = t.env
    env.getSpecificPlayer = function() return alice end
    env.getPlayer = function() return alice end
    alice.isDead = function() return false end
    alice.getPlayerNum = function() return 0 end
    -- in singleplayer notices stay local: keep their keys
    t.notices = {}
    local toast = t.ZS.Sync.toast
    t.ZS.Sync.toast = function(player, key, vars)
        t.notices[#t.notices + 1] = key
        return toast(player, key, vars)
    end
    return t, alice, t.ZS.Ledger.settlementOf(alice)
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

local function lastToast(t)
    return t.notices[#t.notices]
end

describe("co-owners", function()
    it("are added and removed by name; a co-owner may leave, the founder abandons", function()
        local t, alice, s = sp()
        local bob = t.player("bob", 105, 104)
        t.cmd(alice, "addOwner", { name = "bob" })
        assert_true(s.owners.bob)
        assert_eq(t.ZS.State.territory(s.sid).founder, "alice")
        t.cmd(alice, "addOwner", { name = "bob" })
        assert_eq(lastToast(t), "err_already")
        t.cmd(alice, "removeOwner", { name = "carl" })
        assert_eq(lastToast(t), "err_not_owner_name")
        -- bob cannot pull the whole place down, but can walk away (no admin rights here)
        t.ZS.isAdmin = function() return false end
        t.cmd(bob, "abandon", {})
        assert_eq(lastToast(t), "err_not_founder")
        assert_true(t.ZS.Ledger.settlement(s.sid) ~= nil)
        t.cmd(bob, "leaveSettlement", {})
        assert_eq(lastToast(t), "ok_left_settlement")
        assert_nil(s.owners.bob)
        local left = false
        for _, e in ipairs(s.journal) do if e.k == "j_owner_left" then left = true end end
        assert_true(left)
        t.cmd(alice, "leaveSettlement", {})
        assert_eq(lastToast(t), "err_founder_abandon")
    end)

    it("one settlement per player", function()
        local t, alice = sp()
        local carl = t.player("carl", 304, 304)
        t.building(300, 300, 8, 8)
        t.cmd(carl, "claimBuilding", { x = 304, y = 304, z = 0 })
        t.cmd(alice, "addOwner", { name = "carl" })
        assert_eq(lastToast(t), "err_owner_elsewhere")
    end)
end)

describe("the map", function()
    it("finds settlers and marks everything worth a look", function()
        local t, alice, s = sp()
        t.env.require("ZondreSettlement/ZS_Map")
        local Map = t.ZS.Map
        local bobUid, bobShell, bob = settler(t, alice, "Bob", 107)
        local annUid, _, ann = settler(t, alice, "Ann", 108)
        local danUid, _, dan = settler(t, alice, "Dan", 109)
        bobShell.x, bobShell.y = 107, 105
        ann.run = { state = "trapped", spot = { x = 400, y = 120, z = 0 }, dir = "e", dist = 300, untilHours = t.ZS.hours() + 20 }
        dan.run = { state = "outbound", dest = { x = 104, y = 500, z = 0 }, cat = "food" }
        bob.request = { kind = "keepsake", x = 150, y = 150, untilHours = t.ZS.hours() + 30 }
        s.rumors = { { id = "r1", kind = "cache", x = 600, y = 100, dir = "e", dist = 500, cat = "food", untilHours = t.ZS.hours() + 50 } }
        for _, uid in ipairs({ bobUid, annUid, danUid }) do t.ZS.Ledger.touchMember(uid) end
        t.ZS.Ledger.touchTerritory(s.sid)
        -- where is Bob?
        local opened
        Map.open = function(x, y) opened = { x = x, y = y } return true end
        Map.find(bobUid)
        assert_true(opened ~= nil and opened.x == 107 and opened.y == 105, "the map opens on Bob")
        local kinds = {}
        for _, mark in ipairs(Map.markers(s.sid)) do kinds[mark.kind] = (kinds[mark.kind] or 0) + 1 end
        assert_eq(kinds.territory, 1)
        assert_eq(kinds.settler, 3)
        assert_eq(kinds.trapped, 1)
        assert_eq(kinds.run, 1)
        assert_eq(kinds.request, 1)
        assert_eq(kinds.rumor, 1)
        -- drawn over the vanilla map through its world <-> screen API
        local calls = { rects = 0, texts = {} }
        local map = {
            mapAPI = {
                worldToUIX = function(_, x) return x - 100 end, worldToUIY = function(_, _, y) return y - 100 end,
                uiToWorldX = function(_, x) return x + 100 end, uiToWorldY = function(_, _, y) return y + 100 end,
            },
            drawRect = function() calls.rects = calls.rects + 1 end,
            drawRectBorder = function() calls.rects = calls.rects + 1 end,
            drawText = function(_, text) calls.texts[#calls.texts + 1] = text end,
        }
        Map.draw(map)
        assert_gt(calls.rects, 6)
        local trapped = false
        for _, text in ipairs(calls.texts) do if string.find(text, "Ann waits for help", 1, true) then trapped = true end end
        assert_true(trapped)
    end)

    it("draws the territory as the shape it really has, also on the isometric map", function()
        local t = sp()
        t.env.require("ZondreSettlement/ZS_Map")
        local Map = t.ZS.Map
        -- isometric: a 10 x 20 tile area is a diamond on screen, not a thin box
        local iso = { mapAPI = {
            worldToUIX = function(_, x, y) return (x - y) * 4 end,
            worldToUIY = function(_, x, y) return (x + y) * 2 end } }
        local corners = Map.quad(iso, { x1 = 0, y1 = 0, x2 = 9, y2 = 19 })
        local spans = Map.spans(corners)
        local left, right, widest = 1e9, -1e9, 0
        for _, span in ipairs(spans) do
            left, right = math.min(left, span.x1), math.max(right, span.x2)
            widest = math.max(widest, span.x2 - span.x1)
        end
        assert_true(math.abs(left - (-80)) < 5 and math.abs(right - 40) < 5, left .. ".." .. right)
        assert_true(widest < 120 and widest > 30, "a diamond: wide in the middle, narrow at the tips " .. widest)
        assert_gt(#spans, 20)
        -- seen from above it is a plain box: every strip as wide as the area
        local flat = { mapAPI = {
            worldToUIX = function(_, x) return x * 3 end, worldToUIY = function(_, _, y) return y * 3 end } }
        for _, span in ipairs(Map.spans(Map.quad(flat, { x1 = 0, y1 = 0, x2 = 9, y2 = 19 }))) do
            assert_true(math.abs(span.x2 - span.x1 - 30) < 0.01)
        end
        assert_gt(#Map.outline(corners), 40)
    end)

    it("the next click on the map sends a runner there", function()
        local t, alice, s = sp()
        t.env.require("ZondreSettlement/ZS_Map")
        local Map = t.ZS.Map
        Map.open = function() return true end
        local uid, _, bob = settler(t, alice, "Bob")
        local map = { mapAPI = { uiToWorldX = function(_, x) return x + 1000 end, uiToWorldY = function(_, _, y) return y + 2000 end },
            drawText = function() end, drawRect = function() end, drawRectBorder = function() end }
        assert_false(Map.onClick(map, 10, 20), "nothing to pick")
        Map.pickRun(uid)
        assert_true(Map.picking ~= nil)
        assert_true(Map.onClick(map, 10, 20))
        assert_nil(Map.picking)
        assert_eq(bob.role, "scavenger")
        assert_eq(bob.roleParams.dest.x, 1010)
        assert_eq(bob.roleParams.dest.y, 2020)
        assert_eq(t.ZS.State.member(uid).run.dest.x, 1010, "the map shows where they went")
        -- a right click cancels a pick
        Map.pickRun(uid)
        assert_true(Map.cancelPick())
        assert_nil(Map.picking)
        local _ = s
    end)

    it("wraps the vanilla map once, and only consumes clicks while picking", function()
        local t = sp()
        local downs, renders = 0, 0
        t.env.ISWorldMap = {
            render = function() renders = renders + 1 end,
            onMouseDown = function() downs = downs + 1 return true end,
            onRightMouseDown = function() return true end,
        }
        t.env.require("ZondreSettlement/ZS_Map")
        local Map = t.ZS.Map
        assert_true(Map.install())
        assert_true(Map.install())
        local self = { mapAPI = {}, drawText = function() end, drawRect = function() end, drawRectBorder = function() end }
        t.env.ISWorldMap.render(self)
        assert_eq(renders, 1)
        t.env.ISWorldMap.onMouseDown(self, 1, 1)
        assert_eq(downs, 1)
    end)
end)

describe("runs and relationships", function()
    it("repeat runs can be switched off and on", function()
        local t, alice = sp()
        local uid, _, bob = settler(t, alice, "Bob")
        t.cmd(alice, "runRepeat", { uid = uid, on = false })
        assert_eq(bob.roleParams.repeatRuns, false)
        assert_eq(t.ZS.State.member(uid).params.repeatRuns, false)
        assert_eq(lastToast(t), "ok_repeat_off")
        t.cmd(alice, "runRepeat", { uid = uid, on = true })
        assert_eq(bob.roleParams.repeatRuns, true)
    end)

    it("the Relationships tab lists every pair once", function()
        local t, alice, s = sp()
        local env = t.env
        env.ISContextMenu = {}
        env.ISCollapsableWindow = { derive = function(base) return setmetatable({}, { __index = base }) end }
        env.require("ZondreSettlement/ZS_ClaimTool")
        env.require("ZondreSettlement/ZS_ContextMenu")
        env.require("ZondreSettlement/ZS_Panel")
        local ZS = t.ZS
        local aUid, _, a = settler(t, alice, "Ann", 107)
        local bUid, _, b = settler(t, alice, "Bob", 108)
        local cUid, _, c = settler(t, alice, "Cid", 109)
        ZS.Bonds.get(s, a, b, true).v, ZS.Bonds.get(s, a, b, true).kind = 50, "friends"
        ZS.Bonds.get(s, b, c, true).v, ZS.Bonds.get(s, b, c, true).kind = -50, "rivals"
        t.cmd(alice, "detail", {})
        local pairsList = ZS.Panel.relationPairs(ZS.Client.detail, s.sid)
        assert_eq(#pairsList, 2)
        assert_eq(pairsList[1].kind, "friends")
        assert_eq(pairsList[2].kind, "rivals")
        local text = ZS.Panel.relationsText(pairsList, pairsList[2], ZS.State.territory(s.sid))
        assert_true(string.find(text, "make peace", 1, true) ~= nil, text)
        local owners = ZS.Panel.owners(ZS.State.territory(s.sid))
        assert_eq(owners[1].name, "alice")
        assert_true(string.find(owners[1].label, "founder", 1, true) ~= nil)
        local _ = aUid .. bUid .. cUid
    end)
end)

-- just enough of the vanilla UI classes to build the window and click its buttons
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
                "createChildren" }) do
            c[m] = c[m] or function() end
        end
        -- as in the game: children are created once the element is instantiated or shown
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
    env.ISContextMenu = { get = function() return { addOption = function() return {} end, addSubMenu = function() end,
        getNew = function(self) return self end } end }
    env.getMouseX = function() return 0 end
    env.getMouseY = function() return 0 end
end

describe("smart planner diagnostics", function()
    it("renders task progress, outcome and settlement blockers without model prose", function()
        local t, alice, s = sp({ sandbox = { SmartNPCEnabled = true } })
        fakeUI(t.env); t.env.require("ZondreSettlement/ZS_Panel")
        local labels, oldText = {}, t.env.getText
        local file = assert(io.open(H.LUA .. "shared/Translate/EN/UI.json", "r"))
        for line in file:lines() do
            local k, v = line:match('"(UI_ZS_Smart[^\"]+)":%s*"([^\"]*)"')
            if k then labels[k] = v end
        end
        file:close()
        t.env.getText = function(k) return labels[k] or oldText(k) end
        local uid, _, m = settler(t, alice, "Bob")
        m.smartStatus = { state = "working", reason = "exposed_windows" }
        m.smartTask = { kind = "board_windows", done = 1, goal = 2, priority = 70, reason = "exposed_windows", role = "builder" }
        m.smartMemory = { { kind = "water_crop", result = "failed", reason = "no_water" } }
        t.ZS.Ledger.touchMember(uid)
        local panel = t.ZS.Panel.Window or t.ZS.Panel.window
        t.ZS.Panel.toggle(); panel = t.ZS.Panel.instance
        local text = panel:memberText(t.ZS.State.member(uid))
        assert_true(string.find(text, "1/2", 1, true) ~= nil)
        assert_true(string.find(text, "Task basis", 1, true) ~= nil)
        assert_true(string.find(text, "Not enough water", 1, true) ~= nil)
        t.ZS.SmartBoard.boards[s.sid] = { revision = 1, offers = {}, blocked = { builder = "no_planks" } }
        local territory = t.ZS.Ledger.publicTerritory(s)
        local body = panel:territoryText(territory)
        assert_true(string.find(body, "Not enough planks", 1, true) ~= nil)
    end)
end)

describe("the settlement window", function()
    it("builds its tabs, shows every one and its buttons work", function()
        local t, alice, s = sp()
        local env = t.env
        fakeUI(env)
        env.require("ZondreSettlement/ZS_ClaimTool")
        env.require("ZondreSettlement/ZS_ContextMenu")
        env.require("ZondreSettlement/ZS_Panel")
        local ZS = t.ZS
        local uid, _, bob = settler(t, alice, "Bob")
        local _, _, ann = settler(t, alice, "Ann", 108)
        ZS.Bonds.get(s, bob, ann, true).v, ZS.Bonds.get(s, bob, ann, true).kind = -50, "rivals"
        t.cmd(alice, "detail", {})
        ZS.Panel.toggle()
        local window = ZS.Panel.instance
        assert_true(window ~= nil and window.views ~= nil)
        assert_eq(#window.tabs.views, #ZS.Panel.TABS)
        for _, tab in ipairs(ZS.Panel.TABS) do
            window.tabs:activateView(window.tabs.views[1].name)
            window.tabs.active = window.views[tab]
            window:prerender()
            assert_eq(window.tab, tab)
            assert_true(type(window.views[tab].text.text) == "string" and #window.views[tab].text.text > 0, tab)
        end
        -- members: pick Bob and change his orders
        window.tabs.active = window.views.Members
        window:prerender()
        window:onSelect("Members", uid)
        window:onAction(window.views.Members.buttons.idle)
        assert_eq(bob.role, "idle")
        bob.role = "scavenger"
        ZS.Ledger.touchMember(uid)
        window:onAction(window.views.Members.buttons["repeat"])
        assert_eq(bob.roleParams.repeatRuns, false)
        -- relationships: the rivals can be reconciled from here
        window.tabs.active = window.views.Relations
        window:prerender()
        local pair = window.views.Relations.list.items[1].item
        window:onSelect("Relations", pair)
        assert_true(window.views.Relations.buttons.mediate.enable)
        window:onAction(window.views.Relations.buttons.mediate)
        assert_true(ZS.Bonds.get(s, bob, ann, false).mediatedDay ~= nil)
        -- territory: the founder sees "abandon", the owner list marks them
        window.tabs.active = window.views.Territory
        window:prerender()
        assert_eq(window.views.Territory.buttons.leave.title, "Abandon the settlement")
        assert_true(string.find(window.views.Territory.list.items[1].label, "founder", 1, true) ~= nil)
        ZS.Panel.toggle()
        assert_nil(ZS.Panel.instance)
    end)
end)

describe("Russian typed text", function()
    it("turns into the English A-Life understands", function()
        local t = sp()
        local R = t.ZS.Russian
        assert_eq(R.translate("Привет, как дела?"), "how are you")
        assert_eq(R.translate("ПРИВЕТ!"), "hello")
        assert_eq(R.translate("Присоединяйся к нам, у нас есть еда"), "join our settlement")
        assert_eq(R.translate("Можно к вам?"), "can i join your group")
        assert_eq(R.translate("Приходите к нам все вместе"), "your whole group")
        assert_eq(R.translate("Да"), "yes")
        assert_eq(R.translate("Когда?"), nil, "'да' is a whole word only")
        assert_eq(R.translate("Не стреляй!"), "do not shoot")
        assert_eq(R.translate("hello there"), nil, "English stays as it is")
        assert_eq(R.translit("ЁЖИК, привет!"), "ezhik  privet ")
        assert_true(R.hasCyrillic("Да"))
        assert_false(R.hasCyrillic("da"))
    end)

    it("reaches the settlement's own intents through A-Life's classifier", function()
        local t = sp()
        local intents = t.A.TalkIntents
        assert_eq(intents.classify("Присоединяйся к нам!"), "ZS_RECRUIT")
        assert_eq(intents.classify("Приходите к нам все вместе"), "ZS_RECRUIT_GROUP")
        assert_eq(intents.normalize("Как дела?"), "how are you")
    end)
end)

describe("Russian in the game's Lua", function()
    it("no Lua source of the mod has a non-ASCII character (the game's compiler mangles them)", function()
        local root = "mods/zondre-settlement/Contents/mods/ZondreSettlement/42/media/lua/"
        local files = { "shared/ZondreSettlement/ZS_Lines.lua", "shared/ZondreSettlement/ZS_Russian.lua" }
        local list = io.popen("find " .. root .. " -name '*.lua'")
        if list ~= nil then
            files = {}
            for path in list:lines() do files[#files + 1] = string.sub(path, #root + 1) end
            list:close()
        end
        assert_gt(#files, 20)
        for _, name in ipairs(files) do
            local file = assert(io.open(root .. name, "rb"))
            local text = file:read("*a")
            file:close()
            local at = string.find(text, "[\128-\255]")
            assert_nil(at, name .. " has a non-ASCII byte at " .. tostring(at))
        end
    end)

    it("the server sends speech as a key; the client says it in its language and fixes the Talk reply", function()
        local t = H.boot({ mode = "server", client = false })
        local alice = t.player("alice", 104, 104)
        local _, shell = t.npc({ x = 105, y = 104, name = "Bob" })
        t.env.sentServerCommands = {}
        assert_true(t.ZS.Sync.say(shell, "recruit_accept", nil, { seed = 2 }))
        local sent
        for _, row in ipairs(t.env.sentServerCommands) do
            if row.module == "ZondreSettlement" and row.command == "say" then sent = row.args end
        end
        assert_true(sent ~= nil and sent.k == "recruit_accept" and sent.seed == 2, "a key, not a text")
        local english = t.ZS.Sync.lineFor(alice, "recruit_accept", nil, 2)
        assert_eq(english, t.ZS.Lines.pick("EN", "recruit_accept", nil, 2), "the Talk reply is English")

        -- a Russian client
        local c = H.boot({ mode = "sp", lang = "RU" })
        local drawn
        c.A.Speech.onServerCommand = function(_, _, args) drawn = args end
        local appended = {}
        local panel = { uid = sent.uid, append = function(_, text) appended[#appended + 1] = text end }
        c.A.TalkMenu = { instance = panel }
        c.ZS.Net.dispatchClient("say", sent)
        local russian = c.ZS.Lines.pick("RU", "recruit_accept", nil, 2)
        assert_true(drawn ~= nil and drawn.text == russian and drawn.uid == sent.uid, "drawn over the head in Russian")
        assert_true(string.find(russian, "[\128-\255]") ~= nil, "it really is Russian: " .. tostring(russian))
        panel:append(english)
        assert_eq(appended[1], russian, "the English Talk reply is swapped")
        panel:append("something else")
        assert_eq(appended[2], "something else")
        local _ = alice
    end)
end)

describe("growing the territory", function()
    it("counts overlaps once and drops an area claimed twice", function()
        local t = sp()
        local T = t.ZS.Territory
        local a = { x1 = 0, y1 = 0, x2 = 9, y2 = 9 }
        local b = { x1 = 5, y1 = 5, x2 = 14, y2 = 14 }
        assert_eq(T.unionArea({ a, b }), 175)
        assert_eq(T.unionArea({ a, { x1 = 0, y1 = 0, x2 = 9, y2 = 9 } }), 100)
        local kept, dropped = T.compact({ a, { x1 = 0, y1 = 0, x2 = 9, y2 = 9 }, { x1 = 2, y1 = 2, x2 = 3, y2 = 3 }, b })
        assert_eq(#kept, 2)
        assert_eq(dropped, 2)
        local grown, how = T.resize(a, 20, -5)
        assert_eq(how, "grow")
        assert_true(grown.x2 == 20 and grown.y1 == -5 and grown.x1 == 0 and grown.y2 == 9)
        local shrunk = T.resize(a, 8, 4)
        assert_true(shrunk.x2 == 8 and shrunk.x1 == 0, "the nearest edge (right) moves in")
    end)

    it("an owner stretches an area outward and pulls an edge in; the old duplicate goes away", function()
        local t, alice, s = sp()
        local ZS = t.ZS
        local before = ZS.copy(s.rects[1])
        -- the founder once claimed the same house twice
        t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
        assert_eq(lastToast(t), "err_already_claimed")
        s.rects[2] = ZS.copy(before)
        ZS.TerritoryService.refreshAll()
        assert_eq(#s.rects, 1, "the duplicate is dropped")
        assert_eq(ZS.State.territory(s.sid).area, (before.x2 - before.x1 + 1) * (before.y2 - before.y1 + 1))
        -- a co-owner grows it toward the barn
        local bob = t.player("bob", before.x2 + 20, before.y1 + 2)
        t.cmd(alice, "addOwner", { name = "bob" })
        t.cmd(bob, "resizeArea", { x = before.x2 + 30, y = before.y1 + 2, z = 0 })
        assert_eq(lastToast(t), "ok_resized")
        assert_eq(s.rects[1].x2, before.x2 + 30)
        assert_eq(ZS.State.territory(s.sid).rects[1].x2, before.x2 + 30)
        -- too big for the server's limit: refused, with the numbers
        t.env.SandboxVars.ZondreSettlement.MaxTerritoryArea = 500
        t.cmd(bob, "resizeArea", { x = before.x2 + 35, y = before.y1 + 2, z = 0 })
        assert_eq(lastToast(t), "err_too_large")
        t.env.SandboxVars.ZondreSettlement.MaxTerritoryArea = 10000
        -- pulling the right edge back in drops a guard post left outside
        ZS.TerritoryService.setPoint(bob, "post", { x = before.x2 + 29, y = before.y1 + 10, z = 0 })
        assert_eq(#s.posts, 1)
        t.cmd(bob, "resizeArea", { x = before.x2 + 27, y = before.y1 + 10, z = 0 })
        assert_eq(lastToast(t), "ok_resized")
        assert_eq(s.rects[1].x2, before.x2 + 27, "the nearest edge is the right one")
        assert_eq(#s.posts, 0)
    end)
end)

-- the mouse tool on the fake ISUI: the screen point is the tile, every fill is kept
local function claimTool(t)
    local env = t.env
    fakeUI(env)
    local mouse = { x = 0, y = 0 }
    env.getMouseX = function() return mouse.x end
    env.getMouseY = function() return mouse.y end
    env.screenToIsoX = function(_, x) return x end
    env.screenToIsoY = function(_, _, y) return y end
    env.ISWorldObjectContextMenu = {}
    local fills = {}
    env.addAreaHighlightForPlayer = function(_, x1, y1, x2, y2, z, r, g, b, a)
        fills[#fills + 1] = { x1 = x1, y1 = y1, x2 = x2, y2 = y2, r = r, g = g, b = b }
    end
    env.require("ZondreSettlement/ZS_ClaimTool")
    env.require("ZondreSettlement/ZS_ContextMenu")
    env.require("ZondreSettlement/ZS_Panel")
    local Claim = t.ZS.ClaimTool
    local tool = {}
    function tool.start(mode)
        assert_true(Claim.start(mode))
        local window = Claim.session.window
        window.getAbsoluteX = function() return 0 end
        window.getAbsoluteY = function() return 0 end
        tool.window = window
        return window
    end
    -- press on one tile, drag to another (a frame on the way), let go
    function tool.drag(x1, y1, x2, y2)
        mouse.x, mouse.y = x1, y1
        tool.window:onMouseDownOutside(x1, y1)
        tool.window:prerender()
        mouse.x, mouse.y = x2, y2
        tool.window:onMouseMoveOutside(1, 1)
        tool.window:prerender()
        tool.window:onMouseUpOutside(x2, y2)
        fills = {}
        tool.window:prerender()
    end
    -- the candidate is the last fill of the frame
    function tool.candidate() return fills[#fills] end
    function tool.green() local c = fills[#fills] return c ~= nil and c.g == 1 and c.r < 1 end
    function tool.text()
        local parts = {}
        for _, line in ipairs(Claim.lines()) do parts[#parts + 1] = line.text end
        return table.concat(parts, " | ")
    end
    return tool, Claim
end

describe("marking the territory with the mouse", function()
    it("the world menu offers the mouse tool, not corners", function()
        local t, alice = sp()
        local env = t.env
        claimTool(t)
        local labels = {}
        local context = {}
        function context:addOption(label, _, fn) labels[#labels + 1] = { label = label, fn = fn } return {} end
        function context:addSubMenu() end
        env.ISContextMenu = { getNew = function(_, parent) return parent end }
        local square = { getX = function() return 104 end, getY = function() return 104 end,
            getZ = function() return 0 end, getBuilding = function() return nil end,
            getObjects = function() return { size = function() return 0 end } end }
        t.ZS.ContextMenu.fillWorld(alice, context, square)
        local found = {}
        for _, row in ipairs(labels) do
            found[row.label] = row.fn
            assert_true(string.find(string.lower(row.label), "corner", 1, true) == nil, row.label)
        end
        assert_true(found["Mark an area with the mouse..."] ~= nil)
        assert_true(found["Mark a farm plot with the mouse..."] ~= nil)
        found["Change the areas with the mouse..."]()
        assert_eq(t.ZS.ClaimTool.session.mode, "edit")
        t.ZS.ClaimTool.stop()
    end)

    it("a new area: drag, see it green with its size, take it", function()
        local t, alice, s = sp()
        local tool, Claim = claimTool(t)
        t.ZS.Panel.toggle()
        local panel = t.ZS.Panel.instance
        tool.start("area")
        assert_true(t.env.ISWorldObjectContextMenu.disableWorldMenu, "no world menu while marking")
        assert_false(panel.visible, "the settlement window steps aside")
        -- next to the house, toward the barn
        tool.drag(116, 94, 125, 100)
        local c = tool.candidate()
        assert_true(c.x1 == 116 and c.y1 == 94 and c.x2 == 126 and c.y2 == 101, "filled tile by tile")
        assert_true(tool.green())
        local text = tool.text()
        assert_true(string.find(text, "10 x 7 = 70 tiles", 1, true) ~= nil, text)
        assert_true(tool.window.acceptButton.visible and tool.window.acceptButton.enable)
        tool.window:onButton(tool.window.acceptButton)
        assert_eq(lastToast(t), "ok_claimed")
        assert_eq(#s.rects, 2)
        assert_eq(s.rects[2].x2, 125)
        assert_nil(Claim.session)
        assert_false(t.env.ISWorldObjectContextMenu.disableWorldMenu)
        assert_true(panel.visible, "and comes back")
        local _ = alice
    end)

    it("too far is red with the reason, cannot be taken; right-click cancels", function()
        local t, alice, s = sp()
        local tool, Claim = claimTool(t)
        tool.start("area")
        tool.drag(200, 94, 210, 100)
        assert_false(tool.green())
        assert_true(string.find(tool.text(), "Get closer first.", 1, true) ~= nil, tool.text())
        assert_false(tool.window.acceptButton.enable)
        assert_false(Claim.accept())
        -- again: a new drag starts over
        tool.window:onButton(tool.window.redoButton)
        assert_eq(Claim.session.state, "aim")
        tool.window:onRightMouseDownOutside(0, 0)
        assert_nil(Claim.session)
        assert_false(t.env.ISWorldObjectContextMenu.disableWorldMenu)
        assert_eq(#s.rects, 1)
        local _ = alice
    end)

    it("an area changes by dragging its corner; the server checks it again", function()
        local t, alice, s = sp()
        local tool = claimTool(t)
        tool.start("edit")
        assert_true(string.find(tool.text(), "edge or a corner", 1, true) ~= nil)
        -- the house claim is 94,94 - 115,113: grab the far corner
        tool.drag(115, 113, 120, 118)
        assert_true(tool.green())
        tool.window:onButton(tool.window.acceptButton)
        assert_eq(lastToast(t), "ok_resized")
        local r = s.rects[1]
        assert_true(r.x1 == 94 and r.y1 == 94 and r.x2 == 120 and r.y2 == 118)
        -- a neighbour next door: the server refuses what overlaps them, what is too far or too large
        local carl = t.player("carl", 134, 98)
        t.building(130, 94, 8, 8)
        t.cmd(carl, "claimBuilding", { x = 134, y = 98, z = 0 })
        t.advanceMs(2000)
        t.cmd(alice, "setArea", { idx = 1, x1 = 94, y1 = 94, x2 = 125, y2 = 118 })
        assert_eq(lastToast(t), "err_overlap_settlement")
        t.advanceMs(2000)
        t.cmd(alice, "setArea", { idx = 1, x1 = 500, y1 = 500, x2 = 510, y2 = 510 })
        assert_eq(lastToast(t), "err_too_far")
        t.advanceMs(2000)
        t.env.SandboxVars.ZondreSettlement.MaxTerritoryArea = 500
        t.cmd(alice, "setArea", { idx = 1, x1 = 94, y1 = 94, x2 = 118, y2 = 118 })
        assert_eq(lastToast(t), "err_too_large")
        t.advanceMs(2000)
        t.cmd(alice, "setArea", { idx = 7, x1 = 94, y1 = 94, x2 = 100, y2 = 100 })
        assert_eq(lastToast(t), "err_invalid")
        assert_eq(s.rects[1].x2, 120, "nothing changed")
    end)

    it("a farm plot: inside the territory it is taken, outside it is red", function()
        local t, alice, s = sp()
        local tool, Claim = claimTool(t)
        tool.start("farm")
        tool.drag(96, 96, 130, 100)
        assert_false(tool.green())
        assert_true(string.find(tool.text(), "outside", 1, true) ~= nil, tool.text())
        tool.drag(96, 96, 100, 100)
        assert_true(tool.green())
        assert_true(Claim.accept())
        assert_eq(lastToast(t), "ok_farm_plot")
        assert_eq(#s.farmPlots, 1)
        local _ = alice
    end)

    it("the dump: outside the territory and close by it is taken, inside it is red", function()
        local t, alice, s = sp()
        local tool, Claim = claimTool(t)
        tool.start("dump")
        assert_true(string.find(tool.text(), "dump", 1, true) ~= nil, tool.text())
        tool.drag(100, 100, 104, 104)
        assert_false(tool.green())
        tool.drag(118, 100, 140, 120)
        assert_false(tool.green(), "too large")
        tool.drag(118, 100, 122, 104)
        assert_true(tool.green(), tool.text())
        assert_true(Claim.accept())
        assert_eq(lastToast(t), "ok_dump_set")
        assert_true(s.dump ~= nil and s.dump.x1 == 118)
        -- taken: the tool closes and the dump stays filled in its color for a while
        assert_nil(Claim.session)
        assert_eq(#Claim.flashes, 1)
        assert_eq(Claim.flashes[1].rect.x1, 118)
        assert_eq(Claim.flashes[1].color, Claim.FLASH.dump)
        local _ = alice
    end)

    it("a click inside the green rectangle takes it, a click elsewhere starts over", function()
        local t, alice, s = sp()
        local tool, Claim = claimTool(t)
        tool.start("dump")
        tool.drag(118, 100, 122, 104)
        assert_true(string.find(tool.text(), "Click inside it", 1, true) ~= nil, tool.text())
        -- elsewhere: the rectangle is dropped, nothing is sent
        tool.window:onMouseDownOutside(140, 140)
        assert_eq(Claim.session.state, "drag")
        tool.window:onMouseUpOutside(140, 140)
        assert_nil(s.dump)
        Claim.redo()
        tool.drag(118, 100, 122, 104)
        tool.window:onMouseDownOutside(120, 102)
        assert_eq(lastToast(t), "ok_dump_set")
        assert_true(s.dump ~= nil and s.dump.x1 == 118 and s.dump.y2 == 104)
        assert_nil(Claim.session)
        assert_false(t.env.ISWorldObjectContextMenu.disableWorldMenu)
        -- the fill is drawn every frame and fades out
        local drawn = 0
        t.env.addAreaHighlightForPlayer = function() drawn = drawn + 1 end
        Claim.renderFlashes()
        assert_eq(drawn, 1)
        t.advanceMs(Claim.FLASH_MS + 1)
        Claim.renderFlashes()
        assert_eq(#Claim.flashes, 0)
        local _ = alice
    end)

    it("the tool waits for the server: a refusal comes back with the reason, no answer closes it", function()
        local t, alice, s = sp()
        local tool, Claim = claimTool(t)
        tool.start("dump")
        tool.drag(118, 100, 122, 104)
        -- the server says no (it saw the player elsewhere)
        local toServer = t.ZS.Net.toServer
        t.ZS.Net.toServer = function() end
        assert_true(Claim.accept())
        assert_eq(Claim.session.state, "sent")
        tool.window:prerender()
        assert_true(string.find(tool.text(), "Sending", 1, true) ~= nil, tool.text())
        assert_eq(tool.window.cancelButton.title, "Close")
        assert_false(tool.window.acceptButton.visible)
        tool.window:onMouseDownOutside(140, 140)
        assert_eq(Claim.session.state, "sent", "clicks wait for the answer")
        Claim.onNotice("err_too_far", {})
        assert_eq(Claim.session.state, "confirm")
        assert_true(string.find(tool.text(), "Get closer first.", 1, true) ~= nil, tool.text())
        tool.window:prerender()
        assert_false(tool.green())
        assert_true(tool.window.acceptButton.visible, "it can be sent again")
        -- again, and this time no answer at all
        assert_true(Claim.accept())
        t.advanceMs(Claim.ANSWER_MS + 1)
        tool.window:prerender()
        assert_nil(Claim.session)
        assert_eq(#Claim.flashes, 1)
        t.ZS.Net.toServer = toServer
        assert_nil(s.dump)
        local _ = alice
    end)

    it("show the borders fills the areas, the farm plots and the dump", function()
        local t, alice, s = sp()
        local _, Claim = claimTool(t)
        t.cmd(alice, "farmPlot", { x1 = 100, y1 = 100, x2 = 103, y2 = 103 })
        t.cmd(alice, "dumpZone", { x1 = 118, y1 = 100, x2 = 122, y2 = 104 })
        Claim.showMine()
        local colors = {}
        for _, item in ipairs(Claim.flashes) do colors[item.color] = (colors[item.color] or 0) + 1 end
        assert_eq(colors[Claim.FLASH.area], #s.rects)
        assert_eq(colors[Claim.FLASH.farm], 1)
        assert_eq(colors[Claim.FLASH.dump], 1)
    end)
end)
