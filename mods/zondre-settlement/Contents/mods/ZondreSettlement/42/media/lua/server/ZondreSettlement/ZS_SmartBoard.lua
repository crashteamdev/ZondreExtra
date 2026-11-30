-- Shared settlement needs, concrete offers, reservations and bounded outcome memory.
if type(isClient) == "function" and isClient() then return end
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Skills"
local ZS = ZondreSettlement
local B = { boards = {}, claims = {}, REFRESH = 5000, DETAILS = 30000, MEMORY = 8 }
ZS.SmartBoard = B

local function pointKey(kind, p)
    return kind .. ":" .. tostring(p.x) .. ":" .. tostring(p.y) .. ":" .. tostring(p.z or 0)
        .. ":" .. tostring(p.side or "")
end
B.pointKey = pointKey
local function number(value, default) return tonumber(value) or default or 0 end

function B.patientAvailable(settlement, member)
    local actor = ProjectALife.ActorRegistry.peek(member.uid)
    local shell = ZS.shellFor(member.uid)
    local x, y = ZS.position(shell)
    return actor ~= nil and actor.lifecycle == "active" and shell ~= nil and ZS.shellAlive(shell)
        and x ~= nil and ZS.Territory.contains(settlement.rects, x, y, 1)
end

function B.invalidate(sid, detail)
    local board = B.boards[sid]
    if board then board.invalid = true; if detail then board.detailsAt = 0 end end
end

local function offer(board, role, kind, priority, reason, targets, goal, context, hours)
    local target = targets and targets[1]
    local key = target and (target.key or pointKey(kind, target)) or (kind .. ":" .. board.sid)
    board.offers[#board.offers + 1] = { role = role, kind = kind, priority = priority, reason = reason,
        targets = targets or {}, goal = goal or 1, key = key, fingerprint = tostring(context or ""),
        hours = hours or 4 }
end

function B.refresh(settlement, force)
    local now, sid = ZS.nowMs(), settlement.sid
    local old = B.boards[sid]
    if not force and old and not old.invalid and now - old.at < B.REFRESH then return old, false end
    local b = settlement.buildings or {}
    local loaded = ZS.Storage.loaded(settlement)
    local food, water = 0, 0
    if ZS.Storage.loaded(settlement) then food, water = ZS.Economy.inventory(settlement) end
    local planks = ZS.Storage.loaded(settlement) and #ZS.Work.planks(settlement) or 0
    local meds = ZS.Storage.loaded(settlement) and #ZS.Buildings.medicalItems(settlement) or 0
    local counts, patients = {}, {}
    for _, m in ipairs(ZS.Ledger.membersOf(sid)) do
        if m.status == "active" then
            if not m.exhausted and m.strike == nil then counts[m.role] = (counts[m.role] or 0) + 1 end
            if m.strike == nil and B.patientAvailable(settlement, m) and ZS.Work.healthShare(m) < ZS.Work.settings.treatBelow then
                patients[#patients + 1] = { uid = m.uid, health = ZS.Work.healthShare(m), key = "patient:" .. m.uid }
            end
        end
    end
    table.sort(patients, function(a, c) if a.health == c.health then return a.uid < c.uid end; return a.health < c.health end)
    local details = old and old.details or { windows = {}, water = {}, harvest = {}, realFarm = false }
    local detailsAt = old and old.detailsAt or 0
    if now - detailsAt >= B.DETAILS or detailsAt == 0 then
        details = { windows = {}, water = {}, harvest = {}, realFarm = ZS.Farming.real() }
        local builder = ProjectALife and ProjectALife.OutpostBuilder
        details.windowAPI = type(ZS.Buildings.adapters.windows) == "function"
            or (builder ~= nil and type(builder.probeBuilding) == "function")
        for _, w in ipairs(ZS.Buildings.windows(settlement)) do
            if not w.barricaded and #details.windows < 16 then
                details.windows[#details.windows + 1] = { x = w.x, y = w.y, z = w.z or 0, side = w.side,
                    key = pointKey("window", w) }
            end
        end
        if details.realFarm then
            local dry, _, ripe = ZS.Farming.jobsFor(settlement)
            for _, p in ipairs(ripe) do if #details.harvest < 16 then
                local row = ZS.copy(p); row.key = pointKey("plant", p); details.harvest[#details.harvest + 1] = row
            end end
            for _, p in ipairs(dry) do if #details.water < 16 then
                local row = ZS.copy(p); row.key = pointKey("plant", p); details.water[#details.water + 1] = row
            end end
        end
        detailsAt = now
    end
    local board = { sid = sid, at = now, detailsAt = detailsAt, details = details, offers = {}, blocked = {},
        loaded = loaded,
        counts = counts, food = food, water = water, planks = planks, meds = meds, patients = #patients,
        foodDays = number(settlement.economy and settlement.economy.foodDays, 0),
        waterDays = number(settlement.economy and settlement.economy.waterDays, 0) }
    board.criticalPatients = 0
    board.worstPatientHealth = patients[1] and ZS.round(patients[1].health * 100) or 100
    for _, patient in ipairs(patients) do if patient.health < 0.4 then board.criticalPatients = board.criticalPatients + 1 end end
    local residents = math.max(1, #ZS.Ledger.membersOf(sid))
    local dailyFood, dailyWater = ZS.getNumber("FoodPerMemberPerDay") * residents, ZS.getNumber("WaterPerMemberPerDay") * residents
    -- React to deliveries immediately instead of waiting for the hourly economy cache.
    local economy = settlement.economy or {}
    board.foodDays = dailyFood > 0 and math.max(0, food + number(economy.foodCredit) - number(economy.foodDebt)) / dailyFood or 999
    board.waterDays = dailyWater > 0 and math.max(0, water + number(economy.waterCredit) - number(economy.waterDebt)) / dailyWater or 999
    local claims = B.claims[sid] or {}
    local taken = {}
    for key in pairs(claims) do taken[key] = true end
    for _, m in ipairs(ZS.Ledger.membersOf(sid)) do
        local d = m.directive
        if d and d.window then taken[pointKey("window", d.window)] = true end
        if d and d.plant then taken[pointKey("plant", d.plant)] = true end
    end
    local function free(targets, limit)
        local result = {}
        for _, p in ipairs(targets) do if not taken[p.key] and #result < (limit or 1) then result[#result + 1] = ZS.copy(p) end end
        return result
    end
    local urgentFood = board.foodDays < 1 and 85 or 50
    if #patients > 0 and meds > 0 then
        local target = free(patients, 1)
        if #target > 0 then offer(board, "medic", "treat_patient", patients[1].health < 0.4 and 100 or 80,
            "injured_resident", target, 1, meds .. ":" .. ZS.round(target[1].health * 100), 3) end
    else board.blocked.medic = #patients == 0 and "no_patients" or "no_meds" end
    if planks >= ZS.Work.settings.planksPerWindow and #details.windows > 0 then
        local targets = free(details.windows, math.min(2, math.floor(planks / ZS.Work.settings.planksPerWindow)))
        if #targets > 0 then offer(board, "builder", "board_windows", 70, "exposed_windows", targets,
            #targets, planks .. ":" .. #details.windows, 3) end
    else board.blocked.builder = planks < ZS.Work.settings.planksPerWindow and "no_planks"
        or not details.windowAPI and "window_api_unavailable" or "no_windows" end
    if details.realFarm then
        local harvest, dry = free(details.harvest, 1), free(details.water, 1)
        if #harvest > 0 then offer(board, "farmer", "harvest_crop", urgentFood + 5, "ripe_crop", harvest, 1,
            #details.harvest .. ":" .. tostring(harvest[1].key), 3)
        elseif #dry > 0 and water >= ZS.Farming.settings.waterLitres then
            offer(board, "farmer", "water_crop", urgentFood, "dry_crop", dry, 1,
                ZS.round(water) .. ":" .. tostring(dry[1].key), 3)
        else board.blocked.farmer = #dry > 0 and "no_water" or "no_crops" end
    elseif #(settlement.farmPlots or {}) > 0 and ZS.getNumber("AbstractFarmYield") > 0 then
        -- The existing abstract farm actually yields once at 18:00, not every AI decision.
        offer(board, "farmer", "farm_batch", urgentFood, "food_supply", {}, 1,
            ZS.Territory.totalArea(settlement.farmPlots) .. ":" .. ZS.day(), ((18 - ZS.hourOfDay()) % 24) + 2)
    else board.blocked.farmer = "no_crops" end
    if number(b.stoves) > 0 and food > 0 and ZS.get("Economy") ~= false then
        offer(board, "cook", "prepare_meal", board.foodDays < 1 and 65 or 45, "meal_due", {}, 1,
            ZS.round(food) .. ":" .. number(b.stoves), 13)
    else board.blocked.cook = number(b.stoves) <= 0 and "no_stove" or "no_food" end
    if number(b.radios) > 0 then
        offer(board, "radio", "radio_watch", 25, "radio_information", {}, 1, number(b.radios),
            ZS.hourOfDay() < 6 and 7 - ZS.hourOfDay() or 2)
    else board.blocked.radio = "no_radio" end
    -- the cleaner: concrete dirty spots (ZS_Clean keeps them), bodies first
    if ZS.Clean ~= nil and loaded then
        local ready, targets, bodies = ZS.Clean.ready(settlement), {}, 0
        for _, row in ipairs(ready) do
            if row.kind == "corpse" then bodies = bodies + 1 end
            local p = { x = row.job.x, y = row.job.y, z = row.job.z or 0 }
            p.key = ZS.Clean.boardKey(p)
            if not taken[p.key] and #targets < 3 then targets[#targets + 1] = p end
        end
        if #targets > 0 then
            offer(board, "cleaner", "clean_up", bodies > 0 and 55 or 30, bodies > 0 and "bodies_on_base" or "dirty_base",
                targets, #targets, #ready .. ":" .. bodies, 3)
        else
            local mess = tonumber(settlement.mess and settlement.mess.total) or 0
            board.blocked.cleaner = (mess > 0 or #ready > 0) and "no_supplies" or "nothing_to_clean"
        end
    end
    local guards = 0
    for _, m in ipairs(ZS.Ledger.membersOf(sid)) do if m.status == "active" and ZS.Roles.watching(m) then guards = guards + 1 end end
    local route = ZS.Territory.perimeterRoute(settlement.rects, 1, 0)
    if guards < 2 and #route > 0 then
        local targets = {}
        for i = 1, math.min(4, #route) do
            local p = ZS.copy(route[i]); p.key = "patrol:" .. sid .. ":" .. i; targets[#targets + 1] = p
        end
        offer(board, "patrol", "patrol_route", guards == 0 and 60 or 35, "insufficient_watch", targets, #targets,
            #route .. ":" .. tostring(ZS.isNight()), 4)
    end
    local rain = 0; pcall(function() rain = getClimateManager():getRainIntensity() end)
    if not loaded then
        local resourceRoles = { medic = true, builder = true, farmer = true, cook = true, cleaner = true }
        for role in pairs(resourceRoles) do board.blocked[role] = "stores_unavailable" end
        for i = #board.offers, 1, -1 do if resourceRoles[board.offers[i].role] then table.remove(board.offers, i) end end
    end
    board.weather = number(rain) > 0.4 and "rain" or "clear"
    table.sort(board.offers, function(a, c) if a.priority == c.priority then return a.role < c.role end; return a.priority > c.priority end)
    local signature = { tostring(loaded), tostring(ZS.isNight()), board.weather, tostring(settlement.raid and settlement.raid.stage or "none"),
        tostring(ZS.round(food)), tostring(ZS.round(water)), tostring(planks), tostring(meds) }
    for _, m in ipairs(ZS.Ledger.membersOf(sid)) do
        signature[#signature + 1] = m.uid .. ":" .. tostring(m.status) .. ":" .. math.floor(number(m.needs and m.needs.rest, 80) / 10)
            .. ":" .. math.floor(ZS.Work.healthShare(m) * 10)
    end
    for _, role in ipairs(ZS.Roles.LIST) do signature[#signature + 1] = role .. ":" .. tostring(counts[role] or 0) end
    for _, plan in ipairs(board.offers) do
        signature[#signature + 1] = plan.key .. ":" .. plan.fingerprint
        for _, p in ipairs(plan.targets) do signature[#signature + 1] = p.key .. ":" .. tostring(p.x or p.uid) .. ":" .. tostring(p.y or "") end
    end
    for _, role in ipairs(ZS.keys(board.blocked)) do signature[#signature + 1] = role .. ":" .. board.blocked[role] end
    board.signature = table.concat(signature, "|")
    local changed = old == nil or old.signature ~= board.signature
    board.revision = (old and old.revision or 0) + (changed and 1 or 0)
    B.boards[sid] = board
    return board, changed
end

local QUOTA = { patrol = 2, farmer = 2, builder = 1, medic = 1, cook = 1, radio = 1, cleaner = 1 }
function B.remember(member, task, result, reason)
    local memory = type(member.smartMemory) == "table" and member.smartMemory or {}
    local failures = 0
    for _, row in ipairs(memory) do if row.key == task.key and row.result == "failed" then failures = failures + 1 end end
    local fingerprint = task.fingerprint
    local currentTarget = task.targets and task.targets[task.index or 1]
    local key = result == "failed" and currentTarget and currentTarget.key or task.key
    local settlement = ZS.Ledger.settlement(member.sid)
    if result == "failed" and settlement then
        -- Remember the FAILED conditions, so replenishment immediately unlocks retry.
        if task.kind == "board_windows" then
            local exposed = 0
            for _, w in ipairs(ZS.Buildings.windows(settlement)) do if not w.barricaded then exposed = exposed + 1 end end
            fingerprint = #ZS.Work.planks(settlement) .. ":" .. exposed
        elseif task.kind == "water_crop" then
            local _, water = ZS.Economy.inventory(settlement)
            fingerprint = ZS.round(water) .. ":" .. tostring(task.targets[1] and task.targets[1].key or "")
        elseif task.kind == "treat_patient" then
            local patient = task.targets[1] and ZS.Ledger.member(task.targets[1].uid)
            fingerprint = #ZS.Buildings.medicalItems(settlement) .. ":" .. ZS.round(patient and ZS.Work.healthShare(patient) * 100 or 100)
        end
    end
    memory[#memory + 1] = { kind = task.kind, key = key, fingerprint = fingerprint, result = result,
        done = task.done, goal = task.goal, decision = ZS.copy(task.decision),
        reason = reason, atHours = ZS.hours(), retryHours = ZS.hours() + math.min(6, 0.5 * 2 ^ math.min(4, failures)) }
    while #memory > B.MEMORY do table.remove(memory, 1) end
    member.smartMemory = memory
    if task.decision and ZondreAI and ZondreAI.outcome then
        local d = task.decision
        ZondreAI.outcome({ id = d.id, kind = d.kind, action = d.action,
            baseline = d.baseline, model_choice = d.model_choice, source = d.source,
            result = result, reason = reason or "unknown", done = task.done or 0, goal = task.goal or 0 })
    end
end

function B.avoided(member, plan)
    for i = #(member.smartMemory or {}), 1, -1 do
        local row = member.smartMemory[i]
        if row.key == plan.key then
            return row.result == "failed" and row.fingerprint == plan.fingerprint and ZS.hours() < row.retryHours
        end
    end
    return false
end

function B.affinity(member, role)
    local tr = member.traits or {}
    local courage, social, diligence = number(tr.courage, 50), number(tr.sociability, 50), number(tr.diligence, 50)
    local pref = diligence
    if role == "patrol" then pref = courage * 0.8 + diligence * 0.2 end
    if role == "medic" or role == "cook" then pref = social * 0.6 + diligence * 0.4 end
    if role == "rest" then pref = 100 - number(member.needs and member.needs.rest, 80) end
    local skill = ZS.Roles.skill[role]
    return ZS.round(ZS.clamp(pref * 0.55 + (skill and ZS.Skills.of(member, skill) or pref) * 0.45, 0, 100))
end

function B.offersFor(member, board)
    local plans = {}
    local rest = number(member.needs and member.needs.rest, 80)
    if rest < 60 and ZS.get("Fatigue") ~= false then
        plans.rest = { role = "rest", kind = "recover", key = "recover:" .. member.uid, targets = {}, goal = 60,
            priority = rest < 30 and 100 or 55, reason = "low_energy", fingerprint = "rest", hours = 8 }
        plans.rest.affinity = B.affinity(member, "rest")
        plans.rest.fitScore = plans.rest.priority * 0.7 + plans.rest.affinity * 0.3
    end
    if rest < 30 then return plans end
    local top = board.offers[1] and board.offers[1].priority or 0
    local ranked = {}
    for _, p in ipairs(board.offers) do
        local claimed = false
        for _, target in ipairs(p.targets) do
            if (B.claims[board.sid] or {})[target.key] then claimed = true end
        end
        if (board.counts[p.role] or 0) < (QUOTA[p.role] or 1) and not claimed and not B.avoided(member, p)
                and p.priority >= top - (top >= 90 and 15 or 40) then
            local plan = ZS.copy(p)
            plan.affinity = B.affinity(member, p.role)
            plan.fitScore = plan.priority * 0.7 + plan.affinity * 0.3
            ranked[#ranked + 1] = plan
        end
    end
    table.sort(ranked, function(a, c) if a.fitScore == c.fitScore then return a.role < c.role end; return a.fitScore > c.fitScore end)
    -- Character affects the shortlist, not just the text of a model request.
    for i = 1, math.min(3, #ranked) do plans[ranked[i].role] = ranked[i] end
    return plans
end

function B.claim(member, task)
    local claims = B.claims[member.sid] or {}
    for _, p in ipairs(task.targets) do if claims[p.key] and claims[p.key] ~= member.uid then return false end end
    for _, p in ipairs(task.targets) do claims[p.key] = member.uid end
    B.claims[member.sid] = claims
    B.invalidate(member.sid)
    return true
end
function B.release(member)
    local claims = B.claims[member.sid] or {}
    for key, uid in pairs(claims) do if uid == member.uid then claims[key] = nil end end
    B.invalidate(member.sid)
end

function B.public(sid)
    local board = B.boards[sid]
    if not board then return nil end
    local view = { revision = board.revision, priorities = {}, blocked = ZS.copy(board.blocked), reserved = 0 }
    for i = 1, math.min(4, #board.offers) do
        local p = board.offers[i]; view.priorities[i] = { kind = p.kind, priority = p.priority, reason = p.reason }
    end
    for _ in pairs(B.claims[sid] or {}) do view.reserved = view.reserved + 1 end
    return view
end
return B
