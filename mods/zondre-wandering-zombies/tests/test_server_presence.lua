local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")
local function bootServer(world)
    local server = H.boot(world, {mode="server", sandbox=H.serverSandbox()})
    server.fire("EveryOneMinute") -- initialise the upstream sandbox before the first scan
    return server
end

describe("dedicated-server zombie presence", function()
    it("tracks network mirrors with a current square but no legacy square, without per-zombie list lookups", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 6)
        for _, z in ipairs(pack) do z.isExistInTheWorld = function() return false end end
        local calls = 0
        local original = world.cell.getZombieList
        world.cell.getZombieList = function(self) calls = calls + 1; return original(self) end
        local server = bootServer(world)
        H.tick(server, 1)
        assert_eq(calls, 1, "one zombie-list read for the entire scan step")
        for _, z in ipairs(pack) do assert_true(server.zwzBrainEntry(z) ~= nil) end
        H.tick(server, 600)
        assert_gt(#server.zwzBrainHordes(), 0)
        assert_gt(server.ZWZBrain.stats.orders, 0)
    end)

    it("still excludes A-Life shells even when the server mirror is listed", function()
        local world = H.newWorld()
        local npc = world:addZombie(1000, 1000, {modData={ProjectALifeOwned=true}})
        npc.isExistInTheWorld = function() return false end
        local server = bootServer(world)
        H.tick(server, 1)
        assert_nil(server.zwzBrainEntry(npc))
        assert_eq(server.ZWZBrain.stats.rejected.foreign, 1)
    end)

    it("rejects listed mirrors whose current square is unloaded", function()
        local world = H.newWorld()
        local z = world:addZombie(1000, 1000)
        z.getCurrentSquare = function() return nil end
        local server = bootServer(world)
        H.tick(server, 1)
        assert_nil(server.zwzBrainEntry(z))
        assert_eq(server.ZWZBrain.stats.rejected.unloaded, 1)
    end)

    it("preserves client and singleplayer legacy world-presence checks", function()
        for _, mode in ipairs({"client", "sp"}) do
            local world = H.newWorld()
            local z = world:addZombie(1000, 1000)
            z.isExistInTheWorld = function() return false end
            local env = H.boot(world, {mode=mode})
            assert_false(env.wzIsValidZombie(z, true))
        end
    end)

    it("does not count busy ordinary zombies as rejected", function()
        local world = H.newWorld()
        local z = world:addZombie(1000, 1000, {target={}})
        z.isExistInTheWorld = function() return false end
        local server = bootServer(world)
        H.tick(server, 1)
        assert_eq(server.ZWZBrain.stats.scanned, 1)
        assert_true(server.zwzBrainEntry(z) ~= nil)
        assert_eq(server.ZWZBrain.stats.rejected.unloaded, 0)
    end)
    it("drops a previously tracked mirror immediately when its current square disappears", function()
        local world = H.newWorld()
        local z = world:addZombie(1000, 1000)
        z.isExistInTheWorld = function() return false end
        local server = bootServer(world)
        H.tick(server, 1)
        assert_true(server.zwzBrainEntry(z) ~= nil)
        z.getCurrentSquare = function() return nil end
        H.tick(server, 1)
        assert_nil(server.zwzBrainEntry(z))
        assert_eq(server.ZWZBrain.stats.rejected.unloaded, 1)
    end)
    it("counts an external wrapper refusal even when it returns no diagnostic reason", function()
        local world = H.newWorld()
        world:addZombie(1000, 1000)
        local server = bootServer(world)
        server.wzIsValidZombie = function() return false end
        H.tick(server, 1)
        assert_eq(server.ZWZBrain.stats.rejected.external, 1)
        assert_eq(server.ZWZBrain.stats.scanned, 0)
    end)
end)
