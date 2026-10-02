local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

describe("recovery", function()
    it("zombies whose modData survived a restart are registered again", function()
        local world = H.newWorld()
        H.addPack(world, 1000, 1000, 6)
        local env = H.boot(world)
        H.tick(env, 1200)
        assert_eq(H.hordeStats(env), 1, "horde before restart")

        -- Server restart: new Lua VM, new zombie objects, persisted modData.
        local restarted = world:cloneForRestart()
        local env2 = H.boot(restarted)
        H.tick(env2, 1200)

        assert_eq(H.hordeStats(env2), 1, "horde formed again after restart")
        assert_eq(#env2.wzGetHordes()[1].followers, 5, "whole pack regrouped")
        for i, z in ipairs(restarted.zombies) do
            assert_gt(#z.paths, 0, "zombie " .. i .. " pathed after restart")
        end
    end)

    it("a zombie that changes owner on an MP client is dropped and picked up again", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 4)
        local server = H.boot(world, { mode = "server" })
        local client = H.boot(world, { mode = "client" })
        local both = { server, client }
        H.tickAll(both, 300)
        assert_eq(client.wzGetNumTracked(), 4, "all four driven by the client")

        local z = pack[1]
        z.remote = true -- ownership moved to another client
        H.tickAll(both, 200)
        assert_eq(client.wzGetNumTracked(), 3, "remote zombie dropped")
        local pathsWhileRemote = #z.paths
        H.tickAll(both, 200)
        assert_eq(#z.paths, pathsWhileRemote, "remote zombie not pathed")

        z.remote = false -- ownership came back
        H.tickAll(both, 600)
        assert_eq(client.wzGetNumTracked(), 4, "zombie registered again")
        assert_gt(#z.paths, pathsWhileRemote, "zombie driven again once local")
    end)
end)
