-- Pure logic: territory geometry, traits, the recruitment formula, protocol.
local H = dofile("mods/zondre-settlement/tests/harness.lua")
local PZ = H.PZ

local function pure()
    local env = PZ.newEnv(PZ.newWorld(), { mode = "sp", searchDirs = { H.LUA .. "shared" },
        sandbox = H.sandbox() })
    local lines = H.translation("RU")
    env.getText = function(key) return lines[key] or key end
    env.require("ZondreSettlement/ZS_Core")
    env.require("ZondreSettlement/ZS_Config")
    env.require("ZondreSettlement/ZS_Territory")
    env.require("ZondreSettlement/ZS_Traits")
    env.require("ZondreSettlement/ZS_Recruit")
    env.require("ZondreSettlement/ZS_Protocol")
    env.require("ZondreSettlement/ZS_Lines")
    env.require("ZondreSettlement/ZS_Loot")
    return env.ZondreSettlement
end

local function inputs(overrides)
    local base = {
        stance = "neutral", regard = 0, hpFrac = 1, hungry = false, alone = false, groupless = false,
        groupMatesNear = 0, isLeader = false, night = false, badWeather = false, zombiesNear = 0,
        traits = { morality = 65, greed = 40, courage = 50, sociability = 50, diligence = 50, volatility = 40, honesty = 60 },
        temperament = "seasoned", settlement = { beds = 1, storage = true, members = 1, wealth = 3, awakeGuards = 0 },
        asksRecent = 0, conditionMet = false, noise = 0, difficulty = 2, badActorLevel = 1, roll = 0.99,
    }
    for k, v in pairs(overrides or {}) do base[k] = v end
    return base
end

describe("territory geometry", function()
    it("normalizes, measures and tests containment", function()
        local ZS = pure()
        local T = ZS.Territory
        local r = T.normalize({ x1 = 10, y1 = 20, x2 = 5, y2 = 15 })
        assert_eq(r.x1, 5) assert_eq(r.x2, 10) assert_eq(r.y1, 15)
        assert_eq(T.area(r), 36)
        assert_true(T.contains({ r }, 5.5, 15.2, 0))
        assert_true(T.contains({ r }, 10.9, 20.9, 0))
        assert_false(T.contains({ r }, 11.1, 20, 0))
        assert_true(T.contains({ r }, 12, 20, 2))
    end)
    it("builds a building claim with a yard and a perimeter route", function()
        local T = pure().Territory
        local r = T.buildingRect(100, 200, 10, 8, 6)
        assert_eq(r.x1, 94) assert_eq(r.x2, 115) assert_eq(r.y1, 194) assert_eq(r.y2, 213)
        local route = T.perimeterRoute({ r }, 1, 0)
        assert_eq(#route, 4)
        assert_eq(route[1].x, 95.5)
        assert_eq(T.distance({ r }, 100, 200), 0)
        assert_gt(T.distance({ r }, 130, 200), 13)
    end)
    it("grabs edges and corners for dragging with the mouse", function()
        local T = pure().Territory
        local r = { x1 = 10, y1 = 10, x2 = 20, y2 = 30 }
        local corner = T.handleAt(r, 21, 9, 1)
        assert_true(corner.x2 and corner.y1 and not corner.x1 and not corner.y2, "a corner grabs two edges")
        local edge = T.handleAt(r, 10, 20, 1)
        assert_true(edge.x1 and not edge.y1 and not edge.y2, "an edge grabs one")
        assert_nil(T.handleAt(r, 15, 20, 1), "the middle grabs nothing")
        assert_nil(T.handleAt(r, 25, 20, 1), "nor does a tile away from it")
        local moved = T.dragEdges(r, corner, 26, 4)
        assert_true(moved.x1 == 10 and moved.y1 == 4 and moved.x2 == 26 and moved.y2 == 30)
        local flipped = T.dragEdges(r, edge, 25, 0)
        assert_true(flipped.x1 == 20 and flipped.x2 == 25, "dragged past the other edge it turns over")
        local index, edges = T.handleIn({ { x1 = 0, y1 = 0, x2 = 40, y2 = 40 }, r }, 20, 20, 1)
        assert_eq(index, 2, "the smaller area wins")
        assert_true(edges.x2)
    end)
    it("says why a rectangle cannot be claimed, the same way for the server and the preview", function()
        local T = pure().Territory
        local own = { { x1 = 0, y1 = 0, x2 = 9, y2 = 9 } }
        local opts = { maxArea = 300, maxRects = 2 }
        local problem, vars = T.claimProblem(own, { x1 = 10, y1 = 0, x2 = 19, y2 = 9 }, opts)
        assert_nil(problem)
        assert_true(vars.w == 10 and vars.h == 10 and vars.area == 200 and vars.max == 300)
        assert_eq(T.claimProblem(own, { x1 = 2, y1 = 2, x2 = 5, y2 = 5 }, opts), "already_claimed")
        assert_eq(T.claimProblem(own, { x1 = 10, y1 = 0, x2 = 30, y2 = 9 }, opts), "too_large")
        assert_eq(T.claimProblem({ own[1], { x1 = 50, y1 = 0, x2 = 51, y2 = 1 } }, { x1 = 20, y1 = 0, x2 = 21, y2 = 1 },
            opts), "too_many_areas")
        assert_eq(T.claimProblem(own, { x1 = 10, y1 = 0, x2 = 12, y2 = 2 },
            { maxArea = 300, others = { { { x1 = 13, y1 = 0, x2 = 20, y2 = 5 } } } }), "overlap_settlement")
        assert_eq(T.claimProblem(own, { x1 = 100, y1 = 0, x2 = 102, y2 = 2 },
            { maxArea = 300, from = { x = 5, y = 5 }, reach = 40 }), "too_far")
        -- replacing an area: its old shape does not count, the count does not grow
        problem, vars = T.claimProblem(own, { x1 = 0, y1 = 0, x2 = 14, y2 = 9 }, { replace = 1, maxArea = 150, maxRects = 1 })
        assert_nil(problem)
        assert_eq(vars.area, 150)
        assert_eq(T.claimProblem(own, { x1 = 0, y1 = 0, x2 = 15, y2 = 9 }, { replace = 1, maxArea = 150 }), "too_large")
        -- farm plots: inside, and not too large
        assert_nil(T.farmProblem(own, { x1 = 1, y1 = 1, x2 = 4, y2 = 4 }))
        assert_eq(T.farmProblem(own, { x1 = 5, y1 = 5, x2 = 12, y2 = 8 }), "outside")
        assert_eq(T.farmProblem({ { x1 = 0, y1 = 0, x2 = 99, y2 = 99 } }, { x1 = 0, y1 = 0, x2 = 20, y2 = 20 }), "farm_too_large")
    end)
end)

describe("traits", function()
    it("are deterministic per identity", function()
        local Traits = pure().Traits
        local a = Traits.roll("seed-1", "civilian", "fresh")
        local b = Traits.roll("seed-1", "civilian", "fresh")
        for _, name in ipairs(Traits.names) do assert_eq(a[name], b[name], name) end
    end)
    it("follow the register: raiders are on average far less moral than rescuers", function()
        local Traits = pure().Traits
        local raider, rescue = 0, 0
        for i = 1, 200 do
            raider = raider + Traits.roll("r" .. i, "raider", "veteran").morality
            rescue = rescue + Traits.roll("r" .. i, "rescue", "seasoned").morality
        end
        assert_gt(rescue / 200 - raider / 200, 40)
    end)
end)

describe("recruitment decision", function()
    it("a friendly NPC accepts", function()
        local d = pure().Recruit.decide(inputs({ stance = "friendly" }))
        assert_eq(d.outcome, "accept")
        assert_eq(d.motive, "genuine")
    end)
    it("a neutral NPC in need accepts, mostly for shelter", function()
        local d = pure().Recruit.decide(inputs({ hpFrac = 0.3, alone = true, groupless = true, hungry = true,
            night = true, zombiesNear = 6 }))
        assert_eq(d.outcome, "accept")
        assert_eq(d.motive, "shelter")
    end)
    it("a neutral NPC without need hesitates and asks for something", function()
        local d = pure().Recruit.decide(inputs({ noise = 5 }))
        assert_eq(d.outcome, "conditional")
        assert_eq(d.condition, "trust")
    end)
    it("a hungry hesitant NPC asks for food", function()
        local d = pure().Recruit.decide(inputs({ stance = "friendly", regard = 0, hungry = true,
            settlement = { members = 9 }, noise = -8, temperament = "veteran" }))
        assert_eq(d.outcome, "conditional")
        assert_eq(d.condition, "gift_food")
    end)
    it("a group leader refuses, a group member with mates refuses", function()
        local R = pure().Recruit
        local leader = R.decide(inputs({ stance = "friendly", isLeader = true, groupMatesNear = 3 }))
        assert_eq(leader.outcome, "refuse") assert_eq(leader.reason, "leader")
        local mate = R.decide(inputs({ stance = "neutral", groupMatesNear = 2 }))
        assert_eq(mate.outcome, "refuse") assert_eq(mate.reason, "group")
    end)
    it("hostile always refuses", function()
        local d = pure().Recruit.decide(inputs({ stance = "hostile", regard = 30 }))
        assert_eq(d.outcome, "refuse") assert_eq(d.reason, "hostile")
    end)
    it("asking again and again backfires", function()
        local d = pure().Recruit.decide(inputs({ asksRecent = 3 }))
        assert_eq(d.outcome, "refuse") assert_eq(d.reason, "pestered")
    end)
    it("difficulty shifts the threshold", function()
        local R = pure().Recruit
        -- 40 base + 8 home + 5 noise = 53: hesitant on normal, yes on easy (threshold 50)
        local i = inputs({ noise = 5, regard = 0 })
        assert_eq(R.decide(i).outcome, "conditional")
        i.difficulty = 1
        assert_eq(R.decide(i).outcome, "accept")
    end)
    it("a bad person with a juicy target accepts with a hidden motive", function()
        local R = pure().Recruit
        local d = R.decide(inputs({ stance = "careful", traits = { morality = 10, greed = 80, volatility = 70,
            sociability = 40 }, settlement = { members = 4, wealth = 15, awakeGuards = 0 } }))
        assert_eq(d.outcome, "accept")
        assert_eq(d.motive, "infiltrator")
        local thief = R.decide(inputs({ traits = { morality = 25, greed = 70, volatility = 30, sociability = 50 },
            settlement = { members = 3, wealth = 10 } }))
        assert_eq(thief.motive, "thief")
    end)
    it("bad actors off: nobody hides a motive", function()
        local d = pure().Recruit.decide(inputs({ badActorLevel = 0, stance = "friendly",
            traits = { morality = 5, greed = 90, volatility = 90, sociability = 50 } }))
        assert_eq(d.outcome, "accept")
        assert_eq(d.motive, "genuine")
    end)
    it("a kept promise unlocks the yes", function()
        local R = pure().Recruit
        local i = inputs({ noise = 0 })
        assert_eq(R.decide(i).outcome, "conditional")
        i.conditionMet = true
        assert_eq(R.decide(i).outcome, "accept")
    end)
end)

describe("protocol", function()
    it("rejects junk and clamps payloads", function()
        local P = pure().Protocol
        assert_nil(P.point({ x = "a", y = 1 }))
        assert_nil(P.point({ x = 1e9, y = 1 }))
        local p = P.point({ x = 10.5, y = 20, z = 99 })
        assert_eq(p.z, 0)
        local role, params = P.role({ role = "scavenger", params = { supply = "food", junk = true } })
        assert_eq(role, "scavenger") assert_eq(params.supply, "food") assert_nil(params.junk)
        assert_nil(P.role({ role = "king" }))
        assert_nil(P.uid({ uid = string.rep("x", 100) }))
        assert_nil(P.name({ name = "bad\nname" }))
    end)
end)

describe("lines", function()
    it("render in both languages and fall back to English", function()
        local L = pure().Lines
        assert_true(string.find(L.pick("RU", "j_joined", { name = "Боб" }, 0), "Боб", 1, true) ~= nil)
        assert_true(string.find(L.pick("EN", "j_joined", { name = "Bob" }, 0), "Bob", 1, true) ~= nil)
        assert_true(L.pick("DE", "recruit_accept", nil, 1) ~= nil)
        assert_eq(L.category("RU", "food"), "еда")
        for _, key in ipairs({ "recruit_accept", "recruit_refuse_group", "mood_evasive", "j_theft" }) do
            assert_eq(#L.EN[key] > 0, true, key)
            assert_eq(#L.RU[key] > 0, true, key)
        end
    end)
end)

describe("loot", function()
    it("rolls items of the asked category", function()
        local Loot = pure().Loot
        local items = Loot.roll("medical", 5)
        assert_eq(#items, 5)
        local medical = {}
        for _, row in ipairs(Loot.tables.medical) do medical[row[1]] = true end
        for _, item in ipairs(items) do assert_true(medical[item], item) end
        assert_eq(#Loot.roll("any", 3), 3)
    end)
end)
