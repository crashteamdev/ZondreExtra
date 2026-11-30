-- Fame, guests at the gate, raids and what settlers remember.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement events", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

-- alice's settlement (a 10x8 house + yard around 100..109 x 100..107), a storage box,
-- and a spawner that creates test actors where A-Life would have placed them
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
    t.ZS.Economy.adapters.countBeds = function() return 2 end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    t.ZS.Economy.adapters.foodValue = function(item) return rawget(item, "food") or 0 end
    t.ZS.Economy.adapters.waterIn = function(item) return rawget(item, "water") or 0 end
    t.ZS.Fame.adapters.heatScore = function() return opts.heat end
    t.ZS.Visitors.adapters.roll = function() return 0.5 end
    t.sandbox = t.env.SandboxVars.ZondreSettlement

    t.spawned = {}
    local Sp = t.ZS.Spawner
    Sp.adapters.faction = function(kind) return kind == "hostile" and "raiders" or "survivors" end
    Sp.adapters.profiles = function(count) local ids = {} for i = 1, count do ids[i] = "p" .. i end return ids end
    Sp.adapters.spawn = function(player, args, finish)
        t.spawned[#t.spawned + 1] = args
        if opts.refuseSpawn then finish(nil, "refused") return false end
        local uids = {}
        for i = 1, args.count do
            local uid = t.npc({ x = args.x + i, y = args.y, name = "Stranger" .. #t.spawned .. i,
                memory = { debugSpawn = true, groupId = "alife-admin-group:" .. args.requestId,
                    hostileOverride = args.hostileOverride, stance = args.stance } })
            uids[i] = uid
        end
        finish(uids)
        return true
    end
    return t, alice, s
end

local function settler(t, alice, spec)
    spec = spec or {}
    local uid, shell = t.npc({ x = spec.x or 106, y = spec.y or 104, name = spec.name or "Bob" })
    t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
    local decision = t.ZS.Recruitment.ask(alice, t.record(uid), shell)
    assert_eq(decision.outcome, "accept")
    local member = t.ZS.Ledger.member(uid)
    member.motive = spec.motive or "genuine"
    if spec.role then member.role = spec.role end
    if spec.traits then for k, v in pairs(spec.traits) do member.traits[k] = v end end
    return uid, shell, member
end

local function kill(t, uid)
    local record = t.record(uid)
    t.A.ActorRegistry.update(uid, record.revision, function(r) r.lifecycle = "dead" end)
end

local function journalKeys(s)
    local keys = {}
    for _, entry in ipairs(s.journal or {}) do keys[#keys + 1] = entry.k end
    return keys
end

local function has(list, value)
    for _, v in ipairs(list) do if v == value then return true end end
    return false
end

local function rolls(list)
    return function() return table.remove(list, 1) or 0.99 end
end

describe("memories", function()
    it("fade, stack, explain the mood and move morale", function()
        local t, alice = base()
        local _, _, bob = settler(t, alice)
        local M = t.ZS.Memories
        M.add(bob, "gift")
        M.add(bob, "gift")
        assert_eq(#bob.memories, 1)
        assert_eq(bob.memories[1].n, 2)
        local full = M.effect(bob)
        assert_true(full > 10, "two gifts lift the mood: " .. full)
        t.advanceHours(24)
        assert_true(M.effect(bob) < full, "and fade with time")
        t.advanceHours(30)
        M.prune(bob)
        assert_eq(#bob.memories, 0)

        local plain = t.ZS.Economy.morale(bob, {})
        M.add(bob, "raid_lost")
        assert_true(t.ZS.Economy.morale(bob, {}) < plain - 10, "a lost raid weighs on morale")
        local rows = M.list(bob)
        assert_eq(rows[1].k, "raid_lost")
    end)

    it("a death is remembered by everyone else, scaled by how sociable they are", function()
        local t, alice = base()
        local _, _, bob = settler(t, alice, { name = "Bob" })
        local carl = select(3, settler(t, alice, { name = "Carl", x = 107 }))
        local dana = select(3, settler(t, alice, { name = "Dana", x = 105 }))
        carl.traits.sociability, dana.traits.sociability = 90, 10
        t.ZS.Members.leave(bob, "dead", "j_died")
        assert_eq(carl.memories[#carl.memories].k, "comrade_died")
        assert_eq(carl.memories[#carl.memories].name, bob.name)
        assert_true(t.ZS.Memories.effect(carl) < t.ZS.Memories.effect(dana), "the sociable one grieves more")
    end)
end)

describe("fame", function()
    it("grows with people, wealth and renown, crosses tiers and reaches the public view", function()
        local t, alice, s = base()
        for i = 1, 4 do settler(t, alice, { name = "S" .. i, x = 104 + i }) end
        s.economy = s.economy or {}
        s.economy.wealth = 12
        t.ZS.Fame.add(s.sid, "raid_repelled")
        t.ZS.Fame.settlementHour(s)
        assert_true(s.fame.value >= 40, "fame " .. tostring(s.fame.value))
        assert_eq(s.fame.tier, "known")
        assert_true(has(journalKeys(s), "j_fame_known"))
        assert_eq(t.ZS.State.territory(s.sid).fameTier, "known")
        local renown = s.fame.renown
        t.advanceHours(24 * 5)
        t.ZS.Fame.settlementHour(s)
        assert_true(s.fame.renown < renown, "renown decays")
    end)

    it("is part of the recruitment decision", function()
        local t = base()
        local inputs = { stance = "neutral", traits = { sociability = 50 }, settlement = { fame = 96 } }
        assert_eq(t.ZS.Recruit.terms(inputs).fame, 8)
        inputs.asking = true
        assert_eq(t.ZS.Recruit.terms(inputs).asking, 15)
    end)

    it("makes A-Life's raids hotter around the owner's base and aims them at it", function()
        local t, alice, s = base()
        s.fame = { value = 80, tier = "famous" }
        t.ZS.Ledger.touchTerritory(s.sid)
        local result = t.A.BaseHeat.target(alice)
        assert_true(result.mult > 2, "mult " .. tostring(result.mult))
        assert_true(result.anchor)
        local far = t.player("bob", 900, 900)
        assert_eq(t.A.BaseHeat.target(far).mult, 1)
        t.sandbox.SettlementRaidHeat = false
        assert_eq(t.A.BaseHeat.target(alice).mult, 1)
        t.sandbox.SettlementRaidHeat = true
    end)
end)

describe("guests at the gate", function()
    local function arrive(t, s)
        local visit = s.visit
        for _, uid in ipairs(visit.uids) do
            local shell = t.A.Watchdog.bindings[uid].shell
            shell.x, shell.y = visit.gate.x, visit.gate.y
        end
        t.ZS.Visitors.step(s)
    end

    it("a refugee walks up, waits outside, and is easy to take in", function()
        local t, alice, s = base()
        assert_true(t.ZS.Visitors.start(s, "refugee", alice))
        local args = t.spawned[1]
        assert_eq(args.mode, "guard")
        assert_eq(args.playerStance, "friendly")
        assert_false(t.ZS.Territory.contains(s.rects, args.x, args.y, 0), "the gate is outside the territory")
        assert_eq(s.visit.state, "coming")
        local uid = s.visit.uids[1]
        assert_eq(t.ZS.State.visitor(uid).kind, "refugee")
        arrive(t, s)
        assert_eq(s.visit.state, "waiting")
        assert_true(has(journalKeys(s), "j_visit_refugee"))

        -- spawned by A-Life's spawner, still eligible; came to ask, so a neutral yes is easy
        local record, shell = t.record(uid), t.A.Watchdog.bindings[uid].shell
        assert_eq(t.ZS.Recruitment.ineligible(alice, record, s), nil)
        local inputs = t.ZS.Recruitment.inputs(alice, record, shell, s)
        assert_true(inputs.asking)
        assert_eq(inputs.groupMatesNear, 0)
        t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
        local decision = t.ZS.Recruitment.ask(alice, record, shell)
        assert_eq(decision.outcome, "accept")
        assert_eq(t.ZS.State.visitor(uid), nil)
        assert_true(t.ZS.Ledger.member(uid) ~= nil)
        assert_eq(s.visit, nil)
        assert_true(t.ZS.Memories ~= nil)
    end)

    it("leave when nobody takes them in, and sending them off upsets the kind-hearted", function()
        local t, alice, s = base()
        local _, _, kind = settler(t, alice, { name = "Kind", traits = { morality = 80 } })
        local _, _, hard = settler(t, alice, { name = "Hard", x = 107, traits = { morality = 20 } })
        t.ZS.Visitors.start(s, "refugee", alice)
        arrive(t, s)
        local uid = s.visit.uids[1]
        local ok = t.ZS.Visitors.sendAway(alice, uid)
        assert_true(ok)
        assert_eq(s.visit, nil)
        assert_eq(t.ZS.State.visitor(uid), nil)
        assert_eq(t.memory(uid).stance, nil)
        local function remembers(member)
            for _, m in ipairs(member.memories or {}) do if m.k == "turned_away" then return true end end
            return false
        end
        assert_true(remembers(kind))
        assert_false(remembers(hard))

        -- the next guest just leaves after waiting
        s.nextVisitHours = 0
        t.ZS.Visitors.start(s, "refugee", alice)
        arrive(t, s)
        t.advanceHours(6)
        t.ZS.Visitors.step(s)
        assert_eq(s.visit, nil)
        assert_true(s.nextVisitHours > t.ZS.hours())
    end)

    it("a wounded stranger brings pursuers; beating them is something people talk about", function()
        local t, alice, s = base()
        t.ZS.Visitors.start(s, "wounded", alice)
        arrive(t, s)
        local uid = s.visit.uids[1]
        local record, shell = t.record(uid), t.A.Watchdog.bindings[uid].shell
        assert_true(t.ZS.Recruitment.inputs(alice, record, shell, s).hpFrac <= 0.45)
        t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
        assert_eq(t.ZS.Recruitment.ask(alice, record, shell).outcome, "accept")
        assert_eq(s.visit.pursuit.state, "pending")
        t.advanceHours(1.5)
        t.ZS.Visitors.step(s)
        assert_eq(s.visit.pursuit.state, "up")
        local hunt = t.spawned[2]
        assert_eq(hunt.mode, "assault")
        assert_true(hunt.hostileOverride)
        assert_eq(hunt.targetUsername, "alice")
        assert_true(has(journalKeys(s), "j_pursuers"))
        for _, hunter in ipairs(s.visit.pursuit.uids) do kill(t, hunter) end
        local renown = s.fame and s.fame.renown or 0
        t.ZS.Visitors.step(s)
        assert_eq(s.visit, nil)
        assert_true(has(journalKeys(s), "j_pursuers_beaten"))
        assert_true(s.fame.renown > renown)
    end)

    it("a trader swaps goods once per offer and never joins", function()
        local t, alice, s = base()
        t.ZS.Visitors.start(s, "trader", alice)
        arrive(t, s)
        local uid = s.visit.uids[1]
        local trader = t.ZS.Visitors.visitorOf(uid)
        trader.offers = { { give = "medical", n = 1, items = { "Base.Bandage" }, want = "food", m = 2 } }
        local shell = t.A.Watchdog.bindings[uid].shell
        alice.x, alice.y = shell.x + 1, shell.y
        local added = {}
        alice:getInventory().AddItem = function(_, fullType) added[#added + 1] = fullType return H.item(fullType) end
        t.ZS.Visitors.adapters.kindOf = function(item) return rawget(item, "kind") end
        local beans = H.item("Base.TinnedBeans")
        beans.kind = "food"
        beans.container = alice:getInventory()
        alice.inventoryItems = { beans }
        local ok, key = t.ZS.Visitors.trade(alice, uid, 1)
        assert_false(ok)
        assert_eq(key, "cant_afford")
        local soup = H.item("Base.TinnedSoup")
        soup.kind = "food"
        soup.container = alice:getInventory()
        table.insert(alice.inventoryItems, soup)
        ok, key = t.ZS.Visitors.trade(alice, uid, 1)
        assert_true(ok, tostring(key))
        assert_eq(#alice.inventoryItems, 0)
        assert_eq(added[1], "Base.Bandage")
        ok, key = t.ZS.Visitors.trade(alice, uid, 1)
        assert_eq(key, "offer_gone")
        assert_eq(t.ZS.Recruitment.ineligible(alice, t.record(uid), s), "recruit_refuse_trader")
        assert_true(has(journalKeys(s), "j_trade"))
    end)

    it("a spy joins at once, gets noticed, slips away and the raid follows", function()
        local t, alice, s = base()
        local _, _, guard = settler(t, alice, { name = "Gus", role = "guard" })
        t.ZS.Visitors.start(s, "spy", alice)
        arrive(t, s)
        assert_true(has(journalKeys(s), "j_visit_refugee"), "a spy looks like a refugee")
        assert_eq(t.ZS.State.visitor(s.visit.uids[1]).kind, "refugee")
        local uid = s.visit.uids[1]
        local decision = t.ZS.Recruitment.ask(alice, t.record(uid), t.A.Watchdog.bindings[uid].shell)
        assert_eq(decision.outcome, "accept")
        local spy = t.ZS.Ledger.member(uid)
        assert_eq(spy.motive, "spy")
        assert_eq(spy.raidFaction, "raiders")
        assert_true(t.ZS.Loyalty.bad(spy))
        t.ZS.chance = function() return 0.05 end -- notices everything, never redeems (morality aside)
        spy.traits.morality, spy.traits.greed, spy.loyalty = 0, 100, 0
        for _ = 1, 60 do
            t.advanceHours(1)
            if t.ZS.Ledger.member(uid) == nil then break end
            t.ZS.Loyalty.hourMember(spy, s)
        end
        local keys = journalKeys(s)
        assert_true(has(keys, "j_hint_spy_walls") or has(keys, "j_hint_spy_count") or has(keys, "j_hint_spy_radio"))
        assert_eq(t.ZS.Ledger.member(uid), nil)
        assert_true(has(keys, "j_spy_gone"))
        assert_true(s.raid ~= nil, "the raid is on its way")
        assert_true(s.raid.informed)
        assert_eq(s.raid.factionId, "raiders")
        assert_true(s.raid.strikeAtHours - t.ZS.hours() <= 36)
        assert_true(guard ~= nil)
    end)
end)

describe("raids", function()
    it("watchers come, a guard spots them, killing them calls the raid off", function()
        local t, alice, s = base()
        settler(t, alice, { name = "Gus", role = "guard" })
        local R = t.ZS.Raids
        R.adapters.roll = rolls({ 0.5, 0.1, 0.1 })
        local raid = R.begin(s)
        assert_eq(raid.stage, "watch")
        R.step(s)
        assert_eq(raid.watchers.state, "up")
        assert_eq(t.spawned[1].mode, "guard")
        assert_false(t.ZS.Territory.contains(s.rects, t.spawned[1].x, t.spawned[1].y, 10))
        R.watchHour(s, raid)
        assert_true(raid.spotted)
        assert_true(has(journalKeys(s), "j_raid_watchers"))
        assert_eq(t.ZS.State.territory(s.sid).alert, "watchers")
        for _, uid in ipairs(raid.watchers.uids) do kill(t, uid) end
        R.step(s)
        assert_eq(s.raid, nil)
        assert_true(has(journalKeys(s), "j_raid_called_off"))
        assert_true(s.lastRaidHours ~= nil)
        assert_eq(t.ZS.State.territory(s.sid).alert, nil)
    end)

    it("strikes at night in waves; beating them off lifts everyone", function()
        local t, alice, s = base()
        local _, _, gus = settler(t, alice, { name = "Gus", role = "guard" })
        s.fame = { value = 70, tier = "famous", renown = 0 }
        local R = t.ZS.Raids
        R.adapters.roll = rolls({ 0.5, 0.5 })
        local raid = R.begin(s)
        local hod = (t.ZS.hourOfDay() + (raid.strikeAtHours - t.ZS.hours())) % 24
        assert_true(hod >= 21 or hod < 4, "a night attack, at " .. hod)
        raid.watchers = { state = "none" }
        t.advanceHours(raid.strikeAtHours - t.ZS.hours() + 0.1)
        R.step(s)
        assert_eq(raid.stage, "active")
        assert_eq(raid.waves, 2)
        local wave = t.spawned[#t.spawned]
        assert_eq(wave.mode, "assault")
        assert_eq(wave.targetUsername, "alice")
        assert_true(wave.hostileOverride)
        assert_true(has(journalKeys(s), "j_raid_start"))
        assert_eq(t.ZS.State.territory(s.sid).alert, "raid")
        -- settlers treat raiders as enemies
        local raider = t.record(raid.uids[1])
        assert_eq(t.A.Relations.status(t.record(gus.uid), raider), "hostile")
        t.advanceHours(0.2)
        R.step(s)
        assert_eq(raid.wave, 2)
        for _, uid in ipairs(raid.uids) do kill(t, uid) end
        R.step(s)
        assert_eq(s.raid, nil)
        assert_true(has(journalKeys(s), "j_raid_repelled"))
        local remembered = false
        for _, m in ipairs(gus.memories) do if m.k == "raid_repelled" then remembered = true end end
        assert_true(remembered)
        assert_true(s.fame.renown >= 10)
    end)

    it("with the owners away the fight happens off-screen, and a lost one costs supplies", function()
        local t, alice, s = base({ items = {} })
        for i = 1, 6 do t.box:AddItem(H.item("Base.Item" .. i)) end
        local R = t.ZS.Raids
        R.adapters.roll = rolls({ 0.5, 0.5, 0.99, 0.99 })
        local raid = R.begin(s)
        raid.watchers = { state = "none" }
        alice.x, alice.y = 2000, 2000
        t.loaded = false
        t.advanceHours(raid.strikeAtHours - t.ZS.hours() + 0.1)
        R.step(s)
        assert_eq(raid.stage, "strike")
        t.advanceHours(25)
        R.step(s)
        assert_eq(s.raid, nil)
        assert_true(has(journalKeys(s), "j_raid_far_lost"))
        assert_true((s.raidLoss or 0) > 0)
        t.loaded = true
        R.step(s)
        assert_eq(s.raidLoss, nil)
        assert_true(#t.box.items < 6)
        assert_true(has(journalKeys(s), "j_raid_looted"))
    end)

    it("only start when the place is known and the cooldown is over", function()
        local t, alice, s = base()
        settler(t, alice)
        local R = t.ZS.Raids
        R.adapters.roll = function() return 0 end
        s.fame = { value = 5 }
        assert_false(R.maybeStart(s))
        s.fame = { value = 60 }
        s.lastRaidHours = t.ZS.hours() - 24
        assert_false(R.maybeStart(s))
        s.lastRaidHours = nil
        assert_true(R.maybeStart(s))
        assert_true(s.raid ~= nil)
        t.sandbox.Raids = 1
        assert_false(R.enabled())
        t.sandbox.Raids = 3
    end)
end)
