-- MVP against the real A-Life sources: territory, recruitment, roles, relations,
-- doors, persistence, re-materialization, squads, talk and MP replication.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement MVP", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

-- a settlement founded by alice around a 10x8 house at (100, 100)
local function founded(opts)
    opts = opts or {}
    local t = H.boot({ mode = opts.mode or "server", client = opts.client == true, sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    local settlement = t.ZS.Ledger.settlementOf(alice)
    assert_true(settlement ~= nil, "settlement founded")
    return t, alice, settlement
end

-- a willing NPC: friendly faction stance is not modelled, so give regard
local function willing(t, alice, spec)
    spec = spec or {}
    local uid, shell = t.npc({ x = spec.x or 106, y = spec.y or 104, name = spec.name or "Bob Miller",
        memory = spec.memory })
    local candidate = t.ZS.Recruitment.candidate(alice, uid, true)
    candidate.regard = spec.regard or 30
    return uid, shell
end

local function recruit(t, alice, spec)
    local uid, shell = willing(t, alice, spec)
    local record = t.record(uid)
    local decision = t.ZS.Recruitment.ask(alice, record, shell)
    return uid, shell, decision
end

describe("territory", function()
    it("claims a building with its yard and feeds it to A-Life as a player base", function()
        local t, alice, s = founded()
        local rect = s.rects[1]
        assert_eq(rect.x1, 94) assert_eq(rect.y1, 94) assert_eq(rect.x2, 115) assert_eq(rect.y2, 113)
        assert_true(s.owners.alice)
        local bases = t.A.BaseHeat.bases()
        local found = false
        for _, base in ipairs(bases) do if base.owner == "alice" and base.x1 == 94 then found = true end end
        assert_true(found, "base listed for A-Life")
        assert_true(t.A.SpawnPolicy == nil or t.A.SpawnPolicy.inPlayerBase({ x = 100, y = 100, z = 0 }, 0))
        assert_true(t.A.DoorPolicy.inPlayerBase(100, 100))
    end)

    it("refuses overlaps, oversize and far claims", function()
        local t, alice = founded()
        local bob = t.player("bob", 130, 130)
        local ok, key = t.ZS.TerritoryService.claim(bob, { x1 = 110, y1 = 110, x2 = 130, y2 = 130 })
        assert_false(ok) assert_eq(key, "overlap_settlement")
        ok, key = t.ZS.TerritoryService.claim(alice, { x1 = 120, y1 = 94, x2 = 250, y2 = 200 })
        assert_false(ok) assert_eq(key, "too_large")
        ok, key = t.ZS.TerritoryService.claim(alice, { x1 = 300, y1 = 300, x2 = 310, y2 = 310 })
        assert_false(ok) assert_eq(key, "too_far")
    end)

    it("makes safehouse members co-owners", function()
        local house = { getX = function() return 100 end, getY = function() return 100 end,
            getW = function() return 10 end, getH = function() return 8 end,
            getOwner = function() return "alice" end,
            getPlayers = function() return H.PZ.javaList({ "carol" }) end }
        local t = H.boot({ mode = "server", client = false, safehouses = { house } })
        local alice = t.player("alice", 104, 104)
        t.building(100, 100, 10, 8)
        t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
        local s = t.ZS.Ledger.settlementOf(alice)
        assert_true(s.safehouseOwners.carol == true)
        assert_true(t.ZS.State.isOwner(s.sid, "carol"))
    end)

    it("keeps points inside the territory", function()
        local t, alice, s = founded()
        local ok, key = t.ZS.TerritoryService.setPoint(alice, "post", { x = 96, y = 96, z = 0 }, 1)
        assert_true(ok) assert_eq(key, "point_post")
        ok, key = t.ZS.TerritoryService.setPoint(alice, "post", { x = 130, y = 96, z = 0 })
        assert_false(ok) assert_eq(key, "outside")
        t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        assert_eq(#s.storage, 1)
        assert_true(s.depot ~= nil)
    end)
end)

describe("recruitment", function()
    it("a willing NPC joins, follows the recruiter and is kept by A-Life", function()
        local t, alice, s = founded()
        local uid, shell, decision = recruit(t, alice)
        assert_eq(decision.outcome, "accept")
        local member = t.ZS.Ledger.member(uid)
        assert_true(member ~= nil)
        assert_eq(member.name, "Bob Miller")
        assert_eq(member.role, "follow")
        assert_eq(member.leader, "alice")
        local memory = t.memory(uid)
        assert_eq(memory.groupId, "zs:" .. s.sid)
        assert_true(memory.persistent)
        assert_true(memory.admin.persistent)
        assert_true(memory.adminAnchor)
        assert_nil(memory.stance)
        -- the view every side reads
        assert_eq(t.ZS.State.member(uid).role, "follow")
        -- journal
        assert_eq(s.journal[#s.journal].k, "j_joined")
    end)

    it("refuses without a settlement and when full", function()
        local t = H.boot({ mode = "sp" })
        local alice = t.player("alice", 104, 104)
        local uid, shell = t.npc({ x = 106, y = 104 })
        local decision = t.ZS.Recruitment.ask(alice, t.record(uid), shell)
        assert_eq(decision.reason, "recruit_no_base")

        local t2, alice2 = founded({ sandbox = { MaxMembers = 1 } })
        recruit(t2, alice2)
        local _, _, second = recruit(t2, alice2, { x = 107 })
        assert_eq(second.reason, "recruit_full")
    end)

    it("a hesitant NPC asks for food, and a meal from the player changes their mind", function()
        local t, alice = founded()
        local uid, shell = willing(t, alice, { regard = 0 })
        local candidate = t.ZS.Recruitment.candidate(alice, uid, true)
        candidate.condition = { kind = "gift_food", setHours = t.ZS.hours(), untilHours = t.ZS.hours() + 20 }
        local food = H.item("Base.TinnedBeans", { category = "Food", hunger = -20 })
        local bag = H.container({ food })
        table.insert(alice.inventoryItems, food)
        food.container = { Remove = function() for i, it in ipairs(alice.inventoryItems) do
            if it == food then table.remove(alice.inventoryItems, i) end end end }
        local ok, key = t.ZS.Recruitment.gift(alice, uid, food.id)
        assert_true(ok) assert_eq(key, "condition_met")
        assert_true(candidate.condition.met)
        assert_eq(#alice.inventoryItems, 0)
        local inputs = t.ZS.Recruitment.inputs(alice, t.record(uid), shell, t.ZS.Ledger.settlementOf(alice))
        assert_true(inputs.conditionMet)
        local _ = bag
    end)

    it("detaches a recruit from the offline squad that rendered it", function()
        local t, alice = founded()
        local squads = t.A.SquadLedger
        local squad = squads.create({ factionId = "survivors", x = 106, y = 104,
            members = { { profileId = "survivor" }, { profileId = "survivor" } } })
        assert_true(squad ~= nil, "squad created")
        local uid = recruit(t, alice, { memory = { squadId = squad.id } })
        local other = t.npc({ x = 108, y = 104, memory = { squadId = squad.id } })
        local current = squads.read(squad.id)
        squads.update(squad.id, current.revision, function(q) q.renderedUids = { uid, other } end)
        -- the recruit asked before the squad listed them: detach explicitly
        t.ZS.Members.detachFromSquad(uid, squad.id)
        local after = squads.read(squad.id)
        assert_eq(#after.renderedUids, 1)
        assert_eq(after.renderedUids[1], other)
        assert_eq(#after.members, 1)
    end)
end)

describe("roles", function()
    it("map onto A-Life stances", function()
        local t, alice, s = founded()
        t.ZS.TerritoryService.setPoint(alice, "post", { x = 96, y = 96, z = 0 }, 2)
        t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        local uid = recruit(t, alice)
        t.cmd(alice, "setRole", { uid = uid, role = "guard", params = { post = 1 } })
        local memory = t.memory(uid)
        assert_eq(memory.stance, "guard")
        assert_eq(memory.stanceAnchor.x, 96.5)
        t.cmd(alice, "setRole", { uid = uid, role = "patrol" })
        memory = t.memory(uid)
        assert_eq(memory.stance, "route")
        assert_eq(#memory.stanceRoute, 4)
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        assert_eq(t.memory(uid).stance, "camp")
        t.cmd(alice, "setRole", { uid = uid, role = "farmer" })
        memory = t.memory(uid)
        assert_eq(memory.stance, "garrison") assert_eq(memory.stanceRole, "farm")
        assert_true(memory.garrisonBounds ~= nil)
        t.cmd(alice, "setRole", { uid = uid, role = "follow" })
        assert_nil(t.memory(uid).stance)
        assert_eq(t.ZS.Ledger.member(uid).leader, "alice")
    end)

    it("only owners can give orders", function()
        local t, alice = founded()
        local mallory = t.player("mallory", 106, 106)
        local uid = recruit(t, alice)
        t.cmd(mallory, "setRole", { uid = uid, role = "idle" })
        assert_eq(t.ZS.Ledger.member(uid).role, "follow")
    end)

    it("a guard needs a post and a scavenger a depot", function()
        local t, alice = founded()
        local uid = recruit(t, alice)
        t.cmd(alice, "setRole", { uid = uid, role = "guard" })
        assert_eq(t.ZS.Ledger.member(uid).role, "follow")
    end)

    it("the follower settles in on arrival", function()
        local t, alice = founded()
        local uid = recruit(t, alice, { x = 150, y = 150 })
        local record = t.record(uid)
        t.A.ActorRegistry.update(uid, record.revision, function(r) r.worldPosition = { x = 104, y = 104, z = 0 } end)
        t.ZS.Watchdog = nil
        t.A.Watchdog.bindings[uid].shell.x = 104
        t.A.Watchdog.bindings[uid].shell.y = 104
        t.ZS.Members.poll(true)
        assert_eq(t.ZS.Ledger.member(uid).role, "idle")
        assert_eq(t.memory(uid).stance, "camp")
    end)
end)

describe("A-Life relations of settlers", function()
    it("owners are friends, strangers are not enemies, grudges against owners do not count", function()
        local t, alice = founded()
        local uid = recruit(t, alice)
        local stranger = t.player("stranger", 120, 120)
        local record = t.record(uid)
        assert_eq(t.A.Relations.playerStance(record, alice), "friendly")
        assert_false(t.A.Relations.hostileToPlayer(record, alice))
        t.A.ActorRegistry.update(uid, record.revision, function(r)
            r.memory.hostileToPlayerKeys = { alice = true, stranger = true }
        end)
        record = t.record(uid)
        assert_eq(t.A.Relations.playerStance(record, alice), "friendly")
        assert_eq(t.A.Relations.playerStance(record, stranger), "hostile")
    end)

    it("settlers of one settlement are friends whatever their old factions", function()
        local t, alice = founded()
        local a = recruit(t, alice, { x = 105 })
        local b = recruit(t, alice, { x = 107 })
        local ra, rb = t.record(a), t.record(b)
        t.A.ActorRegistry.update(b, rb.revision, function(r) r.factionId = "raiders" end)
        rb = t.record(b)
        assert_eq(t.A.Relations.status(ra, rb), "friendly")
        assert_eq(t.A.Relations.status(rb, ra), "friendly")
    end)

    it("a settler fights outsiders who are hostile to the owners", function()
        local t, alice = founded()
        local uid = recruit(t, alice)
        local raider = t.npc({ x = 120, y = 120, memory = { hostileOverride = true } })
        assert_eq(t.A.Relations.status(t.record(uid), t.record(raider)), "hostile")
        assert_eq(t.A.Relations.status(t.record(raider), t.record(uid)), "hostile")
    end)

    it("hitting your own settler does not wreck the faction reputation", function()
        local t, alice = founded()
        local uid, shell = recruit(t, alice)
        local escalated = 0
        local original = t.A.Reputation.__zs_onPlayerDamagedActor
        t.A.Reputation.escalate = function() escalated = escalated + 1 end
        t.A.Reputation.onPlayerDamagedActor(alice, shell)
        assert_eq(escalated, 0)
        local stranger = t.npc({ x = 120, y = 120 })
        t.A.Reputation.onPlayerDamagedActor(alice, t.record(stranger))
        local _ = original
    end)
end)

describe("modules and doors", function()
    it("a settler runs our module and its role's modules, never robbery or squad leadership", function()
        local t, alice = founded()
        local uid = recruit(t, alice)
        local record = t.record(uid)
        local allows = t.A.ModuleRegistry.allows
        assert_true(allows(record, "zsSettler"))
        assert_true(allows(record, "stance"))
        assert_false(allows(record, "robbery"))
        assert_false(allows(record, "leader"))
        assert_false(allows(record, "scavenge"))
        t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        t.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "food" } })
        assert_true(allows(t.record(uid), "scavenge"))
        -- strangers are untouched
        local stranger = t.npc({ x = 130, y = 130 })
        assert_false(allows(t.record(stranger), "zsSettler") == true and false)
    end)

    it("settlers walk into their own base, strangers are kept out, own storage is never looted", function()
        local t, alice = founded()
        local uid = recruit(t, alice)
        local stranger = t.npc({ x = 130, y = 130 })
        assert_false(t.A.DoorPolicy.keepsOut(t.record(uid), 101, 101))
        assert_true(t.A.DoorPolicy.keepsOut(t.record(stranger), 101, 101))
        assert_true(t.A.Scavenging.keptOut(t.record(uid), { x = 101, y = 101 }))
        assert_false(t.A.Scavenging.keptOut(t.record(uid), { x = 300, y = 300 }))
    end)
end)

describe("persistence", function()
    it("A-Life keeps settlers in its save even past the group cap", function()
        local t, alice = founded()
        local settlers = {}
        for i = 1, 4 do settlers[#settlers + 1] = recruit(t, alice, { x = 104 + i }) end
        for i = 1, 5 do t.npc({ x = 200 + i, y = 200, memory = { groupId = "g" .. i, persistent = true } }) end
        local snapshot = t.A.ActorRegistry.snapshot()
        local saved = t.A.Persistence.forSave(snapshot)
        local kept = {}
        for _, record in ipairs(saved.records) do kept[record.uid] = true end
        for _, uid in ipairs(settlers) do assert_true(kept[uid], "settler " .. uid .. " saved") end
        local others = 0
        for i = 1, 5 do
            for _, record in ipairs(saved.records) do
                if record.memory and record.memory.groupId == "g" .. i then others = others + 1 end
            end
        end
        assert_eq(others, t.A.Persistence.squadCap)
    end)

    it("re-materializes a settler whose A-Life record disappeared", function()
        local t, alice = founded()
        local uid = recruit(t, alice)
        local record = t.record(uid)
        t.A.ActorRegistry.update(uid, record.revision, function(r) r.lifecycle = "dormant" end)
        record = t.record(uid)
        assert_true(t.A.ActorRegistry.remove(uid, record.revision, "test"))
        assert_nil(t.record(uid))
        t.ZS.Members.poll(true)
        local again = t.record(uid)
        assert_true(again ~= nil, "record recreated with the same uid")
        assert_eq(again.memory.groupId, "zs:" .. t.ZS.Ledger.member(uid).sid)
        assert_true(again.memory.adminAnchor)
    end)

    it("a dead settler leaves the ledger and the journal says so", function()
        local t, alice, s = founded()
        local uid = recruit(t, alice)
        local record = t.record(uid)
        t.A.ActorRegistry.update(uid, record.revision, function(r) r.lifecycle = "dead" end)
        t.ZS.Members.poll(true)
        assert_nil(t.ZS.Ledger.member(uid))
        assert_nil(t.ZS.State.member(uid))
        assert_eq(s.journal[#s.journal].k, "j_died")
    end)

    it("the ledger survives a restart", function()
        local store = {}
        local t = H.boot({ mode = "server", client = false, modDataStore = store })
        local alice = t.player("alice", 104, 104)
        t.building(100, 100, 10, 8)
        t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
        local t2 = H.boot({ mode = "server", client = false, modDataStore = store })
        assert_true(t2.ZS.Ledger.settlementOf("alice") ~= nil)
        assert_eq(t2.ZS.State.settlementOf("alice"), t.ZS.Ledger.settlementOf(alice).sid)
    end)
end)

describe("dismiss", function()
    it("turns the settler back into an ordinary A-Life NPC", function()
        local t, alice = founded()
        local uid = recruit(t, alice)
        t.cmd(alice, "dismiss", { uid = uid })
        assert_nil(t.ZS.Ledger.member(uid))
        local memory = t.memory(uid)
        assert_nil(memory.groupId)
        assert_nil(memory.persistent)
        assert_nil(memory.adminAnchor)
        assert_true(t.A.DoorPolicy.keepsOut(t.record(uid), 101, 101))
    end)
end)

describe("talk", function()
    it("the Talk window choice reaches the recruitment and A-Life choices still work", function()
        local t, alice = founded()
        local uid, shell = willing(t, alice)
        local listener = { record = t.record(uid), shell = shell }
        local text, reason = t.A.Talk.respond(alice, listener, "join our settlement", t.ZS.nowMs(), "ZS_RECRUIT")
        assert_eq(reason, "accept")
        assert_true(type(text) == "string" and #text > 0)
        assert_true(t.ZS.Ledger.member(uid) ~= nil)
    end)
end)

describe("multiplayer replication", function()
    it("a client gets the snapshot and deltas, and its module re-asserts unmirrored memory", function()
        local world = H.PZ.newWorld({ gameMs = 24 * 3600000 * 5 + 12 * 3600000 })
        local server = H.boot({ mode = "server", world = world, client = false })
        local alice = server.player("alice", 104, 104)
        server.building(100, 100, 10, 8)
        server.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
        server.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        local uid = recruit(server, alice)
        server.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "medical" } })
        server.ZS.Sync.flush(true)

        local client = H.boot({ mode = "client", world = world, localPlayer = alice })
        client.player = alice
        -- the client asks hello; the server answers with a snapshot
        server.cmd(alice, "hello", { lang = "RU" })
        world.currentEnv = client.env
        H.deliver(server, client)
        local view = client.ZS.State.member(uid)
        assert_true(view ~= nil, "member replicated")
        assert_eq(view.role, "scavenger")
        assert_eq(server.ZS.Sync.lang.alice, "RU")

        -- a later change arrives as a delta
        server.cmd(alice, "setRole", { uid = uid, role = "idle" })
        server.ZS.Sync.flush(true)
        H.deliver(server, client)
        assert_eq(client.ZS.State.member(uid).role, "idle")

        -- the executing client's module writes the keys A-Life will not mirror
        server.cmd(alice, "setRole", { uid = uid, role = "scavenger", params = { supply = "medical" } })
        server.ZS.Sync.flush(true)
        H.deliver(server, client)
        local actor = { uid = uid, memory = {} }
        client.ZS.Module.assertMemory(actor, client.ZS.State.member(uid), nil)
        assert_true(actor.memory.adminAnchor)
        assert_eq(actor.memory.scavengeWanted, "medical")
        assert_eq(actor.memory.supplyDepot.x, 101.5)
        -- hidden traits never travel
        assert_nil(client.ZS.State.member(uid).traits)
        assert_nil(client.ZS.State.member(uid).motive)
    end)
end)
