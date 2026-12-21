local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement hooks", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

describe("ZondreSettlement hooks", function()
    it("installs every A-Life hook on the server", function()
        local t = H.boot({ mode = "server", client = false })
        local status = t.ZS.Hooks.status
        for _, key in ipairs({ "alife", "modules.allows", "relations.playerStance", "relations.hostileToPlayer",
            "relations.status", "doors.keepsOut", "loot.keptOut", "bases.heat", "bases.mirror",
            "targets.protection", "talk.choices", "talk.dialogue", "reputation.damaged", "reputation.killed",
            "talk.respond", "talk.onHelped", "persistence.forSave", "population.nearEnough" }) do
            assert_eq(status[key], "ok", key)
        end
        assert_true(t.ZS.Hooks.allOk())
    end)

    it("installs the shared hooks on a client and skips the server-only ones", function()
        local t = H.boot({ mode = "client", client = false })
        local status = t.ZS.Hooks.status
        assert_eq(status["relations.status"], "ok")
        assert_eq(status["doors.keepsOut"], "ok")
        assert_nil(status["persistence.forSave"])
        assert_nil(status["talk.respond"])
    end)

    it("rechecks outsider hostility when the settlement changes owners", function()
        local t = H.boot({ mode = "server", client = false })
        local state, hooks = t.ZS.State, t.ZS.Hooks
        t.player("alice", 100, 100)
        local bob = t.player("bob", 101, 100)
        local outsider = { uid = "stranger", memory = {} }
        local function stance(_, player)
            return player == bob and "hostile" or "neutral"
        end
        state.setTerritory("home", { sid = "home", owners = { alice = true } })
        assert_false(hooks.outsiderHostileTo(outsider, "home", stance))
        state.setTerritory("home", { sid = "home", owners = { bob = true } })
        assert_true(hooks.outsiderHostileTo(outsider, "home", stance))
    end)

    it("is idempotent: a second install does not wrap twice", function()
        local t = H.boot({ mode = "server", client = false })
        local before = t.A.Relations.status
        t.ZS.Hooks.install()
        t.env.fire("OnServerStarted")
        assert_eq(t.A.Relations.status, before)
    end)

    it("registers the settler module and inserts its topics before the A-Life answers", function()
        local t = H.boot({ mode = "server", client = false })
        assert_true(t.A.ModuleRegistry.get("zsSettler") ~= nil)
        local choices = t.A.TalkIntents.choices
        assert_eq(choices[1].id, "NPC_OPEN")
        local positions, firstAnswer = {}, nil
        for index, choice in ipairs(choices) do
            positions[choice.id] = index
            if choice.answer and firstAnswer == nil then firstAnswer = index end
        end
        assert_true(firstAnswer ~= nil)
        for _, choice in ipairs(t.ZS.Hooks.choices) do
            assert_true(positions[choice.id] > 1 and positions[choice.id] < firstAnswer)
        end
        assert_true(positions.YES >= firstAnswer and positions.NO > positions.YES)
    end)

    it("classifies English free text as a recruitment request", function()
        local t = H.boot({ mode = "server", client = false })
        t.A.DialogueData.load()
        local intent = t.A.TalkIntents.classify("hey, want to join our settlement?", false, t.A.DialogueData)
        assert_eq(intent, "ZS_RECRUIT")
        -- A-Life's own intents keep working
        local other = t.A.TalkIntents.classify("can i join your group", false, t.A.DialogueData)
        assert_true(other ~= "ZS_RECRUIT")
    end)
end)
