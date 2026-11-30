-- Phases 2-5: supply runs, economy, loyalty / traitors, farming.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement systems", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

-- alice's settlement with one storage container (a fake ItemContainer)
local function base(opts)
    opts = opts or {}
    local t = H.boot({ mode = "server", client = false, sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "post", { x = 96, y = 96, z = 0 }, 0)
    local s = t.ZS.Ledger.settlementOf(alice)
    local box = H.container(opts.items or {})
    t.box = box
    t.loaded = opts.loaded ~= false
    t.ZS.Storage.adapters.containers = function() return t.loaded and { box } or {} end
    t.ZS.Storage.adapters.loaded = function() return t.loaded end
    t.ZS.Economy.adapters.countBeds = function() return opts.beds or 2 end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    t.ZS.Economy.adapters.foodValue = function(item) return rawget(item, "food") or 0 end
    t.ZS.Economy.adapters.waterIn = function(item) return rawget(item, "water") or 0 end
    t.ZS.Economy.adapters.takeWater = function(item, litres)
        local taken = math.min(rawget(item, "water") or 0, litres)
        item.water = (rawget(item, "water") or 0) - taken
        return taken
    end
    -- nothing happens on the road unless a test says so (test_stories)
    t.ZS.Stories.adapters.roll = function() return 0.99 end
    return t, alice, s
end

local function settler(t, alice, spec)
    spec = spec or {}
    local uid, shell = t.npc({ x = spec.x or 106, y = spec.y or 104, name = spec.name or "Bob" })
    t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
    local decision = t.ZS.Recruitment.ask(alice, t.record(uid), shell)
    assert_eq(decision.outcome, "accept")
    local member = t.ZS.Ledger.member(uid)
    if spec.motive then member.motive = spec.motive end
    if spec.traits then for k, v in pairs(spec.traits) do member.traits[k] = v end end
    return uid, shell, member
end

local function food(units)
    local item = H.item("Base.TinnedBeans", { category = "Food" })
    item.food = units
    return item
end

local function water(litres)
    local item = H.item("Base.WaterBottle", { category = "Water" })
    item.water = litres
    return item
end

local function setLifecycle(t, uid, lifecycle)
    local record = t.record(uid)
    t.A.ActorRegistry.update(uid, record.revision, function(r) r.lifecycle = lifecycle end)
end

local function finishDirective(t, alice, uid, shell)
    local member = t.ZS.Ledger.member(uid)
    local d = member.directive
    assert_true(d ~= nil, "a directive is pending")
    shell.x, shell.y = d.x, d.y
    t.cmd(alice, "done", { uid = uid, id = d.id })
end

describe("supply runs", function()
    it("go out live, simulate off-screen, come back and fill the storage", function()
        local t, alice, s = base()
        t.ZS.Scavenge.adapters.destination = function(b) return { x = b.x + 200, y = b.y, z = 0 } end
        local uid, shell, member = settler(t, alice)
        t.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "medical" } })
        assert_eq(member.run.state, "outbound")
        local memory = t.memory(uid)
        assert_eq(memory.behaviorProfile, "scavenger")
        assert_eq(memory.scavengeWanted, "medical")
        assert_eq(memory.scavengeArea.x, s.depot.x + 200)

        -- A-Life puts them to sleep far away: the run goes off-screen
        setLifecycle(t, uid, "dormant")
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "offline")
        assert_eq(member.status, "away")
        assert_eq(t.record(uid).worldPosition.x, s.depot.x + 200)
        assert_eq(t.ZS.State.member(uid).status, "away")

        -- time passes; survives (no risk), comes back with loot
        t.ZS.chance = function() return 0.99 end
        t.advanceHours(30)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "returning")
        assert_true(#member.run.pendingLoot > 0)
        assert_true(t.record(uid).worldPosition.x < s.depot.x + 60)

        -- they show up near home and walk to the depot
        setLifecycle(t, uid, "active")
        t.ZS.Scavenge.tick(true)
        assert_eq(member.directive.kind, "deliver")
        local expected = #member.run.pendingLoot
        finishDirective(t, alice, uid, shell)
        assert_eq(#t.box.items, expected)
        assert_eq(member.run.state, "cooldown")
        assert_eq(s.journal[#s.journal].k, "j_run_return")
        -- and rest at home between runs
        assert_eq(t.memory(uid).stance, "camp")
    end)

    it("an unseen return walks straight into the storage", function()
        local t, alice = base()
        t.ZS.Scavenge.adapters.destination = function(b) return { x = b.x + 150, y = b.y, z = 0 } end
        local uid, _, member = settler(t, alice)
        t.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "food" } })
        setLifecycle(t, uid, "dormant")
        t.ZS.Scavenge.tick(true)
        t.ZS.chance = function() return 0.99 end
        t.advanceHours(30)
        t.ZS.Scavenge.tick(true)
        t.advanceHours(2)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "cooldown")
        assert_true(#t.box.items > 0)
    end)

    it("can end in death", function()
        local t, alice, s = base({ sandbox = { ScavengeRisk = 400 } })
        t.ZS.Scavenge.adapters.destination = function(b) return { x = b.x + 450, y = b.y, z = 0 } end
        local uid = settler(t, alice)
        t.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "ammo" } })
        setLifecycle(t, uid, "dormant")
        t.ZS.Scavenge.tick(true)
        -- first roll below 0.3 x risk (death), second above the 10% miracle and the trapped half
        local rolls = { 0.01, 0.7 }
        t.ZS.chance = function() return table.remove(rolls, 1) or 0.5 end
        t.advanceHours(40)
        t.ZS.Scavenge.tick(true)
        assert_nil(t.ZS.Ledger.member(uid))
        assert_eq(s.journal[#s.journal].k, "j_lost")
    end)
end)

describe("economy", function()
    it("meals eat the food that spoils first and refill the needs", function()
        local fresh, canned = food(30), food(30)
        fresh.getAge = function() return 5 end
        fresh.getOffAgeMax = function() return 6 end
        local t, alice, s = base({ items = { canned, fresh, food(30), food(30), water(5) } })
        local uid, _, member = settler(t, alice)
        member.needs.food, member.needs.water = 30, 30
        t.ZS.Economy.mealFor(s, { member })
        assert_false(t.box:contains(fresh), "the spoiling food went first")
        assert_eq(member.needs.food, 80)
        assert_eq(member.needs.water, 80)
        local _ = uid
    end)

    it("an unreachable storage means debt, paid when it loads again", function()
        local t, alice, s = base({ items = { food(200), water(10) } })
        local _, _, member = settler(t, alice)
        t.loaded = false
        t.ZS.Economy.mealFor(s, { member })
        assert_eq(s.economy.foodDebt, 50)
        assert_eq(#t.box.items, 2)
        t.loaded = true
        t.ZS.Economy.mealFor(s, { member })
        assert_eq(s.economy.foodDebt, 0)
        -- 50 debt + 50 meal eaten from a 200-unit item (whole item consumed)
        assert_eq(#t.box.items, 1)
    end)

    it("freezes while every owner is away", function()
        local t, alice, s = base()
        local _, _, member = settler(t, alice)
        member.needs.food = 50
        t.world.players = {}
        s.economy.ownersSeenHours = t.ZS.hours() - 5
        t.ZS.Economy.settlementHour(s)
        assert_true(s.economy.frozen)
        assert_eq(member.needs.food, 50)
    end)

    it("hunger and misery make people leave", function()
        local t, alice, s = base()
        local uid, _, member = settler(t, alice)
        member.morale = 10
        member.miserableSince = t.ZS.hours() - 50
        assert_true(t.ZS.Economy.leaveCheck(member))
        assert_nil(t.ZS.Ledger.member(uid))
        assert_eq(s.journal[#s.journal].k, "j_left")
    end)

    it("morale follows the needs", function()
        local t, alice, s = base()
        local _, _, member = settler(t, alice)
        member.needs = { food = 100, water = 100, safety = 100, comfort = 100, social = 100 }
        assert_eq(math.floor(t.ZS.Economy.morale(member, {})), 100)
        member.needs = { food = 0, water = 0, safety = 0, comfort = 0, social = 0 }
        assert_eq(math.floor(t.ZS.Economy.morale(member, {})), 10)
        local _ = s
    end)
end)

describe("loyalty and bad actors", function()
    it("a thief schemes, cases the storage, gets seen, then steals and runs", function()
        local items = { H.item("Base.Pistol", { category = "Weapon" }), H.item("Base.Bandage", { category = "FirstAid" }),
            H.item("Base.Plank", { category = "Material" }), food(30) }
        local t, alice, s = base({ items = items })
        local uid, shell, member = settler(t, alice, { motive = "thief", traits = { greed = 90, diligence = 80,
            morality = 10 } })
        member.joinedAtHours = t.ZS.hours() - 30
        local guardUid, _, guard = settler(t, alice, { x = 101, y = 102, name = "Gary" })
        guard.role = "guard"
        guard.lastPos = { x = 101, y = 102, z = 0 }

        -- probation is over; it is night and the owner went away
        t.world.gameMs = math.floor(t.world.gameMs / 86400000) * 86400000 + 23 * 3600000
        alice.x, alice.y = 400, 400
        t.ZS.chance = function() return 0.99 end
        t.ZS.Loyalty.hourMember(member, s)
        assert_eq(member.plan.phase, "scheming")
        t.ZS.Loyalty.hourMember(member, s)
        assert_gt(member.plan.progress, 0)
        assert_eq(member.directive.kind, "case")

        -- the guard saw it
        finishDirective(t, alice, uid, shell)
        assert_eq(member.plan.hintsSeen, 1)
        assert_eq(s.journal[#s.journal].k, "j_hint_seen")
        assert_true(t.ZS.State.member(uid).suspect)

        -- the plan ripens: strike
        guard.role = "idle"
        member.plan.progress = 120
        t.ZS.Loyalty.hourMember(member, s)
        local stolen = t.memory(uid).stolenLoot
        assert_true(stolen ~= nil and #stolen >= 3, "items taken into stolenLoot")
        assert_eq(#t.box.items, 0)
        assert_eq(member.directive.kind, "flee")
        finishDirective(t, alice, uid, shell)
        assert_nil(t.ZS.Ledger.member(uid))
        assert_eq(s.journal[#s.journal].k, "j_theft")
        local _ = guardUid
    end)

    it("being saved can turn a schemer into a real settler", function()
        local t, alice, s = base()
        local _, _, member = settler(t, alice, { motive = "thief" })
        member.plan.phase = "scheming"
        member.loyalty, member.morale = 80, 80
        t.ZS.Loyalty.event(member, "saved", alice)
        assert_true(t.ZS.Loyalty.redemptionChance(member) > 0.4)
        t.world.gameMs = math.floor(t.world.gameMs / 86400000) * 86400000 + 12 * 3600000
        t.ZS.chance = function() return 0.1 end
        t.ZS.Loyalty.hourMember(member, s)
        assert_eq(member.motive, "genuine")
        assert_eq(s.journal[#s.journal].k, "j_redeemed")
    end)

    it("confronting: an innocent is hurt, a schemer may confess", function()
        local t, alice, s = base()
        local uid, _, good = settler(t, alice)
        local before = good.loyalty
        -- nothing in the journal about them yet: no grounds
        t.cmd(alice, "confront", { uid = uid })
        assert_eq(good.loyalty, before)
        local toasts = t.toasts()
        assert_eq(toasts[#toasts], "err_no_evidence")
        t.ZS.Loyalty.clue(good, "j_hint_seen", { witness = "Gary" })
        t.cmd(alice, "confront", { uid = uid })
        assert_eq(good.loyalty, before - 10)
        assert_nil(good.evidence, "the matter is settled")
        local _, _, schemer = settler(t, alice, { x = 107, motive = "thief" })
        schemer.plan.phase = "scheming"
        t.ZS.Loyalty.clue(schemer, "j_hint_seen", { witness = "Gary" })
        t.ZS.chance = function() return 0.0 end
        local ok, outcome = t.ZS.Loyalty.confront(schemer, alice)
        assert_true(ok) assert_eq(outcome, "confess")
        assert_eq(schemer.motive, "genuine")
        assert_eq(s.journal[#s.journal].k, "j_confessed")
    end)

    it("an infiltrator's strike: hostile to the victim, settlers turn on them, the safehouse does not protect", function()
        local t, alice = base()
        local uid, _, traitor = settler(t, alice, { motive = "infiltrator" })
        local other = settler(t, alice, { x = 107, name = "Dana" })
        assert_true(t.ZS.Loyalty.strike(traitor, "alice", "planned"))
        local record = t.record(uid)
        assert_true(record.memory.hostileOverride)
        assert_eq(record.memory.behaviorProfile, "manhunt")
        assert_eq(t.A.Relations.playerStance(record, alice), "hostile")
        assert_true(t.A.Relations.hostileToPlayer(record, alice))
        assert_eq(t.A.Relations.status(t.record(other), record), "hostile")
        -- inside a safehouse the victim is fair game during the strike only
        t.env.SafeHouse.getSafeHouse = function() return {} end
        assert_nil(t.A.TargetPolicy.protection(alice, {}))
        local bob = t.player("bob", 104, 104)
        assert_eq(t.A.TargetPolicy.protection(bob, {}), "target_safehouse")
        -- the window ends: they are gone and stay hostile
        traitor.strike.untilMs = 0
        t.ZS.Loyalty.tenMinutes()
        assert_nil(t.ZS.Ledger.member(uid))
        assert_true(t.memory(uid).hostileOverride)
    end)

    it("an evasive answer gives schemers away more often when they are dishonest", function()
        local t, alice = base()
        local _, _, liar = settler(t, alice, { motive = "thief", traits = { honesty = 0 } })
        local _, _, honest = settler(t, alice, { x = 107 })
        local dodges = 0
        for h = 1, 100 do
            t.advanceHours(1)
            if t.ZS.Loyalty.evasive(liar) then dodges = dodges + 1 end
            assert_false(t.ZS.Loyalty.evasive(honest))
        end
        assert_gt(dodges, 50)
    end)
end)

describe("farming", function()
    local function plant(x, y, opts)
        opts = opts or {}
        return { x = x, y = y, z = 0, state = "seeded", waterLvl = opts.water or 20, waterNeeded = 70,
            hasVegetable = opts.ripe == true, saveData = function(p) p.saved = (p.saved or 0) + 1 end }
    end

    it("farmers water thirsty plants with the base's water", function()
        local t, alice, s = base({ items = { water(5) } })
        local plants = { plant(102, 103), plant(103, 103, { water = 90 }), plant(140, 140) }
        t.ZS.Farming.adapters.system = function()
            return { getLuaObjectCount = function() return #plants end,
                getLuaObjectByIndex = function(_, i) return plants[i] end,
                getLuaObjectAt = function(_, x, y) for _, p in ipairs(plants) do if p.x == x and p.y == y then return p end end end }
        end
        t.ZS.Farming.probed = nil
        t.cmd(alice, "farmPlot", { x1 = 100, y1 = 100, x2 = 105, y2 = 105 })
        local uid, shell, member = settler(t, alice)
        member.skills.farm = 40 -- an average hand: one trip, 30 points of water
        t.cmd(alice, "setRole", { uid = uid, role = "farmer" })
        t.ZS.Farming.scan()
        assert_eq(member.directive.kind, "farm")
        assert_eq(member.directive.plant.x, 102)
        finishDirective(t, alice, uid, shell)
        assert_eq(plants[1].waterLvl, 50)
        assert_eq(plants[1].saved, 1)
        assert_eq(t.box.items[1].water, 4)
        local _ = s
    end)

    it("ripe crops are reported once a day", function()
        local t, alice, s = base()
        local plants = { plant(102, 103, { ripe = true, water = 90 }) }
        t.ZS.Farming.adapters.system = function()
            return { getLuaObjectCount = function() return 1 end, getLuaObjectByIndex = function() return plants[1] end }
        end
        t.ZS.Farming.probed = nil
        local uid = settler(t, alice)
        t.cmd(alice, "setRole", { uid = uid, role = "farmer" })
        t.ZS.Farming.scan()
        t.ZS.Farming.scan()
        local reports = 0
        for _, e in ipairs(s.journal) do if e.k == "j_harvest_ready" then reports = reports + 1 end end
        assert_eq(reports, 1)
    end)

    it("without a farming system the farm still feeds the base", function()
        local t, alice, s = base()
        t.ZS.Farming.adapters.system = function() return nil end
        t.ZS.Farming.probed = nil
        t.cmd(alice, "farmPlot", { x1 = 100, y1 = 100, x2 = 109, y2 = 105 })
        local uid = settler(t, alice)
        t.cmd(alice, "setRole", { uid = uid, role = "farmer" })
        t.ZS.chance = function() return 0.5 end
        local added = t.ZS.Farming.abstractDay(s)
        assert_gt(added, 0)
        assert_eq(#t.box.items, added)
    end)
end)
