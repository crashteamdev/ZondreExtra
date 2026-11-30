-- Supply runs as stories: forks on the road, runners trapped out there, rumors, reports.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement run stories", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

local function rolls(list)
    return function() return table.remove(list, 1) or 0.99 end
end

local function always(value) return function() return value end end

-- alice's settlement around 100..109 x 100..107 with a storage box and a test spawner
local function base(opts)
    opts = opts or {}
    local t = H.boot({ mode = "server", client = false, sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "post", { x = 96, y = 96, z = 0 }, 0)
    local s = t.ZS.Ledger.settlementOf(alice)
    local box = H.container({})
    t.box = box
    t.ZS.Storage.adapters.containers = function() return { box } end
    t.ZS.Storage.adapters.loaded = function() return true end
    t.ZS.Economy.adapters.countBeds = function() return 2 end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    for _, name in ipairs({ "Bonds", "Infection", "Requests", "Challenge", "Visitors", "Stories" }) do
        t.ZS[name].adapters.roll = always(0.99)
    end
    t.ZS.Stories.adapters.town = function() return "Riverside" end
    t.ZS.Stories.adapters.place = function() return { x = 400, y = 104, z = 0 } end
    t.zeds = {}
    t.ZS.Stories.adapters.zombies = function(spot, count)
        t.zeds[#t.zeds + 1] = { spot = spot, count = count }
        return count
    end
    t.given = {}
    t.ZS.Stories.adapters.give = function(player, items)
        for _, item in ipairs(items) do t.given[#t.given + 1] = item end
        return #items
    end
    t.ZS.Scavenge.adapters.destination = function(b) return { x = b.x + (opts.dest or 200), y = b.y, z = 0 } end
    t.spawned = {}
    local Sp = t.ZS.Spawner
    Sp.adapters.faction = function(kind) return kind == "hostile" and "raiders" or "survivors" end
    Sp.adapters.profiles = function(count) local ids = {} for i = 1, count do ids[i] = "p" .. i end return ids end
    Sp.adapters.spawn = function(player, args, finish)
        t.spawned[#t.spawned + 1] = args
        local uids = {}
        for i = 1, args.count do
            uids[i] = t.npc({ x = args.x + i, y = args.y, name = "Stray" .. #t.spawned,
                memory = { debugSpawn = true, groupId = "alife-admin-group:" .. args.requestId } })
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
    member.motive = "genuine"
    member.name = spec.name or "Bob"
    member.role = spec.role or "idle"
    for k, v in pairs(spec.traits or {}) do member.traits[k] = v end
    return uid, shell, member
end

local function setLifecycle(t, uid, lifecycle)
    local record = t.record(uid)
    t.A.ActorRegistry.update(uid, record.revision, function(r) r.lifecycle = lifecycle end)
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

local function reportKeys(report)
    local keys = {}
    for _, line in ipairs(report and report.lines or {}) do keys[#keys + 1] = line.k end
    return keys
end

-- sends a settler out and lets A-Life put them to sleep far away
local function sendOut(t, alice, uid, supply)
    t.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = supply or "food" } })
    setLifecycle(t, uid, "dormant")
    t.ZS.Scavenge.tick(true)
    assert_eq(t.ZS.Ledger.member(uid).run.state, "offline")
end

-- a run that goes wrong at the destination and leaves them trapped
local function trapped(t, alice, uid)
    sendOut(t, alice, uid, "ammo")
    local fates = { 0.01, 0.3 } -- death roll, then "trapped" rather than lost
    t.ZS.chance = function() return table.remove(fates, 1) or 0.99 end
    t.advanceHours(60)
    t.ZS.Scavenge.tick(true)
    t.ZS.chance = function() return 0.99 end
    local member = t.ZS.Ledger.member(uid)
    assert_eq(member.run.state, "trapped")
    return member
end

describe("forks on the road", function()
    it("the owners answer: break into a locked store for a better haul", function()
        local t, alice, s = base()
        local uid, _, member = settler(t, alice)
        -- a fork is planned (0.1 < 50%), half-way out; then it is a locked store (0.3)
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.0, 0.0, 0.3, 0.5 })
        sendOut(t, alice, uid)
        assert_true(member.run.forkAtHours ~= nil)
        t.advanceHours(1)
        t.ZS.Scavenge.tick(true)
        local fork = member.run.fork
        assert_eq(fork.kind, "cache")
        assert_true(has(journalKeys(s), "j_fork_cache"))
        assert_eq(t.ZS.State.member(uid).run.fork.kind, "cache", "the owners see the question")
        -- the run waits for the answer
        t.ZS.chance = function() return 0.99 end
        t.advanceHours(1.5)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "offline")
        assert_true(member.run.fork ~= nil)

        t.cmd(alice, "forkChoice", { uid = uid, choice = "a" })
        assert_true(has(t.toasts(), "ok_fork_chosen"))
        assert_nil(member.run.fork)
        assert_eq(member.run.bonus.cat, fork.cat)
        assert_true(member.run.bonus.n >= 3)

        t.advanceHours(30)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "returning")
        local haul = #member.run.pendingLoot
        assert_true(haul >= member.run.bonus.n + 1, "the extra finds came along")
        t.advanceHours(2)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "cooldown")
        assert_eq(#t.box.items, haul)
        -- and they tell how it went
        local report = s.reports[#s.reports]
        local keys = reportKeys(report)
        assert_eq(keys[1], "rp_went")
        assert_true(has(keys, "rp_cache_a"))
        assert_true(has(keys, "rp_loot"))
        assert_false(has(keys, "rp_self_call"))
        assert_eq(t.ZS.State.territory(s.sid).reports[1].name, "Bob")
    end)

    it("nobody answers: the runner decides by character", function()
        local t, alice, s = base()
        local uid, _, member = settler(t, alice, { traits = { courage = 80 } })
        -- a gang (0.7); a bold one fights (lean "b") and wins (0.1 < 0.7)
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.0, 0.0, 0.7, 0.1 })
        sendOut(t, alice, uid)
        t.advanceHours(1)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.fork.kind, "bandits")
        local fame = s.fame and s.fame.renown or 0
        t.advanceHours(2.5)
        t.ZS.Scavenge.tick(true)
        assert_nil(member.run.fork)
        assert_eq(member.run.bonus.cat, "weapons")
        assert_true(s.fame.renown > fame, "word of the fight spreads")
        local keys = {}
        for _, line in ipairs(member.run.log) do keys[#keys + 1] = line.k end
        assert_true(has(keys, "rp_self_call"))
        assert_true(has(keys, "rp_bandits_b_won"))
    end)

    it("ordered into a fight against their judgement, losing it is remembered", function()
        local t, alice = base()
        local uid, _, member = settler(t, alice, { traits = { courage = 10, volatility = 10 } })
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.0, 0.0, 0.7, 0.9, 0.9 })
        sendOut(t, alice, uid)
        t.advanceHours(1)
        t.ZS.Scavenge.tick(true)
        local loyalty = member.loyalty
        t.cmd(alice, "forkChoice", { uid = uid, choice = "b" })
        assert_true(member.run.hurt)
        assert_eq(member.loyalty, loyalty - 3)
        assert_true(has((function()
            local keys = {}
            for _, m in ipairs(member.memories) do keys[#keys + 1] = m.k end
            return keys
        end)(), "sent_into_danger"))
    end)

    it("a survivor brought home waits at the gate and joins", function()
        local t, alice, s = base()
        local uid, _, member = settler(t, alice)
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.0, 0.0, 0.1 })
        sendOut(t, alice, uid)
        t.advanceHours(1)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.fork.kind, "survivor")
        t.cmd(alice, "forkChoice", { uid = uid, choice = "a" })
        assert_true(member.run.guest)
        t.ZS.chance = function() return 0.99 end
        t.advanceHours(30)
        t.ZS.Scavenge.tick(true)
        t.advanceHours(2)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "cooldown")
        assert_eq(#s.guests, 1)
        -- alice is home: the survivor shows up at the gate
        t.ZS.Stories.tick(true)
        local guest = s.guests[1]
        assert_eq(guest.state, "waiting")
        local visitor = t.ZS.Visitors.visitorOf(guest.uid)
        assert_eq(visitor.kind, "saved")
        assert_eq(visitor.of, "Bob")
        assert_true(has(journalKeys(s), "j_guest_brought"))
        assert_eq(t.ZS.State.visitor(guest.uid).kind, "saved")
        -- asked, they say yes
        local newUid = guest.uid
        local decision = t.ZS.Recruitment.ask(alice, t.record(newUid), t.ZS.shellFor(newUid))
        assert_eq(decision.outcome, "accept")
        assert_true(t.ZS.Ledger.member(newUid) ~= nil)
        assert_eq(#s.guests, 0)
        assert_nil(t.ZS.Visitors.visitorOf(newUid))
        local kinds = {}
        for _, m in ipairs(member.memories) do kinds[#kinds + 1] = m.k end
        assert_true(has(kinds, "brought_home"))
    end)
end)

describe("trapped out there", function()
    it("waits at the spot, the dead gather when help comes, an owner gets them out", function()
        local t, alice, s = base({ sandbox = { ScavengeRisk = 400 }, dest = 300 })
        local uid, shell = settler(t, alice)
        local member = trapped(t, alice, uid)
        local spot = member.run.spot
        assert_eq(member.status, "away")
        assert_true(has(journalKeys(s), "j_trapped"))
        assert_eq(t.record(uid).worldPosition.x, spot.x)
        local memory = t.memory(uid)
        assert_eq(memory.stance, "guard")
        assert_eq(memory.stanceAnchor.x, spot.x)
        assert_eq(memory.home.x, spot.x)
        local view = t.ZS.State.member(uid)
        assert_eq(view.run.state, "trapped")
        assert_true(view.run.dist > 250 and view.run.dir == "e")
        -- orders do not reach them
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        assert_true(has(t.toasts(), "err_trapped"))
        -- the poll keeps them there
        t.ZS.Members.pollOne(member)
        assert_eq(t.memory(uid).stance, "guard")

        -- alice comes near: zombies gather, once
        alice.x, alice.y = spot.x - 30, spot.y
        t.ZS.Scavenge.tick(true)
        t.ZS.Scavenge.tick(true)
        assert_eq(#t.zeds, 1)
        assert_eq(t.zeds[1].count, 6)
        -- A-Life brings them into the world; alice reaches them
        setLifecycle(t, uid, "active")
        shell.x, shell.y = spot.x + 1, spot.y
        alice.x, alice.y = spot.x + 2, spot.y
        local renown = s.fame and s.fame.renown or 0
        t.ZS.Scavenge.tick(true)
        assert_nil(member.run)
        assert_eq(member.status, "active")
        assert_eq(member.role, "follow")
        assert_true(member.arriving)
        assert_true(has(journalKeys(s), "j_rescued"))
        assert_true(s.fame.renown > renown)
        local kinds = {}
        for _, m in ipairs(member.memories) do kinds[#kinds + 1] = m.k end
        assert_true(has(kinds, "rescued"))
    end)

    it("nobody comes: they die out there", function()
        local t, alice, s = base({ sandbox = { ScavengeRisk = 400 }, dest = 300 })
        local uid = settler(t, alice)
        trapped(t, alice, uid)
        t.advanceHours(40)
        t.ZS.Scavenge.tick(true)
        assert_nil(t.ZS.Ledger.member(uid))
        assert_eq(s.journal[#s.journal].k, "j_trapped_died")
    end)

    it("nobody comes: a tough one limps home alone and does not forget it", function()
        local t, alice, s = base({ sandbox = { ScavengeRisk = 400 }, dest = 300 })
        local uid = settler(t, alice, { traits = { courage = 90 } })
        local member = trapped(t, alice, uid)
        local loyalty = member.loyalty
        t.ZS.Stories.adapters.roll = always(0.1)
        t.advanceHours(40)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.state, "returning")
        assert_true(has(journalKeys(s), "j_trapped_back"))
        assert_eq(member.loyalty, loyalty - 12)
        t.advanceHours(2)
        t.ZS.Scavenge.tick(true)
        assert_true(has(reportKeys(s.reports[#s.reports]), "rp_trapped_alone"))
    end)

    it("another settler goes to the rescue, then returns to their post", function()
        local t, alice, s = base({ sandbox = { ScavengeRisk = 400 }, dest = 300 })
        local uid = settler(t, alice, { name = "Bob" })
        local target = trapped(t, alice, uid)
        local rescuerUid, _, rescuer = settler(t, alice, { name = "Ann", role = "guard" })
        rescuer.roleParams = { post = 1 }
        t.cmd(alice, "sendRescue", { uid = rescuerUid, other = uid })
        assert_true(has(t.toasts(), "ok_rescue_sent"))
        assert_eq(rescuer.role, "scavenger")
        assert_eq(rescuer.run.rescueOf, uid)
        assert_eq(rescuer.roleParams.back.role, "guard")
        assert_eq(rescuer.run.dest.x, target.run.spot.x)
        assert_true(has(journalKeys(s), "j_rescue_sent"))
        -- only one goes
        local thirdUid = settler(t, alice, { name = "Cid" })
        t.cmd(alice, "sendRescue", { uid = thirdUid, other = uid })
        assert_true(has(t.toasts(), "err_already_sent"))

        setLifecycle(t, rescuerUid, "dormant")
        t.ZS.Scavenge.tick(true)
        assert_eq(rescuer.run.state, "offline")
        assert_nil(rescuer.run.forkAtHours, "a rescue has no detours")
        t.ZS.Stories.adapters.roll = always(0.1)
        t.ZS.chance = function() return 0.99 end
        t.advanceHours(8)
        t.ZS.Scavenge.tick(true)
        assert_eq(target.run.state, "returning")
        assert_eq(rescuer.run.state, "returning")
        assert_true(has(journalKeys(s), "j_rescue_done"))
        t.advanceHours(2)
        t.ZS.Scavenge.tick(true)
        -- both home; Ann back on guard duty, Bob tells who got him out
        assert_eq(rescuer.role, "guard")
        assert_eq(rescuer.roleParams.post, 1)
        assert_nil(rescuer.run)
        assert_eq(t.memory(rescuerUid).stance, "guard")
        assert_eq(target.run.state, "cooldown")
        local found = {}
        for _, report in ipairs(s.reports) do
            for _, k in ipairs(reportKeys(report)) do found[k] = true end
        end
        assert_true(found.rp_rescue_done and found.rp_rescued_by)
    end)
end)

describe("rumors", function()
    it("a runner hears one: true or not is kept from the clients", function()
        local t, alice, s = base()
        -- a stash (0.1), lasts a while (0.5), true (0.5 >= 25%)
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.5, 0.5 })
        local rumor = t.ZS.Stories.hear(s, "run", "Bob")
        assert_eq(rumor.kind, "cache")
        assert_true(rumor.real)
        assert_eq(rumor.town, "Riverside")
        assert_eq(rumor.dir, "e")
        assert_true(has(journalKeys(s), "j_rumor_cache"))
        local public = t.ZS.State.territory(s.sid).rumors[1]
        assert_eq(public.id, rumor.id)
        assert_nil(public.real)
        -- alice walks there: the stash is hers
        alice.x, alice.y = 400, 106
        t.ZS.Stories.tick(true)
        assert_true(#t.given >= 4)
        assert_eq(#s.rumors, 0)
        assert_eq(s.journal[#s.journal].k, "j_rumor_cache_found")
    end)

    it("a false one leads nowhere; a spy's rumor is always false", function()
        local t, alice, s = base()
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.5, 0.1 })
        t.ZS.Stories.hear(s, "run", "Bob")
        assert_false(s.rumors[1].real)
        alice.x, alice.y = 400, 104
        t.ZS.Stories.tick(true)
        assert_eq(#t.given, 0)
        assert_eq(s.journal[#s.journal].k, "j_rumor_cache_empty")
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.1, 0.5, 0.9 })
        local lie = t.ZS.Stories.onGuest(s, "spy", "Eve")
        assert_true(lie ~= nil)
        assert_false(lie.real)
    end)

    it("send a runner to a gang den: the gang is there, then back to free time", function()
        local t, alice, s = base()
        t.ZS.Stories.adapters.den = function() return { id = "den1", x = 420, y = 110, town = "Muldraugh" } end
        t.ZS.Stories.adapters.roll = rolls({ 0.5, 0.5 })
        local rumor = t.ZS.Stories.hear(s, "guest", "Eve")
        assert_eq(rumor.kind, "den")
        assert_eq(rumor.town, "Muldraugh")
        local uid, _, member = settler(t, alice)
        t.cmd(alice, "sendRumor", { uid = uid, rumor = rumor.id })
        assert_true(has(t.toasts(), "ok_rumor_sent"))
        assert_eq(#s.rumors, 0)
        assert_eq(member.run.rumor.kind, "den")
        assert_eq(member.run.riskMul, 2.2)
        assert_eq(member.run.dest.x, 420)
        assert_eq(t.ZS.State.member(uid).run.rumor, "den")
        -- the gang shows up on the road, whatever the dice say
        t.ZS.Stories.adapters.roll = rolls({ 0.0, 0.0 })
        setLifecycle(t, uid, "dormant")
        t.ZS.Scavenge.tick(true)
        t.advanceHours(1)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.run.fork.kind, "bandits")
        t.cmd(alice, "forkChoice", { uid = uid, choice = "a" })
        t.ZS.chance = function() return 0.99 end
        local renown = s.fame and s.fame.renown or 0
        t.advanceHours(30)
        t.ZS.Scavenge.tick(true)
        assert_true(s.fame.renown > renown, "raiding a den is talked about")
        t.advanceHours(2)
        t.ZS.Scavenge.tick(true)
        assert_eq(member.role, "idle")
        assert_nil(member.run)
        local keys = reportKeys(s.reports[#s.reports])
        assert_true(has(keys, "rp_bandits_a"))
        assert_true(has(keys, "rp_rumor_den"))
    end)

    it("someone signalling for help really waits there", function()
        local t, alice, s = base()
        t.ZS.Stories.adapters.roll = rolls({ 0.9, 0.5, 0.5 })
        local rumor = t.ZS.Stories.hear(s, "run", "Bob")
        assert_eq(rumor.kind, "survivor")
        alice.x, alice.y = 400 - 60, 104
        t.ZS.Stories.tick(true)
        assert_eq(rumor.state, "waiting")
        assert_eq(t.spawned[#t.spawned].x, 400)
        assert_true(has(journalKeys(s), "j_rumor_survivor_found"))
        assert_true(t.ZS.State.territory(s.sid).rumors[1].waiting)
        local decision = t.ZS.Recruitment.ask(alice, t.record(rumor.uid), t.ZS.shellFor(rumor.uid))
        assert_eq(decision.outcome, "accept")
        assert_eq(#s.rumors, 0)
    end)

    it("busy settlers cannot be sent", function()
        local t, alice, s = base()
        t.ZS.Stories.adapters.roll = rolls({ 0.1, 0.5, 0.5 })
        local rumor = t.ZS.Stories.hear(s, "run", "Bob")
        local uid, _, member = settler(t, alice)
        member.status = "away"
        t.cmd(alice, "sendRumor", { uid = uid, rumor = rumor.id })
        assert_true(has(t.toasts(), "err_busy"))
        assert_eq(#s.rumors, 1)
    end)
end)

describe("run story lines", function()
    it("every line exists in both languages and fills its blanks", function()
        local t = H.boot({ mode = "sp" })
        local Lines = t.ZS.Lines
        local vars = { name = "Bob", by = "alice", other = "Ann", place = "pharmacy", want = "medical", cat = "food",
            dir = "ne", dist = 240, town = "Riverside", h = 30, n = 4, count = 6 }
        local prefixes = { "rp_", "q_", "a_", "u_", "j_fork_", "j_trapped", "j_rescue", "j_rumor_", "j_guest_",
            "rescued", "trapped_call", "saved_hello", "report_" }
        local checked = 0
        for key in pairs(Lines.EN) do
            for _, prefix in ipairs(prefixes) do
                if string.sub(key, 1, #prefix) == prefix then
                    for _, lang in ipairs({ "EN", "RU" }) do
                        assert_true(type(Lines[lang][key]) == "table", lang .. " " .. key)
                        local text = Lines.pick(lang, key, vars, 0)
                        assert_true(text ~= nil and not string.find(text, "{", 1, true), lang .. " " .. key .. ": " .. tostring(text))
                    end
                    checked = checked + 1
                    break
                end
            end
        end
        assert_true(checked >= 60, "checked " .. checked)
        assert_eq(Lines.pick("RU", "q_cache", { place = "pharmacy" }, 0), "запертое здание (аптека): вскрывать?")
    end)
end)
