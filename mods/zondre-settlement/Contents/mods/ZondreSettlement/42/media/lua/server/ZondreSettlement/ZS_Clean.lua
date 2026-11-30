-- The cleaner (server): keeps the territory clean the way a player would.
--
--   bodies    after a while (time to search them) a body is carried to the dump,
--             a zone the owners mark outside the territory; its things go with it;
--   stains    blood and grime are washed off with bleach (or cleaning liquid) and
--             a mop, broom, sponge or rag from the storage, like ISCleanBlood;
--   trash     empty cans, broken glass and the like go into garbage bags;
--   graffiti  scrubbed off with petrol, like ISCleanGraffiti (sandbox CleanerGraffiti).
--
-- The territory is looked over a slice at a time (Clean.cursor); what is found is
-- kept in Clean.jobs (not saved: the next sweep finds it again). A free cleaner gets
-- a directive "clean" to the nearest job; the executor walks there, works, and the
-- server does the job when "done" arrives (ZS_Service). A body is two legs: picked
-- up (corpse_pick), then carried to the dump (corpse_drop).
-- Every engine call below sends its own packets to the clients on a server:
-- removeBlood, removeGrime, removeGraffiti, becomeCorpseItem -> removeCorpse,
-- tryAddCorpseToWorld -> sendCorpse, transmitRemoveItemFromSquare.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Skills"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Storage"

local ZS = ZondreSettlement
local T = ZS.Territory
local Skills = ZS.Skills
local Ledger = ZS.Ledger
local Members = ZS.Members
local Storage = ZS.Storage
local Clean = ZS.Clean or { adapters = {}, jobs = {}, cursor = {}, carrying = {}, sweep = {},
    metrics = { hauled = 0, washed = 0, trash = 0, graffiti = 0, dropped = 0, scans = 0 } }
ZS.Clean = Clean

Clean.settings = {
    scanBudget = 2000,      -- squares looked at per settlement every ten minutes
    floors = 1,             -- z = 0 .. floors
    stainFluid = 0.25,      -- ZomboidGlobals.CleanBloodBleachAmount
    graffitiFluid = 1.25,   -- ZomboidGlobals.CleanGraffitiPetrolAmount
    trashPerTrip = 5,       -- items picked up from one square at a time
    trashPerBag = 10,       -- items one garbage bag takes
    washMs = 5000, graffitiMs = 6000, trashMs = 3000, pickMs = 3000, dropMs = 2500,
    mopBonus = 1.25,        -- a mop or a broom works faster than a rag
    carryHours = 2,         -- a body not at the dump by then is put down where the cleaner stands
    carryLostHours = 24,    -- a body nobody can put down for this long is gone
    jobHours = 1,           -- a job not done by then (no way in?) is let be for a while
    skipHours = 6,
}

-- the order a cleaner takes the work in
Clean.ORDER = { "corpse", "stain", "trash", "graffiti" }

-- what counts as trash: only junk nobody misses (not the game's "Junk" category,
-- which also holds money, matches and cigarettes)
Clean.JUNK = {
    ["Base.TinCanEmpty"] = true, ["Base.PopEmpty"] = true, ["Base.Pop2Empty"] = true, ["Base.Pop3Empty"] = true,
    ["Base.BeerCanEmpty"] = true, ["Base.WaterRationCanEmpty"] = true, ["Base.BrokenGlass"] = true,
    ["Base.SmashedBottle"] = true, ["Base.FountainCup"] = true, ["Base.UnusableMetal"] = true,
    ["Base.UnusableWood"] = true, ["Base.Splinters"] = true, ["Base.DryerLint"] = true, ["Base.Receipt"] = true,
    ["Base.ScratchTicket_Loser"] = true, ["Base.Flier"] = true, ["Base.Brochure"] = true,
    ["Base.GardeningSprayEmpty"] = true, ["Base.Straw2"] = true,
}
Clean.JUNK_PREFIX = { "Base.Dung_" }

-- what scrubs (the game's tag base:cleanstains)
Clean.TOOLS = { ["Base.Mop"] = 3, ["Base.Broom"] = 3, ["Base.Broom_Twig"] = 3, ["Base.Sponge"] = 2,
    ["Base.ToiletBrush"] = 2, ["Base.GrillBrush"] = 2, ["Base.DishCloth"] = 1, ["Base.BathTowel"] = 1 }
Clean.BAGS = { ["Base.Garbagebag"] = true, ["Base.Bag_TrashBag"] = true }
Clean.FLUIDS = { stain = { "bleach", "cleaningliquid" }, graffiti = { "petrol", "gasoline" } }

local function log(...) ZS.log("clean", ...) end

local function key(x, y, z) return x .. "," .. y .. "," .. (z or 0) end

local function list(javaList)
    local result = {}
    if javaList == nil then return result end
    pcall(function()
        for i = 0, javaList:size() - 1 do result[#result + 1] = javaList:get(i) end
    end)
    return result
end

local function fullType(item) return tostring(ZS.call(item, "getFullType") or "") end

local function square(x, y, z)
    return Storage.square({ x = x, y = y, z = z or 0 })
end

-- items ---------------------------------------------------------------------------------------

function Clean.isJunk(item)
    if item == nil then return false end
    if type(Clean.adapters.isJunk) == "function" then return Clean.adapters.isJunk(item) end
    if ZS.call(item, "isFavorite") == true then return false end
    -- something that holds water or things is not trash
    if ZS.call(item, "getFluidContainer") ~= nil then return false end
    local inventory = ZS.call(item, "getInventory")
    if inventory ~= nil and ZS.call(inventory, "isEmpty") == false then return false end
    local name = fullType(item)
    if Clean.JUNK[name] then return true end
    for _, prefix in ipairs(Clean.JUNK_PREFIX) do
        if string.sub(name, 1, #prefix) == prefix then return true end
    end
    return false
end

-- the litres of one of the fluids in an item (B42 fluid containers)
function Clean.fluidIn(item, names)
    if type(Clean.adapters.fluidIn) == "function" then return Clean.adapters.fluidIn(item, names) end
    local litres = 0
    pcall(function()
        local fluid = item:getFluidContainer()
        if fluid == nil then return end
        local amount = tonumber(fluid:getAmount()) or 0
        if amount <= 0 then return end
        local primary = fluid:getPrimaryFluid()
        local name = string.lower(tostring(primary and (primary:getFluidTypeString() or primary:toString()) or ""))
        for _, wanted in ipairs(names) do
            if string.find(name, wanted, 1, true) then litres = amount; return end
        end
    end)
    return litres
end

function Clean.takeFluid(item, litres)
    if type(Clean.adapters.takeFluid) == "function" then return Clean.adapters.takeFluid(item, litres) end
    local taken = 0
    pcall(function()
        local fluid = item:getFluidContainer()
        local amount = tonumber(fluid:getAmount()) or 0
        taken = math.min(amount, litres)
        fluid:adjustAmount(amount - taken)
    end)
    if taken > 0 then
        pcall(function() item:syncItemFields() end)
        if ZS.isMPServer() and type(sendItemStats) == "function" then
            pcall(sendItemStats, item)
            Storage.resync(ZS.call(item, "getContainer"))
        end
    end
    return taken
end

-- the first storage item with enough of a fluid: { item, container }
function Clean.fluidSource(settlement, job)
    local names, need = Clean.FLUIDS[job], job == "graffiti" and Clean.settings.graffitiFluid or Clean.settings.stainFluid
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            if Clean.fluidIn(item, names) >= need - 0.0001 then return { item = item, container = container } end
        end
    end
    return nil
end

-- the best scrubbing tool in the storage (nil: none); returns item, rank
function Clean.tool(settlement)
    local best, bestRank
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            local rank = Clean.TOOLS[fullType(item)]
            if rank ~= nil and ZS.call(item, "isBroken") ~= true and (bestRank == nil or rank > bestRank) then
                best, bestRank = item, rank
            end
        end
    end
    return best, bestRank or 0
end

function Clean.bag(settlement)
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            if Clean.BAGS[fullType(item)] then
                local inventory = ZS.call(item, "getInventory")
                if inventory == nil or ZS.call(inventory, "isEmpty") ~= false then
                    return { item = item, container = container }
                end
            end
        end
    end
    return nil
end

-- the world -----------------------------------------------------------------------------------

-- the trash on a square: IsoWorldInventoryObjects of junk and the broken glass
function Clean.trashOn(sq)
    if type(Clean.adapters.trashOn) == "function" then return Clean.adapters.trashOn(sq) end
    local result = {}
    for _, object in ipairs(list(ZS.call(sq, "getWorldObjects"))) do
        if Clean.isJunk(ZS.call(object, "getItem")) then result[#result + 1] = object end
    end
    local glass = ZS.call(sq, "getBrokenGlass")
    if glass ~= nil then result[#result + 1] = glass end
    return result
end

function Clean.corpsesOn(sq)
    if type(Clean.adapters.corpsesOn) == "function" then return Clean.adapters.corpsesOn(sq) end
    return list(ZS.call(sq, "getDeadBodys"))
end

-- what needs doing on a square: { corpses, stain, trash, graffiti }
function Clean.look(sq)
    if type(Clean.adapters.look) == "function" then return Clean.adapters.look(sq) end
    local found = { corpses = #Clean.corpsesOn(sq), stain = false, trash = 0, graffiti = false }
    found.stain = ZS.call(sq, "haveBlood") == true or ZS.call(sq, "haveGrime") == true
    found.graffiti = ZS.call(sq, "haveGraffiti") == true
    found.trash = #Clean.trashOn(sq)
    return found
end

function Clean.removeStains(sq)
    if type(Clean.adapters.removeStains) == "function" then return Clean.adapters.removeStains(sq) end
    local ok = pcall(function() sq:removeBlood(false, false) end)
    pcall(function() sq:removeGrime() end)
    return ok
end

function Clean.removeGraffiti(sq)
    if type(Clean.adapters.removeGraffiti) == "function" then return Clean.adapters.removeGraffiti(sq) end
    return pcall(function() sq:removeGraffiti() end)
end

function Clean.removeTrash(sq, object)
    if type(Clean.adapters.removeTrash) == "function" then return Clean.adapters.removeTrash(sq, object) end
    local ok = pcall(function()
        if type(triggerEvent) == "function" and instanceof(object, "IsoBrokenGlass") then
            triggerEvent("OnObjectAboutToBeRemoved", object)
        end
        sq:transmitRemoveItemFromSquare(object)
    end)
    if ok then pcall(function() object:getItem():setWorldItem(nil) end) end
    return ok
end

-- the body as an item (it leaves the square for everyone)
function Clean.pickCorpse(sq, body)
    if type(Clean.adapters.pickCorpse) == "function" then return Clean.adapters.pickCorpse(sq, body) end
    local item
    local ok, err = pcall(function() item = body:becomeCorpseItem(false) end)
    if not ok then log("pick failed", err) end
    return item
end

-- the item back as a body on a square
function Clean.dropCorpse(sq, item, ox, oy)
    if type(Clean.adapters.dropCorpse) == "function" then return Clean.adapters.dropCorpse(sq, item, ox, oy) end
    local ok, result = pcall(function() return sq:tryAddCorpseToWorld(item, ox, oy) end)
    if not ok then log("drop failed", result) end
    return ok and result ~= false
end

-- the dump ------------------------------------------------------------------------------------

function Clean.dumpSpot(settlement)
    local dump = settlement.dump
    if dump == nil then return nil end
    local x, y = ZS.randInt(dump.x1, dump.x2), ZS.randInt(dump.y1, dump.y2)
    return { x = x, y = y, z = 0 }
end

-- the dump can take a body only when its squares are loaded (someone is near)
function Clean.dumpReady(settlement)
    local dump = settlement.dump
    if dump == nil then return false end
    if type(Clean.adapters.dumpReady) == "function" then return Clean.adapters.dumpReady(settlement) end
    return square(math.floor((dump.x1 + dump.x2) / 2), math.floor((dump.y1 + dump.y2) / 2), 0) ~= nil
end

-- the sweep -----------------------------------------------------------------------------------

local function excluded(settlement)
    local skip = {}
    for _, point in ipairs(settlement.storage or {}) do skip[key(math.floor(point.x), math.floor(point.y), point.z)] = true end
    local depot = settlement.depot
    if depot ~= nil then skip[key(math.floor(depot.x), math.floor(depot.y), depot.z)] = true end
    return skip
end

-- the n-th square of the territory (rects one after another, floors inside)
local function nth(rects, n, floors)
    for _, rect in ipairs(rects) do
        local w, h = rect.x2 - rect.x1 + 1, rect.y2 - rect.y1 + 1
        local size = w * h * (floors + 1)
        if n < size then
            local z = math.floor(n / (w * h))
            local rest = n % (w * h)
            return rect.x1 + rest % w, rect.y1 + math.floor(rest / w), z
        end
        n = n - size
    end
    return nil
end

local function total(rects, floors)
    local sum = 0
    for _, rect in ipairs(rects) do sum = sum + T.area(rect) * (floors + 1) end
    return sum
end

-- Looks over the next slice of the territory; a full sweep publishes the mess.
function Clean.sweep(settlement)
    local sid = settlement.sid
    local rects = settlement.rects or {}
    local floors = Clean.settings.floors
    local size = total(rects, floors)
    if size == 0 then return 0 end
    local jobs = Clean.jobs[sid] or {}
    Clean.jobs[sid] = jobs
    local skip = excluded(settlement)
    local cursor = (Clean.cursor[sid] or 0) % size
    local budget = math.min(Clean.settings.scanBudget, size)
    local now = ZS.hours()
    local looked = 0
    for _ = 1, budget do
        local x, y, z = nth(rects, cursor, floors)
        cursor = cursor + 1
        if cursor >= size then
            cursor = 0
            Clean.publish(settlement)
        end
        if x ~= nil then
            local k = key(x, y, z)
            local sq = square(x, y, z)
            if sq ~= nil then
                looked = looked + 1
                local found = Clean.look(sq)
                if skip[k] then found.trash = 0 end
                if found.corpses > 0 or found.stain or found.trash > 0 or found.graffiti then
                    local job = jobs[k] or { x = x, y = y, z = z }
                    -- a body's clock starts the first time it is seen
                    if found.corpses > 0 then job.since = job.since or now else job.since = nil end
                    job.corpses, job.stain, job.trash, job.graffiti = found.corpses, found.stain, found.trash, found.graffiti
                    jobs[k] = job
                else
                    jobs[k] = nil
                end
            end
        end
    end
    Clean.cursor[sid] = cursor
    Clean.metrics.scans = Clean.metrics.scans + 1
    return looked
end

-- the counts the panel shows (settlement.mess, ZS_Buildings.public)
function Clean.publish(settlement)
    local mess = { corpses = 0, stains = 0, trash = 0, graffiti = 0 }
    for _, job in pairs(Clean.jobs[settlement.sid] or {}) do
        mess.corpses = mess.corpses + (job.corpses or 0)
        if job.stain then mess.stains = mess.stains + 1 end
        mess.trash = mess.trash + (job.trash or 0)
        if job.graffiti then mess.graffiti = mess.graffiti + 1 end
    end
    mess.total = mess.corpses + mess.stains + mess.trash + mess.graffiti
    local before = settlement.mess or {}
    settlement.mess = mess
    if before.total ~= mess.total or before.corpses ~= mess.corpses then Ledger.touchTerritory(settlement.sid) end
    return mess
end

-- giving out the work -------------------------------------------------------------------------

local function latch(settlement, what, name)
    settlement.economy = settlement.economy or {}
    local seen = settlement.economy.cleanerShort or {}
    settlement.economy.cleanerShort = seen
    if seen[what] == ZS.day() then return end
    seen[what] = ZS.day()
    Ledger.journal(settlement.sid, "j_cleaner_" .. what, { name = name })
end

function Clean.freeCleaners(settlement)
    local result = {}
    local registry = ProjectALife and ProjectALife.ActorRegistry
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local onJob = member.status == "active" and member.role == "cleaner" and not member.exhausted
            and (member.run == nil or not member.run.offline)
        local record = registry and registry.peek(member.uid)
        if onJob and member.directive == nil and member.smartTask == nil and Clean.carrying[member.uid] == nil
                and record ~= nil and record.lifecycle == "active" then
            result[#result + 1] = member
        end
    end
    return result
end

-- what the storage allows today: { stain = bool, graffiti = bool, trash = bool, corpse = bool, mop = bool }
function Clean.supplies(settlement, name)
    local can = {}
    local tool, rank = Clean.tool(settlement)
    can.mop = rank >= 3
    local bleach = Clean.fluidSource(settlement, "stain") ~= nil
    can.stain = tool ~= nil and bleach
    can.graffiti = ZS.get("CleanerGraffiti") ~= false and tool ~= nil and Clean.fluidSource(settlement, "graffiti") ~= nil
    local economy = settlement.economy or {}
    can.trash = (tonumber(economy.bagLeft) or 0) > 0 or Clean.bag(settlement) ~= nil
    can.corpse = Clean.dumpReady(settlement)
    can.short = {}
    if not bleach then can.short[#can.short + 1] = "no_bleach" end
    if tool == nil then can.short[#can.short + 1] = "no_tool" end
    if not can.trash then can.short[#can.short + 1] = "no_bags" end
    if settlement.dump == nil then can.short[#can.short + 1] = "no_dump" end
    return can
end

local function jobKind(job, can, now, delay)
    if job.skipUntil ~= nil and now < job.skipUntil then return nil end
    if (job.corpses or 0) > 0 and can.corpse and now - (job.since or now) >= delay then return "corpse" end
    if job.stain and can.stain then return "stain" end
    if (job.trash or 0) > 0 and can.trash then return "trash" end
    if job.graffiti and can.graffiti then return "graffiti" end
    return nil
end

local RANK = { corpse = 1, stain = 2, trash = 3, graffiti = 4 }
local POSE = { corpse = "search_low", stain = "search_low", trash = "search_low", graffiti = "search_mid" }
local MS = { corpse = "pickMs", stain = "washMs", trash = "trashMs", graffiti = "graffitiMs" }

-- the key of a spot on the Smart board (its reservations)
local function boardKey(spot)
    return ZS.SmartBoard ~= nil and ZS.SmartBoard.pointKey("clean", spot) or ("clean:" .. key(spot.x, spot.y, spot.z))
end
Clean.boardKey = boardKey

-- spots already being cleaned or reserved by a Smart task
local function takenSpots(settlement)
    local taken = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local d = member.directive
        if d ~= nil and d.kind == "clean" and d.job ~= "corpse_drop" and d.spot ~= nil then
            taken[key(d.spot.x, d.spot.y, d.spot.z)] = true
        end
    end
    local claims = ZS.SmartBoard ~= nil and ZS.SmartBoard.claims[settlement.sid] or nil
    if claims ~= nil then
        for _, job in pairs(Clean.jobs[settlement.sid] or {}) do
            if claims[boardKey(job)] ~= nil then taken[key(job.x, job.y, job.z)] = true end
        end
    end
    return taken
end

-- What can be done now, most urgent first, nearest first: { { job, kind }, ... }
function Clean.ready(settlement, from, can)
    if not Storage.loaded(settlement) then return {} end
    can = can or Clean.supplies(settlement)
    local taken = takenSpots(settlement)
    local now, delay = ZS.hours(), ZS.getNumber("CleanerCorpseDelayHours")
    local result = {}
    for k, job in pairs(Clean.jobs[settlement.sid] or {}) do
        local kind = not taken[k] and jobKind(job, can, now, delay) or nil
        if kind ~= nil then
            local d = from ~= nil and ZS.dist2(from.x, from.y, job.x + 0.5, job.y + 0.5) or 0
            result[#result + 1] = { job = job, kind = kind, d = d, rank = RANK[kind] }
        end
    end
    table.sort(result, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.d ~= b.d then return a.d < b.d end
        return key(a.job.x, a.job.y, a.job.z) < key(b.job.x, b.job.y, b.job.z)
    end)
    return result
end

-- the directive for one job
function Clean.directiveFor(member, job, kind, can)
    local eff = Skills.efficiency(member, "clean")
    if can.mop and (kind == "stain" or kind == "graffiti") then eff = eff * Clean.settings.mopBonus end
    return { kind = "clean", job = kind == "corpse" and "corpse_pick" or kind,
        x = job.x + 0.5, y = job.y + 0.5, z = job.z or 0, reach = 1.8, pose = POSE[kind],
        poseMs = math.floor(Clean.settings[MS[kind]] / math.max(0.4, eff)),
        spot = { x = job.x, y = job.y, z = job.z or 0 }, at = ZS.hours() }
end

-- the directive for a spot a Smart task reserved (nil, reason: nothing to do there / no supplies)
function Clean.directiveAt(settlement, member, spot)
    local job = (Clean.jobs[settlement.sid] or {})[key(spot.x, spot.y, spot.z)]
    if job == nil then return nil, "target_changed" end
    local can = Clean.supplies(settlement)
    local kind = jobKind(job, can, ZS.hours(), ZS.getNumber("CleanerCorpseDelayHours"))
    if kind == nil then
        local dirty = (job.corpses or 0) > 0 or job.stain or (job.trash or 0) > 0 or job.graffiti
        return nil, dirty and "no_supplies" or "target_changed"
    end
    return Clean.directiveFor(member, job, kind, can)
end

-- Hands the free cleaners the nearest most urgent work. Returns how many got some.
function Clean.assign(settlement)
    local cleaners = Clean.freeCleaners(settlement)
    if #cleaners == 0 or not Storage.loaded(settlement) then return 0 end
    local jobs = Clean.jobs[settlement.sid] or {}
    local can = Clean.supplies(settlement)
    -- the owners hear once a day what is missing, but only when there is work it holds up
    local wanted = {}
    for _, job in pairs(jobs) do
        if (job.corpses or 0) > 0 then wanted.no_dump = true end
        if job.stain then wanted.no_bleach = true; wanted.no_tool = true end
        if (job.trash or 0) > 0 then wanted.no_bags = true end
    end
    for _, short in ipairs(can.short) do
        if wanted[short] then latch(settlement, short, cleaners[1].name) end
    end
    local given, used = 0, {}
    for _, cleaner in ipairs(cleaners) do
        local sx, sy = ZS.position(ZS.shellFor(cleaner.uid))
        local pick
        for _, row in ipairs(Clean.ready(settlement, sx and { x = sx, y = sy } or nil, can)) do
            if not used[row.job] then pick = row; break end
        end
        if pick == nil then break end
        used[pick.job] = true
        Members.direct(cleaner, Clean.directiveFor(cleaner, pick.job, pick.kind, can))
        given = given + 1
    end
    return given
end

-- the work done -------------------------------------------------------------------------------

local function count(settlement, what, n)
    settlement.economy = settlement.economy or {}
    local day = settlement.economy.cleanDay
    if type(day) ~= "table" or day.day ~= ZS.day() then
        Clean.report(settlement)
        day = { day = ZS.day(), bodies = 0, stains = 0, trash = 0, graffiti = 0 }
        settlement.economy.cleanDay = day
    end
    day[what] = (day[what] or 0) + (n or 1)
end

-- yesterday's work in one journal line
function Clean.report(settlement)
    local day = settlement.economy and settlement.economy.cleanDay
    if type(day) ~= "table" or day.day == ZS.day() then return false end
    settlement.economy.cleanDay = nil
    if (day.bodies or 0) + (day.stains or 0) + (day.trash or 0) + (day.graffiti or 0) == 0 then return false end
    Ledger.journal(settlement.sid, "j_cleaner_day", { bodies = day.bodies or 0, stains = (day.stains or 0) + (day.graffiti or 0),
        trash = day.trash or 0 })
    return true
end

local function forget(settlement, spot, what)
    local jobs = Clean.jobs[settlement.sid]
    local job = jobs and jobs[key(spot.x, spot.y, spot.z)]
    if job == nil then return end
    if what == "corpse" then
        job.corpses = math.max(0, (job.corpses or 1) - 1)
        if job.corpses == 0 then job.since = nil end
    elseif what == "stain" then job.stain = false
    elseif what == "graffiti" then job.graffiti = false
    elseif what == "trash" then job.trash = 0 end
    if (job.corpses or 0) == 0 and not job.stain and not job.graffiti and (job.trash or 0) == 0 then
        jobs[key(spot.x, spot.y, spot.z)] = nil
    end
end

local function practice(member, hours)
    if ZS.Work ~= nil then ZS.Work.practice(member, "clean", hours) else Skills.practice(member, "clean", hours) end
end

local function wash(settlement, member, spot, sq, kind)
    local found = Clean.look(sq)
    if kind == "stain" and not found.stain or kind == "graffiti" and not found.graffiti then
        forget(settlement, spot, kind)
        return false, "target_changed"
    end
    if Clean.tool(settlement) == nil then return false, "no_supplies" end
    local source = Clean.fluidSource(settlement, kind)
    if source == nil then return false, "no_supplies" end
    local ok = kind == "graffiti" and Clean.removeGraffiti(sq) or kind == "stain" and Clean.removeStains(sq)
    if not ok then return false, "operation_failed" end
    Clean.takeFluid(source.item, kind == "graffiti" and Clean.settings.graffitiFluid or Clean.settings.stainFluid)
    forget(settlement, spot, kind)
    if kind == "graffiti" then
        Clean.metrics.graffiti = Clean.metrics.graffiti + 1
        count(settlement, "graffiti")
    else
        Clean.metrics.washed = Clean.metrics.washed + 1
        count(settlement, "stains")
    end
    practice(member, 0.2)
    return true
end

local function sweepTrash(settlement, member, spot, sq)
    local trash = Clean.trashOn(sq)
    if #trash == 0 then forget(settlement, spot, "trash"); return false, "target_changed" end
    settlement.economy = settlement.economy or {}
    local picked = 0
    for _, object in ipairs(trash) do
        if picked >= Clean.settings.trashPerTrip then break end
        if (tonumber(settlement.economy.bagLeft) or 0) <= 0 then
            -- a fresh bag from the storage
            local bag = Clean.bag(settlement)
            if bag == nil then break end
            Storage.remove(bag.container, bag.item)
            settlement.economy.bagLeft = Clean.settings.trashPerBag
        end
        if Clean.removeTrash(sq, object) then
            picked = picked + 1
            settlement.economy.bagLeft = settlement.economy.bagLeft - 1
        end
    end
    if picked == 0 then return false, "no_supplies" end
    if picked >= #trash then forget(settlement, spot, "trash") end
    Clean.metrics.trash = Clean.metrics.trash + picked
    count(settlement, "trash", picked)
    practice(member, 0.1 * picked)
    return true
end

local function pickUp(settlement, member, spot, sq, directive)
    local bodies = Clean.corpsesOn(sq)
    if #bodies == 0 then forget(settlement, spot, "corpse"); return false, "target_changed" end
    if not Clean.dumpReady(settlement) then return false, "no_supplies" end
    local item = Clean.pickCorpse(sq, bodies[1])
    if item == nil then return false, "operation_failed" end
    forget(settlement, spot, "corpse")
    Clean.carrying[member.uid] = { item = item, from = { x = spot.x, y = spot.y, z = spot.z or 0 }, since = ZS.hours() }
    local to = Clean.dumpSpot(settlement)
    Members.direct(member, { kind = "clean", job = "corpse_drop", x = to.x + 0.5, y = to.y + 0.5, z = 0, reach = 2,
        pose = "search_low", poseMs = Clean.settings.dropMs, pace = "walk", spot = to, at = ZS.hours(),
        -- a Smart task goes on with the body: the drop is the work done, not the pick
        smartTask = directive.smartTask, smartIssuedMs = directive.smartTask and ZS.nowMs() or nil })
    return true, "continues"
end

-- puts a carried body down on a square; true when it is back in the world
function Clean.putDown(uid, sq, ox, oy)
    local carried = Clean.carrying[uid]
    if carried == nil or sq == nil then return false end
    if not Clean.dropCorpse(sq, carried.item, ox or 0.5, oy or 0.5) then return false end
    Clean.carrying[uid] = nil
    return true
end

local function dropOff(settlement, member, directive)
    local spot = directive.spot or { x = math.floor(directive.x), y = math.floor(directive.y), z = 0 }
    if not Clean.putDown(member.uid, square(spot.x, spot.y, spot.z), 0.2 + ZS.chance() * 0.6, 0.2 + ZS.chance() * 0.6) then
        return false, "operation_failed"
    end
    Clean.metrics.hauled = Clean.metrics.hauled + 1
    count(settlement, "bodies")
    practice(member, 0.5)
    return true
end

-- the executor is done with a "clean" directive (ZS_Service "done"); true when the
-- work was done (true, "continues": a body was picked up and is on its way)
function Clean.onDone(member, directive, shell)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return false, "unavailable" end
    local job = directive.job
    if job == "corpse_drop" then return dropOff(settlement, member, directive) end
    local spot = directive.spot
    if spot == nil then return false, "operation_failed" end
    local sq = square(spot.x, spot.y, spot.z)
    if sq == nil then return false, "unavailable" end
    if job == "stain" or job == "graffiti" then return wash(settlement, member, spot, sq, job) end
    if job == "trash" then return sweepTrash(settlement, member, spot, sq) end
    if job == "corpse_pick" then return pickUp(settlement, member, spot, sq, directive) end
    return false, "operation_failed"
end

-- A cleaner who stopped carrying (new orders, worn out, gone) puts the body down
-- where they stand, or where it was taken from.
function Clean.settleCarried()
    local dropped = 0
    for _, uid in ipairs(ZS.keys(Clean.carrying)) do
        local carried = Clean.carrying[uid]
        local member = Ledger.member(uid)
        local d = member and member.directive
        local carrying = member ~= nil and member.status == "active" and type(d) == "table" and d.kind == "clean"
            and d.job == "corpse_drop"
        -- no way to the dump: put it down here
        if carrying and ZS.hours() - (carried.since or 0) > Clean.settings.carryHours then
            Members.direct(member, nil)
            carrying = false
        end
        if not carrying then
            local sq
            local sx, sy, sz = ZS.position(ZS.shellFor(uid))
            if sx ~= nil then sq = square(math.floor(sx), math.floor(sy), math.floor(sz or 0)) end
            if sq == nil then sq = square(carried.from.x, carried.from.y, carried.from.z) end
            if Clean.putDown(uid, sq) then
                dropped = dropped + 1
                Clean.metrics.dropped = Clean.metrics.dropped + 1
            elseif ZS.hours() - (carried.since or 0) > Clean.settings.carryLostHours then
                log("body lost", uid)
                Clean.carrying[uid] = nil
            end
        end
    end
    return dropped
end

-- ticks -----------------------------------------------------------------------------------------

-- someone may clean: a cleaner, or anyone the Smart planner may make one
local function hasCleaner(settlement)
    local smart = ZS.Smart ~= nil and ZS.Smart.enabled
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.status == "active" and (member.role == "cleaner" or smart) then return true end
    end
    return false
end

-- a job nobody finished in time (a locked room, no path) waits a few hours
function Clean.expire(settlement)
    local now, expired = ZS.hours(), 0
    local jobs = Clean.jobs[settlement.sid] or {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local d = member.directive
        if type(d) == "table" and d.kind == "clean" and d.job ~= "corpse_drop" and d.smartTask == nil
                and now - (tonumber(d.at) or now) > Clean.settings.jobHours then
            local job = d.spot and jobs[key(d.spot.x, d.spot.y, d.spot.z)]
            if job ~= nil then job.skipUntil = now + Clean.settings.skipHours end
            Members.direct(member, nil)
            expired = expired + 1
        end
    end
    return expired
end

function Clean.settlementTenMinutes(settlement)
    if not hasCleaner(settlement) then return end
    Clean.expire(settlement)
    Clean.sweep(settlement)
    Clean.assign(settlement)
end

function Clean.tenMinutes()
    pcall(Clean.settleCarried)
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Clean.settlementTenMinutes, settlement)
            if not ok then log(sid, err) end
        end
    end
end

function Clean.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then pcall(Clean.report, settlement) end
    end
end

if ZS.Service ~= nil then ZS.Service.directiveDone.clean = Clean.onDone end

return Clean
