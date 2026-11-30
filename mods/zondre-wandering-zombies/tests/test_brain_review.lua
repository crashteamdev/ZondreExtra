local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

-- Regressions found by the review of the server-side horde brain.

local function hordeOf(env, zombie)
    for _, horde in ipairs(env.zwzBrainHordes()) do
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

local function dist(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

describe("server horde brain (review regressions)", function()
    it("a horde survives scan laps longer than Entry TTL", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 6)
        for i = 1, 40 do world:addZombie(3000 + i * 30, 3000, { outside = false }) end -- a long zombie list
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { Growth = false } }) })
        env.ZWZConfig.server.ScanPerTick = 2  -- a lap of 46 zombies takes 23 ticks (~370 ms)
        env.ZWZConfig.server.EntryTtlMs = 100 -- shorter than a lap

        local horde = formHorde({ env }, env, 6)
        local leader = horde.leader
        for _ = 1, 600 do
            H.tick(env, 1)
            local now = hordeOf(env, leader)
            assert_true(now ~= nil and #now.followers == 5, "the horde stays whole")
        end
    end)

    it("a leader that just got a new target is not taken for stuck", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 5)
        local env = H.boot(world, { sandbox = H.serverSandbox({
            WanderingZombies = { HordeWanderChance = 100 },
            ZondreHordes = { Growth = false, Cohesion = false },
        }) })
        local leader = formHorde({ env }, env, 5).leader

        -- stuck for longer than Stuck Ms, then walking slowly (0.3 tiles/s)
        leader.frozen = true
        H.tick(env, 500)
        leader.frozen = nil
        leader.speed = 0.005
        local before = #leader.paths
        H.tick(env, 125) -- 2 s
        assert_true(#leader.paths - before <= 1,
            "one target while it starts walking, got " .. (#leader.paths - before))
    end)

    it("an idle straggler keeps the horde move instead of a catch-up path to the leader", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 5)
        local env = H.boot(world, { sandbox = H.serverSandbox({
            WanderingZombies = { HordeWanderChance = 100 },
            ZondreHordes = { Growth = false, CatchUpIntervalMs = 100, StragglerShare = 100 },
        }) })
        local horde = formHorde({ env }, env, 5)
        local leader, straggler = horde.leader, horde.followers[1]
        -- both blocked: the leader is re-targeted every Stuck Ms, the straggler
        -- idles 12 tiles away (beyond Cohesion Radius, within Rally Travel Distance)
        leader.frozen, straggler.frozen = true, true
        straggler.x, straggler.y = leader.x + 12, leader.y

        local checked, seen = 0, #leader.paths
        for _ = 1, 3000 do
            H.tick(env, 1)
            if #leader.paths > seen then
                seen = #leader.paths
                local move = leader.paths[seen]
                if dist(move, leader) > 8 and hordeOf(env, straggler) ~= nil then
                    local mark = #straggler.paths
                    assert_true(mark > 0 and dist(straggler.paths[mark], move) <= 6, "straggler got the horde move")
                    H.tick(env, 30) -- the next upkeeps (about 500 ms)
                    for i = mark + 1, #straggler.paths do
                        local p = straggler.paths[i]
                        assert_true(dist(p, leader) > 6, string.format(
                            "straggler re-pathed to the leader (%d,%d) right after the move to (%d,%d)",
                            p.x, p.y, move.x, move.y))
                    end
                    checked = checked + 1
                    seen = #leader.paths
                end
            end
            if checked >= 2 then break end
        end
        assert_true(checked >= 2, "saw horde moves with an idle straggler")
    end)

    it("a busy report from a zombie's new owner counts before the scan sees the change", function()
        local world = H.PZ.newWorld()
        local pA = world:addPlayer(5000, 5000)
        local pB = world:addPlayer(5000, 5010)
        local pack = H.addPack(world, 1000, 1000, 6)
        for _, z in ipairs(pack) do z.owner = pA end
        local sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 300 } })
        local server = H.boot(world, { mode = "server", name = "server", sandbox = sandbox })
        local A = H.boot(world, { mode = "client", name = "A", player = pA, sandbox = sandbox })
        local B = H.boot(world, { mode = "client", name = "B", player = pB, sandbox = sandbox })
        server.zwzIsBusy = function() return false end -- the server does not see client targets
        local envs = { server, A, B }
        local horde = formHorde(envs, server, 6)

        local z = horde.followers[1]
        z.owner = pB
        B.sendClientCommand("ZondreHordes", "busy", { ids = { z.onlineId } })
        H.tickAll(envs, 1)
        assert_nil(hordeOf(server, z), "dropped on the new owner's report")
    end)

    it("a failing send to one owner does not lose the orders of the others", function()
        local world = H.PZ.newWorld()
        local pA = world:addPlayer(5000, 5000)
        local pB = world:addPlayer(5000, 5010)
        local pack = H.addPack(world, 1000, 1000, 6)
        for i, z in ipairs(pack) do z.owner = (i % 2 == 0) and pB or pA end
        local sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 300 } })
        local server = H.boot(world, { mode = "server", name = "server", sandbox = sandbox })
        local A = H.boot(world, { mode = "client", name = "A", player = pA, sandbox = sandbox })
        local B = H.boot(world, { mode = "client", name = "B", player = pB, sandbox = sandbox })
        local send = server.sendServerCommand
        server.sendServerCommand = function(player, ...)
            if player == pA then error("player A disconnected") end
            return send(player, ...)
        end

        H.tickAll({ server, A, B }, 400)
        for i, z in ipairs(pack) do
            if z.owner == pB then
                local byB = 0
                for _, p in ipairs(z.paths) do if p.by == "B" then byB = byB + 1 end end
                assert_gt(byB, 0, "zombie " .. i .. " of B still driven")
            end
        end
    end)

    it("Max Horde Size caps a seed when Seed Size is 0", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 10)
        local env = H.boot(world, { sandbox = H.serverSandbox({
            ZombieConfig = { RallyTravelDistance = 20, RallyGroupSize = 0, RallyGroupRadius = 3 },
            ZondreHordes = { SeedSize = 0, MaxHordeSize = 4, RecruitIntervalMs = 200 },
        }) })
        for _ = 1, 600 do
            H.tick(env, 1)
            for _, horde in ipairs(env.zwzBrainHordes()) do
                assert_true(#horde.followers + 1 <= 4, "horde size " .. (#horde.followers + 1) .. " <= 4")
            end
        end
    end)
end)
