-- The work of the base (hourly, server): the new roles, practice and fatigue.
--
--   medic     treats the hurt with the storage's medical supplies (better in an
--             infirmary) and may notice a hidden bite on a check-up;
--   cook      needs a stove: the same food goes further and meals lift the mood;
--   builder   boards up the territory's windows with planks from the storage;
--   radio     needs a radio: listens to the air for rumors and raiders' chatter;
--   watch     the night watchman: sleeps by day, keeps watch at night, raises the alarm.
-- Every role trains its skill (ZS_Skills); work tires and rest restores
-- (member.needs.rest). Someone worked to exhaustion drops their tools and sleeps
-- until rested (member.exhausted), whatever their orders say.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Skills"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Storage"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Buildings"

local ZS = ZondreSettlement
local Roles = ZS.Roles
local Skills = ZS.Skills
local Ledger = ZS.Ledger
local Members = ZS.Members
local Storage = ZS.Storage
local Memories = ZS.Memories
local Buildings = ZS.Buildings
local Work = ZS.Work or { adapters = {},
    metrics = { treated = 0, bites = 0, meals = 0, boarded = 0, heard = 0, alarms = 0, exhausted = 0, skillUps = 0 } }
ZS.Work = Work

Work.settings = {
    tiredBelow = 30, exhaustedBelow = 12, restedAt = 60,
    treatBelow = 0.85,          -- health share that needs a medic
    treatHeal = 0.25,           -- health share one treatment gives (x skill)
    biteCheck = 0.12, biteCheckInfirmary = 0.25,
    cookSaving = 0.25,          -- share of food a good cook saves (x skill)
    planksPerWindow = 2, boardMs = 6000,
    radioChance = 0.03, chatterChance = 0.10,
    alarmDefense = 1.5,
}

local function roll()
    if type(Work.adapters.roll) == "function" then return Work.adapters.roll() end
    return ZS.chance()
end

local function bad(member) return ZS.Loyalty ~= nil and ZS.Loyalty.bad(member) end

local function say(member, key, vars)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, key, vars) end
end

-- on the job: present, not worn out, not on a run
function Work.onJob(member, role)
    return member.status == "active" and member.role == role and not member.exhausted
        and (member.run == nil or not member.run.offline)
        and (ZS.Smart == nil or ZS.Smart.workAllowed(member))
end

function Work.workers(settlement, role)
    local result = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if Work.onJob(member, role) then result[#result + 1] = member end
    end
    return result
end

-- the best of them at it
function Work.best(settlement, role)
    local skill = Roles.skill[role]
    local best, bestValue
    for _, member in ipairs(Work.workers(settlement, role)) do
        local value = Skills.efficiency(member, skill)
        if best == nil or value > bestValue then best, bestValue = member, value end
    end
    return best, bestValue or 0
end

-- practice ---------------------------------------------------------------------------------

-- settlers from before skills existed get theirs from who they were
function Work.ensureSkills(member)
    if member.skills ~= nil then return member.skills end
    member.skills = Skills.roll(member.identitySeed or member.uid, member.register, member.temperament)
    return member.skills
end

function Work.practice(member, skill, hours)
    local level = Skills.practice(member, skill, hours)
    if level ~= nil and level ~= "novice" then
        Work.metrics.skillUps = Work.metrics.skillUps + 1
        Ledger.journal(member.sid, "j_skill_" .. level, { name = member.name, skill = skill })
    end
    return level
end

-- fatigue -----------------------------------------------------------------------------------

function Work.fatigueOn() return ZS.get("Fatigue") ~= false end

function Work.tiredness(member)
    local rest = tonumber(member.needs and member.needs.rest) or 80
    if member.exhausted or rest < Work.settings.exhaustedBelow then return "exhausted" end
    if rest < Work.settings.tiredBelow then return "tired" end
    return nil
end

-- one hour of work or rest (from the economy's hour, so it freezes with it)
function Work.fatigueHour(member, settlement, night)
    if not Work.fatigueOn() then return end
    member.needs = member.needs or {}
    local rest = tonumber(member.needs.rest) or 80
    local away = member.status == "away" or (member.run ~= nil and member.run.offline == true)
    local delta = Roles.restDelta(member, night, away)
    if delta > 0 then
        -- a bed for everyone sleeps better
        local b = Buildings.of(settlement)
        local members = math.max(1, #Ledger.membersOf(settlement.sid))
        if (tonumber(b.beds) or 0) < members then delta = delta * 0.7 end
    end
    member.needs.rest = ZS.clamp(rest + delta, 0, 100)
    local before = member.exhausted
    if not member.exhausted and Roles.work[member.role or ""] and member.needs.rest < Work.settings.exhaustedBelow
            and member.status == "active" and not away and member.strike == nil then
        member.exhausted = true
        member.directive = nil
        Work.metrics.exhausted = Work.metrics.exhausted + 1
        Ledger.journal(member.sid, "j_exhausted", { name = member.name })
        Memories.add(member, "overworked")
        say(member, "exhausted")
    elseif member.exhausted and member.needs.rest >= Work.settings.restedAt then
        member.exhausted = nil
        say(member, "rested")
    end
    if before ~= member.exhausted then
        Members.sync(member)
        Ledger.touchMember(member.uid)
    end
end

-- morale lost to tiredness (ZS_Economy.morale)
function Work.moralePenalty(member)
    if not Work.fatigueOn() then return 0 end
    local rest = tonumber(member.needs and member.needs.rest) or 80
    return math.max(0, 35 - rest) * 0.4
end

-- medic -------------------------------------------------------------------------------------

function Work.healthShare(member)
    local state = member.shellState
    if type(state) == "table" and tonumber(state.health) and tonumber(state.maximumHealth)
            and state.maximumHealth > 0 then
        return ZS.clamp(state.health / state.maximumHealth, 0, 1)
    end
    if tonumber(member.hp) then return ZS.clamp(member.hp, 0, 1) end
    return 1
end

-- treats one patient: the shell when it is loaded, else the A-Life record
function Work.heal(patient, share)
    if type(Work.adapters.heal) == "function" then return Work.adapters.heal(patient, share) end
    local shell = ZS.shellFor(patient.uid)
    local health = ProjectALife and ProjectALife.Health
    if shell ~= nil then
        if health ~= nil and type(health.heal) == "function" then pcall(health.heal, shell) end
        local sim = ProjectALife.ShellSimulation
        pcall(function()
            local maximum = sim.maximumFor(shell)
            local now = tonumber(sim.trueHealth(shell)) or 0
            sim.setHealth(shell, math.min(maximum, now + maximum * share))
        end)
    end
    Members.updateRecord(patient.uid, function(record)
        local memory = type(record.memory) == "table" and record.memory or {}
        local state = memory.shellState
        if type(state) == "table" and tonumber(state.health) and tonumber(state.maximumHealth) then
            state.health = math.min(state.maximumHealth, state.health + state.maximumHealth * share)
        end
    end)
    local state = patient.shellState
    if type(state) == "table" and tonumber(state.health) and tonumber(state.maximumHealth) then
        state.health = math.min(state.maximumHealth, state.health + state.maximumHealth * share)
    end
    return true
end

function Work.medicHour(settlement)
    local medic, eff = Work.best(settlement, "medic")
    if medic == nil then return 0 end
    local b = Buildings.of(settlement)
    if (b.generatorsOn or 0) > 0 then eff = eff * 1.1 end
    local patients = {}
    local smart = medic.smartTask
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.status == "active" and member.strike == nil and Work.healthShare(member) < Work.settings.treatBelow then
            if smart == nil or (smart.targets[1] and smart.targets[1].uid == member.uid
                    and ZS.SmartBoard.patientAvailable(settlement, member)) then patients[#patients + 1] = member end
        end
    end
    table.sort(patients, function(a, c) return Work.healthShare(a) < Work.healthShare(c) end)
    local treated = 0
    local slots = b.infirmary and 2 or 1
    local supplies = Storage.loaded(settlement) and Buildings.medicalItems(settlement) or {}
    if smart ~= nil and #supplies == 0 then
        ZS.Smart.finish(medic, "failed", "no_meds")
        return 0
    end
    if smart ~= nil and #patients == 0 then
        ZS.Smart.finish(medic, "interrupted", "target_changed")
        return 0
    end
    for _, patient in ipairs(patients) do
        if treated >= slots then break end
        local share = Work.settings.treatHeal * eff
        local row = table.remove(supplies, 1)
        if row ~= nil then
            Storage.remove(row.container, row.item)
        else
            -- bare hands: rest, water, a clean rag
            share = share * 0.4
            settlement.economy = settlement.economy or {}
            if settlement.economy.noMedsDay ~= ZS.day() then
                settlement.economy.noMedsDay = ZS.day()
                Ledger.journal(settlement.sid, "j_medic_no_supplies", { name = medic.name })
            end
        end
        if not Work.heal(patient, share) then
            if smart ~= nil then ZS.Smart.finish(medic, "failed", "operation_failed") end
            break
        end
        treated = treated + 1
        Work.metrics.treated = Work.metrics.treated + 1
        if patient ~= medic then Memories.add(patient, "treated", { name = medic.name }) end
        patient.treatedNote = patient.treatedNote or -1000
        if ZS.hours() - patient.treatedNote >= 12 then
            patient.treatedNote = ZS.hours()
            Ledger.journal(settlement.sid, "j_medic_treated", { name = medic.name, patient = patient.name })
        end
        Work.practice(medic, "medic", 1)
        if smart ~= nil then ZS.Smart.workDone(medic, "treat_patient", 1); break end
    end
    if smart ~= nil then return treated end
    -- a daily look at everyone: a hidden bite may not stay hidden
    settlement.economy = settlement.economy or {}
    if ZS.Infection ~= nil and ZS.Infection.enabled()
            and (settlement.economy.checkupDay or -1) ~= ZS.day() and math.floor(ZS.hourOfDay()) >= 9 then
        settlement.economy.checkupDay = ZS.day()
        local p = (b.infirmary and Work.settings.biteCheckInfirmary or Work.settings.biteCheck) * eff
        for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
            if member ~= medic and member.bite ~= nil and not member.bite.known and member.status == "active"
                    and roll() < p then
                Work.metrics.bites = Work.metrics.bites + 1
                ZS.Infection.reveal(member, "found", medic.name)
            end
        end
        Work.practice(medic, "medic", 0.3)
    end
    return treated
end

-- cook ---------------------------------------------------------------------------------------

-- the share of a meal's food the cook saves, and who cooked (ZS_Economy.mealFor)
function Work.cookSaving(settlement)
    local cook, eff = Work.best(settlement, "cook")
    if cook == nil then return 0, nil end
    if not Buildings.has(settlement, "stoves") then
        settlement.economy = settlement.economy or {}
        if settlement.economy.noStoveDay ~= ZS.day() then
            settlement.economy.noStoveDay = ZS.day()
            Ledger.journal(settlement.sid, "j_cook_no_stove", { name = cook.name })
        end
        return 0, nil
    end
    return ZS.clamp(Work.settings.cookSaving * eff, 0, 0.4), cook
end

function Work.onMealCooked(cook, consumedFood)
    if cook.smartTask ~= nil and (tonumber(consumedFood) or 0) <= 0 then return end
    Work.metrics.meals = Work.metrics.meals + 1
    Work.practice(cook, "cook", 1)
    if ZS.Smart ~= nil then ZS.Smart.workDone(cook, "prepare_meal", 1) end
end

-- builder -----------------------------------------------------------------------------------

local function planks(settlement)
    local result = {}
    for _, container in ipairs(Storage.containers(settlement)) do
        for _, item in ipairs(Storage.items(container)) do
            if tostring(ZS.call(item, "getFullType") or "") == "Base.Plank" then
                result[#result + 1] = { item = item, container = container }
            end
        end
    end
    return result
end
Work.planks = planks

local function freeBuilders(settlement)
    local result = {}
    local registry = ProjectALife and ProjectALife.ActorRegistry
    for _, member in ipairs(Work.workers(settlement, "builder")) do
        local record = registry and registry.peek(member.uid)
        if member.directive == nil and member.smartTask == nil and record ~= nil and record.lifecycle == "active" then
            result[#result + 1] = member
        end
    end
    return result
end

function Work.builderScan(settlement)
    local builders = freeBuilders(settlement)
    if #builders == 0 or not Storage.loaded(settlement) then return 0 end
    local stock = #planks(settlement)
    local per = Work.settings.planksPerWindow
    if stock < per then
        settlement.economy = settlement.economy or {}
        if settlement.economy.noPlanksDay ~= ZS.day() then
            settlement.economy.noPlanksDay = ZS.day()
            Ledger.journal(settlement.sid, "j_builder_no_planks", { name = builders[1].name })
        end
        return 0
    end
    local taken = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local d = member.directive
        if d ~= nil and d.kind == "build" and d.window ~= nil then taken[d.window.x .. "," .. d.window.y .. "," .. d.window.side] = true end
    end
    local windows = Buildings.windows(settlement)
    local given = 0
    local workbench = Buildings.has(settlement, "workbenches")
    for _, builder in ipairs(builders) do
        if stock < per then break end
        local job
        for _, opening in ipairs(windows) do
            local key = opening.x .. "," .. opening.y .. "," .. tostring(opening.side)
            if not opening.barricaded and not taken[key] then job = opening; taken[key] = true; break end
        end
        if job == nil then break end
        stock = stock - per
        given = given + 1
        local eff = Skills.efficiency(builder, "build") * (workbench and 1.25 or 1)
        Members.direct(builder, { kind = "build", x = job.x + 0.5, y = job.y + 0.5, z = job.z or 0, reach = 2.2,
            pose = "board_up", poseMs = math.floor(Work.settings.boardMs / math.max(0.4, eff)),
            window = { x = job.x, y = job.y, z = job.z or 0, side = job.side } })
    end
    return given
end

-- the window behind a directive, looked up again at the moment of work
function Work.windowAt(settlement, spot)
    for _, opening in ipairs(Buildings.windows(settlement)) do
        if opening.x == spot.x and opening.y == spot.y and (opening.z or 0) == (spot.z or 0)
                and tostring(opening.side) == tostring(spot.side) then
            return opening
        end
    end
    return nil
end

function Work.board(opening, shell, count)
    if type(Work.adapters.board) == "function" then return Work.adapters.board(opening, shell, count) end
    local done = false
    pcall(function()
        if IsoBarricade == nil or type(IsoBarricade.AddBarricadeToObject) ~= "function" then return end
        local barricade = IsoBarricade.AddBarricadeToObject(opening.object, shell)
        if barricade == nil then return end
        for _ = 1, count do barricade:addPlank(nil, nil) end
        pcall(function() barricade:transmitCompleteItemToClients() end)
        done = true
    end)
    return done
end

function Work.onBuildDone(member, directive, shell)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil or directive.window == nil then return false, "target_changed" end
    local opening = Work.windowAt(settlement, directive.window)
    if opening == nil or opening.barricaded then return false, "target_changed" end
    local stock = planks(settlement)
    local per = Work.settings.planksPerWindow
    if #stock < per then return false, "no_planks" end
    if not Work.board(opening, shell, per) then return false, "operation_failed" end
    for i = 1, per do Storage.remove(stock[i].container, stock[i].item) end
    Work.metrics.boarded = Work.metrics.boarded + 1
    local b = Buildings.of(settlement)
    b.boarded = (tonumber(b.boarded) or 0) + 1
    Ledger.journal(settlement.sid, "j_builder_boarded", { name = member.name })
    Work.practice(member, "build", 1)
    Ledger.touchTerritory(settlement.sid)
    return true
end

-- radio ----------------------------------------------------------------------------------------

function Work.radioHour(settlement)
    local hour = math.floor(ZS.hourOfDay())
    if hour < 6 then return nil end
    local operator, eff = Work.best(settlement, "radio")
    if operator == nil then return nil end
    if not Buildings.has(settlement, "radios") then
        settlement.economy = settlement.economy or {}
        if settlement.economy.noRadioDay ~= ZS.day() then
            settlement.economy.noRadioDay = ZS.day()
            Ledger.journal(settlement.sid, "j_radio_none", { name = operator.name })
        end
        return nil
    end
    Work.practice(operator, "radio", 1)
    if ZS.Smart ~= nil then ZS.Smart.workDone(operator, "radio_watch", 1) end
    if Buildings.has(settlement, "generatorsOn") then eff = eff * 1.3 end
    -- raiders talk on the air too
    local raid = settlement.raid
    if type(raid) == "table" and raid.stage ~= "active" and not raid.spotted and ZS.Raids ~= nil
            and roll() < Work.settings.chatterChance * eff then
        Work.metrics.heard = Work.metrics.heard + 1
        Ledger.journal(settlement.sid, "j_radio_chatter", { name = operator.name })
        ZS.Raids.spot(settlement, raid, operator.name)
        return "chatter"
    end
    if ZS.Stories ~= nil and roll() < Work.settings.radioChance * eff then
        local rumor = ZS.Stories.hear(settlement, "radio", operator.name)
        if rumor ~= nil then
            Work.metrics.heard = Work.metrics.heard + 1
            return "rumor"
        end
    end
    return nil
end

-- watch ------------------------------------------------------------------------------------------

-- the best one keeping watch right now (guards, patrols, the watchman at night)
function Work.lookout(settlement, night)
    local best, bestEff
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.status == "active" and Roles.watching(member, night) and not bad(member) then
            local eff = Skills.efficiency(member, "guard")
            if best == nil or eff > bestEff then best, bestEff = member, eff end
        end
    end
    return best, bestEff or 0
end

-- chance a lookout adds to spotting watchers in an hour (ZS_Raids.watchHour)
function Work.spotBonus(settlement)
    local night = ZS.isNight()
    local p = 0
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        if member.status == "active" and Roles.watching(member, night) and not bad(member) then
            local eff = Skills.efficiency(member, "guard")
            p = p + 0.12 * eff
            -- someone who stays awake for exactly this
            if member.role == "watch" then p = p + 0.08 * eff end
        end
    end
    return p
end

-- The raid starts: whoever keeps watch sees them coming (ZS_Raids.launch).
function Work.onRaidLaunch(settlement, raid)
    local lookout = Work.lookout(settlement, ZS.isNight())
    if lookout == nil then return false end
    raid.alarm = lookout.name
    Work.metrics.alarms = Work.metrics.alarms + 1
    local dir = ZS.Spawner ~= nil and ZS.Spawner.compass(raid.angle) or nil
    Ledger.journal(settlement.sid, "j_watch_alarm", { name = lookout.name, dir = dir })
    say(lookout, "watch_alarm", { dir = dir })
    Work.practice(lookout, "guard", 1)
    return true
end

-- what keeping watch adds to a far fight (ZS_Raids.balance)
function Work.raidDefense(settlement, raid)
    local d = Buildings.defense(settlement)
    if raid ~= nil and raid.alarm ~= nil then d = d + Work.settings.alarmDefense end
    return d
end

-- ticks ------------------------------------------------------------------------------------------

local PRACTICE = { guard = true, patrol = true, farmer = true }

function Work.settlementHour(settlement)
    local economy = settlement.economy or {}
    if economy.frozen or ZS.get("Economy") == false then return end
    local night = ZS.isNight()
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        Work.ensureSkills(member)
        if member.status == "active" and not member.exhausted then
            local role = member.role or "idle"
            if PRACTICE[role] or (role == "watch" and night) then
                Work.practice(member, Roles.skill[role], 0.5)
            end
        end
    end
    Work.medicHour(settlement)
    Work.radioHour(settlement)
end

function Work.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Work.settlementHour, settlement)
            if not ok then ZS.log("work", sid, err) end
        end
    end
end

function Work.tenMinutes()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Work.builderScan, settlement)
            if not ok then ZS.log("builder", sid, err) end
        end
    end
end

if ZS.Service ~= nil then ZS.Service.directiveDone.build = Work.onBuildDone end

return Work
