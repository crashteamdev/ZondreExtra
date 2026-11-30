-- What the settlement counts as its own: every container on the territory (every
-- floor, the basement, the cars parked inside, the bags in them) and every water
-- source (wells, barrels, taps), not only the marked storage squares.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement storage", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

-- alice's settlement on 100..109 x 100..107, no storage marked, real storage code
local function base(opts)
    opts = opts or {}
    local t = H.boot({ mode = opts.mode or "server", client = false })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    local s = t.ZS.Ledger.settlementOf(alice)
    s.rects = opts.rects or { { x1 = 100, y1 = 100, x2 = 109, y2 = 107 } }
    t.ZS.Storage.cache = {}
    t.env.IsoFlagType = { waterPiped = "waterPiped" }
    return t, alice, s
end

local function square(t, x, y, z)
    return t.world.cell:getGridSquare(x, y, z or 0)
end

local function put(t, x, y, z, object)
    table.insert(square(t, x, y, z).objects, object)
    return object
end

-- a piece of furniture with one container (the IsoObject calls the scan makes)
local function furniture(box)
    return { getContainerCount = function() return 1 end, getContainerByIndex = function() return box end,
        getContainer = function() return box end, isFloor = function() return false end,
        getFluidContainer = function() return nil end, getProperties = function() return nil end }
end

local function food(units)
    return H.item("Base.TinnedBeans", { category = "Food", hunger = -units / 100 })
end

local function has(list, value)
    for _, v in ipairs(list) do if v == value then return true end end
    return false
end

-- a world object the game treats as a water source (IsoObject:hasWater and friends)
local function waterSource(litres, opts)
    opts = opts or {}
    local object = { __class = "IsoObject", litres = litres, used = 0 }
    object.getContainerCount = function() return 0 end
    object.getProperties = function()
        return { has = function(_, flag) return opts.noFluid == true and flag == "waterPiped" end }
    end
    object.isFloor = function() return opts.floor == true end
    object.hasWater = function(o) return o.litres > 0 end
    object.isTaintedWater = function() return opts.tainted == true end
    object.getFluidAmount = function(o) return o.litres end
    object.useFluid = function(o, amount)
        local used = math.min(o.litres, amount)
        o.litres, o.used = o.litres - used, o.used + used
        return used
    end
    object.getFluidContainer = function()
        if opts.noFluid then return nil end
        return { getContainerName = function() return opts.name or "" end,
            getRainCatcher = function() return opts.rain or 0 end }
    end
    return object
end

describe("the storage", function()
    it("is every container on the territory, the marked ones first", function()
        local t, alice, s = base()
        local fridge = H.container({ food(30) })
        local crate = H.container({})
        local outside = H.container({ food(30) })
        put(t, 108, 106, 0, furniture(fridge))
        put(t, 101, 101, 0, furniture(crate))
        put(t, 120, 120, 0, furniture(outside))
        t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
        local containers = t.ZS.Storage.containers(s)
        assert_eq(containers[1], crate, "the marked storage comes first")
        assert_true(has(containers, fridge), "an unmarked fridge in the house counts")
        assert_false(has(containers, outside), "nothing outside the territory")
        -- the finds still go to the marked storage
        t.ZS.Storage.deliver(s, { "Base.Plank" })
        assert_eq(#crate.items, 1)
        assert_eq(#fridge.items, 1)
    end)

    it("reaches into bags and backpacks lying in the containers", function()
        local t, _, s = base()
        local pocket = H.container({ food(20) })
        local backpack = H.item("Base.Bag_Schoolbag", { category = "Container" })
        local inner = H.container({ food(40) })
        local pouch = H.item("Base.Purse", { category = "Container" })
        pouch.getInventory = function() return pocket end
        table.insert(inner.items, pouch)
        pouch.container = inner
        backpack.getInventory = function() return inner end
        local crate = H.container({ backpack })
        put(t, 102, 102, 0, furniture(crate))
        local containers = t.ZS.Storage.containers(s)
        assert_true(has(containers, inner), "the backpack")
        assert_true(has(containers, pocket), "the purse in the backpack")
        local food, _, items = t.ZS.Economy.inventory(s)
        assert_eq(food, 60)
        assert_eq(items, 4)
        assert_eq(t.ZS.Economy.eat(s, 60), 60)
        assert_eq(#inner.items, 1, "the purse stays, the food is eaten")
        assert_eq(#pocket.items, 0)
    end)

    it("sends a bag in a crate again whole in MP (the game cannot place it)", function()
        local t, _, s = base()
        local sent = {}
        t.env.sendRemoveItemFromContainer = function(container, item) sent[#sent + 1] = { "remove", container, item } end
        t.env.sendAddItemToContainer = function(container, item) sent[#sent + 1] = { "add", container, item } end
        local inner = H.container({ food(40) })
        local backpack = H.item("Base.Bag_Schoolbag", { category = "Container" })
        backpack.getInventory = function() return inner end
        inner.getContainingItem = function() return backpack end
        local crate = H.container({ backpack })
        put(t, 102, 102, 0, furniture(crate))
        assert_true(t.ZS.isMPServer())
        t.ZS.Economy.eat(s, 40)
        assert_eq(#sent, 3)
        assert_eq(sent[1][2], inner)
        assert_eq(sent[2][1], "remove"); assert_eq(sent[2][2], crate); assert_eq(sent[2][3], backpack)
        assert_eq(sent[3][1], "add"); assert_eq(sent[3][3], backpack)
    end)

    it("looks on every floor and in the basement", function()
        local t, _, s = base()
        local chunk = { getMinLevel = function() return -1 end, getMaxLevel = function() return 2 end }
        for x = 100, 109 do
            for y = 100, 107 do square(t, x, y, 0).getChunk = function() return chunk end end
        end
        local cellar = H.container({ food(25) })
        local attic = H.container({ food(25) })
        put(t, 103, 103, -1, furniture(cellar))
        put(t, 104, 104, 2, furniture(attic))
        local containers = t.ZS.Storage.containers(s)
        assert_true(has(containers, cellar), "the basement")
        assert_true(has(containers, attic), "the second floor up")
    end)

    it("does not stop half way across a big territory", function()
        local t, _, s = base({ rects = { { x1 = 100, y1 = 100, x2 = 199, y2 = 199 }, { x1 = 150, y1 = 150, x2 = 210, y2 = 160 } } })
        t.ZS.Buildings.adapters.kindOf = function(object) return rawget(object, "kind") end
        t.ZS.Buildings.adapters.windows = function() return {} end
        put(t, 199, 199, 1, { kind = "bed" })
        put(t, 198, 199, 1, { kind = "bed" })
        put(t, 210, 160, 0, { kind = "stove" })
        local far = H.container({})
        put(t, 199, 198, 0, furniture(far))
        local b = t.ZS.Buildings.refresh(s)
        assert_eq(b.beds, 1, "the bed in the far corner")
        assert_eq(b.stoves, 1, "the second area is scanned too")
        assert_true(has(t.ZS.Storage.containers(s), far))
        -- the overlap of the two areas is visited once
        local visits = {}
        t.ZS.Storage.walk(s, function(_, x, y, z)
            local key = x .. "," .. y .. "," .. z
            assert_nil(visits[key], "visited twice: " .. key)
            visits[key] = true
        end)
    end)

    it("counts the trunks of the cars parked on the territory", function()
        local t, _, s = base()
        local trunk = H.container({ food(50) })
        local glovebox = H.container({})
        local car = { getX = function() return 105 end, getY = function() return 106 end, getPartCount = function() return 3 end }
        local parts = { { getItemContainer = function() return trunk end }, { getItemContainer = function() return nil end },
            { getItemContainer = function() return glovebox end } }
        car.getPartByIndex = function(_, i) return parts[i + 1] end
        for _, spot in ipairs({ { 105, 106 }, { 105, 107 } }) do
            square(t, spot[1], spot[2], 0).getVehicleContainer = function() return car end
        end
        local containers = t.ZS.Storage.containers(s)
        assert_true(has(containers, trunk))
        assert_true(has(containers, glovebox))
        local count = 0
        for _, c in ipairs(containers) do if c == trunk then count = count + 1 end end
        assert_eq(count, 1, "a car on two squares counts once")
    end)

    it("counts a bag dropped on the floor, not loose items", function()
        local t, _, s = base()
        local inner = H.container({ food(30) })
        local bag = H.item("Base.Bag_DuffelBag", { category = "Container" })
        bag.__class = "InventoryContainer"
        bag.getInventory = function() return inner end
        local loose = food(30)
        local function onFloor(item)
            return { __class = "IsoWorldInventoryObject", getItem = function() return item end,
                getContainerCount = function() return 0 end, isFloor = function() return false end,
                getFluidContainer = function() return nil end, getProperties = function() return nil end }
        end
        put(t, 103, 105, 0, onFloor(bag))
        put(t, 104, 105, 0, onFloor(loose))
        local containers = t.ZS.Storage.containers(s)
        assert_true(has(containers, inner))
        assert_eq(#containers, 1)
    end)

    it("notices a container brought in later", function()
        local t, _, s = base()
        assert_eq(#t.ZS.Storage.containers(s), 0)
        local crate = H.container({ food(10) })
        put(t, 102, 102, 0, furniture(crate))
        assert_eq(#t.ZS.Storage.containers(s), 0, "remembered spots until the next look")
        t.advanceHours(t.ZS.Storage.settings.refreshHours + 0.5)
        assert_true(has(t.ZS.Storage.containers(s), crate))
    end)
end)

describe("water on the territory", function()
    it("a well anywhere on the territory waters the settlers", function()
        local t, _, s = base()
        local well = put(t, 109, 107, 0, waterSource(400, { name = "Well", rain = 0.1 }))
        assert_eq(t.ZS.Buildings.kindOf(well), "well", "not taken for a rain collector")
        local b = t.ZS.Buildings.refresh(s)
        assert_eq(b.wells, 1)
        assert_eq(b.collectors, 0)
        assert_true(has(t.ZS.Economy.waterObjects(s), well))
        local _, water = t.ZS.Economy.inventory(s)
        assert_eq(water, 400)
        assert_eq(t.ZS.Economy.drink(s, 6), 6)
        assert_eq(well.used, 6, "taken through the game's own useFluid (it syncs the object)")
    end)

    it("a tap with water in the pipes counts, a puddle on the floor does not", function()
        local t, _, s = base()
        local sink = put(t, 101, 102, 0, waterSource(30, { noFluid = true }))
        local puddle = put(t, 103, 102, 0, waterSource(5, { floor = true, noFluid = true }))
        local sources = t.ZS.Economy.waterObjects(s)
        assert_true(has(sources, sink))
        assert_false(has(sources, puddle))
    end)

    it("tainted water only when there is a stove to boil it", function()
        local t, _, s = base()
        t.ZS.Buildings.adapters.windows = function() return {} end
        local toilet = put(t, 101, 103, 0, waterSource(20, { tainted = true, noFluid = true }))
        local bottle = H.item("Base.WaterBottle", { category = "Water" })
        bottle.getFluidContainer = function()
            return { getAmount = function() return 1 end, isTainted = function() return false end,
                getPrimaryFluid = function() return { getFluidTypeString = function() return "TaintedWater" end } end }
        end
        put(t, 102, 103, 0, furniture(H.container({ bottle })))
        s.buildings = { stoves = 0 }
        local _, water = t.ZS.Economy.inventory(s)
        assert_eq(water, 0)
        assert_eq(t.ZS.Economy.drink(s, 3), 0)
        assert_eq(toilet.used, 0)
        s.buildings = { stoves = 1 }
        _, water = t.ZS.Economy.inventory(s)
        assert_eq(water, 21)
    end)
end)

describe("what the base is built of", function()
    it("reads the 42.21 tile properties (has / get, not Is / Val)", function()
        local t, _, s = base()
        t.env.IsoFlagType = { waterPiped = "waterPiped", WallN = "flag:WallN" }
        local function props(named, flags)
            return { has = function(_, key) return named[key] ~= nil or flags[key] == true end,
                get = function(_, key) return named[key] end }
        end
        local bed = { getProperties = function() return props({ BedType = "goodBed" }, {}) end }
        local bench = { getProperties = function() return props({ CustomName = "Workbench" }, {}) end }
        assert_eq(t.ZS.Buildings.kindOf(bed), "bed")
        assert_eq(t.ZS.Buildings.kindOf(bench), "workbench")
        local wall = { getProperties = function() return props({}, { ["flag:WallN"] = true }) end }
        put(t, 100, 100, 0, wall)
        assert_true(t.ZS.Buildings.blocked(square(t, 100, 100, 0)))
        assert_false(t.ZS.Buildings.blocked(square(t, 101, 101, 0)))
        local _ = s
    end)
end)
