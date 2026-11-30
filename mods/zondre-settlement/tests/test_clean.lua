-- The cleaner: bodies to the dump, blood and grime, trash, graffiti (ZS_Clean),
-- and the dump zone itself.
local H = dofile("mods/zondre-settlement/tests/harness.lua")

if not H.alifePresent() then
    describe("ZondreSettlement cleaner", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

local function always(value) return function() return value end end

local function key(x, y, z) return x .. "," .. y .. "," .. (z or 0) end

local function bleach(litres)
    local item = H.item("Base.Bleach")
    item.fluid, item.fluidName = litres or 1, "bleach"
    return item
end

local function petrol(litres)
    local item = H.item("Base.PetrolCan")
    item.fluid, item.fluidName = litres or 5, "petrol"
    return item
end

-- alice's house claim (94,94 - 115,113) with one storage box and a world of mess
-- the test fills in: mess[key] = { corpses = n, stain = bool, trash = { ... }, graffiti = bool }
local function base(opts)
    opts = opts or {}
    local t = H.boot({ mode = "server", client = false, sandbox = opts.sandbox })
    local alice = t.player("alice", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.ZS.TerritoryService.setPoint(alice, "storage", { x = 101, y = 101, z = 0 })
    local s = t.ZS.Ledger.settlementOf(alice)
    s.economy = s.economy or {}
    local box = H.container(opts.items or {})
    t.box = box
    t.ZS.Storage.adapters.containers = function() return { box } end
    t.ZS.Storage.adapters.loaded = function() return true end
    t.ZS.Buildings.adapters.scan = function() return { beds = 4 } end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    t.ZS.chance = always(0.5)

    local C = t.ZS.Clean
    local mess, dropped = {}, {}
    t.mess, t.dropped = mess, dropped
    local function at(sq) return mess[key(sq:getX(), sq:getY(), sq:getZ())] end
    C.adapters.look = function(sq)
        local m = at(sq) or {}
        return { corpses = m.corpses or 0, stain = m.stain == true, trash = #(m.trash or {}), graffiti = m.graffiti == true }
    end
    C.adapters.corpsesOn = function(sq)
        local m, bodies = at(sq), {}
        for i = 1, (m and m.corpses or 0) do bodies[i] = { body = i } end
        return bodies
    end
    C.adapters.trashOn = function(sq)
        local m, copy = at(sq), {}
        for i, object in ipairs(m and m.trash or {}) do copy[i] = object end
        return copy
    end
    C.adapters.removeStains = function(sq) at(sq).stain = false; return true end
    C.adapters.removeGraffiti = function(sq) at(sq).graffiti = false; return true end
    C.adapters.removeTrash = function(sq, object)
        local list = at(sq).trash
        for i, other in ipairs(list) do
            if other == object then table.remove(list, i); return true end
        end
        return false
    end
    C.adapters.pickCorpse = function(sq)
        local m = at(sq)
        m.corpses = m.corpses - 1
        return { corpseFrom = key(sq:getX(), sq:getY(), sq:getZ()) }
    end
    C.adapters.dropCorpse = function(sq, item)
        dropped[#dropped + 1] = { x = sq:getX(), y = sq:getY(), item = item }
        return true
    end
    C.adapters.fluidIn = function(item, names)
        for _, name in ipairs(names) do
            if item.fluidName == name then return item.fluid or 0 end
        end
        return 0
    end
    C.adapters.takeFluid = function(item, litres)
        item.fluid = item.fluid - litres
        return litres
    end
    if opts.dumpReady ~= nil then C.adapters.dumpReady = always(opts.dumpReady) end
    return t, alice, s
end

local function cleaner(t, alice, spec)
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
    t.ZS.Members.setRole(member, "cleaner", {}, nil)
    return uid, shell, member
end

local function finishDirective(t, alice, uid, shell)
    local member = t.ZS.Ledger.member(uid)
    local d = member.directive
    assert_true(d ~= nil, "a directive is pending")
    shell.x, shell.y = d.x, d.y
    t.cmd(alice, "done", { uid = uid, id = d.id })
end

local function count(s, wanted)
    local n = 0
    for _, e in ipairs(s.journal or {}) do if e.k == wanted then n = n + 1 end end
    return n
end

local function markDump(t, alice)
    t.cmd(alice, "dumpZone", { x1 = 120, y1 = 100, x2 = 124, y2 = 104 })
end

describe("the cleaner role", function()
    it("is a role like the others", function()
        local t = base()
        local found = false
        for _, role in ipairs(t.ZS.Roles.LIST) do if role == "cleaner" then found = true end end
        assert_true(found)
        assert_true(t.ZS.Protocol.ROLES.cleaner)
        assert_eq(t.ZS.Roles.skill.cleaner, "clean")
        assert_true(t.ZS.Roles.work.cleaner)
    end)

    it("washes blood off with bleach and a mop from the storage", function()
        local fluid = bleach(1)
        local t, alice, s = base({ items = { fluid, H.item("Base.Mop") } })
        t.mess[key(100, 105, 0)] = { stain = true }
        local uid, shell, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_eq(bob.directive.kind, "clean")
        assert_eq(bob.directive.job, "stain")
        assert_eq(bob.directive.spot.x, 100)
        finishDirective(t, alice, uid, shell)
        assert_false(t.mess[key(100, 105, 0)].stain)
        assert_true(math.abs(fluid.fluid - 0.75) < 0.001, "a quarter litre used")
        assert_eq(#t.box.items, 2, "the mop and the bottle stay")
        t.ZS.Clean.settlementTenMinutes(s)
        assert_nil(bob.directive, "nothing left to wash")
        assert_eq(t.ZS.Clean.metrics.washed, 1)
    end)

    it("without a mop or a rag says so once a day and leaves the blood", function()
        local t, alice, s = base({ items = { bleach(1) } })
        t.mess[key(100, 105, 0)] = { stain = true }
        local _, _, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_nil(bob.directive)
        assert_eq(count(s, "j_cleaner_no_tool"), 1)
        assert_eq(count(s, "j_cleaner_no_bleach"), 0)
    end)

    it("carries a body to the dump after a while, in two legs", function()
        local t, alice, s = base({ items = { bleach(1), H.item("Base.Mop") } })
        markDump(t, alice)
        assert_true(s.dump ~= nil and s.dump.x1 == 120)
        t.mess[key(104, 110, 0)] = { corpses = 1 }
        local uid, shell, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_nil(bob.directive, "time to search the body first")
        t.advanceHours(2)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_eq(bob.directive.job, "corpse_pick")
        finishDirective(t, alice, uid, shell)
        assert_eq(t.mess[key(104, 110, 0)].corpses, 0)
        assert_true(t.ZS.Clean.carrying[uid] ~= nil, "carrying it")
        local d = bob.directive
        assert_eq(d.job, "corpse_drop")
        assert_true(d.spot.x >= 120 and d.spot.x <= 124 and d.spot.y >= 100 and d.spot.y <= 104, "to the dump")
        finishDirective(t, alice, uid, shell)
        assert_eq(#t.dropped, 1)
        assert_eq(t.dropped[1].item.corpseFrom, key(104, 110, 0))
        assert_true(t.dropped[1].x >= 120 and t.dropped[1].x <= 124)
        assert_nil(t.ZS.Clean.carrying[uid])
        assert_nil(bob.directive)
        -- the next day the journal says what was done
        t.advanceHours(24)
        t.ZS.Clean.hourly()
        assert_eq(count(s, "j_cleaner_day"), 1)
    end)

    it("puts the body down when given other orders on the way", function()
        local t, alice, s = base({ sandbox = { CleanerCorpseDelayHours = 0 } })
        markDump(t, alice)
        t.mess[key(104, 110, 0)] = { corpses = 1 }
        local uid, shell, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        finishDirective(t, alice, uid, shell)
        assert_true(t.ZS.Clean.carrying[uid] ~= nil)
        shell.x, shell.y = 110, 105
        t.ZS.Members.setRole(bob, "idle", {}, nil)
        assert_eq(t.ZS.Clean.settleCarried(), 1)
        assert_nil(t.ZS.Clean.carrying[uid])
        assert_eq(t.dropped[1].x, 110, "where they stood")
    end)

    it("puts it down where it stands when the dump cannot be reached in time", function()
        local t, alice, s = base({ sandbox = { CleanerCorpseDelayHours = 0 } })
        markDump(t, alice)
        t.mess[key(104, 110, 0)] = { corpses = 1 }
        local uid, shell, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        finishDirective(t, alice, uid, shell)
        t.ZS.Clean.settleCarried()
        assert_true(t.ZS.Clean.carrying[uid] ~= nil, "still on the way")
        t.advanceHours(3)
        assert_eq(t.ZS.Clean.settleCarried(), 1)
        assert_nil(bob.directive)
        assert_eq(#t.dropped, 1)
    end)

    it("without a dump the bodies stay and the owners hear why", function()
        local t, alice, s = base({ sandbox = { CleanerCorpseDelayHours = 0 } })
        t.mess[key(104, 110, 0)] = { corpses = 2 }
        local _, _, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_nil(bob.directive)
        assert_eq(count(s, "j_cleaner_no_dump"), 1)
        assert_eq(s.mess.corpses, 2, "the panel counts them")
    end)

    it("waits with bodies while the dump is not loaded", function()
        local t, alice, s = base({ sandbox = { CleanerCorpseDelayHours = 0 }, dumpReady = false })
        markDump(t, alice)
        t.mess[key(104, 110, 0)] = { corpses = 1 }
        local _, _, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_nil(bob.directive)
    end)

    it("takes bodies before blood, and two cleaners do not share a spot", function()
        local t, alice, s = base({ items = { bleach(2), H.item("Base.Rag"), H.item("Base.DishCloth") },
            sandbox = { CleanerCorpseDelayHours = 0 } })
        markDump(t, alice)
        t.mess[key(100, 105, 0)] = { stain = true, corpses = 1 }
        local _, _, bob = cleaner(t, alice, { name = "Bob" })
        local _, _, eve = cleaner(t, alice, { name = "Eve", x = 100, y = 104 })
        t.ZS.Clean.settlementTenMinutes(s)
        local jobs = {}
        if bob.directive then jobs[#jobs + 1] = bob.directive.job end
        if eve.directive then jobs[#jobs + 1] = eve.directive.job end
        assert_eq(#jobs, 1, "one spot, one cleaner")
        assert_eq(jobs[1], "corpse_pick")
    end)

    it("clears only junk into garbage bags from the storage", function()
        local C
        local t, alice, s = base({ items = { H.item("Base.Garbagebag") } })
        C = t.ZS.Clean
        local trash = {}
        for i = 1, 12 do trash[i] = { n = i } end
        t.mess[key(110, 110, 0)] = { trash = trash }
        local uid, shell, bob = cleaner(t, alice)
        C.settlementTenMinutes(s)
        assert_eq(bob.directive.job, "trash")
        finishDirective(t, alice, uid, shell)
        assert_eq(#t.mess[key(110, 110, 0)].trash, 7, "five at a time")
        assert_eq(#t.box.items, 0, "the bag was taken")
        assert_eq(s.economy.bagLeft, 5)
        C.settlementTenMinutes(s)
        finishDirective(t, alice, uid, shell)
        assert_eq(#t.mess[key(110, 110, 0)].trash, 2)
        assert_eq(s.economy.bagLeft, 0)
        C.settlementTenMinutes(s)
        assert_nil(bob.directive, "no bags left")
        assert_eq(count(s, "j_cleaner_no_bags"), 1)
    end)

    it("knows junk from things worth keeping", function()
        local t = base()
        local C = t.ZS.Clean
        C.adapters.isJunk = nil
        assert_true(C.isJunk(H.item("Base.TinCanEmpty")))
        assert_true(C.isJunk(H.item("Base.BrokenGlass")))
        assert_true(C.isJunk(H.item("Base.Dung_Cow")))
        assert_false(C.isJunk(H.item("Base.Money")))
        assert_false(C.isJunk(H.item("Base.Matches")))
        assert_false(C.isJunk(H.item("Base.Axe")))
        local bottle = H.item("Base.PopEmpty")
        bottle.getFluidContainer = function() return {} end
        assert_false(C.isJunk(bottle), "it holds water")
        local favorite = H.item("Base.TinCanEmpty")
        favorite.isFavorite = function() return true end
        assert_false(C.isJunk(favorite))
    end)

    it("scrubs graffiti with petrol, unless the sandbox says no", function()
        local can = petrol(5)
        local t, alice, s = base({ items = { can, H.item("Base.Sponge") } })
        t.mess[key(96, 96, 0)] = { graffiti = true }
        local uid, shell, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_eq(bob.directive.job, "graffiti")
        assert_eq(bob.directive.pose, "search_mid")
        finishDirective(t, alice, uid, shell)
        assert_false(t.mess[key(96, 96, 0)].graffiti)
        assert_true(math.abs(can.fluid - 3.75) < 0.001)

        local t2, alice2, s2 = base({ items = { petrol(5), H.item("Base.Sponge") }, sandbox = { CleanerGraffiti = false } })
        t2.mess[key(96, 96, 0)] = { graffiti = true }
        local _, _, bob2 = cleaner(t2, alice2)
        t2.ZS.Clean.settlementTenMinutes(s2)
        assert_nil(bob2.directive)
    end)

    it("lets a job nobody can finish be for a while", function()
        local t, alice, s = base({ items = { bleach(1), H.item("Base.Mop") } })
        t.mess[key(100, 105, 0)] = { stain = true }
        local _, _, bob = cleaner(t, alice)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_eq(bob.directive.job, "stain")
        t.advanceHours(2)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_nil(bob.directive, "given up on it")
        t.advanceHours(7)
        t.ZS.Clean.settlementTenMinutes(s)
        assert_eq(bob.directive.job, "stain", "tried again later")
    end)

    it("does not look at the territory without a cleaner", function()
        local t, alice, s = base()
        local before = t.ZS.Clean.metrics.scans
        t.ZS.Clean.settlementTenMinutes(s)
        assert_eq(t.ZS.Clean.metrics.scans, before)
        local _ = alice
    end)
end)

describe("the dump", function()
    local function lastToast(t)
        local toasts = t.toasts()
        return toasts[#toasts]
    end

    it("lies outside the territory, close and small enough", function()
        local t, alice, s = base()
        t.cmd(alice, "dumpZone", { x1 = 100, y1 = 100, x2 = 103, y2 = 103 })
        assert_eq(lastToast(t), "err_dump_overlap")
        t.cmd(alice, "dumpZone", { x1 = 300, y1 = 100, x2 = 303, y2 = 103 })
        assert_true(lastToast(t) == "err_too_far" or lastToast(t) == "err_dump_too_far", lastToast(t))
        t.cmd(alice, "dumpZone", { x1 = 117, y1 = 94, x2 = 130, y2 = 113 })
        assert_eq(lastToast(t), "err_dump_too_large")
        assert_nil(s.dump)
        markDump(t, alice)
        assert_eq(lastToast(t), "ok_dump_set")
        assert_eq(t.ZS.Ledger.publicTerritory(s).dump.x2, 124)
        t.cmd(alice, "clearDump", {})
        assert_eq(lastToast(t), "ok_dump_cleared")
        assert_nil(s.dump)
    end)

    it("is dropped when the territory moves away from it", function()
        local t, alice, s = base()
        t.env.SandboxVars.ZondreSettlement.DumpMaxDistance = 10
        markDump(t, alice)
        assert_true(s.dump ~= nil)
        s.rects = { { x1 = 60, y1 = 60, x2 = 70, y2 = 70 } }
        t.ZS.TerritoryService.cleanupPoints(s)
        assert_nil(s.dump)
    end)

    it("the geometry: overlap, distance, size", function()
        local t = base()
        local T = t.ZS.Territory
        local rects = { { x1 = 0, y1 = 0, x2 = 9, y2 = 9 } }
        assert_eq(T.dumpProblem(rects, { x1 = 5, y1 = 5, x2 = 12, y2 = 6 }, 40), "dump_overlap")
        assert_eq(T.dumpProblem(rects, { x1 = 60, y1 = 0, x2 = 62, y2 = 2 }, 40), "dump_too_far")
        assert_eq(T.dumpProblem(rects, { x1 = 12, y1 = 0, x2 = 22, y2 = 9 }, 40), "dump_too_large")
        assert_nil(T.dumpProblem(rects, { x1 = 12, y1 = 0, x2 = 16, y2 = 4 }, 40))
        assert_eq(T.dumpProblem({}, { x1 = 12, y1 = 0, x2 = 16, y2 = 4 }, 40), "no_settlement")
    end)
end)
