local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

local function hordeOf(env, zombie)
    for _, horde in ipairs(env.wzGetHordes()) do
        if horde.leader == zombie then return horde end
        for _, f in ipairs(horde.followers) do
            if f == zombie then return horde end
        end
    end
    return nil
end

local function largestHorde(env)
    local best = nil
    for _, horde in ipairs(env.wzGetHordes()) do
        if best == nil or #horde.followers > #best.followers then best = horde end
    end
    return best
end

local function ring(world, cx, cy, count, radius, opts)
    local list = {}
    for i = 1, count do
        local angle = (i / count) * math.pi * 2
        table.insert(list, world:addZombie(cx + math.cos(angle) * radius, cy + math.sin(angle) * radius, opts))
    end
    return list
end

describe("gradual horde growth", function()
    it("sandbox defaults match the Lua defaults", function()
        local env = H.boot(H.newWorld())
        local fileDefaults = H.PZ.readSandboxDefaults(H.MOD .. "/sandbox-options.txt").ZondreHordes
        for key, value in pairs(env.ZWZConfig.defaults) do
            assert_eq(fileDefaults[key], value, "default of ZondreHordes." .. key)
        end
        for key in pairs(fileDefaults) do
            assert_true(env.ZWZConfig.defaults[key] ~= nil, "Lua default for ZondreHordes." .. key)
        end
    end)

    it("a horde starts as a seed and recruits one loner per interval", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 3)
        ring(world, 1000, 1000, 5, 8)
        local env = H.boot(world, { sandbox = H.sandbox({ ZondreHordes = { RecruitIntervalMs = 1000 } }) })

        local sizes, growthAt = {}, {}
        local last = 0
        for _ = 1, 1500 do
            H.tick(env, 1)
            local horde = largestHorde(env)
            local size = horde and (#horde.followers + 1) or 0
            if size ~= last then
                table.insert(sizes, size)
                table.insert(growthAt, world.realMs)
                last = size
            end
        end

        assert_eq(H.hordeStats(env), 1, "a single horde")
        assert_eq(last, 8, "all eight zombies joined in the end")
        assert_true(sizes[1] <= 4 + 1, "first observed size is the seed (+ an immediate recruit): " .. sizes[1])
        for i = 2, #sizes do
            assert_eq(sizes[i] - sizes[i - 1], 1, "grows one zombie at a time")
            if i > 2 then
                assert_true(growthAt[i] - growthAt[i - 1] >= 1000 - 1, "recruits spaced by RecruitIntervalMs")
            end
        end
    end)

    it("without growth the same pack is grouped at once (upstream)", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 8)
        local env = H.boot(world, { sandbox = H.sandbox({ ZondreHordes = { Growth = false, Cohesion = false } }) })

        local firstSize = nil
        for _ = 1, 400 do
            H.tick(env, 1)
            local horde = largestHorde(env)
            if horde and firstSize == nil then firstSize = #horde.followers + 1 end
        end
        assert_eq(firstSize, 8, "upstream groups the whole pack in one pass")
    end)

    it("Max Horde Size caps recruiting and merging", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 12)
        local env = H.boot(world, { sandbox = H.sandbox({
            WanderingZombies = { Merge = true, MergeCooldown = 0 },
            ZondreHordes = { MaxHordeSize = 6, RecruitIntervalMs = 200 },
        }) })

        for _ = 1, 3000 do
            H.tick(env, 1)
            for _, horde in ipairs(env.wzGetHordes()) do
                assert_true(#horde.followers + 1 <= 6, "horde size " .. (#horde.followers + 1) .. " <= 6")
            end
        end
        assert_true(H.hordeStats(env) >= 2, "the pack splits into capped hordes")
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
        local env = H.boot(world, { sandbox = H.sandbox({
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
    end)
end)
