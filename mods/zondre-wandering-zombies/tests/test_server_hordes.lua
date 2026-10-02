local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

-- Server-side horde brain, singleplayer: the brain runs in the same VM as the
-- client logic and applies its orders directly.

local function hordes(env) return env.zwzBrainHordes() end

local function hordeOf(env, zombie)
    for _, horde in ipairs(hordes(env)) do
        if horde.leader == zombie then return horde end
        for _, f in ipairs(horde.followers) do
            if f == zombie then return horde end
        end
    end
    return nil
end

local function largest(env)
    local best = nil
    for _, horde in ipairs(hordes(env)) do
        if best == nil or #horde.followers > #best.followers then best = horde end
    end
    return best
end

local function formHorde(env, size, maxTicks)
    for _ = 1, maxTicks or 3000 do
        H.tick(env, 1)
        local list = hordes(env)
        if #list == 1 and #list[1].followers + 1 == size then return list[1] end
    end
    error("horde of " .. size .. " never formed")
end

local function angleOf(path)
    return math.deg(math.atan2(path.y - path.fromY, path.x - path.fromX))
end

local function angleDiff(a, b)
    local d = math.abs(a - b) % 360
    return math.min(d, 360 - d)
end

local function stamp(zombie)
    zombie.modData.ProjectALifeOwned = true
    zombie.modData.ProjectALifeActor = true
    zombie.vars.ALifeActor = "true"
    zombie.vars.ALifeUID = "npc-late"
end

describe("server hordes (singleplayer)", function()
    it("a pack forms one horde and every member is pathed", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 6)
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 500 } }) })

        local horde = formHorde(env, 6)
        H.tick(env, 400)

        assert_eq(#hordes(env), 1, "still one horde")
        assert_eq(env.wzGetNumLeaders(), 0, "client-side hordes are off")
        assert_true(hordeOf(env, horde.leader) ~= nil, "same horde")
        for i, z in ipairs(pack) do
            assert_gt(#z.paths, 0, "member " .. i .. " pathed")
            assert_true(env.zwzIsManaged(z), "member " .. i .. " managed by the brain")
        end
    end)

    it("a horde starts as a seed and recruits one loner per interval", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 3)
        for i = 1, 5 do
            local angle = (i / 5) * math.pi * 2
            world:addZombie(1000 + math.cos(angle) * 8, 1000 + math.sin(angle) * 8)
        end
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 1000 } }) })

        local sizes, at, last = {}, {}, 0
        for _ = 1, 1500 do
            H.tick(env, 1)
            local horde = largest(env)
            local size = horde and (#horde.followers + 1) or 0
            if size ~= last then
                table.insert(sizes, size)
                table.insert(at, world.realMs)
                last = size
            end
        end

        assert_eq(#hordes(env), 1, "a single horde")
        assert_eq(last, 8, "all eight joined")
        assert_eq(sizes[1], 4, "starts as a seed of Seed Size")
        for i = 2, #sizes do
            assert_eq(sizes[i] - sizes[i - 1], 1, "grows one zombie at a time")
            assert_true(at[i] - at[i - 1] >= 1000 - 1, "recruits spaced by Recruit Interval")
        end
    end)

    it("without growth a pack is grouped at once", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 8)
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { Growth = false, Cohesion = false } }) })

        local first = nil
        for _ = 1, 400 do
            H.tick(env, 1)
            local horde = largest(env)
            if horde and first == nil then first = #horde.followers + 1 end
        end
        assert_eq(first, 8, "whole pack in one go")
    end)

    it("Max Horde Size caps recruiting and merging", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 12)
        local env = H.boot(world, { sandbox = H.serverSandbox({
            WanderingZombies = { Merge = true, MergeCooldown = 0 },
            ZondreHordes = { MaxHordeSize = 6, RecruitIntervalMs = 200 },
        }) })

        for _ = 1, 3000 do
            H.tick(env, 1)
            for _, horde in ipairs(hordes(env)) do
                assert_true(#horde.followers + 1 <= 6, "horde size " .. (#horde.followers + 1) .. " <= 6")
            end
        end
        assert_true(#hordes(env) >= 2, "the pack splits into capped hordes")
    end)

    it("hordes close to each other merge", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 4)
        H.addPack(world, 1015, 1000, 4)
        local env = H.boot(world, { sandbox = H.serverSandbox({
            WanderingZombies = { Merge = true, MergeCooldown = 0 },
            ZondreHordes = { RecruitIntervalMs = 100000, GatherWaitMs = 0 },
        }) })

        local merged = false
        for _ = 1, 2000 do
            H.tick(env, 1)
            local list = hordes(env)
            if #list == 1 and #list[1].followers == 7 then merged = true break end
        end
        assert_true(merged, "two seeds merged into one horde of 8")
    end)

    it("only recruits valid idle loners", function()
        local world = H.newWorld()
        local seed = H.addPack(world, 1000, 1000, 4)
        local recruit = world:addZombie(1008, 1000)
        local excluded = {
            world:addZombie(1000, 1008, { target = {} }),
            world:addZombie(992, 1000, { outside = false }),
            world:addZombie(1000, 992, { speedType = 1 }),
            world:addZombie(1006, 1006, { modData = { ProjectALifeOwned = true } }),
        }
        local env = H.boot(world, { sandbox = H.serverSandbox({
            WanderingZombies = { AllowSprinters = false },
            ZondreHordes = { RecruitIntervalMs = 200 },
        }) })

        H.tick(env, 1500)

        local horde = hordeOf(env, seed[1])
        assert_true(horde ~= nil, "seed formed a horde")
        local recruitHorde = hordeOf(env, recruit)
        assert_true(recruitHorde ~= nil and recruitHorde.leader == horde.leader, "the idle loner was recruited")
        for i, z in ipairs(excluded) do
            assert_nil(hordeOf(env, z), "excluded zombie " .. i .. " not in a horde")
        end
        assert_eq(#excluded[4].paths, 0, "the NPC never got a path")
    end)

    it("a loner next to a horde with room is held, not sent wandering", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 4)
        local loner = world:addZombie(1008, 1000)
        local env = H.boot(world, { sandbox = H.serverSandbox({
            WanderingZombies = { WanderChance = 100 },
            ZondreHordes = { RecruitIntervalMs = 1000000, GatherWaitMs = 1000000 },
        }) })

        H.tick(env, 100)
        assert_true(env.zwzIsManaged(loner), "loner held for the horde")
        local before = #loner.paths
        H.tick(env, 600)
        assert_eq(#loner.paths, before, "held loner gets no wander paths")
        assert_nil(hordeOf(env, loner), "not recruited yet (long interval)")
    end)

    it("a wandering horde keeps its heading within Heading Jitter", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 5)
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { HeadingJitter = 20, RecruitIntervalMs = 200 } }) })
        local leader = formHorde(env, 5).leader
        local before = #leader.paths

        H.tick(env, 4000)

        assert_true(hordeOf(env, leader).leader == leader, "same leader throughout")
        local moves = {}
        for i = before + 1, #leader.paths do table.insert(moves, leader.paths[i]) end
        assert_true(#moves >= 3, "leader moved several times (" .. #moves .. ")")
        for i = 2, #moves do
            local diff = angleDiff(angleOf(moves[i]), angleOf(moves[i - 1]))
            assert_true(diff <= 20 + 6, "turn " .. i .. " is " .. string.format("%.1f", diff) .. " degrees")
        end
    end)

    it("a leader waits for stragglers, which get catch-up paths, then moves on", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 5)
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = {
            StragglerWaitMs = 4000, CatchUpIntervalMs = 500, RecruitIntervalMs = 200,
        } }) })
        local horde = formHorde(env, 5)
        local leader = horde.leader
        local stragglers = { horde.followers[1], horde.followers[2] }
        local brainHorde = env.zwzBrainEntry(leader).horde

        -- two of four followers keep lagging 12 tiles behind, idle
        local function lag()
            for _, z in ipairs(stragglers) do
                z.x, z.y = leader.x + 12, leader.y
                z.path = nil
            end
        end

        -- the leader finishes its current move and starts waiting
        for _ = 1, 3000 do
            if brainHorde.waitSince ~= nil then break end
            lag()
            H.tick(env, 1)
        end
        assert_true(brainHorde.waitSince ~= nil, "leader started waiting for stragglers")
        local waitStart = brainHorde.waitSince
        H.tick(env, 30) -- a move decided before the wait reaches the zombie (flush interval)
        local leaderPaths, stragglerPaths = #leader.paths, #stragglers[1].paths

        while world.realMs - waitStart < 3500 do
            lag()
            H.tick(env, 1)
        end
        assert_eq(#leader.paths, leaderPaths, "leader waits while 2/4 followers lag behind")
        assert_gt(#stragglers[1].paths, stragglerPaths, "straggler got a catch-up path")

        while world.realMs - waitStart < 6000 do
            lag()
            H.tick(env, 1)
        end
        assert_gt(#leader.paths, leaderPaths, "leader moves on after Straggler Wait")
        assert_eq(#hordes(env)[1].followers, 4, "stragglers within Rally Travel Distance stay")
    end)

    it("a busy follower leaves; a busy leader hands the horde over", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 6)
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 200 } }) })
        local horde = formHorde(env, 6)

        local follower = horde.followers[1]
        follower.target = {}
        H.tick(env, 10)
        assert_nil(hordeOf(env, follower), "follower with a target left the horde")
        assert_eq(#hordes(env), 1, "the horde goes on")

        local leader = hordes(env)[1].leader
        leader.target = {}
        H.tick(env, 10)
        local list = hordes(env)
        assert_eq(#list, 1, "still one horde")
        assert_true(list[1].leader ~= leader, "a follower took over")
        assert_eq(#list[1].followers, 3, "the rest stayed together")
        assert_nil(hordeOf(env, leader), "the old leader is out")
    end)

    it("Project A-Life NPCs are never grouped or pathed, even when stamped late", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 6)
        local npcs = {
            world:addZombie(1001, 1000, { modData = { ProjectALifeOwned = true } }),
            world:addZombie(1000, 1001, { modData = { ProjectALifeActor = true } }),
            world:addZombie(999, 1000, { vars = { ALifeUID = "npc-1" } }),
            world:addZombie(1000, 999, { vars = { ALifeActor = "true" } }),
        }
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 200 } }) })

        formHorde(env, 6)
        for i, npc in ipairs(npcs) do
            assert_eq(#npc.paths, 0, "NPC " .. i .. " never pathed")
            assert_nil(hordeOf(env, npc), "NPC " .. i .. " not in a horde")
        end

        local victim = pack[2]
        stamp(victim)
        local pathsAtStamp = #victim.paths
        H.tick(env, 600)
        assert_eq(#victim.paths, pathsAtStamp, "no path after the stamp")
        assert_nil(hordeOf(env, victim), "stamped zombie dropped")
        assert_false(env.zwzIsManaged(victim), "and released")
    end)

    it("hordes form again after a restart", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 6)
        local env = H.boot(world, { sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 200 } }) })
        formHorde(env, 6)

        local restarted = world:cloneForRestart()
        local env2 = H.boot(restarted, { sandbox = H.serverSandbox({ ZondreHordes = { RecruitIntervalMs = 200 } }) })
        formHorde(env2, 6)
        for i, z in ipairs(restarted.zombies) do
            assert_gt(#z.paths, 0, "zombie " .. i .. " pathed after restart")
        end
    end)
end)
