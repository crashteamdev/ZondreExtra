local H = dofile("mods/zondre-wandering-zombies/tests/wz_harness.lua")

-- Every way Project A-Life marks one of its NPC shells on a client
-- (ALifeAnimationClient.lua / ALifeAIFence.markOwned).
local MARKERS = {
    { name = "modData.ProjectALifeOwned", opts = { modData = { ProjectALifeOwned = true } } },
    { name = "modData.ProjectALifeActor", opts = { modData = { ProjectALifeActor = true } } },
    { name = "variable ALifeUID", opts = { vars = { ALifeUID = "npc-42" } } },
    { name = "variable ALifeActor", opts = { vars = { ALifeActor = "true" } } },
}

local function stamp(zombie)
    zombie.modData.ProjectALifeOwned = true
    zombie.modData.ProjectALifeActor = true
    zombie.modData.ProjectALifeUID = "npc-late"
    zombie.vars.ALifeActor = "true"
    zombie.vars.ALifeUID = "npc-late"
end

local function snapshotModData(z)
    local copy = {}
    for k, v in pairs(z.modData) do copy[k] = v end
    return copy
end

describe("Project A-Life NPCs", function()
    for _, marker in ipairs(MARKERS) do
        it("are never pathed or grouped (" .. marker.name .. ")", function()
            local world = H.newWorld()
            local zombies = H.addPack(world, 1000, 1000, 4)
            local npc = world:addZombie(1001, 1000, H.PZ.deepCopy(marker.opts))
            local before = snapshotModData(npc)
            local env = H.boot(world)

            H.tick(env, 600)

            assert_eq(#npc.paths, 0, "NPC never received a WZ path")
            for k, v in pairs(npc.modData) do
                assert_eq(v, before[k], "NPC modData key " .. tostring(k) .. " untouched")
            end
            assert_eq(H.hordeStats(env), 1, "plain zombies still form their horde")
            for _, z in ipairs(zombies) do assert_gt(#z.paths, 0, "plain zombie pathed") end
        end)
    end

    it("stamped after joining a horde are dropped and never pathed again", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 6)
        local env = H.boot(world)

        H.tick(env, 1200)
        assert_eq(H.hordeStats(env), 1, "horde formed")
        assert_eq(#env.wzGetHordes()[1].followers, 5, "whole pack gathered")

        -- A-Life takes over two members, one of which may be the leader.
        local victims = { pack[1], pack[2] }
        local pathsAtStamp = {}
        for i, z in ipairs(victims) do
            stamp(z)
            pathsAtStamp[i] = #z.paths
        end

        H.tick(env, 600)

        for i, z in ipairs(victims) do
            assert_eq(#z.paths, pathsAtStamp[i], "no path after the A-Life stamp (victim " .. i .. ")")
        end
        assert_eq(H.hordeStats(env), 1, "remaining zombies keep a horde")
        for _, horde in ipairs(env.wzGetHordes()) do
            local members = { horde.leader }
            for _, f in ipairs(horde.followers) do table.insert(members, f) end
            for _, m in ipairs(members) do
                assert_true(m ~= victims[1] and m ~= victims[2], "NPC is not a horde member")
            end
        end
        assert_eq(env.wzGetNumTracked(), #pack - 2, "NPCs dropped from the tracked list")
        local moved = 0
        for i = 3, #pack do
            if #pack[i].paths > 0 then moved = moved + 1 end
        end
        assert_eq(moved, #pack - 2, "remaining members still pathed")
    end)

    it("work together with A-Life's own Wandering Zombies adapter", function()
        local world = H.newWorld()
        local pack = H.addPack(world, 1000, 1000, 4)
        local npc = world:addZombie(1001, 1001, { modData = { ProjectALifeOwned = true } })
        local env = H.boot(world, { extraFiles = { H.FIXTURES .. "/ALifeWanderingZombiesAdapter.lua" } })

        assert_true(env.ProjectALife.WanderingZombiesAdapter.installed, "adapter installed over the fork")
        H.tick(env, 600)

        assert_eq(#npc.paths, 0, "NPC untouched")
        assert_eq(H.hordeStats(env), 1, "horde formed")
        for _, z in ipairs(pack) do assert_gt(#z.paths, 0, "plain zombie pathed") end
    end)
end)
