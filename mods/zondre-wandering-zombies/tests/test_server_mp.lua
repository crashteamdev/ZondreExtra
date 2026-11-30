local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

-- Server-side horde brain in multiplayer: one server VM and two client VMs
-- (players A and B). A zombie is simulated by its owner's client only; every
-- path records which VM issued it (path.by).

local function newWorld()
    local world = H.PZ.newWorld()
    local pA = world:addPlayer(5000, 5000)
    local pB = world:addPlayer(5000, 5010)
    return world, pA, pB
end

local function boot(world, pA, pB, sandbox)
    sandbox = sandbox or H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 300 } })
    local server = H.boot(world, { mode = "server", name = "server", sandbox = sandbox })
    local A = H.boot(world, { mode = "client", name = "A", player = pA, sandbox = sandbox })
    local B = H.boot(world, { mode = "client", name = "B", player = pB, sandbox = sandbox })
    return { server, A, B }, server, A, B
end

local function hordeOf(server, zombie)
    for _, horde in ipairs(server.zwzBrainHordes()) do
        if horde.leader == zombie then return horde end
        for _, f in ipairs(horde.followers) do
            if f == zombie then return horde end
        end
    end
    return nil
end

local function formHorde(envs, server, size)
    for _ = 1, 4000 do
        H.tickAll(envs, 1)
        local list = server.zwzBrainHordes()
        if #list == 1 and #list[1].followers + 1 == size then return list[1] end
    end
    error("horde of " .. size .. " never formed")
end

local function pathsBy(zombie, name, fromIndex)
    local n = 0
    for i = fromIndex or 1, #zombie.paths do
        if zombie.paths[i].by == name then n = n + 1 end
    end
    return n
end

local function ownedPack(world, owners, count)
    local pack = H.addPack(world, 1000, 1000, count)
    for i, z in ipairs(pack) do z.owner = owners[(i - 1) % #owners + 1] end
    return pack
end

describe("server hordes (multiplayer)", function()
    it("forms and executes cross-owner hordes when only the server legacy square is absent", function()
        local world, pA, pB = newWorld()
        local pack = ownedPack(world, {pA, pB}, 6)
        for _, z in ipairs(pack) do
            local legacy = z.isExistInTheWorld
            z.isExistInTheWorld = function(self)
                local env = world.currentEnv
                if env and env.isServer() then return false end
                return legacy(self)
            end
        end
        local envs, server = boot(world, pA, pB)
        formHorde(envs, server, 6)
        H.tickAll(envs, 600)
        assert_gt(server.ZWZBrain.stats.sent, 0)
        for _, z in ipairs(pack) do
            assert_gt(pathsBy(z, z.owner == pA and "A" or "B"), 0)
            assert_eq(pathsBy(z, "server"), 0)
        end
    end)

    it("game VMs never inherit the stock interpreter's next function", function()
        local world, pA, pB = newWorld()
        local envs = boot(world, pA, pB)
        for _, env in ipairs(envs) do assert_nil(env.next) end
        H.tickAll(envs, 5)
    end)

    it("zombies of two different owners form one horde, each pathed by its owner only", function()
        local world, pA, pB = newWorld()
        local pack = ownedPack(world, { pA, pB }, 6)
        local envs, server, A, B = boot(world, pA, pB)

        formHorde(envs, server, 6)
        H.tickAll(envs, 600)

        assert_eq(#server.zwzBrainHordes(), 1, "one horde across both owners")
        assert_eq(A.wzGetNumLeaders() + B.wzGetNumLeaders(), 0, "clients form no hordes of their own")
        for i, z in ipairs(pack) do
            local owner = (z.owner == pA) and "A" or "B"
            local other = (owner == "A") and "B" or "A"
            assert_gt(pathsBy(z, owner), 0, "zombie " .. i .. " pathed by its owner " .. owner)
            assert_eq(pathsBy(z, other), 0, "zombie " .. i .. " never pathed by the other client")
            assert_eq(pathsBy(z, "server"), 0, "zombie " .. i .. " never pathed by the server")
        end
        assert_gt(server.ZWZBrain.stats.sent, 0, "orders went over the network")
    end)

    it("a zombie that changes owner stays in its horde and is driven by the new owner", function()
        local world, pA, pB = newWorld()
        local pack = ownedPack(world, { pA }, 6)
        local envs, server, A, B = boot(world, pA, pB)
        local horde = formHorde(envs, server, 6)
        H.tickAll(envs, 100)

        local z = horde.followers[1]
        local before = #z.paths
        z.owner = pB
        H.tickAll(envs, 800)

        local now = hordeOf(server, z)
        assert_true(now ~= nil and now.leader == horde.leader, "still in the same horde")
        assert_gt(pathsBy(z, "B", before + 1), 0, "the new owner drives it")
        assert_eq(pathsBy(z, "A", before + 1), 0, "the old owner no longer does")
        assert_true(B.zwzIsManaged(z), "managed on the new owner")
        assert_false(A.zwzIsManaged(z), "released on the old owner")
        for _, m in ipairs(pack) do
            if m ~= z then assert_eq(pathsBy(m, "B"), 0, "other members untouched by B") end
        end
    end)

    it("the owner reports a zombie that got a target; reports from others are ignored", function()
        local world, pA, pB = newWorld()
        ownedPack(world, { pA }, 6)
        local envs, server, A, B = boot(world, pA, pB)
        -- the server does not see targets of client-simulated zombies
        server.zwzIsBusy = function() return false end
        local horde = formHorde(envs, server, 6)

        local z = horde.followers[1]
        z.target = {}
        H.tickAll(envs, 60)
        assert_gt(server.ZWZBrain.stats.busyReports, 0, "owner reported it")
        assert_nil(hordeOf(server, z), "dropped from the horde")

        z.target = nil
        H.tickAll(envs, 600)
        assert_nil(hordeOf(server, z), "kept out while busy (Busy Ms)")

        local g = server.zwzBrainHordes()[1].followers[1]
        B.sendClientCommand("ZondreHordes", "busy", { ids = { g.onlineId } })
        H.tickAll(envs, 5)
        assert_true(hordeOf(server, g) ~= nil, "a report from a client that does not own it is ignored")
    end)

    it("the server paths zombies nobody owns itself", function()
        local world, pA, pB = newWorld()
        local pack = H.addPack(world, 1000, 1000, 5, { remote = true })
        local envs, server = boot(world, pA, pB)

        formHorde(envs, server, 5)
        H.tickAll(envs, 300)
        for i, z in ipairs(pack) do
            assert_gt(pathsBy(z, "server"), 0, "unowned zombie " .. i .. " pathed by the server")
            assert_eq(pathsBy(z, "A") + pathsBy(z, "B"), 0, "no client drives it")
        end
    end)

    it("clients let go of zombies when the server stops sending orders", function()
        local world, pA, pB = newWorld()
        local pack = ownedPack(world, { pA }, 5)
        local envs, server, A, B = boot(world, pA, pB)
        A.ZWZConfig.server.ManagedTtlMs = 2000
        server.ZWZConfig.server.KeepAliveMs = 500
        formHorde(envs, server, 5)
        H.tickAll(envs, 200)
        for _, z in ipairs(pack) do assert_true(A.zwzIsManaged(z), "managed while the server talks") end

        local before = {}
        for i, z in ipairs(pack) do before[i] = #z.paths end
        H.tickAll({ A, B }, 600) -- the server is gone

        for i, z in ipairs(pack) do
            assert_false(A.zwzIsManaged(z), "zombie " .. i .. " released after Managed TTL")
        end
        local wandered = 0
        for i, z in ipairs(pack) do
            if pathsBy(z, "A", before[i] + 1) > 0 then wandered = wandered + 1 end
        end
        assert_gt(wandered, 0, "the owner's loner logic drives them again")
    end)

    it("hordes form again after a server restart", function()
        local world, pA, pB = newWorld()
        ownedPack(world, { pA, pB }, 6)
        local envs, server = boot(world, pA, pB)
        formHorde(envs, server, 6)

        local restarted = world:cloneForRestart()
        local qA, qB = restarted.players[1], restarted.players[2]
        for i, z in ipairs(restarted.zombies) do z.owner = (i % 2 == 0) and qB or qA end
        local envs2, server2 = boot(restarted, qA, qB)

        formHorde(envs2, server2, 6)
        for i, z in ipairs(restarted.zombies) do
            assert_gt(#z.paths, 0, "zombie " .. i .. " pathed after restart")
        end
    end)

    it("a horde homes in on a nearby player chosen from the online players", function()
        local world, pA, pB = newWorld()
        pA.x, pA.y = 1080, 1000
        local pack = ownedPack(world, { pB }, 5)
        local envs, server = boot(world, pA, pB, H.serverSandbox({
            WanderingZombies = {
                HordeHomingStartHour = 0, HordeHomingTotalHours = 24, HordeToPlayers = 100,
                HordeRadius = 10, HordeFleePlayers = 0,
            },
            ZondreHordes = { RecruitIntervalMs = 300 },
        }))
        local horde = formHorde(envs, server, 5)
        local leader = horde.leader
        local function distToPlayer() return math.sqrt((leader.x - pA.x) ^ 2 + (leader.y - pA.y) ^ 2) end
        local start = distToPlayer()

        local homed = false
        for _ = 1, 3000 do
            H.tickAll(envs, 1)
            local e = server.zwzBrainEntry(leader)
            if e and e.horde and e.horde.homing then homed = true end
        end
        assert_true(homed, "the brain picked homing")
        assert_true(distToPlayer() < start - 20, string.format("leader closed in: %.0f -> %.0f", start, distToPlayer()))
        for i, z in ipairs(pack) do assert_eq(pathsBy(z, "server") + pathsBy(z, "A"), 0, "only owner B drives " .. i) end
    end)

    it("a client refuses orders for a busy zombie and reports it", function()
        local world, pA, pB = newWorld()
        local z = world:addZombie(1000, 1000, { owner = pA, target = {} })
        local envs, server, A = boot(world, pA, pB)
        H.tickAll(envs, 40)

        world.currentEnv = A
        A.fire("OnServerCommand", "ZondreHordes", "orders", { o = { { i = z.onlineId, k = "p", x = 1010, y = 1000, z = 0 } } })
        world.currentEnv = nil
        assert_eq(#z.paths, 0, "no path for a zombie with a target")
        assert_false(A.zwzIsManaged(z), "not managed")
        local reported = false
        local send = A.sendClientCommand
        A.sendClientCommand = function(module, command, args)
            if module == "ZondreHordes" and command == "busy" and args.ids[1] == z.onlineId then reported = true end
            return send(module, command, args)
        end
        H.tickAll({ A }, 40)
        assert_true(reported, "reported busy to the server")
    end)

    it("a client reports a managed zombie that picks a target, without waiting for orders", function()
        local world, pA, pB = newWorld()
        local z = world:addZombie(1000, 1000, { owner = pA })
        local envs, server, A, B = boot(world, pA, pB)
        H.tickAll(envs, 40)

        world.currentEnv = A
        A.fire("OnServerCommand", "ZondreHordes", "orders", { o = { { i = z.onlineId, k = "p", x = 1010, y = 1000, z = 0 } } })
        world.currentEnv = nil
        assert_true(A.zwzIsManaged(z), "managed")

        local reported = false
        local send = A.sendClientCommand
        A.sendClientCommand = function(module, command, args)
            if module == "ZondreHordes" and command == "busy" and args.ids[1] == z.onlineId then reported = true end
            return send(module, command, args)
        end
        z.target = {}
        H.tickAll({ A, B }, 60) -- no server orders meanwhile
        assert_true(reported, "reported within a second")
        assert_false(A.zwzIsManaged(z), "and let go")
    end)

    it("a client lets go of a zombie as soon as another client owns it", function()
        local world, pA, pB = newWorld()
        local z = world:addZombie(1000, 1000, { owner = pA })
        local envs, server, A, B = boot(world, pA, pB)
        H.tickAll(envs, 40)

        world.currentEnv = A
        A.fire("OnServerCommand", "ZondreHordes", "orders", { o = { { i = z.onlineId, k = "h" } } })
        world.currentEnv = nil
        assert_true(A.zwzIsManaged(z), "held on its owner")

        z.owner = pB
        H.tickAll({ A, B }, 30) -- no server: the client notices by itself
        assert_false(A.zwzIsManaged(z), "released once remote")
    end)

    it("with Server-Side Hordes off the server stays silent and clients lead hordes", function()
        local world, pA, pB = newWorld()
        ownedPack(world, { pA }, 6)
        local envs, server, A = boot(world, pA, pB, H.sandbox())

        H.tickAll(envs, 600)
        assert_eq(server.ZWZBrain.stats.orders, 0, "no server orders")
        assert_eq(#server.zwzBrainHordes(), 0, "no server hordes")
        assert_eq(A.wzGetNumLeaders(), 1, "the owner's client formed the horde")
    end)
end)
