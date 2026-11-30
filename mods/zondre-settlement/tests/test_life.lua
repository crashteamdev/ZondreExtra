-- Inner life: relationships and feuds, hidden bites, personal requests, a challenger.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement inner life", function()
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
    t.ZS.Storage.adapters.containers = function() return { box } end
    t.ZS.Storage.adapters.loaded = function() return true end
    t.ZS.Economy.adapters.countBeds = function() return 2 end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    for _, name in ipairs({ "Bonds", "Infection", "Requests", "Challenge", "Visitors" }) do
        t.ZS[name].adapters.roll = always(0.99)
    end
    t.spawned = {}
    local Sp = t.ZS.Spawner
    Sp.adapters.faction = function(kind) return kind == "hostile" and "raiders" or "survivors" end
    Sp.adapters.profiles = function(count) local ids = {} for i = 1, count do ids[i] = "p" .. i end return ids end
    Sp.adapters.spawn = function(player, args, finish)
        t.spawned[#t.spawned + 1] = args
        local uids = {}
        for i = 1, args.count do
            uids[i] = t.npc({ x = args.x + i, y = args.y, name = "Kin" .. #t.spawned,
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
    member.motive = spec.motive or "genuine"
    member.role = spec.role or "idle"
    for k, v in pairs(spec.traits or {}) do member.traits[k] = v end
    for k, v in pairs(spec.set or {}) do member[k] = v end
    return uid, shell, member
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

local function lastMemory(member)
    local memories = member.memories or {}
    return memories[#memories]
end

local function hasMemory(member, kind)
    for _, memory in ipairs(member.memories or {}) do if memory.k == kind then return true end end
    return false
end

local function kill(t, uid)
    local record = t.record(uid)
    t.A.ActorRegistry.update(uid, record.revision, function(r) r.lifecycle = "dead" end)
end

describe("relationships", function()
    it("character decides who gets along; time together and a shared fight bring people closer", function()
        local t, alice, s = base()
        local B = t.ZS.Bonds
        local _, _, ann = settler(t, alice, { name = "Ann", traits = { sociability = 90, morality = 70, volatility = 20,
            diligence = 60 } })
        local _, _, bob = settler(t, alice, { name = "Bob", x = 107, traits = { sociability = 85, morality = 70,
            volatility = 25, diligence = 60 } })
        local _, _, cat = settler(t, alice, { name = "Cat", x = 105, traits = { sociability = 20, morality = 10,
            volatility = 90, diligence = 10 } })
        assert_true(B.affinity(ann, bob) > B.affinity(ann, cat) + 30, "kindred spirits get along better")
        assert_true(B.affinity(ann, cat) < 0)

        local bond = B.get(s, ann, bob, true)
        bond.v = 33
        B.change(s, ann, bob, 4)
        assert_eq(bond.kind, "friends")
        assert_true(has(journalKeys(s), "j_bond_friends"))
        assert_eq(lastMemory(ann).k, "new_friend")
        assert_eq(lastMemory(ann).name, "Bob")

        -- a raid held off together
        local before = bond.v
        B.together(s.sid, 6)
        assert_eq(bond.v, before + 6)

        -- hourly drift pulls toward what their characters make of each other
        local feud = B.get(s, ann, cat, true)
        local start = feud.v
        for _ = 1, 48 do B.settlementHour(s) end
        assert_true(feud.v < start, "Ann and Cat drift apart: " .. start .. " -> " .. feud.v)
    end)

    it("friends can fall in love, and a couple grieves and leaves together", function()
        local t, alice, s = base()
        local B = t.ZS.Bonds
        B.adapters.spark = function() return true end
        local annUid, _, ann = settler(t, alice, { name = "Ann" })
        local _, _, bob = settler(t, alice, { name = "Bob", x = 107 })
        local carlUid, _, carl = settler(t, alice, { name = "Carl", x = 105 })
        local bond = B.get(s, ann, bob, true)
        bond.v, bond.kind = 58, "friends"
        B.change(s, ann, bob, 5)
        assert_eq(bond.kind, "couple")
        assert_true(has(journalKeys(s), "j_bond_couple"))
        assert_eq(lastMemory(bob).k, "new_love")
        B.get(s, carl, bob, true).kind = "friends"

        -- company of loved ones lifts the need for company
        assert_true(B.socialShift(bob) >= 20, "partner + friend at home")

        -- Ann is sent away: Bob goes with her
        B.adapters.roll = always(0)
        t.cmd(alice, "dismiss", { uid = annUid })
        assert_eq(t.ZS.Ledger.member(annUid), nil)
        assert_eq(t.ZS.Ledger.member(bob.uid), nil, "the partner followed")
        assert_true(has(journalKeys(s), "j_left_with"))
        assert_true(t.ZS.Ledger.member(carlUid) ~= nil, "a friend of a friend does not chain along")
        assert_true(hasMemory(carl, "friend_left"))
        assert_eq(B.metrics.followed, 1)
    end)

    it("a death hits the partner hardest", function()
        local t, alice, s = base()
        local B = t.ZS.Bonds
        local _, _, ann = settler(t, alice, { name = "Ann" })
        local _, _, bob = settler(t, alice, { name = "Bob", x = 107 })
        local _, _, dan = settler(t, alice, { name = "Dan", x = 105 })
        local bond = B.get(s, ann, bob, true)
        bond.v, bond.kind = 70, "couple"
        local loyalty = bob.loyalty
        t.ZS.Members.leave(ann, "dead", "j_died")
        assert_true(hasMemory(bob, "partner_died"))
        assert_true(bob.loyalty < loyalty)
        assert_true(t.ZS.Memories.effect(bob) < t.ZS.Memories.effect(dan) - 15, "Bob grieves far more than Dan")
        assert_eq(s.bonds[B.key(ann.uid, bob.uid)], nil, "bonds of the dead are cleared")
    end)

    it("rivals quarrel and fight, issue an ultimatum, and leave if nobody acts", function()
        local t, alice, s = base()
        local B = t.ZS.Bonds
        local _, _, hot = settler(t, alice, { name = "Hot", traits = { volatility = 80 } })
        local _, _, calm = settler(t, alice, { name = "Calm", x = 107, traits = { volatility = 30 } })
        calm.shellState = { health = 1, maximumHealth = 1 }
        local bond = B.get(s, hot, calm, true)
        bond.v, bond.kind = -50, "rivals"
        t.ZS.Ledger.touchMember(hot.uid)
        assert_eq(t.ZS.State.member(hot.uid).rivals[1], calm.uid, "owners can see the feud")
        B.adapters.roll = rolls({ 0, 0 })
        assert_true(B.friction(s, hot, calm, bond))
        assert_true(has(journalKeys(s), "j_fight"))
        assert_true(hasMemory(calm, "beaten"))
        assert_true(calm.shellState.health < 1)
        assert_true(hasMemory(hot, "quarrel"))
        assert_false(B.friction(s, hot, calm, bond), "not again so soon")

        bond.v = -60
        B.adapters.roll = always(0)
        B.ultimatumHour(s)
        assert_true(s.ultimatum ~= nil)
        assert_eq(s.ultimatum.from, hot.uid)
        assert_eq(t.ZS.State.territory(s.sid).ultimatum.againstName, "Calm")
        assert_true(has(journalKeys(s), "j_ultimatum"))

        t.advanceHours(25)
        B.ultimatumHour(s)
        assert_eq(t.ZS.Ledger.member(hot.uid), nil, "kept their word and left")
        assert_true(has(journalKeys(s), "j_ultimatum_left"))
        assert_eq(s.ultimatum, nil)
    end)

    it("an owner can make peace (once a day) and that ends the ultimatum", function()
        local t, alice, s = base()
        local B = t.ZS.Bonds
        local hotUid, _, hot = settler(t, alice, { name = "Hot", traits = { volatility = 80 } })
        local calmUid, _, calm = settler(t, alice, { name = "Calm", x = 107 })
        local bond = B.get(s, hot, calm, true)
        bond.v, bond.kind = -60, "rivals"
        B.adapters.roll = always(0)
        B.ultimatumHour(s)
        assert_true(s.ultimatum ~= nil)
        t.cmd(alice, "mediate", { uid = hotUid, other = calmUid })
        assert_eq(t.toasts()[#t.toasts()], "ok_mediated")
        assert_eq(s.ultimatum, nil)
        assert_eq(bond.kind, nil)
        assert_true(hasMemory(calm, "made_peace"))
        t.cmd(alice, "mediate", { uid = hotUid, other = calmUid })
        assert_eq(t.toasts()[#t.toasts()], "err_mediated_today")
        -- the ultimatum was answered by sending the other one away
        bond.v, bond.kind = -60, "rivals"
        s.nextUltimatumHours = 0
        B.ultimatumHour(s)
        t.cmd(alice, "dismiss", { uid = calmUid })
        B.ultimatumHour(s)
        assert_true(has(journalKeys(s), "j_ultimatum_met"))
        assert_true(hasMemory(hot, "ultimatum_won"))
    end)

    it("can be switched off", function()
        local t, alice, s = base({ sandbox = { Relationships = false } })
        local _, _, ann = settler(t, alice, { name = "Ann" })
        settler(t, alice, { name = "Bob", x = 107 })
        t.ZS.Bonds.settlementHour(s)
        assert_eq(s.bonds, nil)
        assert_eq(t.ZS.Bonds.socialShift(ann), 0)
    end)
end)

describe("hidden bites", function()
    it("a bite stays hidden, shows signs, and is found when examined", function()
        local t, alice, s = base()
        local I = t.ZS.Infection
        local uid, _, bob = settler(t, alice, { name = "Bob" })
        settler(t, alice, { name = "Dan", x = 107 })
        I.adapters.roll = always(0)
        assert_true(I.expose(bob, "run_wounded"))
        assert_true(bob.bite.turnAtHours > t.ZS.hours() + 29)
        local view = t.ZS.State.member(uid)
        assert_eq(view.sick, nil)
        assert_eq(view.bitten, nil)

        t.advanceHours(7)
        I.adapters.roll = rolls({ 0, 0.99 })
        I.memberHour(bob, s)
        assert_true(has(journalKeys(s), s.journal[#s.journal].k))
        assert_true(string.find(s.journal[#s.journal].k, "j_bite_sign_", 1, true) ~= nil)
        assert_eq(s.journal[#s.journal].v.witness, "Dan")
        assert_true(t.ZS.State.member(uid).sick)
        assert_eq(t.ZS.State.member(uid).bitten, nil)

        I.adapters.roll = always(0)
        t.cmd(alice, "examine", { uid = uid })
        assert_eq(t.toasts()[#t.toasts()], "ok_bitten")
        assert_true(t.ZS.State.member(uid).bitten)
        assert_true(has(journalKeys(s), "j_bite_found"))

        -- known: putting them down is no betrayal
        local loyalty = bob.loyalty
        t.ZS.Loyalty.onHarm(uid, alice, "attack")
        assert_eq(bob.loyalty, loyalty)
        kill(t, uid)
        t.ZS.Members.pollOne(bob)
        assert_true(has(journalKeys(s), "j_bite_mercy"))
    end)

    it("examining a healthy settler costs a little goodwill", function()
        local t, alice = base()
        local uid, _, bob = settler(t, alice)
        t.cmd(alice, "examine", { uid = uid })
        assert_eq(t.toasts()[#t.toasts()], "ok_clean")
        assert_true(hasMemory(bob, "examined"))
    end)

    it("turns at the base and may take the nearest one with them", function()
        local t, alice, s = base()
        local I = t.ZS.Infection
        local turned = {}
        I.adapters.turnShell = function(member) turned[#turned + 1] = member.uid return true end
        local uid, _, bob = settler(t, alice, { name = "Bob" })
        local _, _, dan = settler(t, alice, { name = "Dan", x = 107 })
        I.adapters.roll = always(0)
        I.expose(bob, "raid_held")
        t.advanceHours(80)
        I.memberHour(bob, s)
        assert_eq(turned[1], uid)
        assert_eq(t.ZS.Ledger.member(uid), nil)
        assert_true(has(journalKeys(s), "j_turned"))
        assert_true(hasMemory(dan, "saw_turn"))
        assert_true(dan.bite ~= nil, "Dan stood too close")
        assert_eq(I.metrics.caught, 1)
    end)

    it("quarantine keeps them apart, and they turn there alone", function()
        local t, alice, s = base()
        local I = t.ZS.Infection
        I.adapters.turnShell = function() return true end
        local uid, _, bob = settler(t, alice, { name = "Bob" })
        local _, _, dan = settler(t, alice, { name = "Dan", x = 107 })
        I.adapters.roll = always(0)
        I.expose(bob, "run_wounded")
        I.adapters.roll = always(0.99)
        t.cmd(alice, "setRole", { uid = uid, role = "quarantine" })
        local memory = t.memory(uid)
        assert_eq(memory.stance, "guard")
        local spot = I.quarantineSpot(s)
        assert_eq(memory.stanceAnchor.x, spot.x)
        t.ZS.TerritoryService.setPoint(alice, "quarantine", { x = 108, y = 106, z = 0 })
        assert_eq(t.memory(uid).stanceAnchor.x, 108.5, "a marked spot wins")
        t.advanceHours(80)
        I.adapters.roll = always(0)
        I.memberHour(bob, s)
        assert_true(has(journalKeys(s), "j_turned_isolated"))
        assert_eq(dan.bite, nil)
        assert_false(hasMemory(dan, "saw_turn"))
    end)

    it("an honest case owns up; a decent one walks off to die alone", function()
        local t, alice, s = base()
        local I = t.ZS.Infection
        local uid, _, bob = settler(t, alice, { name = "Bob", traits = { honesty = 90, morality = 80 } })
        settler(t, alice, { name = "Dan", x = 107 })
        I.adapters.roll = always(0)
        I.expose(bob, "run_wounded")
        t.advanceHours(5)
        I.adapters.roll = rolls({ 0 })
        I.memberHour(bob, s)
        assert_true(bob.bite.known)
        assert_true(has(journalKeys(s), "j_bite_confessed"))
        t.advanceHours(bob.bite.turnAtHours - t.ZS.hours() - 3)
        I.adapters.roll = always(0)
        I.memberHour(bob, s)
        assert_eq(t.ZS.Ledger.member(uid), nil)
        assert_true(has(journalKeys(s), "j_bite_walked_away"))
    end)

    it("nobody sees it when they turn far from anyone", function()
        local t, alice, s = base()
        local I = t.ZS.Infection
        local uid, _, bob = settler(t, alice, { name = "Bob" })
        I.adapters.roll = always(0)
        I.expose(bob, "run_wounded")
        local record = t.record(uid)
        t.A.ActorRegistry.update(uid, record.revision, function(r) r.lifecycle = "dormant" end)
        t.advanceHours(80)
        I.memberHour(bob, s)
        assert_true(has(journalKeys(s), "j_turned_unseen"))
        assert_eq(t.record(uid), nil)
    end)

    it("supply-run wounds and raids are where bites come from; off means never", function()
        local t, alice = base({ sandbox = { HiddenBites = false } })
        local _, _, bob = settler(t, alice)
        t.ZS.Infection.adapters.roll = always(0)
        assert_false(t.ZS.Infection.expose(bob, "run_wounded"))
        local t2, alice2, s2 = base()
        local _, _, guard = settler(t2, alice2, { role = "guard" })
        local _, _, cook = settler(t2, alice2, { name = "Cook", x = 107 })
        t2.ZS.Infection.adapters.roll = always(0)
        t2.ZS.Raids.aftermath(s2, "raid_lost", 3)
        assert_true(guard.bite ~= nil, "the guard fought at the gate")
        assert_eq(cook.bite, nil)
    end)
end)

describe("personal requests", function()
    it("an item request is answered by the right gift", function()
        local t, alice, s = base()
        local R = t.ZS.Requests
        local uid, _, bob = settler(t, alice, { name = "Bob" })
        R.start(bob, s, "item")
        bob.request.cat = "smokes"
        assert_eq(t.ZS.State.member(uid).request.kind, "item")
        assert_true(has(journalKeys(s), "j_request_item"))
        local loyalty = bob.loyalty
        local beans = H.item("Base.TinnedBeans", { category = "Food", hunger = -20 })
        local smokes = H.item("Base.Cigarettes", { category = "Junk" })
        for _, item in ipairs({ beans, smokes }) do
            table.insert(alice.inventoryItems, item)
            item.container = alice:getInventory()
        end
        t.cmd(alice, "gift", { uid = uid, itemId = beans.id })
        assert_true(bob.request ~= nil, "beans are not cigarettes")
        t.cmd(alice, "gift", { uid = uid, itemId = smokes.id })
        assert_eq(t.toasts()[#t.toasts()], "ok_request_done")
        assert_eq(bob.request, nil)
        assert_true(bob.loyalty >= loyalty + 10)
        assert_true(hasMemory(bob, "request_done"))
        assert_true(bob.nextRequestHours > t.ZS.hours() + 90)
    end)

    it("a talk request is answered by asking how they are", function()
        local t, alice, s = base()
        local uid, _, bob = settler(t, alice)
        t.ZS.Requests.start(bob, s, "talk")
        t.cmd(alice, "askMood", { uid = uid })
        assert_eq(bob.request, nil)
        assert_true(has(journalKeys(s), "j_request_done"))
    end)

    it("a keepsake: found at the spot on the map, then brought back", function()
        local t, alice, s = base()
        local R = t.ZS.Requests
        R.adapters.place = function() return { x = 300, y = 104, z = 0 }, "e", 196 end
        local _, _, bob = settler(t, alice)
        R.start(bob, s, "fetch")
        assert_eq(bob.request.dir, "e")
        R.tick(true)
        assert_true(not bob.request.found, "nobody went yet")
        alice.x = 295
        R.tick(true)
        assert_true(bob.request.found)
        assert_true(has(journalKeys(s), "j_request_found"))
        assert_true(bob.request ~= nil, "still has to be handed over")
        alice.x = 104
        R.tick(true)
        assert_eq(bob.request, nil)
        assert_true(has(journalKeys(s), "j_request_done"))
    end)

    it("a relative is found out there and joins: family", function()
        local t, alice, s = base()
        local R = t.ZS.Requests
        R.adapters.place = function() return { x = 300, y = 104, z = 0 }, "e", 196 end
        local _, _, bob = settler(t, alice)
        R.start(bob, s, "kin")
        assert_true(bob.kinAsked)
        alice.x, alice.y = 250, 104
        R.tick(true)
        assert_eq(#t.spawned, 1)
        assert_eq(t.spawned[1].mode, "guard")
        local kinUid = bob.request.kinUid
        assert_eq(t.ZS.State.visitor(kinUid).kind, "kin")
        assert_true(has(journalKeys(s), "j_request_kin_found"))
        local decision = t.ZS.Recruitment.ask(alice, t.record(kinUid), t.ZS.shellFor(kinUid))
        assert_eq(decision.outcome, "accept")
        local kin = t.ZS.Ledger.member(kinUid)
        assert_true(kin ~= nil)
        assert_eq(bob.request, nil)
        assert_true(has(journalKeys(s), "j_request_kin_done"))
        assert_eq(t.ZS.Bonds.kindOf(bob, kin), "family")
        assert_true(hasMemory(bob, "kin_found"))
        assert_eq(t.ZS.State.visitor(kinUid), nil)
    end)

    it("forgotten or turned down, it is remembered", function()
        local t, alice, s = base()
        local R = t.ZS.Requests
        local uid, _, bob = settler(t, alice, { name = "Bob" })
        local _, _, dan = settler(t, alice, { name = "Dan", x = 107 })
        R.start(bob, s, "item")
        local loyalty = bob.loyalty
        t.advanceHours(49)
        R.memberHour(bob, s)
        assert_eq(bob.request, nil)
        assert_eq(bob.loyalty, loyalty - 6)
        assert_true(hasMemory(bob, "request_ignored"))
        assert_true(has(journalKeys(s), "j_request_expired"))
        R.start(dan, s, "talk")
        t.cmd(alice, "declineRequest", { uid = dan.uid })
        assert_eq(t.toasts()[#t.toasts()], "ok_request_declined")
        assert_true(hasMemory(dan, "request_declined"))
        local _ = uid
    end)

    it("come on their own after a few days, at most two at a time", function()
        local t, alice, s = base()
        local R = t.ZS.Requests
        R.adapters.roll = always(0)
        local members = {}
        for i = 1, 3 do members[i] = select(3, settler(t, alice, { name = "S" .. i, x = 104 + i })) end
        for _, member in ipairs(members) do R.memberHour(member, s) end
        assert_eq(R.openIn(s.sid), 0, "not on the first day")
        t.advanceHours(100)
        for _, member in ipairs(members) do R.memberHour(member, s) end
        assert_eq(R.openIn(s.sid), 2)
    end)
end)

describe("a challenger", function()
    local function crowd(opts)
        local t, alice, s = base(opts)
        local C = t.ZS.Challenge
        local now = t.ZS.hours()
        local leadUid, _, lead = settler(t, alice, { name = "Rex", traits = { sociability = 80, courage = 85,
            volatility = 70 }, set = { joinedAtHours = now - 100, morale = 40 } })
        local _, _, pal = settler(t, alice, { name = "Pal", x = 107, set = { loyalty = 40 } })
        local _, _, true1 = settler(t, alice, { name = "True", x = 105, set = { loyalty = 80 } })
        t.ZS.Bonds.get(s, lead, pal, true).kind = "friends"
        return t, alice, s, C, leadUid, lead, pal, true1
    end

    it("grumbles, gathers supporters, then argues with orders in the open", function()
        local t, alice, s, C, leadUid, lead, pal, loyal = crowd()
        C.adapters.roll = always(0)
        C.settlementHour(s)
        assert_eq(s.challenge.uid, leadUid)
        assert_eq(t.ZS.State.territory(s.sid).challenge.stage, "grumbling")
        assert_true(has(journalKeys(s), "j_challenge_grumble"))
        C.adapters.roll = rolls({ 0.05, 0.5 })
        C.settlementHour(s)
        assert_true(s.challenge.support[pal.uid], "a friend sides with them")
        assert_eq(s.challenge.support[loyal.uid], nil)
        t.advanceHours(25)
        C.adapters.roll = always(0.99)
        C.settlementHour(s)
        assert_eq(s.challenge.stage, "open")
        assert_true(hasMemory(loyal, "unrest"))
        assert_false(hasMemory(pal, "unrest"))
        C.adapters.roll = always(0)
        t.cmd(alice, "setRole", { uid = leadUid, role = "guard" })
        assert_eq(t.toasts()[#t.toasts()], "err_refused")
        assert_eq(lead.role, "idle")
    end)

    it("talking it out can work", function()
        local t, alice, s, C, leadUid, lead = crowd()
        C.adapters.roll = always(0)
        C.settlementHour(s)
        local loyalty = lead.loyalty
        t.cmd(alice, "challengeTalk", { uid = leadUid })
        assert_eq(t.toasts()[#t.toasts()], "ok_challenge_backed")
        assert_eq(s.challenge, nil)
        assert_true(lead.loyalty > loyalty)
        assert_true(s.nextChallengeHours > t.ZS.hours() + 100)
    end)

    it("a say in things (deputy) settles it", function()
        local t, alice, s, C, leadUid, lead = crowd()
        C.adapters.roll = always(0)
        C.settlementHour(s)
        t.cmd(alice, "challengeDeputy", { uid = leadUid })
        assert_eq(s.challenge, nil)
        assert_true(lead.deputy)
        assert_true(t.ZS.State.member(leadUid).deputy)
        assert_true(hasMemory(lead, "respected"))
        assert_false(C.could(lead), "a deputy does not challenge again")
    end)

    it("sending them away splits the settlement", function()
        local t, alice, s, C, leadUid, _, pal, loyal = crowd()
        C.adapters.roll = always(0)
        C.settlementHour(s)
        s.challenge.support[pal.uid] = true
        t.cmd(alice, "dismiss", { uid = leadUid })
        assert_eq(t.ZS.Ledger.member(pal.uid), nil, "the supporter went with them")
        assert_true(t.ZS.Ledger.member(loyal.uid) ~= nil)
        assert_true(has(journalKeys(s), "j_challenge_split"))
        assert_eq(s.challenge, nil)
    end)

    it("left alone, they walk out with their people", function()
        local t, alice, s, C, leadUid, _, pal, loyal = crowd()
        C.adapters.roll = always(0)
        C.settlementHour(s)
        s.challenge.support[pal.uid] = true
        t.advanceHours(80)
        C.adapters.roll = always(0.5)
        C.settlementHour(s)
        assert_eq(t.ZS.Ledger.member(leadUid), nil)
        assert_eq(t.ZS.Ledger.member(pal.uid), nil)
        assert_true(t.ZS.Ledger.member(loyal.uid) ~= nil)
        assert_true(has(journalKeys(s), "j_challenge_walkout"))
        assert_eq(C.metrics.walkouts, 1)
    end)

    it("needs a bold, unhappy settler", function()
        local t, alice, s = base()
        local now = t.ZS.hours()
        local _, _, meek = settler(t, alice, { traits = { sociability = 30, courage = 30, volatility = 70 },
            set = { joinedAtHours = now - 100, morale = 30 } })
        local _, _, happy = settler(t, alice, { x = 107, traits = { sociability = 90, courage = 90, volatility = 70 },
            set = { joinedAtHours = now - 100, morale = 80, loyalty = 70 } })
        settler(t, alice, { x = 105 })
        t.ZS.Challenge.adapters.roll = always(0)
        t.ZS.Challenge.settlementHour(s)
        assert_eq(s.challenge, nil)
        assert_false(t.ZS.Challenge.could(meek))
        assert_false(t.ZS.Challenge.could(happy))
    end)
end)

describe("inner life lines", function()
    it("render requests in Russian with localized things and directions", function()
        local t = base()
        local L = t.ZS.Lines
        local text = L.pick("RU", "j_request_kin", { name = "Боб", rel = 1, dist = 200, dir = "ne" }, 0)
        assert_eq(text, "Боб просит найти сестру: последний раз видели ~200 клеток от нас, со стороны северо-востока.")
        local fetch = L.pick("EN", "r_fetch", { thing = "locket", dist = 150, dir = "s" }, 0)
        assert_eq(fetch, "bring their locket (~150 tiles to the south)")
        assert_eq(L.pick("RU", "j_request_item", { name = "Ия", cat = "smokes" }, 0),
            "Ия мечтает о том, чтобы раздобыть сигареты.")
        for _, key in ipairs({ "j_quarrel", "j_fight", "j_ultimatum", "j_turned", "j_bite_found", "j_challenge_walkout",
            "m_partner_died", "m_saw_turn", "r_kin_waiting", "request_kin", "bite_confess", "challenge_refuse" }) do
            assert_true(L.EN[key] ~= nil and L.RU[key] ~= nil, key)
        end
    end)
end)
