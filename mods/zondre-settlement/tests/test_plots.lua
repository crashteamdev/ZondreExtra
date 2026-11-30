-- Traitors 2.0: evidence, misleading clues, collusion, the raid-night inside man, deals.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement plots", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

local function always(value) return function() return value end end

local function rolls(list)
    return function() return table.remove(list, 1) or 0.99 end
end

-- alice's settlement around 100..109 x 100..107, a storage box, a test spawner
local function base(opts)
    opts = opts or {}
    local t = H.boot({ mode = "server", client = false, sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "post", { x = 96, y = 96, z = 0 }, 0)
    local s = t.ZS.Ledger.settlementOf(alice)
    local box = H.container(opts.items or { H.item("Base.Pistol", { category = "Weapon" }),
        H.item("Base.Bandage", { category = "FirstAid" }), H.item("Base.Plank", { category = "Material" }),
        H.item("Base.Hammer", { category = "Tool" }), H.item("Base.Nails", { category = "Material" }),
        H.item("Base.TinnedBeans", { category = "Food" }), H.item("Base.Axe", { category = "Weapon" }),
        H.item("Base.Saw", { category = "Tool" }) })
    t.box = box
    t.ZS.Storage.adapters.containers = function() return { box } end
    t.ZS.Storage.adapters.loaded = function() return true end
    t.ZS.Economy.adapters.countBeds = function() return 2 end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    for _, name in ipairs({ "Bonds", "Infection", "Requests", "Challenge", "Visitors", "Stories", "Raids", "Plots" }) do
        t.ZS[name].adapters.roll = always(0.99)
    end
    t.ZS.Stories.adapters.town = function() return "Riverside" end
    t.ZS.Stories.adapters.place = function() return { x = 400, y = 104, z = 0 } end
    t.ZS.Stories.adapters.den = function() return { id = "den1", x = 104, y = 400, town = "Rosewood" } end
    t.spawned = {}
    local Sp = t.ZS.Spawner
    Sp.adapters.faction = function(kind) return kind == "hostile" and "raiders" or "survivors" end
    Sp.adapters.profiles = function(count) local ids = {} for i = 1, count do ids[i] = "p" .. i end return ids end
    Sp.adapters.spawn = function(player, args, finish)
        t.spawned[#t.spawned + 1] = args
        local uids = {}
        for i = 1, args.count do
            uids[i] = t.npc({ x = args.x + i, y = args.y, name = "Raider" .. i,
                memory = { debugSpawn = true, groupId = "alife-admin-group:" .. args.requestId } })
        end
        finish(uids)
        return true
    end
    t.ZS.chance = always(0.99)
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
    member.name = spec.name or "Bob"
    member.role = spec.role or "idle"
    member.joinedAtHours = t.ZS.hours() - 30
    for k, v in pairs(spec.traits or {}) do member.traits[k] = v end
    if spec.motive == "thief" or spec.motive == "infiltrator" then
        member.plan = { phase = "scheming", progress = spec.progress or 0, hints = 0, hintsSeen = 0 }
    end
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

local function lastToast(t)
    local toasts = t.toasts()
    return toasts[#toasts]
end

local function atHour(t, hour)
    t.world.gameMs = math.floor(t.world.gameMs / 86400000) * 86400000 + hour * 3600000
end

describe("evidence", function()
    it("clues add up (a witness counts double), show to the owners and fade after six days", function()
        local t, alice, s = base()
        local uid, _, bob = settler(t, alice)
        t.ZS.Loyalty.clue(bob, "j_hint_seen", { witness = "Gary" })
        t.ZS.Loyalty.clue(bob, "j_hint_sleep", {})
        assert_eq(t.ZS.Loyalty.evidence(bob), 3)
        assert_eq(t.ZS.State.member(uid).evidence, 3)
        assert_true(t.ZS.State.member(uid).suspect)
        assert_nil(t.ZS.State.member(uid).motive, "nothing hidden goes out")
        assert_eq(s.journal[#s.journal].k, "j_hint_sleep")
        t.advanceHours(150)
        t.ZS.Loyalty.hourMember(bob, s)
        assert_nil(bob.evidence)
        assert_nil(t.ZS.State.member(uid).evidence)
    end)

    it("no confrontation without enough evidence; 0 lets the owners accuse anyone", function()
        local t, alice = base()
        local uid, _, bob = settler(t, alice)
        t.ZS.Loyalty.clue(bob, "j_hint_sleep", {})
        t.cmd(alice, "confront", { uid = uid })
        assert_eq(lastToast(t), "err_no_evidence")
        local t2, alice2 = base({ sandbox = { ConfrontEvidence = 0 } })
        local uid2 = settler(t2, alice2)
        t2.cmd(alice2, "confront", { uid = uid2 })
        assert_eq(lastToast(t2), "ok_innocent")
    end)
end)

describe("misleading clues", function()
    it("an honest settler up at night looks guilty; confronting them is an honest mistake", function()
        local t, alice, s = base()
        local uid, _, bob = settler(t, alice)
        local _, _, dana = settler(t, alice, { x = 107, name = "Dana" })
        atHour(t, 23)
        t.ZS.Plots.adapters.roll = always(0.0)
        local subject = t.ZS.Plots.misread(s)
        assert_true(subject ~= nil)
        assert_eq(s.journal[#s.journal].k, "j_hint_seen")
        assert_true(subject.evidence.clues[1].misread)
        local before = subject.loyalty
        t.cmd(alice, "confront", { uid = subject.uid })
        assert_eq(lastToast(t), "ok_innocent")
        assert_eq(subject.loyalty, before - 5)
        local _ = uid, bob, dana
    end)

    it("a schemer frames a rival; the wrongly accused points back at them", function()
        local t, alice, s = base()
        local _, _, gary = settler(t, alice, { name = "Gary", role = "guard" })
        local danaUid, _, dana = settler(t, alice, { x = 107, name = "Dana" })
        local snakeUid, _, snake = settler(t, alice, { x = 108, name = "Sly", motive = "thief", progress = 30,
            traits = { honesty = 0 } })
        local bond = t.ZS.Bonds.get(s, snake, dana, true)
        bond.v, bond.kind = -50, "rivals"
        t.ZS.Plots.adapters.roll = always(0.0)
        local target = t.ZS.Plots.frame(snake, s)
        assert_eq(target.uid, danaUid, "a rival before the guard")
        local entry = s.journal[#s.journal]
        assert_eq(entry.k, "j_hint_seen")
        assert_eq(entry.v.witness, "Sly")
        assert_eq(entry.v.name, "Dana")
        assert_eq(dana.evidence.clues[1].framer, snakeUid)
        assert_nil(snake.evidence)
        -- the owner believes it and confronts Dana
        t.cmd(alice, "confront", { uid = danaUid })
        assert_eq(lastToast(t), "ok_framed")
        assert_eq(s.journal[#s.journal].k, "j_hint_framer")
        assert_eq(t.ZS.Loyalty.evidence(snake), 3)
        assert_true(t.ZS.Loyalty.canConfront(snake))
        -- no rival: the guard is in the way
        bond.kind = nil
        local again = t.ZS.Plots.frame(snake, s)
        assert_eq(again.uid, gary.uid)
    end)
end)

describe("collusion", function()
    it("two schemers team up: one faster plan, an alibi, whispers, and they strike together", function()
        local t, alice, s = base()
        local aUid, _, a = settler(t, alice, { name = "Ann", motive = "thief", traits = { greed = 90 } })
        local bUid, _, b = settler(t, alice, { x = 108, name = "Ben", motive = "thief", traits = { greed = 90 } })
        local _, _, gary = settler(t, alice, { x = 103, name = "Gary" })
        t.ZS.Plots.adapters.roll = always(0.0)
        t.ZS.Plots.pactHour(s)
        assert_eq(a.plan.partner, bUid)
        assert_eq(b.plan.partner, aUid)
        assert_eq(t.ZS.Plots.boost(a, 1), 1.4)
        -- a witness talks, the partner vouches: the clue counts for less
        t.ZS.Loyalty.clue(a, "j_hint_seen", { witness = "Gary" })
        assert_true(has(journalKeys(s), "j_alibi"))
        assert_eq(t.ZS.Loyalty.evidence(a), 1)
        -- whispering by the fire: a clue on both
        local first = aUid < bUid and a or b
        assert_true(t.ZS.Plots.whisper(first, s))
        assert_eq(s.journal[#s.journal].k, "j_hint_whisper")
        assert_eq(t.ZS.Loyalty.evidence(b), aUid < bUid and 1 or 2)
        -- the plan ripens for both; at night with the owner away one strikes and the other goes too
        t.ZS.Plots.adapters.roll = always(0.99)
        atHour(t, 23)
        alice.x, alice.y = 400, 400
        a.plan.progress = 120
        t.ZS.Loyalty.hourMember(a, s)
        assert_eq(a.plan.phase, "fleeing")
        assert_eq(b.plan.phase, "fleeing")
        assert_eq(#t.box.items, 0, "two of them cleaned the storage out")
        assert_eq(t.ZS.Plots.metrics.joint, 1)
        local _ = gary
    end)

    it("a confession names the partner, who may run", function()
        local t, alice, s = base()
        local _, _, a = settler(t, alice, { name = "Ann", motive = "thief" })
        local bUid, _, b = settler(t, alice, { x = 108, name = "Ben", motive = "infiltrator" })
        settler(t, alice, { x = 103, name = "Gary" })
        t.ZS.Plots.adapters.roll = always(0.0)
        t.ZS.Plots.pactHour(s)
        t.ZS.Plots.adapters.roll = always(0.99)
        t.ZS.Loyalty.clue(a, "j_hint_seen", { witness = "Gary" })
        t.ZS.Loyalty.clue(a, "j_hint_sleep", {})
        t.ZS.chance = always(0.0) -- confesses
        local ok, outcome = t.ZS.Loyalty.confront(a, alice)
        assert_true(ok) assert_eq(outcome, "confess")
        assert_eq(a.motive, "genuine")
        assert_true(has(journalKeys(s), "j_hint_named"))
        assert_eq(t.ZS.Loyalty.evidence(b), 4)
        assert_nil(b.plan.partner)
        -- this time the partner bolts at once
        local t2, alice2, s2 = base()
        local _, _, a2 = settler(t2, alice2, { name = "Ann", motive = "thief" })
        local _, _, b2 = settler(t2, alice2, { x = 108, name = "Ben", motive = "thief" })
        t2.ZS.Plots.adapters.roll = always(0.0)
        t2.ZS.Plots.pactHour(s2)
        t2.ZS.Plots.onConfessed(a2, b2.uid)
        assert_true(has(journalKeys(s2), "j_partner_ran"))
        assert_eq(b2.plan.phase, "fleeing")
        local _ = bUid
    end)
end)

describe("the inside man", function()
    local function raid(t, s)
        local r = t.ZS.Raids.begin(s, { factionId = "raiders" })
        r.watchers = { state = "none" }
        return r
    end

    local function doors(t)
        local opened = {}
        t.ZS.Plots.adapters.doors = function()
            return { { object = "inner", x = 104, y = 104, exterior = false },
                { object = "front", x = 104, y = 100, exterior = true },
                { object = "back", x = 104, y = 107, exterior = true },
                { object = "side", x = 100, y = 104, exterior = true } }
        end
        t.ZS.Plots.adapters.openDoor = function(door)
            opened[#opened + 1] = door
            return true
        end
        return opened
    end

    it("sells the base out, tries the doors at night, opens them when the raid starts and robs the storage", function()
        local t, alice, s = base()
        local uid, _, rat = settler(t, alice, { name = "Rat", motive = "thief" })
        settler(t, alice, { x = 103, name = "Gary", role = "guard" })
        local r = raid(t, s)
        t.ZS.Plots.adapters.roll = always(0.0)
        atHour(t, 23)
        t.ZS.Plots.insiderHour(s)
        assert_eq(r.insider, uid)
        assert_true(r.informed)
        assert_nil(t.ZS.State.territory(s.sid).raid, "the insider is no public matter")
        t.ZS.Plots.insiderHour(s)
        assert_eq(s.journal[#s.journal].k, "j_hint_door")
        assert_eq(t.ZS.Loyalty.evidence(rat), 2)
        -- the raid comes: two outside doors open first, then the rat runs off with the loot
        local opened = doors(t)
        t.ZS.Raids.launch(s, r, alice)
        assert_eq(#opened, 2)
        assert_true(opened[1] ~= "inner" and opened[2] ~= "inner")
        assert_true(has(journalKeys(s), "j_raid_doors"))
        assert_eq(rat.plan.phase, "fleeing")
        assert_true(#(t.memory(uid).stolenLoot or {}) > 0)
    end)

    it("an infiltrator turns on the owner when the doors open", function()
        local t, alice, s = base()
        local uid, _, knife = settler(t, alice, { name = "Knife", motive = "infiltrator" })
        local r = raid(t, s)
        r.insider = uid
        doors(t)
        t.ZS.Raids.launch(s, r, alice)
        assert_true(knife.strike ~= nil)
        assert_eq(knife.strike.victim, "alice")
        assert_eq(knife.strike.why, "raid")
    end)

    it("with nobody home the inside man weakens the defence and leaves with the raiders", function()
        local t, alice, s = base()
        local uid, _, rat = settler(t, alice, { name = "Rat", motive = "thief" })
        settler(t, alice, { x = 103, name = "Gary", role = "guard" })
        local r = raid(t, s)
        local defense = t.ZS.Raids.balance(s, r)
        r.insider = uid
        local weaker = t.ZS.Raids.balance(s, r)
        assert_eq(weaker, math.max(0, defense - 3))
        t.ZS.Raids.adapters.roll = always(0.99) -- the raid is lost
        t.ZS.Raids.resolveFar(s, r)
        assert_nil(t.ZS.Ledger.member(uid))
        assert_true(has(journalKeys(s), "j_raid_insider_left"))
        assert_true((tonumber(s.raidLoss) or 0) >= 5)
        local _ = rat
    end)
end)

describe("the bargain", function()
    it("a cornered thief offers their crew's den for their freedom", function()
        local t, alice, s = base()
        local uid, _, rat = settler(t, alice, { name = "Rat", motive = "thief", traits = { honesty = 80 } })
        settler(t, alice, { x = 103, name = "Gary" })
        local r = t.ZS.Raids.begin(s, { factionId = "raiders" })
        r.insider = uid
        t.ZS.Loyalty.clue(rat, "j_hint_seen", { witness = "Gary" })
        t.ZS.Plots.adapters.roll = always(0.0) -- bargains, tells the truth
        t.cmd(alice, "confront", { uid = uid })
        assert_eq(lastToast(t), "ok_deal")
        assert_true(t.ZS.State.member(uid).deal ~= nil, "the owners see the offer")
        assert_eq(rat.plan.phase, "bargaining")
        assert_eq(s.journal[#s.journal].k, "j_deal_offer")
        t.cmd(alice, "dealAnswer", { uid = uid, accept = true })
        assert_eq(lastToast(t), "ok_deal_accepted")
        assert_nil(t.ZS.Ledger.member(uid))
        local den = s.rumors[#s.rumors]
        assert_eq(den.kind, "den")
        assert_eq(den.source, "deal")
        assert_true(den.real)
        assert_eq(den.town, "Rosewood")
        local keys = journalKeys(s)
        assert_true(has(keys, "j_raid_exposed"), "the inside man gave the raid away")
        assert_true(has(keys, "j_deal_accepted"))
        assert_true(s.raid.spotted)
        assert_nil(s.raid.insider)
    end)

    it("a liar names an empty place: the runner and the owner find nothing", function()
        local t, alice, s = base()
        local rumor = t.ZS.Stories.hearDen(s, "Rat", false)
        assert_false(rumor.real)
        assert_eq(rumor.x, 400)
        assert_nil(t.ZS.State.territory(s.sid).rumors[1].real, "the truth stays on the server")
        alice.x, alice.y = 400, 104
        t.ZS.Stories.tick(true)
        assert_true(has(journalKeys(s), "j_rumor_den_empty"))
    end)

    it("refused or left unanswered: they run, or fight", function()
        local t, alice, s = base()
        local uid, _, knife = settler(t, alice, { name = "Knife", motive = "infiltrator", traits = { courage = 90 } })
        t.ZS.Loyalty.clue(knife, "j_hint_seen", { witness = "Gary" })
        t.ZS.Plots.adapters.roll = always(0.0)
        t.cmd(alice, "confront", { uid = uid })
        t.cmd(alice, "dealAnswer", { uid = uid, accept = false })
        assert_eq(lastToast(t), "ok_deal_attacked")
        assert_true(knife.strike ~= nil)
        assert_true(has(journalKeys(s), "j_deal_refused"))
        -- a thief nobody answers walks off after the hour
        local ratUid, _, rat = settler(t, alice, { x = 108, name = "Rat", motive = "thief" })
        t.ZS.Loyalty.clue(rat, "j_hint_seen", { witness = "Gary" })
        t.cmd(alice, "confront", { uid = ratUid })
        assert_true(rat.deal ~= nil)
        t.advanceHours(1.5)
        t.ZS.Plots.tenMinutes()
        assert_nil(rat.deal)
        assert_eq(rat.plan.phase, "fleeing")
        t.cmd(alice, "dealAnswer", { uid = ratUid, accept = true })
        assert_eq(lastToast(t), "err_no_deal")
    end)
end)

describe("plot lines", function()
    it("every new line exists in both languages", function()
        local t = base()
        for _, key in ipairs({ "confront_framed", "confront_misread", "confront_deal", "deal_kept", "deal_kept_nothing",
            "j_hint_whisper", "j_hint_door", "j_hint_framer", "j_hint_named", "j_alibi", "j_partner_ran", "j_raid_doors",
            "j_raid_insider_left", "j_raid_exposed", "j_deal_offer", "j_deal_accepted", "j_deal_accepted_nothing",
            "j_deal_refused", "j_rumor_den_empty", "rp_rumor_den_false" }) do
            assert_true(t.ZS.Lines.EN[key] ~= nil, "EN " .. key)
            assert_true(t.ZS.Lines.RU[key] ~= nil, "RU " .. key)
            assert_eq(#t.ZS.Lines.EN[key], #t.ZS.Lines.RU[key], key)
        end
    end)
end)
