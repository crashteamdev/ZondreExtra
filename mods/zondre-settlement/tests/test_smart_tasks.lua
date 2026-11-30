local H = dofile("mods/zondre-settlement/tests/harness.lua")
if not H.alifePresent() then
    describe("smart task planner", function() it("skipped: alife/ sources missing", function() end) end)
    return
end
local function base()
    local t = H.boot({ mode = "server", client = false, sandbox = { SmartNPCEnabled = true, BadActors = 1 } })
    t.owner = t.player("owner", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(t.owner, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.home = t.ZS.Ledger.settlementOf(t.owner)
    t.home.buildings = { stoves = 1, radios = 1, beds = 4, windows = 2, boarded = 0 }
    t.home.economy = { foodDays = 3, waterDays = 3 }
    t.box = H.container({})
    t.windows = { { x = 100, y = 101, z = 0, side = "N", barricaded = false },
        { x = 105, y = 101, z = 0, side = "N", barricaded = false } }
    t.ZS.Storage.adapters.containers = function() return { t.box } end
    t.ZS.Storage.adapters.loaded = function() return true end
    t.ZS.Economy.adapters.waterObjects = function() return {} end
    t.ZS.Economy.adapters.foodValue = function(item) return rawget(item, "food") or 0 end
    t.ZS.Economy.adapters.waterIn = function(item) return rawget(item, "water") or 0 end
    t.ZS.Economy.adapters.takeWater = function(item, litres)
        local got = math.min(item.water or 0, litres); item.water = (item.water or 0) - got; return got
    end
    t.ZS.Buildings.adapters.windows = function() return t.windows end
    t.ZS.Work.adapters.board = function(opening) opening.barricaded = true; return true end
    t.A.Perception.findThreat = function() return t.threat end
    t.AI = t.env.ZondreAI
    t.AI.write = function() return true end
    t.AI.read = function() return nil end
    t.ZS.Recruitment.adapters.hungry = function() return false end
    function t.add(name)
        local uid, shell = t.npc({ x = 104, y = 104, name = name or "Bob" })
        t.ZS.Recruitment.candidate(t.owner, uid, true).regard = 30
        t.ZS.Recruitment.ask(t.owner, t.record(uid), shell)
        local m = t.ZS.Ledger.member(uid)
        m.role, m.bite, m.strike, m.directive, m.run = "idle", nil, nil, nil, nil
        m.needs = { rest = 80, food = 80, water = 80 }; m.lastPos = { x = 104, y = 104, z = 0 }
        t.ZS.Smart.due[uid] = nil
        return m, shell
    end
    t.m, t.shell = t.add()
    function t.stock(kind, n)
        for _ = 1, n or 1 do
            local item = H.item(kind == "plank" and "Base.Plank" or kind == "meds" and "Base.Bandage" or "Base.TinnedBeans",
                { category = kind == "meds" and "Medical" or "Food" })
            if kind == "food" then item.food = 100 end
            if kind == "water" then item.water = 2 end
            t.box:AddItem(item)
        end
        t.ZS.SmartBoard.invalidate(t.home.sid)
    end
    function t.choose(role, m)
        m = m or t.m
        t.ZS.Smart.scene(t.home)
        t.ZS.Smart.due[m.uid] = nil
        t.ZS.Smart.consider(m)
        local slot, job
        for i = 1, 8 do if t.AI.slots[i] and t.AI.slots[i].key == "settlement:" .. m.uid then slot, job = i, t.AI.slots[i] end end
        assert_true(job ~= nil, "model request submitted")
        assert_true(job.choices[role] ~= nil, "role is an available concrete offer: " .. role)
        t.AI.read = function(i) return i == slot and job.id .. "\t" .. role .. "\t0.9\t0.8\tEND" or nil end
        t.AI.cursor = slot - 1; t.advanceMs(500); t.AI.tick()
        assert_true(m.smartTask ~= nil, "actual task accepted")
        return m.smartTask
    end
    function t.finishDirective(m, shell)
        m, shell = m or t.m, shell or t.shell
        local d = m.directive; assert_true(d ~= nil)
        shell.x, shell.y, shell.z = d.x, d.y, d.z
        t.advanceMs((tonumber(d.poseMs) or 0) + 100)
        t.cmd(t.owner, "done", { uid = m.uid, id = d.id })
        return d
    end
    return t
end

describe("concrete smart tasks", function()
    it("boards exactly two reserved windows, consumes four real planks and stops on completion", function()
        local t = base(); t.stock("plank", 4)
        local task = t.choose("builder")
        assert_eq(task.kind, "board_windows"); assert_eq(task.goal, 2)
        assert_eq(t.ZS.SmartBoard.public(t.home.sid).reserved, 2)
        local first = t.finishDirective()
        assert_eq(t.m.smartTask.done, 1); assert_eq(#t.ZS.Work.planks(t.home), 2)
        assert_eq(t.m.directive.window.x, 105)
        t.cmd(t.owner, "done", { uid = t.m.uid, id = first.id }) -- late duplicate must do nothing
        assert_eq(t.m.smartTask.done, 1)
        t.finishDirective()
        assert_nil(t.m.smartTask); assert_nil(t.m.directive); assert_eq(t.m.role, "idle")
        assert_eq(#t.ZS.Work.planks(t.home), 0); assert_eq(t.ZS.Work.metrics.boarded, 2)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
        assert_eq(t.ZS.SmartBoard.public(t.home.sid).reserved, 0)
    end)
    it("does not credit a failed native boarding operation", function()
        local t = base(); t.stock("plank", 4); t.ZS.Work.adapters.board = function() return false end
        t.choose("builder"); t.finishDirective()
        assert_eq(t.ZS.Work.metrics.boarded, 0); assert_eq(#t.ZS.Work.planks(t.home), 4)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].reason, "operation_failed")
        assert_nil(t.m.smartTask)
    end)
    it("stale generation receipts cannot perform boarding or consume stock", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        t.ZS.Members.updateRecord(t.m.uid, function(r) r.generation = r.generation + 1 end)
        t.finishDirective()
        assert_eq(t.ZS.Work.metrics.boarded, 0); assert_eq(#t.ZS.Work.planks(t.home), 4)
        assert_nil(t.m.smartTask)
    end)
    it("a receipt from another floor cannot perform the work", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        local d = t.m.directive; t.shell.x, t.shell.y, t.shell.z = d.x, d.y, 1
        t.advanceMs(d.poseMs + 100)
        t.cmd(t.owner, "done", { uid = t.m.uid, id = d.id })
        assert_eq(t.ZS.Work.metrics.boarded, 0); assert_true(t.m.directive ~= nil)
    end)
    it("standing at a target without an action receipt also times out", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        local d = t.m.directive; t.shell.x, t.shell.y = d.x, d.y
        t.ZS.SmartTasks.poll(t.m); t.advanceMs(61000); t.ZS.SmartTasks.poll(t.m)
        assert_nil(t.m.smartTask); assert_eq(t.m.smartStatus.reason, "no_progress")
    end)
    it("failure memory suppresses the same unreachable target but expires", function()
        local t = base(); t.stock("plank", 4); local task = t.choose("builder")
        t.ZS.Smart.finish(t.m, "failed", "no_progress")
        assert_true(t.ZS.SmartBoard.avoided(t.m, task))
        t.advanceHours(0.6); assert_false(t.ZS.SmartBoard.avoided(t.m, task))
    end)
    it("a failure on the second window remembers that window and partial progress", function()
        local t = base(); t.stock("plank", 4); t.choose("builder"); t.finishDirective()
        local task = t.m.smartTask
        local failedKey = task.targets[2].key
        t.ZS.Smart.finish(t.m, "failed", "no_progress")
        local last = t.m.smartMemory[#t.m.smartMemory]
        assert_eq(last.key, failedKey); assert_eq(last.done, 1); assert_eq(last.goal, 2)
        local choices = t.ZS.Smart.choices(t.m, t.home)
        assert_nil(choices.builder)
    end)
    it("new supplies unlock a retry without waiting out resource failure cooldown", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        t.box.items = {}; t.finishDirective()
        assert_eq(t.m.smartMemory[#t.m.smartMemory].reason, "no_planks")
        t.stock("plank", 4)
        local choices = t.ZS.Smart.choices(t.m, t.home)
        assert_true(choices.builder ~= nil)
    end)
    it("a stalled physical task releases its targets and explains lack of progress", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        t.shell.x, t.shell.y = 109, 107
        t.ZS.SmartTasks.poll(t.m)
        t.advanceMs(61000); t.ZS.SmartTasks.poll(t.m)
        assert_nil(t.m.smartTask); assert_eq(t.m.smartStatus.reason, "no_progress")
        assert_eq(t.ZS.SmartBoard.public(t.home.sid).reserved, 0)
    end)
    it("physical patrol ends only after visiting the circuit points", function()
        local t = base(); local task = t.choose("patrol")
        assert_eq(task.kind, "patrol_route"); assert_true(task.goal > 1)
        for _ = 1, task.goal do t.finishDirective() end
        assert_nil(t.m.smartTask); assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
    end)
    it("rest ends at recovered energy, not after five real minutes", function()
        local t = base(); t.m.needs.rest = 20; t.choose("rest")
        t.advanceMs(301000); t.ZS.Smart.consider(t.m)
        assert_true(t.m.smartTask ~= nil)
        t.m.needs.rest = 60; t.ZS.Smart.consider(t.m)
        assert_nil(t.m.smartTask); assert_eq(t.m.role, "idle")
        assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
    end)
    it("manual work scans do not replace a smart builder's reserved target", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        local d = t.m.directive; t.ZS.Work.builderScan(t.home)
        assert_eq(t.m.directive.id, d.id)
    end)
    it("a player order releases reservations and preserves the player's new role", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        t.cmd(t.owner, "setRole", { uid = t.m.uid, role = "follow" })
        assert_eq(t.m.role, "follow"); assert_nil(t.m.smartTask); assert_nil(t.m.directive)
        assert_eq(t.ZS.SmartBoard.public(t.home.sid).reserved, 0)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].reason, "player_orders")
    end)
    it("rematerialization interrupts, never completes, an old generation's task", function()
        local t = base(); t.stock("plank", 4); t.choose("builder")
        t.ZS.Members.updateRecord(t.m.uid, function(r) r.generation = r.generation + 1 end)
        t.ZS.Smart.consider(t.m)
        assert_nil(t.m.smartTask); assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "interrupted")
    end)
end)

describe("coordination, events and personality", function()
    it("unloaded stores are shown as unknown, not fabricated empty inventory", function()
        local t = base(); t.stock("plank", 4); t.ZS.Storage.adapters.loaded = function() return false end
        local board = t.ZS.SmartBoard.refresh(t.home, true)
        assert_eq(board.blocked.builder, "stores_unavailable")
        local choices = t.ZS.Smart.choices(t.m, t.home)
        assert_nil(choices.builder); assert_nil(choices.cook)
    end)
    it("reserves builder work so another resident cannot duplicate it", function()
        local t = base(); t.stock("plank", 8); local other = t.add("Sam")
        t.choose("builder")
        local choices = t.ZS.Smart.choices(other, t.home)
        assert_nil(choices.builder)
    end)
    it("an urgent patient outranks leisure and promotes a new plan", function()
        local t = base(); local patrol = t.choose("patrol")
        local patient = t.add("Patient"); patient.shellState = { health = 20, maximumHealth = 100 }
        t.stock("meds")
        local board = t.ZS.SmartBoard.refresh(t.home, true)
        assert_eq(board.offers[1].kind, "treat_patient"); assert_eq(board.offers[1].priority, 100)
        t.ZS.Smart.consider(t.m)
        assert_nil(t.m.smartTask); assert_eq(t.m.smartMemory[#t.m.smartMemory].reason, "higher_priority")
    end)
    it("medical work is targeted to one patient and consumes one medical item", function()
        local t = base(); local patient = t.add("Patient"); patient.shellState = { health = 20, maximumHealth = 100 }
        local other = t.add("Other"); other.shellState = { health = 60, maximumHealth = 100 }
        t.stock("meds", 2); t.choose("medic")
        assert_eq(t.m.smartTask.targets[1].uid, patient.uid)
        t.ZS.Work.medicHour(t.home)
        assert_true(patient.shellState.health > 20); assert_eq(other.shellState.health, 60)
        assert_eq(#t.ZS.Buildings.medicalItems(t.home), 1)
        assert_nil(t.m.smartTask); assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
    end)
    it("a failed treatment does not count as completed medical work", function()
        local t = base(); local patient = t.add("Patient"); patient.shellState = { health = 20, maximumHealth = 100 }
        t.stock("meds", 2); t.choose("medic")
        t.ZS.Work.adapters.heal = function() return false end
        t.ZS.Work.medicHour(t.home)
        assert_eq(t.ZS.Work.metrics.treated, 0); assert_eq(patient.shellState.health, 20)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "failed")
    end)
    it("a patient who leaves home is not treated remotely", function()
        local t = base(); local patient, shell = t.add("Patient"); patient.shellState = { health = 20, maximumHealth = 100 }
        t.stock("meds", 2); t.choose("medic"); shell.x, shell.y = 400, 400
        t.ZS.Work.medicHour(t.home)
        assert_eq(#t.ZS.Buildings.medicalItems(t.home), 2); assert_eq(patient.shellState.health, 20)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].reason, "target_changed")
    end)
    it("a supply event makes an idle resident reconsider without the full cooldown", function()
        local t = base(); t.ZS.Smart.scene(t.home)
        t.ZS.Smart.due[t.m.uid] = t.ZS.nowMs() + 60000
        t.ZS.Storage.deliver(t.home, { "Base.Plank", "Base.Plank" })
        t.ZS.Smart.scene(t.home)
        assert_true(t.ZS.Smart.due[t.m.uid] <= t.ZS.nowMs() + 2001)
    end)
    it("a changed need invalidates an outstanding old-context model reply", function()
        local t = base(); t.ZS.Smart.consider(t.m); local job = t.AI.slots[1]
        assert_true(job ~= nil); t.m.needs.rest = 10
        t.ZS.SmartBoard.invalidate(t.home.sid); t.ZS.Smart.scene(t.home)
        assert_nil(t.AI.slots[1]); assert_nil(t.m.smartTask)
    end)
    it("courage and sociability alter task affinity without leaking secret motives", function()
        local t = base(); local B = t.ZS.SmartBoard
        t.m.traits.courage = 10; local timid = B.affinity(t.m, "patrol")
        t.m.traits.courage = 90; assert_true(B.affinity(t.m, "patrol") > timid)
        t.m.traits.sociability = 10; local loner = B.affinity(t.m, "medic")
        t.m.traits.sociability = 90; assert_true(B.affinity(t.m, "medic") > loner)
        t.m.motive = "hidden_traitor"; t.m.bite = nil
        t.ZS.Smart.consider(t.m)
        local text = t.ZS.Smart.public(t.m)
        assert_nil(text.motive); assert_nil(text.traits)
    end)
    it("outcome memory is bounded and survives a disabled startup", function()
        local t = base(); local task = { kind = "board_windows", key = "window", fingerprint = "x" }
        for _ = 1, 20 do t.ZS.SmartBoard.remember(t.m, task, "failed", "no_progress") end
        assert_eq(#t.m.smartMemory, 8)
        t.stock("plank", 4); t.choose("builder")
        t.env.SandboxVars.ZondreSettlement.SmartNPCEnabled = false; t.ZS.Smart.start()
        assert_nil(t.m.smartTask); assert_nil(t.m.directive); assert_eq(t.m.role, "idle")
        assert_eq(#t.m.smartMemory, 8); assert_eq(t.m.smartMemory[8].reason, "restart")
    end)
    it("diagnostics report actual progress, outcomes, blocked work and model outage", function()
        local t = base(); t.stock("plank", 4); t.choose("builder"); t.finishDirective()
        local view = t.ZS.Ledger.publicMember(t.m).smartInfo
        assert_eq(view.task.done, 1); assert_eq(view.task.goal, 2); assert_eq(view.task.kind, "board_windows")
        local board = t.ZS.Ledger.publicTerritory(t.home).smartBoard
        assert_eq(board.blocked.medic, "no_patients")
        t.finishDirective(); view = t.ZS.Ledger.publicMember(t.m).smartInfo
        assert_eq(view.last.result, "completed")
        t.ZS.Smart.scene(t.home); t.advanceMs(2500); t.ZS.Smart.due[t.m.uid] = nil; t.ZS.Smart.consider(t.m)
        local job = t.AI.slots[1]; assert_true(job ~= nil)
        t.advanceMs(16000); t.AI.cursor = 0; t.AI.tick()
        assert_eq(t.ZS.Smart.public(t.m).state, "working")
        assert_eq(t.m.smartTask.decision.source, "board_timeout")
    end)
end)

describe("existing work completion feedback", function()
    it("cooking completes only on an actual food-consuming meal", function()
        local t = base(); t.windows = {}; t.stock("food"); t.choose("cook")
        t.ZS.Economy.mealFor(t.home, t.ZS.Ledger.membersOf(t.home.sid))
        assert_nil(t.m.smartTask); assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
        assert_true(t.ZS.Work.metrics.meals > 0)
    end)
    it("a meal covered by existing food credit does not fabricate new cooking progress", function()
        local t = base(); t.windows = {}; t.stock("food"); t.choose("cook")
        t.home.economy.foodCredit = 1000
        t.ZS.Economy.mealFor(t.home, t.ZS.Ledger.membersOf(t.home.sid))
        assert_true(t.m.smartTask ~= nil); assert_eq(t.m.smartTask.done, 0)
        assert_eq(t.ZS.Work.metrics.meals, 0)
    end)
    it("radio task counts listening even when no rumor is received", function()
        local t = base(); t.windows = {}; t.choose("radio")
        t.ZS.Work.adapters.roll = function() return 1 end
        t.ZS.Work.radioHour(t.home)
        assert_nil(t.m.smartTask); assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
    end)
    it("a vanished crop blocks a task instead of giving fake harvesting credit", function()
        local t = base(); t.windows = {}; local plant = { x = 103, y = 104, z = 0, waterLvl = 10,
            waterNeeded = 60, state = "seeded", hasVegetable = false }
        t.ZS.Farming.probed = true
        t.ZS.Farming.plants = function() return { plant } end
        t.ZS.Farming.findPlant = function() return nil end
        t.stock("water"); t.home.economy.foodDays = 0.1
        t.ZS.Smart.consider(t.m); local job = t.AI.slots[1]; assert_true(job ~= nil)
        t.AI.read = function() return job.id .. "\tfarmer\t0.9\t0.8\tEND" end
        t.AI.cursor = 0; t.advanceMs(500); t.AI.tick()
        assert_nil(t.m.smartTask); assert_eq(t.ZS.Farming.metrics.watered, 0)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "interrupted")
    end)
    it("watering completes only after plant mutation and consumption of water", function()
        local t = base(); t.windows = {}; local plant = { x = 103, y = 104, z = 0, waterLvl = 10,
            waterNeeded = 60, state = "seeded", hasVegetable = false }
        t.ZS.Farming.probed = true; t.ZS.Farming.plants = function() return { plant } end
        t.ZS.Farming.findPlant = function() return plant end
        t.stock("water"); t.home.economy.foodDays = 0.1
        t.choose("farmer"); local _, before = t.ZS.Economy.inventory(t.home)
        t.finishDirective(); local _, after = t.ZS.Economy.inventory(t.home)
        assert_true(after < before); assert_true(plant.waterLvl > 10)
        assert_nil(t.m.smartTask); assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
    end)
end)

-- the cleaner as a Smart job: concrete dirty spots from ZS_Clean, real supplies
local function dirty(t, spots, opts)
    opts = opts or {}
    t.windows = {}
    local C = t.ZS.Clean
    local mess = {}
    t.mess, t.dropped = mess, {}
    for k, v in pairs(spots) do mess[k] = v end
    local function at(sq) return mess[sq:getX() .. "," .. sq:getY() .. "," .. sq:getZ()] end
    C.adapters.look = function(sq)
        local m = at(sq) or {}
        return { corpses = m.corpses or 0, stain = m.stain == true, trash = 0, graffiti = false }
    end
    C.adapters.corpsesOn = function(sq)
        local m, bodies = at(sq), {}
        for i = 1, (m and m.corpses or 0) do bodies[i] = { body = i } end
        return bodies
    end
    C.adapters.removeStains = function(sq) at(sq).stain = false; return true end
    C.adapters.pickCorpse = function(sq) local m = at(sq); m.corpses = m.corpses - 1; return { corpse = true } end
    C.adapters.dropCorpse = function(sq, item) t.dropped[#t.dropped + 1] = { x = sq:getX(), item = item }; return true end
    C.adapters.fluidIn = function(item) return rawget(item, "bleach") or 0 end
    C.adapters.takeFluid = function(item, litres) item.bleach = item.bleach - litres; return litres end
    if opts.supplies ~= false then
        local bottle = H.item("Base.Bleach"); bottle.bleach = 1
        t.bottle = bottle
        t.box:AddItem(bottle); t.box:AddItem(H.item("Base.Mop"))
    end
    if opts.dump then t.cmd(t.owner, "dumpZone", { x1 = 120, y1 = 100, x2 = 124, y2 = 104 }) end
    C.sweep(t.home)
    t.ZS.SmartBoard.invalidate(t.home.sid, true)
end

describe("the cleaner as a smart task", function()
    it("washes the reserved spots with real bleach and stops when they are clean", function()
        local t = base()
        dirty(t, { ["100,105,0"] = { stain = true }, ["101,105,0"] = { stain = true } })
        local task = t.choose("cleaner")
        assert_eq(task.kind, "clean_up"); assert_eq(task.goal, 2)
        assert_eq(t.m.role, "cleaner")
        assert_eq(t.m.directive.kind, "clean"); assert_eq(t.m.directive.smartTask, task.id)
        t.finishDirective()
        assert_eq(t.m.smartTask.done, 1)
        t.finishDirective()
        assert_nil(t.m.smartTask); assert_eq(t.m.role, "idle")
        assert_false(t.mess["100,105,0"].stain); assert_false(t.mess["101,105,0"].stain)
        assert_true(math.abs(t.bottle.bleach - 0.5) < 0.001)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
    end)
    it("a body counts when it reaches the dump, not when it is picked up", function()
        local t = base()
        t.env.SandboxVars.ZondreSettlement.CleanerCorpseDelayHours = 0
        dirty(t, { ["104,110,0"] = { corpses = 1 } }, { dump = true })
        local task = t.choose("cleaner")
        assert_eq(task.goal, 1); assert_eq(task.reason, "bodies_on_base")
        t.finishDirective()
        assert_eq(t.m.smartTask.done, 0)
        assert_eq(t.m.directive.job, "corpse_drop"); assert_eq(t.m.directive.smartTask, task.id)
        t.ZS.Smart.consider(t.m)
        assert_true(t.m.smartTask ~= nil, "carrying the body is part of the task")
        t.finishDirective()
        assert_nil(t.m.smartTask); assert_eq(#t.dropped, 1)
        assert_eq(t.m.smartMemory[#t.m.smartMemory].result, "completed")
    end)
    it("is not offered without supplies, and a manual cleaner leaves reserved spots alone", function()
        local t = base()
        dirty(t, { ["100,105,0"] = { stain = true } }, { supplies = false })
        local _, plans, board = t.ZS.Smart.choices(t.m, t.home)
        assert_nil(plans.cleaner); assert_eq(board.blocked.cleaner, "no_supplies")

        local t2 = base()
        dirty(t2, { ["100,105,0"] = { stain = true } })
        t2.choose("cleaner")
        local other = t2.add("Eve")
        t2.ZS.Members.setRole(other, "cleaner", {}, nil)
        assert_eq(t2.ZS.Clean.assign(t2.home), 0, "the only spot is taken by the smart task")
    end)
end)
