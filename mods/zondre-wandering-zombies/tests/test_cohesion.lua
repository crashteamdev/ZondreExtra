local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

local function angleOf(path)
    return math.deg(math.atan2(path.y - path.fromY, path.x - path.fromX))
end

local function angleDiff(a, b)
    local d = math.abs(a - b) % 360
    return math.min(d, 360 - d)
end

local function formHorde(env, size)
    for _ = 1, 3000 do
        H.tick(env, 1)
        local hordes = env.wzGetHordes()
        if #hordes == 1 and #hordes[1].followers + 1 == size then return hordes[1] end
    end
    error("horde of " .. size .. " never formed")
end

local function isLeader(env, zombie)
    for _, horde in ipairs(env.wzGetHordes()) do
        if horde.leader == zombie then return horde end
    end
    return nil
end

-- Keeps the given followers lagging `offset` tiles east of the leader, idle.
local function lag(stragglers, leader, offset)
    for _, z in ipairs(stragglers) do
        z.x, z.y = leader.x + offset, leader.y
        z.path = nil
    end
end

describe("horde cohesion", function()
    it("a wandering horde keeps its heading within Heading Jitter", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 5)
        local env = H.boot(world, { sandbox = H.sandbox({ ZondreHordes = { HeadingJitter = 20 } }) })
        local leader = formHorde(env, 5).leader
        local before = #leader.paths

        H.tick(env, 4000)

        assert_true(isLeader(env, leader) ~= nil, "same leader throughout")
        local moves = {}
        for i = before + 1, #leader.paths do table.insert(moves, leader.paths[i]) end
        assert_true(#moves >= 3, "leader moved several times (" .. #moves .. ")")
        for i = 2, #moves do
            -- +6 degrees: targets are floored to whole tiles by wzDoPath
            local diff = angleDiff(angleOf(moves[i]), angleOf(moves[i - 1]))
            assert_true(diff <= 20 + 6, "turn " .. i .. " is " .. string.format("%.1f", diff) .. " degrees")
        end
    end)

    it("a leader waits for stragglers, which get catch-up paths, then moves on", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 5)
        local env = H.boot(world, { sandbox = H.sandbox({ ZondreHordes = {
            StragglerWaitMs = 4000, CatchUpIntervalMs = 500,
        } }) })
        local horde = formHorde(env, 5)
        local leader = horde.leader
        local stragglers = { horde.followers[1], horde.followers[2] }

        -- let the leader finish its current move
        for _ = 1, 2000 do
            if rawget(leader, "path") == nil then break end
            H.tick(env, 1)
        end

        local leaderPaths = #leader.paths
        local stragglerPaths = #stragglers[1].paths
        local startMs = world.realMs
        while world.realMs - startMs < 3000 do
            lag(stragglers, leader, 12)
            H.tick(env, 1)
        end
        assert_eq(#leader.paths, leaderPaths, "leader waits while 2/4 followers lag behind")
        assert_gt(#stragglers[1].paths, stragglerPaths, "straggler got a catch-up path")

        while world.realMs - startMs < 6000 do
            lag(stragglers, leader, 12)
            H.tick(env, 1)
        end
        assert_gt(#leader.paths, leaderPaths, "leader moves on after Straggler Wait")
        assert_eq(#env.wzGetHordes()[1].followers, 4, "stragglers within Rally Travel Distance stay in the horde")
    end)

    it("a follower beyond Rally Travel Distance still drops out (upstream)", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 5)
        local env = H.boot(world)
        local horde = formHorde(env, 5)
        local runaway = horde.followers[1]

        lag({ runaway }, horde.leader, 30)
        runaway.frozen = true
        H.tick(env, 200)

        for _, h in ipairs(env.wzGetHordes()) do
            for _, f in ipairs(h.followers) do
                assert_true(f ~= runaway, "runaway is no longer a follower")
            end
        end
    end)
end)
