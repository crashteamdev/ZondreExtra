local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

-- With the fork's growth/cohesion switched off the mod must behave like upstream.
local UPSTREAM = { ZondreHordes = { Growth = false, Cohesion = false } }

describe("upstream behaviour is preserved", function()
    it("idle zombies outside form a horde and get horde paths", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 6)
        local env = H.boot(world, { sandbox = H.sandbox(UPSTREAM) })

        H.tick(env, 400)

        local leaders = H.hordeStats(env)
        assert_eq(leaders, 1, "one horde formed from one pack")
        for i, z in ipairs(pack) do
            assert_gt(#z.paths, 0, "zombie " .. i .. " got a path")
        end
    end)

    it("zombies far apart stay loners", function()
        local world = H.newWorld()
        world:addZombie(1000, 1000)
        world:addZombie(1100, 1100)
        local env = H.boot(world, { sandbox = H.sandbox(UPSTREAM) })

        H.tick(env, 400)

        local leaders, waiting = H.hordeStats(env)
        assert_eq(leaders, 0, "no horde")
        assert_eq(waiting, 2, "both wait for partners")
    end)

    it("zombies with a target are left to vanilla AI", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 4, { target = {} })
        local env = H.boot(world, { sandbox = H.sandbox(UPSTREAM) })

        H.tick(env, 400)

        for _, z in ipairs(pack) do assert_eq(#z.paths, 0, "no WZ path for a targeting zombie") end
    end)

    it("remote zombies are not driven on an MP client", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 4, { remote = true })
        local server = H.boot(world, { mode = "server", sandbox = H.sandbox(UPSTREAM) })
        local client = H.boot(world, { mode = "client", sandbox = H.sandbox(UPSTREAM) })

        H.tickAll({ server, client }, 400)

        for _, z in ipairs(pack) do assert_eq(#z.paths, 0, "remote zombie untouched") end
    end)

    it("an MP client drives its own zombies with vars received from the server", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 5)
        local server = H.boot(world, { mode = "server", sandbox = H.sandbox(UPSTREAM) })
        local client = H.boot(world, { mode = "client", sandbox = H.sandbox(UPSTREAM) })

        H.tickAll({ server, client }, 400)

        assert_eq(H.hordeStats(client), 1, "client formed the horde")
        for _, z in ipairs(pack) do assert_gt(#z.paths, 0, "client pathed its zombie") end
    end)
end)
