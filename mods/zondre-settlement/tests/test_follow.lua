-- A recruit as a companion, through the real A-Life decision loop: follows the
-- leader, guards them, walks home on its own.
--
-- Live report (MP, 0.8.1): a recruit said yes and then "did their own thing".
-- In the ideal case the loop does follow (first tests), so 0.8.2 closes the ways
-- out of the follow role: a refused path used to return nil and hand the NPC to
-- A-Life's own stance / idle life; a new member kept the plan A-Life had for
-- them (no refresh when the view appeared); an outpost alarm or support call of
-- their old people runs before every module.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement follow", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

-- what the game's shell watchdog and path finder would answer
local function bind(t, uid)
    local W = t.A.Watchdog
    W.adapters = W.adapters or {}
    W.adapters.shellAlive = function(shell) return shell ~= nil and shell.dead ~= true end
    W.adapters.shellIdentity = function(shell)
        local data = shell:getModData()
        return data.ProjectALifeUID, data.ProjectALifeGeneration
    end
    W.bindings[uid].uid = uid
    t.A.Movement.adapters = t.A.Movement.adapters or {}
    t.paths = {}
    t.A.Movement.adapters.issuePath = function(shell, target)
        if t.refusePaths then return false end
        t.paths[#t.paths + 1] = { x = target.x, y = target.y }
        return true
    end
end

-- alice's settlement around a 10x8 house at (100, 100); Bob met far away
local function sp(spec)
    spec = spec or {}
    local t = H.boot({ mode = "sp" })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    local uid, shell = t.npc({ x = 160, y = 104, name = "Bob", memory = spec.memory })
    bind(t, uid)
    if spec.before then spec.before(t, uid, shell) end
    t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
    alice.x, alice.y = 158, 104
    t.ZS.Recruitment.ask(alice, t.record(uid), shell)
    assert_eq(t.ZS.Ledger.member(uid).role, "follow")
    return t, alice, uid, shell
end

local function think(t, uid, ms)
    t.advanceMs(ms or 2000)
    t.A.DecisionLoop.think(uid, t.world.realMs)
    return t.A.DecisionLoop.states[uid] or {}
end

-- nobody is around: A-Life keeps only the record
local function unload(t, uid, x, y)
    local record = t.record(uid)
    t.A.ActorRegistry.update(uid, record.revision, function(r)
        r.lifecycle = "dormant"
        r.worldPosition = { x = x, y = y, z = 0 }
    end)
end

local function journalHas(t, alice, key)
    local s = t.ZS.Ledger.settlementOf(alice)
    for _, entry in ipairs(s.journal or {}) do
        if entry.k == key then return true end
    end
    return false
end

describe("following the leader through the real A-Life loop", function()
    it("a fresh recruit drops what A-Life had them doing and follows", function()
        local t, alice, uid = sp({ before = function(t, uid)
            -- sitting down for a while (A-Life's idle life)
            t.A.DecisionLoop.states[uid] = { kind = "idle", intent = "idle_sit_ground",
                cooldownUntilMs = t.world.realMs + 600000 }
        end })
        alice.x, alice.y = 140, 104
        local state = think(t, uid)
        assert_eq(state.kind, "movement")
        assert_eq(state.intent, "follow")
        -- far behind: runs, toward the leader
        assert_true(#t.paths >= 1)
        assert_true(t.paths[#t.paths].x < 150)
    end)

    it("an alarm of their old outpost does not pull a recruit away", function()
        local t, alice, uid = sp({ memory = {
            outpostAlert = { x = 400, y = 400, z = 0, untilMs = 1e15 },
            supportSpotlightObjective = { x = 420, y = 400, z = 0 },
        } })
        assert_nil(t.memory(uid).outpostAlert)
        assert_nil(t.memory(uid).supportSpotlightObjective)
        alice.x, alice.y = 140, 104
        local state = think(t, uid)
        assert_eq(state.intent, "follow")
    end)

    it("a refused path does not hand the follower back to A-Life's own plans", function()
        local t, alice, uid = sp()
        alice.x, alice.y = 140, 104
        t.refusePaths = true
        local state = think(t, uid)
        assert_eq(state.kind, "idle")
        assert_eq(state.intent, "follow_wait")
        assert_true((t.ZS.Module.metrics.why.move_refused or 0) >= 1)
        assert_true(string.find(t.ZS.Module.report(), "move_refused", 1, true) ~= nil)
        -- the way opens again: on the move
        t.refusePaths = false
        state = think(t, uid)
        assert_eq(state.intent, "follow")
    end)

    it("waits next to the leader", function()
        local t, alice, uid = sp()
        alice.x, alice.y = 161, 104
        local state = think(t, uid)
        assert_eq(state.intent, "follow_close")
    end)

    it("on a dedicated server the executing client leads the recruit", function()
        local world = H.PZ.newWorld({ gameMs = 24 * 3600000 * 5 + 12 * 3600000 })
        local server = H.boot({ mode = "server", world = world, client = false })
        local alice = server.player("alice", 104, 104)
        server.building(100, 100, 10, 8)
        server.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
        local client = H.boot({ mode = "client", world = world, localPlayer = alice })
        client.player = alice
        client.env.require("ProjectALife/Core/ALifeExecutor")
        client.A.Executor.started = true
        -- A-Life's ownership hand-off is its own business: alice's client owns Bob
        client.A.Executor.authorityFor = function() return true end
        world.currentEnv = server.env
        local uid, shell = server.npc({ x = 160, y = 104, name = "Bob" })
        world.currentEnv = client.env
        client.npc({ uid = uid, x = 160, y = 104, name = "Bob" })
        bind(client, uid)
        world.currentEnv = server.env
        server.ZS.Recruitment.candidate(alice, uid, true).regard = 30
        alice.x, alice.y = 158, 104
        server.ZS.Recruitment.ask(alice, server.record(uid), shell)
        server.ZS.Sync.flush(true)
        server.cmd(alice, "hello", { lang = "EN" })
        world.currentEnv = client.env
        H.deliver(server, client)
        assert_eq(client.ZS.State.member(uid).role, "follow")
        assert_true(client.A.ModuleRegistry.allows(client.record(uid), "zsSettler"))
        alice.x, alice.y = 140, 104
        local state = think(client, uid)
        assert_eq(state.intent, "follow")
        assert_eq(client.ZS.Module.metrics.why.not_executing, nil)
    end)
end)

describe("a follower guards the leader", function()
    it("a zombie going for the leader is the follower's threat", function()
        local t, alice, uid, shell = sp()
        alice.x, alice.y = 150, 104
        local zombie = t.world:addZombie(147, 104, { z = 0 })
        zombie.getTarget = function() return alice end
        zombie.isDead = function() return false end
        local threat, _, kind = t.A.Perception.findThreat(t.record(uid), shell, "patrol")
        assert_eq(threat, zombie)
        assert_eq(kind, "zombie")
        -- the hook picks it even when the follower's own eyes do not
        assert_eq(t.ZS.Hooks.leaderThreat(alice, shell), zombie)
        -- too far from the leader to guard them: not our business
        shell.x = 190
        assert_nil(t.ZS.Hooks.guardedLeader(t.record(uid), shell))
    end)

    it("a follower is on a short leash around the leader, others are not", function()
        local t, alice, uid = sp()
        alice.x, alice.y = 150, 104
        local anchor, leash = t.A.Combat.leashFor(t.record(uid))
        assert_eq(anchor.x, 150)
        assert_eq(leash, t.ZS.tuning.followLeash)
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        anchor = t.A.Combat.leashFor(t.record(uid))
        assert_true(anchor == nil or anchor.x ~= 150)
    end)
end)

describe("going home on their own", function()
    it("sent home from afar, walks there one leg at a time", function()
        local t, alice, uid = sp()
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        local state = think(t, uid)
        assert_eq(state.kind, "movement")
        assert_eq(state.intent, "go_home")
        local leg = t.paths[#t.paths]
        -- 30 tiles toward the hearth/middle, not the whole way
        assert_true(leg.x < 160 and leg.x >= 129, "leg x " .. tostring(leg.x))
        -- at home the stance takes over
        local shell = t.A.Watchdog.bindings[uid].shell
        shell.x, shell.y = 104, 104
        t.A.DecisionLoop.states[uid] = nil
        state = think(t, uid)
        assert_true(state.intent ~= "go_home")
    end)

    it("unseen, they walk in after as long as the way takes", function()
        local t, alice, uid = sp()
        t.cmd(alice, "setRole", { uid = uid, role = "rest" })
        unload(t, uid, 700, 104)
        t.ZS.Members.poll(true)
        local member = t.ZS.Ledger.member(uid)
        assert_true(member.homeTrip ~= nil)
        t.advanceHours(1)
        t.ZS.Members.poll(true)
        assert_eq(t.record(uid).worldPosition.x, 700, "600 tiles take two hours")
        t.advanceHours(1.1)
        t.ZS.Members.poll(true)
        local pos = t.record(uid).worldPosition
        assert_true(t.ZS.Territory.contains(t.ZS.Ledger.settlementOf(alice).rects, pos.x, pos.y, 0))
        assert_nil(t.ZS.Ledger.member(uid).homeTrip)
        assert_true(journalHas(t, alice, "j_walked_home"))
    end)

    it("a follower who lost the leader heads home", function()
        local t, alice, uid = sp()
        unload(t, uid, 400, 104)
        alice.x, alice.y = 104, 104
        t.ZS.Members.poll(true)
        assert_eq(t.ZS.Ledger.member(uid).role, "follow")
        t.advanceHours(0.6)
        t.ZS.Members.poll(true)
        assert_eq(t.ZS.Ledger.member(uid).role, "idle")
        assert_true(journalHas(t, alice, "j_follow_lost"))
        t.ZS.Members.poll(true)
        t.advanceHours(2)
        t.ZS.Members.poll(true)
        assert_true(journalHas(t, alice, "j_walked_home"))
    end)

    it("a follower close behind is not lost while unloaded for a moment", function()
        local t, alice, uid = sp()
        unload(t, uid, 150, 104)
        alice.x, alice.y = 140, 104
        t.ZS.Members.poll(true)
        t.advanceHours(2)
        t.ZS.Members.poll(true)
        assert_eq(t.ZS.Ledger.member(uid).role, "follow")
    end)
end)

-- a schemer at alice's side: motive and plan set as Loyalty would have them
local function schemer(t, uid, motive, phase)
    local member = t.ZS.Ledger.member(uid)
    member.motive = motive
    member.plan = { progress = phase == "scheming" and 120 or 0, phase = phase, hints = 0, hintsSeen = 0 }
    member.joinedAtHours = t.ZS.hours() - (phase == "scheming" and 30 or 2)
    member.traits.greed = 80
    return member
end

local function night(t)
    t.world.gameMs = math.floor(t.world.gameMs / 86400000) * 86400000 + 23 * 3600000
end

-- out in the wild: alice and Bob far from the base
local function road(t, alice, uid)
    alice.x, alice.y = 300, 104
    local shell = t.A.Watchdog.bindings[uid].shell
    shell.x, shell.y = 302, 104
    t.ZS.Ledger.member(uid).lastPos = { x = 302, y = 104, z = 0 }
    return shell
end

describe("traitors at your side", function()
    it("a striking follower is no bodyguard, has no leash and is hunted by A-Life, not led", function()
        local t, alice, uid, shell = sp()
        local member = schemer(t, uid, "infiltrator", "scheming")
        alice.x, alice.y = 150, 104
        t.ZS.Loyalty.strike(member, "alice", "test")
        local record = t.record(uid)
        assert_nil(t.ZS.Hooks.guardedLeader(record, shell))
        local anchor, leash = t.A.Combat.leashFor(record)
        assert_true(leash ~= t.ZS.tuning.followLeash or anchor == nil or anchor.x ~= 150)
        local ctx = { now = 1000, startMovement = function() error("must not lead") end,
            setActivity = function() end, persistMemory = function() end }
        assert_nil(t.ZS.Module.evaluate(record, shell, ctx))
        -- nor do they give up and walk home while striking
        unload(t, uid, 400, 104)
        t.ZS.Members.poll(true)
        t.advanceHours(1)
        t.ZS.Members.poll(true)
        assert_eq(t.ZS.Ledger.member(uid).role, "follow")
        assert_nil(t.ZS.Ledger.member(uid).homeTrip)
    end)

    it("a thief far from the base neither cases nor empties the storage from afar", function()
        local t, alice, uid = sp()
        t.env.SandboxVars.ZondreSettlement.TraitorRoadBetrayal = false
        local s = t.ZS.Ledger.settlementOf(alice)
        t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        local box = H.container({ H.item("Base.Pistol", { category = "Weapon" }) })
        t.ZS.Storage.adapters.containers = function() return { box } end
        t.ZS.Storage.adapters.loaded = function() return true end
        local member = schemer(t, uid, "thief", "scheming")
        road(t, alice, uid)
        alice.x, alice.y = 400, 400 -- no owner at the base either: a perfect night for it
        night(t)
        t.ZS.chance = function() return 0.99 end
        assert_false(t.ZS.Loyalty.steal(member, s))
        t.ZS.Loyalty.hourMember(member, s)
        assert_nil(member.directive)
        assert_eq(#box.items, 1)
        assert_true(t.ZS.Ledger.member(uid) ~= nil)
    end)

    it("alone with the leader far from home at night, an infiltrator turns on them", function()
        local t, alice, uid = sp()
        local member = schemer(t, uid, "infiltrator", "scheming")
        road(t, alice, uid)
        night(t)
        t.ZS.chance = function() return 0 end
        t.ZS.Loyalty.hourMember(member, t.ZS.Ledger.settlementOf(alice))
        assert_true(member.strike ~= nil)
        assert_eq(member.strike.victim, "alice")
        assert_eq(member.strike.why, "road")
        assert_true(journalHas(t, alice, "j_attack"))
        assert_true(t.memory(uid).hostileOverride)
    end)

    it("a thief slips away on the road, even before probation is over", function()
        local t, alice, uid = sp()
        local member = schemer(t, uid, "thief", "probation")
        road(t, alice, uid)
        night(t)
        t.ZS.chance = function() return 0 end
        t.ZS.Loyalty.hourMember(member, t.ZS.Ledger.settlementOf(alice))
        assert_eq(member.directive.kind, "flee")
        -- away from alice, not from the far-off base
        assert_true(member.directive.x > 302, "runs away from the leader")
        -- the runaway is not sent home nor "lost" while running
        unload(t, uid, 340, 104)
        alice.x = 600 -- she went on: the runaway is far behind her
        t.ZS.Members.poll(true)
        t.advanceHours(1)
        t.ZS.Members.poll(true)
        assert_eq(t.ZS.Ledger.member(uid).directive.kind, "flee")
        assert_nil(t.ZS.Ledger.member(uid).homeTrip)
        assert_eq(t.ZS.Ledger.member(uid).role, "follow")
        t.ZS.Loyalty.onFled(member)
        assert_nil(t.ZS.Ledger.member(uid))
        assert_true(journalHas(t, alice, "j_road_deserted"))
    end)

    it("not near the base, not with a witness, not an infiltrator still on probation, not when switched off", function()
        local function case(setup)
            local t, alice, uid = sp()
            local member = schemer(t, uid, setup.motive or "infiltrator", setup.phase or "scheming")
            road(t, alice, uid)
            night(t)
            t.ZS.chance = function() return 0 end
            setup.fn(t, alice, uid)
            t.ZS.Loyalty.hourMember(member, t.ZS.Ledger.settlementOf(alice))
            return member
        end
        -- close to the base
        local m = case({ fn = function(t, alice, uid)
            alice.x = 140
            t.A.Watchdog.bindings[uid].shell.x = 142
        end })
        assert_nil(m.strike)
        -- another settler walks with them
        m = case({ fn = function(t, alice)
            local other = t.npc({ x = 104, y = 104, name = "Carl" })
            t.ZS.Recruitment.candidate(alice, other, true).regard = 30
            alice.x, alice.y = 104, 104
            t.ZS.Recruitment.ask(alice, t.record(other), t.A.Watchdog.bindings[other].shell)
            alice.x, alice.y = 300, 104
            t.ZS.Ledger.member(other).lastPos = { x = 298, y = 104, z = 0 }
        end })
        assert_nil(m.strike)
        -- an infiltrator wants inside first
        m = case({ phase = "probation", fn = function() end })
        assert_nil(m.strike)
        -- the sandbox switch
        m = case({ fn = function(t) t.env.SandboxVars.ZondreSettlement.TraitorRoadBetrayal = false end })
        assert_nil(m.strike)
        -- an honest recruit never does any of it
        m = case({ motive = "genuine", fn = function() end })
        assert_nil(m.strike)
        assert_nil(m.directive)
    end)
end)
