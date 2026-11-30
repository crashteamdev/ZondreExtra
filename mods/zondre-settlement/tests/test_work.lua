-- Deeper mechanics: skills, the new roles (medic, cook, builder, radio, night
-- watch), fatigue, what the base is built of, the farmer's harvest, real hunger
-- when asked to join, help in a fight, whole groups.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement work", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

local function always(value) return function() return value end end

-- alice's settlement around 100..109 x 100..107 with one storage box
local function base(opts)
    opts = opts or {}
    local t = H.boot({ mode = "server", client = false, sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "post", { x = 96, y = 96, z = 0 }, 0)
    local s = t.ZS.Ledger.settlementOf(alice)
    s.economy = s.economy or {}
    local box = H.container(opts.items or {})
    t.box = box
    t.ZS.Storage.adapters.containers = function() return { box } end
    t.ZS.Storage.adapters.loaded = function() return true end
    if opts.scan ~= false then
        local found = opts.buildings or {}
        t.ZS.Buildings.adapters.scan = function()
            local copy = {}
            for k, v in pairs(found) do copy[k] = v end
            copy.beds = copy.beds or 4
            return copy
        end
    end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    for _, name in ipairs({ "Bonds", "Infection", "Requests", "Challenge", "Visitors", "Stories", "Raids", "Plots", "Work" }) do
        t.ZS[name].adapters.roll = always(0.99)
    end
    t.ZS.Stories.adapters.town = function() return "Riverside" end
    t.ZS.Stories.adapters.place = function() return { x = 400, y = 104, z = 0 } end
    t.ZS.Stories.adapters.den = function() return nil end
    t.ZS.chance = always(0.5)
    return t, alice, s
end

local function settler(t, alice, spec)
    spec = spec or {}
    local uid, shell = t.npc({ x = spec.x or 106, y = spec.y or 104, name = spec.name or "Bob" })
    t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
    t.ZS.Recruitment.adapters.hungry = always(false)
    local decision = t.ZS.Recruitment.ask(alice, t.record(uid), shell)
    assert_eq(decision.outcome, "accept")
    local member = t.ZS.Ledger.member(uid)
    member.motive = "genuine"
    member.name = spec.name or "Bob"
    member.joinedAtHours = t.ZS.hours() - 30
    for k, v in pairs(spec.skills or {}) do member.skills[k] = v end
    if spec.role ~= nil then t.ZS.Members.setRole(member, spec.role, spec.params or {}, nil) end
    return uid, shell, member
end

local function keys(s)
    local result = {}
    for _, e in ipairs(s.journal or {}) do result[#result + 1] = e.k end
    return result
end

local function has(list, value)
    for _, v in ipairs(list) do if v == value then return true end end
    return false
end

local function finishDirective(t, alice, uid, shell)
    local member = t.ZS.Ledger.member(uid)
    local d = member.directive
    assert_true(d ~= nil, "a directive is pending")
    shell.x, shell.y = d.x, d.y
    t.cmd(alice, "done", { uid = uid, id = d.id })
end

local function toNight(t)
    local hod = t.ZS.hourOfDay()
    t.advanceHours((22 - hod) % 24)
end

describe("skills", function()
    it("come from the past life, grow with the work and say so in the journal", function()
        local t, alice, s = base()
        local Sk = t.ZS.Skills
        local medic = Sk.roll("seed-1", "rescue", "seasoned")
        local clerk = Sk.roll("seed-1", "civilian", "seasoned")
        assert_gt(medic.medic, clerk.medic)
        assert_eq(Sk.roll("seed-1", "rescue", "seasoned").medic, medic.medic, "the same person, the same skills")
        local _, _, bob = settler(t, alice, { skills = { guard = 24 } })
        assert_true(bob.skills ~= nil and bob.skills.guard == 24)
        for _ = 1, 4 do t.ZS.Work.practice(bob, "guard", 1) end
        assert_gt(bob.skills.guard, 25)
        assert_true(has(keys(s), "j_skill_capable"))
        -- better at it, better results; tired, worse
        bob.skills.scav = 80
        bob.needs.rest = 80
        local sharp = Sk.efficiency(bob, "scav")
        bob.needs.rest = 20
        assert_true(Sk.efficiency(bob, "scav") < sharp)
        bob.skills.scav = 10
        bob.needs.rest = 80
        assert_true(Sk.efficiency(bob, "scav") < sharp)
    end)

    it("off: every settler works the same", function()
        local t, alice = base({ sandbox = { Skills = false } })
        local _, _, bob = settler(t, alice, { skills = { scav = 90 } })
        assert_eq(t.ZS.Skills.efficiency(bob, "scav"), 1)
        assert_eq(t.ZS.Skills.practice(bob, "scav", 10), nil)
        assert_eq(bob.skills.scav, 90)
    end)
end)

describe("fatigue and the night watch", function()
    it("the watchman sleeps by day and keeps watch at night", function()
        local t, alice, s = base()
        local uid, _, bob = settler(t, alice, { role = "watch" })
        assert_eq(t.memory(uid).stance, "camp")
        assert_false(t.ZS.Roles.watching(bob))
        toNight(t)
        t.ZS.Members.sync(bob)
        assert_eq(t.memory(uid).stance, "guard")
        assert_true(t.ZS.Roles.watching(bob))
        assert_eq(t.ZS.Loyalty.guards(s), 1)
    end)

    it("work wears them out; the exhausted sleep it off whatever the orders", function()
        local t, alice, s = base()
        local uid, _, bob = settler(t, alice, { role = "guard" })
        assert_eq(t.memory(uid).stance, "guard")
        bob.needs.rest = 14
        t.ZS.Work.fatigueHour(bob, s, false)
        assert_true(bob.exhausted)
        assert_eq(t.memory(uid).stance, "camp")
        assert_true(has(keys(s), "j_exhausted"))
        assert_eq(t.ZS.State.member(uid).tired, "exhausted")
        assert_false(t.ZS.Roles.watching(bob))
        local hit = t.ZS.Economy.morale(bob, {})
        bob.needs.rest = 80
        assert_gt(t.ZS.Economy.morale(bob, {}), hit)
        bob.needs.rest = 58
        t.ZS.Work.fatigueHour(bob, s, false)
        assert_eq(bob.exhausted, nil)
        assert_eq(t.memory(uid).stance, "guard")
    end)

    it("the lookout raises the alarm and the base holds better", function()
        local t, alice, s = base()
        settler(t, alice, { name = "Nina", role = "watch", skills = { guard = 40 } })
        local raid = { stage = "watch", angle = 0, size = 4 }
        assert_false(t.ZS.Work.onRaidLaunch(s, raid), "asleep in the day")
        toNight(t)
        local before = t.ZS.Raids.balance(s, raid)
        assert_true(t.ZS.Work.onRaidLaunch(s, raid))
        assert_eq(raid.alarm, "Nina")
        assert_true(has(keys(s), "j_watch_alarm"))
        assert_gt(t.ZS.Raids.balance(s, raid), before)
        assert_gt(t.ZS.Work.spotBonus(s), 0.15)
    end)
end)

describe("the medic and the cook", function()
    it("the medic treats the hurt with the storage's supplies", function()
        local t, alice, s = base({ items = { H.item("Base.Bandage", { category = "FirstAid" }) } })
        local _, _, doc = settler(t, alice, { name = "Doc", role = "medic", skills = { medic = 40 } })
        local _, _, bob = settler(t, alice, { name = "Bob", x = 107 })
        bob.shellState = { health = 50, maximumHealth = 100 }
        assert_eq(t.ZS.Work.medicHour(s), 1)
        assert_eq(#t.box.items, 0, "the bandage was used")
        assert_eq(bob.shellState.health, 75)
        assert_true(has(keys(s), "j_medic_treated"))
        local remembered = false
        for _, m in ipairs(bob.memories or {}) do if m.k == "treated" then remembered = true end end
        assert_true(remembered)
        assert_gt(doc.skills.medic, 40)
        -- nothing left: bare hands, and a word in the journal
        bob.shellState.health = 50
        t.ZS.Work.medicHour(s)
        assert_true(bob.shellState.health > 58 and bob.shellState.health < 62, "a little better without supplies")
        assert_true(has(keys(s), "j_medic_no_supplies"))
    end)

    it("a check-up may find a hidden bite", function()
        local t, alice, s = base()
        settler(t, alice, { name = "Doc", role = "medic" })
        local _, _, bob = settler(t, alice, { name = "Bob", x = 107 })
        bob.bite = { atHours = t.ZS.hours(), turnAtHours = t.ZS.hours() + 40, signs = 0 }
        t.ZS.Work.adapters.roll = always(0)
        t.ZS.Work.medicHour(s)
        assert_true(bob.bite.known)
        assert_true(has(keys(s), "j_bite_found"))
    end)

    local function meal(withStove)
        local food = {}
        for i = 1, 4 do
            local item = H.item("Base.TinnedBeans", { category = "Food" })
            item.food = 30
            food[i] = item
        end
        local t, alice, s = base({ items = food, buildings = { stoves = withStove and 1 or 0 } })
        t.ZS.Economy.adapters.foodValue = function(item) return rawget(item, "food") or 0 end
        local _, _, cook = settler(t, alice, { name = "Cook", role = "cook", skills = { cook = 40 } })
        local _, _, bob = settler(t, alice, { name = "Bob", x = 107 })
        t.ZS.Economy.mealFor(s, { cook, bob })
        return t, s, bob
    end

    it("a cook at a stove makes the food go further and the meal better", function()
        local t, s, bob = meal(true)
        assert_eq(#t.box.items, 1, "75 units eaten instead of 100")
        local cooked = false
        for _, m in ipairs(bob.memories or {}) do if m.k == "cooked_meal" then cooked = true end end
        assert_true(cooked)
        local t2, s2 = meal(false)
        assert_eq(#t2.box.items, 0)
        assert_true(has(keys(s2), "j_cook_no_stove"))
        local _ = s
    end)
end)

describe("the builder and the radio", function()
    it("boards up the territory's windows with planks from the storage", function()
        local planks = { H.item("Base.Plank"), H.item("Base.Plank"), H.item("Base.Plank") }
        local t, alice, s = base({ items = planks })
        local windows = { { x = 101, y = 100, z = 0, side = "N", object = {}, barricaded = false } }
        t.ZS.Buildings.adapters.windows = function() return windows end
        t.ZS.Work.adapters.board = function(opening, shell, count)
            opening.barricaded, opening.planks = true, count
            return true
        end
        local uid, shell, bob = settler(t, alice, { role = "builder" })
        assert_eq(t.ZS.Work.builderScan(s), 1)
        assert_eq(bob.directive.kind, "build")
        finishDirective(t, alice, uid, shell)
        assert_true(windows[1].barricaded)
        assert_eq(#t.box.items, 1, "two planks used")
        assert_true(has(keys(s), "j_builder_boarded"))
        assert_eq(t.ZS.Work.builderScan(s), 0, "nothing left to board")
    end)

    it("without planks the builder says what is missing", function()
        local t, alice, s = base()
        t.ZS.Buildings.adapters.windows = function() return { { x = 101, y = 100, z = 0, side = "N", object = {} } } end
        settler(t, alice, { role = "builder" })
        assert_eq(t.ZS.Work.builderScan(s), 0)
        assert_true(has(keys(s), "j_builder_no_planks"))
    end)

    it("the radio brings rumors, and raiders' chatter", function()
        local t, alice, s = base({ buildings = { radios = 1 } })
        settler(t, alice, { name = "Sparks", role = "radio" })
        t.ZS.Work.adapters.roll = always(0)
        assert_eq(t.ZS.Work.radioHour(s), "rumor")
        assert_eq(#s.rumors, 1)
        assert_eq(s.rumors[1].from, "Sparks")
        s.raid = { stage = "watch", angle = 90 }
        assert_eq(t.ZS.Work.radioHour(s), "chatter")
        assert_true(s.raid.spotted)
        assert_true(has(keys(s), "j_radio_chatter"))
    end)

    it("no radio, no news", function()
        local t, alice, s = base({ buildings = { radios = 0 } })
        settler(t, alice, { role = "radio" })
        t.ZS.Work.adapters.roll = always(0)
        assert_eq(t.ZS.Work.radioHour(s), nil)
        assert_true(has(keys(s), "j_radio_none"))
    end)
end)

describe("the base", function()
    it("is recognised from the objects on the territory", function()
        local t, alice, s = base({ scan = false, items = { H.item("Base.Bandage", { category = "FirstAid" }),
            H.item("Base.Bandage", { category = "FirstAid" }), H.item("Base.Pills", { category = "FirstAid" }) } })
        local function put(x, y, object)
            local square = t.world.cell:getGridSquare(x, y, 0)
            table.insert(square.objects, object)
        end
        put(102, 102, { kind = "bed" })
        put(102, 103, { kind = "bed" })
        put(104, 102, { kind = "stove" })
        put(105, 102, { kind = "generator", isActivated = function() return true end })
        local barrel = { kind = "collector", getFluidContainer = function() return {} end }
        put(106, 102, barrel)
        t.ZS.Buildings.adapters.kindOf = function(object) return rawget(object, "kind") end
        local north = s.rects[1].y1
        t.ZS.Buildings.adapters.blocked = function(square) return square.y == north end
        local b = t.ZS.Buildings.refresh(s)
        assert_eq(b.beds, 1)
        assert_eq(b.stoves, 1)
        assert_eq(b.generatorsOn, 1)
        assert_eq(b.collectors, 1)
        assert_true(b.infirmary, "a bed and three medical items")
        assert_true(b.fence > 0 and b.fence < 1)
        assert_eq(s.beds, 1)
        assert_eq(t.ZS.State.territory(s.sid).buildings.stoves, 1)
        assert_gt(t.ZS.Buildings.comfort(s), 10)
        -- rain collectors anywhere on the territory feed the base
        t.ZS.Economy.adapters.waterObjects = nil
        local found = false
        for _, object in ipairs(t.ZS.Economy.waterObjects(s)) do if object == barrel then found = true end end
        assert_true(found)
        local _ = alice
    end)
end)

describe("the harvest", function()
    local function farm(t, alice, harvest)
        local plants = { { x = 102, y = 103, z = 0, state = "seeded", waterLvl = 90, waterNeeded = 70,
            hasVegetable = true, hasSeed = true, typeOfSeed = "Carrots" } }
        t.ZS.Farming.adapters.crops = function()
            return { Carrots = { vegetableName = "Base.Carrots", seedName = "farming.CarrotSeed", minVeg = 3, maxVeg = 3 } }
        end
        t.ZS.Farming.adapters.system = function()
            return { getLuaObjectCount = function() return #plants end,
                getLuaObjectByIndex = function(_, i) return plants[i] end,
                getLuaObjectAt = function(_, x, y) for _, p in ipairs(plants) do if p.x == x and p.y == y then return p end end end,
                harvest = harvest }
        end
        t.ZS.Farming.probed = nil
        t.cmd(alice, "farmPlot", { x1 = 100, y1 = 100, x2 = 105, y2 = 105 })
        return plants
    end

    it("farmers pick ripe crops into the storage", function()
        local t, alice, s = base()
        farm(t, alice, function(_, plant) plant.hasVegetable, plant.hasSeed = false, false end)
        local uid, shell, bob = settler(t, alice, { role = "farmer", skills = { farm = 40 } })
        t.ZS.Farming.scan()
        assert_eq(bob.directive.act, "harvest")
        finishDirective(t, alice, uid, shell)
        local carrots, seeds = 0, 0
        for _, item in ipairs(t.box.items) do
            if item.fullType == "Base.Carrots" then carrots = carrots + 1 end
            if item.fullType == "farming.CarrotSeed" then seeds = seeds + 1 end
        end
        assert_eq(carrots, 3)
        assert_eq(seeds, 2)
        assert_true(has(keys(s), "j_harvested"))
        assert_false(has(keys(s), "j_harvest_ready"), "nothing left for the players to pick")
    end)

    it("a harvest the game did not take yields nothing", function()
        local t, alice, s = base()
        farm(t, alice, function() end)
        local uid, shell = settler(t, alice, { role = "farmer" })
        t.ZS.Farming.scan()
        finishDirective(t, alice, uid, shell)
        assert_eq(#t.box.items, 0)
        assert_eq(t.ZS.Farming.metrics.harvestFailed, 1)
        local _ = s
    end)

    it("off: ripe crops go to the journal", function()
        local t, alice, s = base({ sandbox = { FarmerHarvest = false } })
        farm(t, alice, function(_, plant) plant.hasVegetable = false end)
        local _, _, bob = settler(t, alice, { role = "farmer" })
        t.ZS.Farming.scan()
        assert_eq(bob.directive, nil)
        assert_true(has(keys(s), "j_harvest_ready"))
    end)
end)

describe("recruiting for real", function()
    it("hunger is what they carry, not the day", function()
        local t = base()
        local R = t.ZS.Recruitment
        local uid, shell = t.npc({ x = 110, y = 104 })
        assert_true(R.hungry(uid, shell))
        shell.inventory:AddItem(H.item("Base.TinnedBeans", { category = "Food", hunger = -0.5 }))
        assert_false(R.hungry(uid, shell))
    end)

    it("only those in the fight owe you for the help, once per fight", function()
        local t, alice = base()
        local R = t.ZS.Recruitment
        local fighter = t.npc({ x = 110, y = 104 })
        local bystander = t.npc({ x = 111, y = 104 })
        local record = t.record(fighter)
        t.A.ActorRegistry.update(fighter, record.revision, function(r) r.activity = "combat" end)
        R.onHelped(alice, 110, 104)
        R.onHelped(alice, 110, 104)
        assert_eq(R.candidate(alice, fighter, false).regard, 8)
        assert_eq(R.candidate(alice, bystander, false), nil)
    end)
end)

describe("whole groups", function()
    local function group(t, size)
        local leader, leaderShell = t.npc({ x = 108, y = 104, name = "Leader",
            memory = { groupId = "grp1", groupRole = "leader" } })
        local mates = {}
        for i = 1, size - 1 do
            mates[i] = t.npc({ x = 108 + i, y = 105, name = "Mate" .. i, memory = { groupId = "grp1" } })
        end
        return leader, leaderShell, mates
    end

    it("the leader brings everyone when the place can take them", function()
        local t, alice, s = base()
        s.fame = { value = 100, tier = "famous", renown = 0 }
        t.ZS.Recruitment.adapters.hungry = always(true)
        local leader, shell, mates = group(t, 3)
        t.ZS.Recruitment.candidate(alice, leader, true).regard = 30
        local outcome = t.ZS.Recruitment.askGroup(alice, t.record(leader), shell)
        assert_eq(outcome, "accept")
        assert_eq(#t.ZS.Ledger.membersOf(s.sid), 3)
        local boss = t.ZS.Ledger.member(leader)
        assert_true(boss.formerLeader)
        assert_true(t.ZS.State.member(leader).formerLeader)
        assert_eq(t.ZS.Bonds.kindOf(boss, t.ZS.Ledger.member(mates[1])), "friends")
        assert_true(has(keys(s), "j_group_joined"))
        assert_true(t.ZS.Ledger.member(mates[2]).skills ~= nil)
        assert_eq(t.memory(mates[1]).groupId, "zs:" .. s.sid)
    end)

    it("not if there is no room for all of them, and only the leader decides", function()
        local t, alice, s = base({ sandbox = { MaxMembers = 2 } })
        s.fame = { value = 100, tier = "famous", renown = 0 }
        local leader, shell, mates = group(t, 3)
        t.ZS.Recruitment.candidate(alice, leader, true).regard = 30
        assert_eq(t.ZS.Recruitment.askGroup(alice, t.record(leader), shell), "refuse")
        assert_eq(#t.ZS.Ledger.membersOf(s.sid), 0)
        local mateShell = t.ZS.shellFor(mates[1])
        assert_eq(t.ZS.Recruitment.askGroup(alice, t.record(mates[1]), mateShell), "not_leader")
        local loner, lonerShell = t.npc({ x = 112, y = 104 })
        assert_eq(t.ZS.Recruitment.askGroup(alice, t.record(loner), lonerShell), "no_group")
    end)

    it("the group bar is higher than one person's", function()
        local t = base()
        local Rc = t.ZS.Recruit
        local inputs = { stance = "neutral", regard = 20, hpFrac = 1, traits = { sociability = 50 },
            settlement = { beds = 2, storage = true, members = 1, fame = 0 }, noise = 0, difficulty = 2,
            groupMatesNear = 2, isLeader = true, groupSize = 3, room = 5 }
        local single = Rc.honestScore({ stance = "neutral", regard = 20, hpFrac = 1, traits = { sociability = 50 },
            settlement = inputs.settlement, noise = 0 })
        assert_true(single >= Rc.ACCEPT, "one of them alone would come")
        assert_true(Rc.decideGroup(inputs).outcome ~= "accept", "the whole group would not")
        inputs.room = 2
        assert_eq(Rc.decideGroup(inputs).reason, "group_full")
    end)
end)

describe("lines", function()
    it("every new line exists in both languages", function()
        local t = base()
        local L = t.ZS.Lines
        for _, key in ipairs({ "role_watch", "role_medic", "role_cook", "role_builder", "role_radio", "exhausted",
                "rested", "watch_alarm", "recruit_group_alone", "recruit_group_ask_leader", "recruit_group_accept",
                "recruit_group_cond_trust", "recruit_group_cond_time", "recruit_group_refuse_group_full",
                "recruit_group_refuse_distrust", "recruit_group_refuse_group_not_now", "recruit_group_refuse_hostile",
                "j_skill_capable", "j_skill_skilled", "j_skill_expert", "j_exhausted", "j_medic_treated",
                "j_medic_no_supplies", "j_cook_no_stove", "j_builder_no_planks", "j_builder_boarded", "j_radio_none",
                "j_radio_chatter", "j_watch_alarm", "j_harvested", "j_group_joined", "m_overworked", "m_treated",
                "m_cooked_meal", "m_joined_together", "role_cleaner", "j_cleaner_no_bleach", "j_cleaner_no_tool",
                "j_cleaner_no_bags", "j_cleaner_no_dump", "j_cleaner_day" }) do
            assert_true(L.EN[key] ~= nil, "EN " .. key)
            assert_true(L.RU[key] ~= nil, "RU " .. key)
            assert_eq(#L.EN[key], #L.RU[key], key)
        end
        for _, name in ipairs(t.ZS.Skills.names) do
            assert_true(L.EN.skill[name] ~= nil and L.RU.skill[name] ~= nil, name)
        end
        for _, role in ipairs(t.ZS.Roles.LIST) do
            assert_true(t.ZS.Protocol.ROLES[role], role)
        end
    end)
end)
