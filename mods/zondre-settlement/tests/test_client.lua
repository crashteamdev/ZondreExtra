-- The executor module (follow, directives) and the client files (menus load and build).
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement client", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

local function sp()
    local t = H.boot({ mode = "sp" })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    local uid, shell = t.npc({ x = 120, y = 104, name = "Bob" })
    t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
    t.ZS.Recruitment.ask(alice, t.record(uid), shell)
    return t, alice, uid, shell
end

-- a fake decision context that records what the module asked for
local function context(now)
    local ctx = { now = now or 1000, moves = {}, memory = {} }
    ctx.startMovement = function(actor, shell, target, intent, opts)
        ctx.moves[#ctx.moves + 1] = { target = target, intent = intent, opts = opts }
        return { kind = "movement", intent = intent }
    end
    ctx.setActivity = function() end
    ctx.persistMemory = function(actor, key, value)
        actor.memory = actor.memory or {}
        actor.memory[key] = value
        ctx.memory[key] = value
    end
    return ctx
end

describe("the settler module", function()
    it("follows the leader and runs when far behind", function()
        local t, alice, uid, shell = sp()
        local ctx = context()
        local state = t.ZS.Module.evaluate(t.record(uid), shell, ctx)
        assert_eq(state.kind, "movement")
        assert_eq(ctx.moves[1].intent, "follow")
        assert_eq(ctx.moves[1].opts.pace, "run")
        -- close enough: wait
        shell.x, shell.y = 105, 104
        state = t.ZS.Module.evaluate(t.record(uid), shell, context())
        assert_eq(state.intent, "follow_close")
        local _ = alice
    end)

    it("hands over to A-Life for stance roles but keeps the base memory asserted", function()
        local t, alice, uid, shell = sp()
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        -- at home: the stance module runs it (outside, the module walks them home)
        shell.x, shell.y = 104, 104
        local ctx = context()
        local actor = t.record(uid)
        actor.memory.adminAnchor = nil
        assert_nil(t.ZS.Module.evaluate(actor, shell, ctx))
        assert_true(ctx.memory.adminAnchor)
    end)

    it("walks a directive, poses, then reports it done once", function()
        local t, alice, uid, shell = sp()
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        local member = t.ZS.Ledger.member(uid)
        t.ZS.Members.direct(member, { kind = "case", x = 101.5, y = 101.5, z = 0, reach = 1.5,
            pose = "search_low", poseMs = 2000 })
        local ctx = context(1000)
        local state = t.ZS.Module.evaluate(t.record(uid), shell, ctx)
        assert_eq(state.kind, "movement")
        assert_eq(ctx.moves[1].target.x, 101.5)
        shell.x, shell.y = 101.5, 101.5
        state = t.ZS.Module.evaluate(t.record(uid), shell, context(1100))
        assert_eq(state.intent, "directive_case")
        local cased = 0
        t.ZS.Service.directiveDone.case = function() cased = cased + 1 end
        t.ZS.Module.evaluate(t.record(uid), shell, context(4000))
        assert_eq(cased, 1)
        assert_nil(t.ZS.Ledger.member(uid).directive)
        t.ZS.Module.evaluate(t.record(uid), shell, context(5000))
        assert_eq(cased, 1)
    end)

    it("ignores NPCs that are not settlers", function()
        local t = sp()
        local other, shell = t.npc({ x = 130, y = 130 })
        assert_nil(t.ZS.Module.evaluate(t.record(other), shell, context()))
    end)
end)

-- a fake ISContextMenu
local function fakeMenu()
    local menu = { options = {}, subs = {} }
    function menu:addOption(name, target, fn, ...)
        local option = { name = name, fn = fn, args = { ... } }
        table.insert(self.options, option)
        return option
    end
    function menu:addSubMenu(option, sub) option.sub = sub end
    function menu:getNew() return fakeMenu() end
    return menu
end

local function find(menu, name)
    for _, option in ipairs(menu.options) do
        if option.name == name then return option end
        if option.sub ~= nil then
            local found = find(option.sub, name)
            if found ~= nil then return found end
        end
    end
    return nil
end

describe("equipment handover menu", function()
    local function ammo(n, into)
        local list = {}
        for i = 1, n do
            local r = H.item("Base.Bullets9mm", { category = "Ammo" })
            r.getDisplayName = function() return "9mm Rounds" end
            into:AddItem(r); list[i] = r
        end
        return list
    end
    local function gun(name, into)
        local w = H.item("Base." .. name, { category = "Weapon" })
        w.IsWeapon = function() return true end
        w.getCondition = function() return rawget(w, "condition") or 10 end
        w.getDisplayName = function() return name end
        into:AddItem(w)
        return w
    end

    it("groups rounds into stacks, lists weapons in hands and bags, sends a portion at once", function()
        local t, alice, uid, shell = sp()
        local env = t.env
        env.ISContextMenu = fakeMenu()
        env.require("ZondreSettlement/ZS_ContextMenu")
        local Menu = t.ZS.ContextMenu
        local inv = H.container({}); alice.getInventory = function() return inv end
        local bag = H.item("Base.Bag_Schoolbag"); bag.IsInventoryContainer = function() return true end
        local bagInv = H.container({}); bag.getInventory = function() return bagInv end
        inv:AddItem(bag)
        local old = gun("Pistol", inv)
        local new = gun("Shotgun", inv); new.isEquipped = function() return true end
        local stored = gun("Rifle", bagInv)
        local broken = gun("Axe", inv); broken.condition = 0
        local rounds = ammo(47, inv)
        ammo(5, bagInv)
        local weapons, stacks = Menu.equipmentGroups(alice)
        assert_eq(#weapons, 3, "broken weapon left out")
        assert_eq(weapons[1].item, new); assert_eq(weapons[1].where, "hands")
        assert_eq(weapons[3].item, stored); assert_eq(weapons[3].where, "bag")
        assert_eq(#stacks, 1); assert_eq(#stacks[1].items, 52)
        assert_eq(stacks[1].items[47], rounds[47], "loose rounds before the bag")
        local portions = Menu.portions(52)
        assert_eq(portions[1], 52); assert_eq(portions[2], 50); assert_eq(portions[#portions], 1)
        -- the menu
        local sent = {}
        t.ZS.Net.toServer = function(command, args) sent[#sent + 1] = { command = command, args = args } end
        local sub = fakeMenu()
        Menu.addEquipment(sub, alice, uid, { generation = 1 })
        assert_true(find(sub, "Shotgun (in hands)") ~= nil)
        assert_true(find(sub, "Rifle (in bag)") ~= nil)
        assert_true(find(sub, "Pistol") ~= nil)
        local stack = find(sub, "9mm Rounds x52")
        assert_true(stack ~= nil and stack.sub ~= nil, "a stack submenu")
        assert_true(find(stack.sub, "All (52)") ~= nil)
        find(stack.sub, "30").fn()
        assert_eq(#sent, 1); assert_eq(sent[1].command, "giveEquipment")
        assert_eq(#sent[1].args.itemIds, 30); assert_eq(sent[1].args.generation, 1)
        local _ = old
    end)

    it("unequips or unpacks first and sends once the items are in the main inventory", function()
        local t, alice, uid = sp()
        local env = t.env
        env.ISContextMenu = fakeMenu()
        local queued = {}
        env.ISTimedActionQueue = { add = function(action) queued[#queued + 1] = action end,
            getTimedActionQueue = function() return { queue = queued } end }
        env.ISUnequipAction = { new = function(_, player, item) return { kind = "unequip", item = item } end }
        env.ISInventoryTransferUtil = { newInventoryTransferAction = function(player, item, from, to)
            return { kind = "transfer", item = item, from = from, to = to } end }
        env.require("ZondreSettlement/ZS_ContextMenu")
        local Menu = t.ZS.ContextMenu
        local inv = H.container({}); alice.getInventory = function() return inv end
        local bagInv = H.container({})
        local held = gun("Shotgun", inv); held.equipped = true
        held.isEquipped = function() return held.equipped end
        local packed = ammo(3, bagInv)
        local sent = {}
        t.ZS.Net.toServer = function(command, args) sent[#sent + 1] = args end
        Menu.handOver(alice, uid, 1, { held, packed[1], packed[2] })
        assert_eq(#queued, 3); assert_eq(queued[1].kind, "unequip"); assert_eq(queued[2].kind, "transfer")
        Menu.handoverTick(); assert_eq(#sent, 0, "waits for the actions")
        held.equipped = false
        for _, r in ipairs({ packed[1], packed[2] }) do bagInv:Remove(r); inv:AddItem(r) end
        Menu.handoverTick()
        assert_eq(#sent, 1); assert_eq(#sent[1].itemIds, 3)
        Menu.handoverTick(); assert_eq(#sent, 1, "sent once")
        -- the actions stopped half way: what made it goes, the rest stays
        local more = ammo(2, bagInv)
        Menu.handOver(alice, uid, 1, more)
        bagInv:Remove(more[1]); inv:AddItem(more[1]); queued = {}
        t.advanceMs(1100)
        Menu.handoverTick()
        assert_eq(#sent, 2); assert_eq(#sent[2].itemIds, 1)
    end)
end)

describe("client files", function()
    it("load in a client VM and build the settlement menus", function()
        local t, alice, uid, shell = sp()
        local env = t.env
        env.ISContextMenu = fakeMenu()
        env.getSpecificPlayer = function() return alice end
        env.UIFont = { Small = 1 }
        alice.isDead = function() return false end
        env.require("ZondreSettlement/ZS_ClaimTool")
        env.require("ZondreSettlement/ZS_ContextMenu")
        env.require("ZondreSettlement/ZS_Panel")
        env.require("ZondreSettlement/ZS_TalkUI")
        env.fire("OnGameStart")
        local square = t.world.cell:getGridSquare(101, 101, 0)
        local context = fakeMenu()
        t.env.ZondreSettlement.ContextMenu.fill(0, context, { { getSquare = function() return square end } }, false)
        assert_true(find(context, "UI_ZS_Menu") ~= nil or find(context, "Settlement") ~= nil, "settlement menu")
        -- the settler next to us gets an orders menu
        shell.x, shell.y = 101.5, 101.5
        context = fakeMenu()
        t.env.ZondreSettlement.ContextMenu.fill(0, context, { { getSquare = function() return square end } }, false)
        local guardOption
        for _, option in ipairs(context.options) do
            if option.sub ~= nil and string.find(tostring(option.name), "Bob", 1, true) then guardOption = option end
        end
        assert_true(guardOption ~= nil, "member menu")
        -- clicking "idle" sends setRole
        local idle = find(guardOption.sub, "UI_ZS_Role_idle") or find(guardOption.sub, "Free time at home")
        assert_true(idle ~= nil)
        idle.fn()
        assert_eq(t.ZS.Ledger.member(uid).role, "idle")
    end)

    it("the settler menu offers the inner-life actions", function()
        local t, alice, uid, shell = sp()
        local env = t.env
        env.ISContextMenu = fakeMenu()
        env.getSpecificPlayer = function() return alice end
        alice.isDead = function() return false end
        env.require("ZondreSettlement/ZS_ClaimTool")
        env.require("ZondreSettlement/ZS_ContextMenu")
        local ZS = t.ZS
        local s = ZS.Ledger.settlementOf(alice)
        local otherUid, otherShell = t.npc({ x = 121, y = 104, name = "Carl" })
        ZS.Recruitment.candidate(alice, otherUid, true).regard = 30
        ZS.Recruitment.ask(alice, t.record(otherUid), otherShell)
        local bob, carl = ZS.Ledger.member(uid), ZS.Ledger.member(otherUid)
        bob.name, carl.name = "Bob", "Carl"
        local bond = ZS.Bonds.get(s, bob, carl, true)
        bond.v, bond.kind = -50, "rivals"
        ZS.Requests.start(bob, s, "talk")
        ZS.Challenge.start(s, bob)
        ZS.Ledger.touchMember(uid)
        shell.x, shell.y = 101.5, 101.5
        local square = t.world.cell:getGridSquare(101, 101, 0)
        local context = fakeMenu()
        ZS.ContextMenu.fill(0, context, { { getSquare = function() return square end } }, false)
        local member
        for _, option in ipairs(context.options) do
            if option.sub ~= nil and string.find(tostring(option.name), "Bob", 1, true) then member = option.sub end
        end
        assert_true(member ~= nil, "member menu")
        for _, label in ipairs({ "Examine them (look for bites)", "Make peace with Carl", "Turn down the request",
            "Talk it out (who leads here)", "Give them a say (deputy)", "Keep in quarantine" }) do
            assert_true(find(member, label) ~= nil, label)
        end
        local info
        for _, option in ipairs(member.options) do
            if string.find(tostring(option.name), "Request: talk to them", 1, true) then info = option end
        end
        assert_true(info ~= nil and info.notAvailable, "the request is shown")
        find(member, "Make peace with Carl").fn()
        assert_true(bond.mediatedDay ~= nil, "mediate reached the server")
        find(member, "Turn down the request").fn()
        assert_eq(bob.request, nil)
    end)

    it("the world menu answers forks, sends help and follows rumors", function()
        local t, alice, uid = sp()
        local env = t.env
        env.ISContextMenu = fakeMenu()
        env.getSpecificPlayer = function() return alice end
        alice.isDead = function() return false end
        env.require("ZondreSettlement/ZS_ClaimTool")
        env.require("ZondreSettlement/ZS_ContextMenu")
        local ZS = t.ZS
        local s = ZS.Ledger.settlementOf(alice)
        local function join(name, x)
            local other, otherShell = t.npc({ x = x, y = 104, name = name })
            ZS.Recruitment.candidate(alice, other, true).regard = 30
            ZS.Recruitment.ask(alice, t.record(other), otherShell)
            local member = ZS.Ledger.member(other)
            member.name, member.role = name, "idle"
            return member
        end
        local bob, carl, dan = ZS.Ledger.member(uid), join("Carl", 122), join("Dan", 124)
        bob.name, bob.role, bob.status = "Bob", "scavenger", "away"
        bob.run = { state = "offline", cat = "food", fork = { kind = "cache", vars = { name = "Bob", place = "pharmacy" },
            openedHours = ZS.hours(), untilHours = ZS.hours() + 2 } }
        carl.role, carl.status = "scavenger", "away"
        carl.run = { state = "trapped", cat = "food", spot = { x = 400, y = 104 }, dir = "e", dist = 296,
            untilHours = ZS.hours() + 20 }
        s.rumors = { { id = "r9", kind = "den", x = 420, y = 110, dir = "e", dist = 316, town = "Muldraugh",
            untilHours = ZS.hours() + 50, real = true } }
        for _, m in ipairs({ bob, carl, dan }) do ZS.Ledger.touchMember(m.uid) end
        ZS.Ledger.touchTerritory(s.sid)
        local square = t.world.cell:getGridSquare(104, 104, 0)
        local context = fakeMenu()
        ZS.ContextMenu.fill(0, context, { { getSquare = function() return square end } }, false)
        local runs = find(context, "Supply runs")
        assert_true(runs ~= nil and runs.sub ~= nil, "supply runs submenu")
        local fork, trapped, rumor
        for _, option in ipairs(runs.sub.options) do
            local name = tostring(option.name)
            if string.find(name, "Bob: a locked building (pharmacy): break in?", 1, true) then fork = option end
            if string.find(name, "Carl: trapped ~296 tiles to the east", 1, true) then trapped = option end
            if string.find(name, "Rumor: a gang den, ~316 tiles to the east, near Muldraugh", 1, true) then rumor = option end
        end
        assert_true(fork ~= nil and trapped ~= nil and rumor ~= nil, "fork, trapped and rumor entries")
        assert_true(find(fork.sub, "Leave it") ~= nil)
        assert_true(find(rumor.sub, "Send Dan") ~= nil)
        assert_nil(find(trapped.sub, "Send Bob"), "someone already out is not offered")
        find(fork.sub, "Break in").fn()
        assert_nil(bob.run.fork, "the answer reached the server")
        find(trapped.sub, "Send Dan").fn()
        assert_eq(dan.run.rescueOf, carl.uid)
        -- the Runs tab of the panel tells the same story
        env.ISCollapsableWindow = { derive = function(base) return setmetatable({}, { __index = base }) end }
        env.require("ZondreSettlement/ZS_Panel")
        local text = ZS.Panel.Window.runsText({}, ZS.State.territory(s.sid))
        for _, part in ipairs({ "Trapped out there", "Carl: trapped", "Rumors", "a gang den", "Out now", "Dan (",
                "to rescue Carl" }) do
            assert_true(string.find(text, part, 1, true) ~= nil, part)
        end
    end)

    it("the settler menu accuses only with evidence and answers a traitor's deal", function()
        local t, alice, uid, shell = sp()
        local env = t.env
        env.ISContextMenu = fakeMenu()
        env.getSpecificPlayer = function() return alice end
        alice.isDead = function() return false end
        env.require("ZondreSettlement/ZS_ClaimTool")
        env.require("ZondreSettlement/ZS_ContextMenu")
        local ZS = t.ZS
        local bob = ZS.Ledger.member(uid)
        bob.name = "Bob"
        shell.x, shell.y = 101.5, 101.5
        local square = t.world.cell:getGridSquare(101, 101, 0)
        local function memberMenu()
            local context = fakeMenu()
            ZS.ContextMenu.fill(0, context, { { getSquare = function() return square end } }, false)
            for _, option in ipairs(context.options) do
                if option.sub ~= nil and string.find(tostring(option.name), "Bob", 1, true) then return option.sub end
            end
            return nil
        end
        assert_nil(find(memberMenu(), "Confront them with the evidence"), "nothing on them")
        ZS.Loyalty.clue(bob, "j_hint_sleep", {})
        local weak = find(memberMenu(), "Confront them (not enough evidence: 1/2)")
        assert_true(weak ~= nil and weak.notAvailable)
        ZS.Loyalty.clue(bob, "j_hint_knife", {})
        assert_true(find(memberMenu(), "Confront them with the evidence") ~= nil)
        -- a schemer bargains; the owner takes the deal from the same menu
        bob.motive = "thief"
        bob.plan = { phase = "scheming", progress = 10 }
        ZS.Plots.adapters.roll = function() return 0.0 end
        ZS.chance = function() return 0.99 end
        find(memberMenu(), "Confront them with the evidence").fn()
        assert_true(bob.deal ~= nil)
        local menu = memberMenu()
        assert_nil(find(menu, "Confront them with the evidence"))
        assert_true(find(menu, "No deal") ~= nil)
        find(menu, "Take the deal: let them go for their crew's hideout").fn()
        assert_nil(ZS.Ledger.member(uid), "they walked away")
        -- the panel card says what the journal has on someone
        env.ISCollapsableWindow = { derive = function(base) return setmetatable({}, { __index = base }) end }
        env.require("ZondreSettlement/ZS_Panel")
        local card = setmetatable({}, { __index = ZS.Panel.Window })
        local text = card:memberText({ uid = "nobody", name = "Dan", role = "idle", status = "active", suspect = true,
            evidence = 3 })
        assert_true(string.find(text, "Evidence: 3", 1, true) ~= nil, text)
    end)

    it("orders list every role; the card shows skills, rest and the base", function()
        local t, alice, uid, shell = sp()
        local env = t.env
        env.ISContextMenu = fakeMenu()
        env.getSpecificPlayer = function() return alice end
        alice.isDead = function() return false end
        env.require("ZondreSettlement/ZS_ClaimTool")
        env.require("ZondreSettlement/ZS_ContextMenu")
        local ZS = t.ZS
        ZS.Ledger.member(uid).name = "Bob"
        ZS.Ledger.touchMember(uid)
        shell.x, shell.y = 101.5, 101.5
        local square = t.world.cell:getGridSquare(101, 101, 0)
        local context = fakeMenu()
        ZS.ContextMenu.fill(0, context, { { getSquare = function() return square end } }, false)
        local member
        for _, option in ipairs(context.options) do
            if option.sub ~= nil and string.find(tostring(option.name), "Bob", 1, true) then member = option.sub end
        end
        local orders = find(member, "Orders")
        assert_true(orders ~= nil and orders.sub ~= nil, "an Orders submenu")
        assert_eq(#orders.sub.options, #ZS.Roles.LIST)
        find(orders.sub, "Night watch").fn()
        assert_eq(ZS.Ledger.member(uid).role, "watch")
        -- a stranger can be asked to bring their whole group
        local strangerUid, stranger = t.npc({ x = 101.5, y = 102.5, name = "Stan" })
        context = fakeMenu()
        ZS.ContextMenu.fill(0, context, { stranger }, false)
        assert_true(find(context, "Invite their whole group") ~= nil)
        local _ = strangerUid
        -- the card
        env.ISCollapsableWindow = { derive = function(base) return setmetatable({}, { __index = base }) end }
        env.require("ZondreSettlement/ZS_Panel")
        ZS.Client.detail = { members = { { uid = "u1", morale = 50, loyalty = 50, needs = { food = 70, water = 70, rest = 20 },
            skills = { { name = "medic", v = 62, level = "skilled" }, { name = "cook", v = 30, level = "capable" } } } } }
        local card = setmetatable({}, { __index = ZS.Panel.Window })
        local text = card:memberText({ uid = "u1", name = "Dan", role = "medic", status = "active", tired = "tired",
            formerLeader = true })
        for _, piece in ipairs({ "medicine 62 (skilled)", "Rest: 20", "Tired", "Used to lead their own group" }) do
            assert_true(string.find(text, piece, 1, true) ~= nil, piece .. " in " .. text)
        end
        local base = ZS.Panel.buildingsText({ beds = 3, stoves = 1, generatorsOn = 0, collectors = 2, radios = 1,
            infirmary = true, fence = 40, boarded = 2, windows = 6 })
        for _, piece in ipairs({ "kitchen", "rain collectors x2", "infirmary", "40%", "2/6" }) do
            assert_true(string.find(base, piece, 1, true) ~= nil, piece .. " in " .. base)
        end
    end)

    it("the Talk choice labels are localized", function()
        local t = H.boot({ mode = "sp", lang = "RU" })
        t.env.getText = function(key)
            if key == "UI_ZS_TalkRecruit" then return "Переезжай к нам в поселение." end
            return key
        end
        t.env.require("ZondreSettlement/ZS_TalkUI")
        t.env.fire("OnGameStart")
        local label
        for _, choice in ipairs(t.A.TalkIntents.choices) do if choice.id == "ZS_RECRUIT" then label = choice.text end end
        assert_eq(label, "Переезжай к нам в поселение.")
    end)

    it("journal entries render in the client's language", function()
        local t = H.boot({ mode = "sp", lang = "RU" })
        local text = t.ZS.Client.renderEntry({ k = "j_run_return", v = { name = "Боб", count = 3, cat = "medical" } })
        assert_true(string.find(text, "медикаменты", 1, true) ~= nil, text)
    end)
end)
