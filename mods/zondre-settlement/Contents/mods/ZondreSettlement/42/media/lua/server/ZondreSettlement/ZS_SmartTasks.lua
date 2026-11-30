-- Concrete task execution through EXISTING resource/work handlers; never fake completion.
if type(isClient) == "function" and isClient() then return end
require "ZondreSettlement/ZS_SmartBoard"
local ZS = ZondreSettlement
local Tasks = { WALL_LIMIT = 1800000, STALLED = 60000 }
ZS.SmartTasks = Tasks

function Tasks.start(member, plan, generation, decision)
    local task = ZS.copy(plan)
    task.decision = ZS.copy(decision)
    task.id = ZS.Ledger.nextId("smart")
    task.generation, task.done, task.index = generation, 0, 1
    if task.kind == "recover" then task.done = ZS.round(tonumber(member.needs and member.needs.rest) or 0) end
    task.startedMs, task.untilMs, task.untilHours = ZS.nowMs(), ZS.nowMs() + Tasks.WALL_LIMIT, ZS.hours() + task.hours
    if task.kind == "farm_batch" or task.kind == "prepare_meal" then
        task.untilMs = ZS.nowMs() + 7200000 -- scheduled economy events can be almost a game day away
    end
    if not ZS.SmartBoard.claim(member, task) then return false end
    member.smartTask, member.smartLease = task, nil
    member.role, member.roleParams, member.leader = task.role, {}, nil
    if not ZS.Members.sync(member) then
        ZS.Smart.finish(member, "interrupted", "unavailable")
        return false
    end
    ZS.Smart.status(member, "working", task.reason)
    ZS.Ledger.touchMember(member.uid)
    if decision and ZondreAI and ZondreAI.emit then
        ZondreAI.emit({ phase = "work", id = decision.id, kind = decision.kind, accepted = true,
            action = decision.action, model_choice = decision.model_choice, baseline = decision.baseline, source = decision.source })
    end
    Tasks.next(member)
    return member.smartTask ~= nil
end

function Tasks.next(member)
    local task = member.smartTask
    if not task or member.directive ~= nil then return end
    local settlement = ZS.Ledger.settlement(member.sid)
    if not settlement then return ZS.Smart.finish(member, "interrupted", "unavailable") end
    local target = task.targets[task.index]
    local d
    if task.kind == "board_windows" then
        if not target then return ZS.Smart.finish(member, "completed", "goal_reached") end
        local opening = ZS.Work.windowAt(settlement, target)
        if not opening or opening.barricaded then return ZS.Smart.finish(member, "interrupted", "target_changed") end
        if not ZS.Storage.loaded(settlement) or #ZS.Work.planks(settlement) < ZS.Work.settings.planksPerWindow then
            return ZS.Smart.finish(member, "failed", "no_planks")
        end
        d = { kind = "build", x = target.x + 0.5, y = target.y + 0.5, z = target.z, reach = 2.2,
            pose = "board_up", poseMs = math.floor(ZS.Work.settings.boardMs / math.max(0.4, ZS.Skills.efficiency(member, "build"))),
            window = ZS.copy(target) }
    elseif task.kind == "water_crop" or task.kind == "harvest_crop" then
        if not target then return ZS.Smart.finish(member, "completed", "goal_reached") end
        local plant = ZS.Farming.findPlant(target.x, target.y, target.z)
        if not plant or not ZS.Farming.alive(plant) then return ZS.Smart.finish(member, "interrupted", "target_changed") end
        if task.kind == "harvest_crop" and not ZS.Farming.ripe(plant) then
            return ZS.Smart.finish(member, "interrupted", "target_changed")
        end
        if task.kind == "water_crop" then
            if not ZS.Farming.thirsty(plant) then return ZS.Smart.finish(member, "interrupted", "target_changed") end
            local _, water = ZS.Economy.inventory(settlement)
            if water < ZS.Farming.settings.waterLitres then return ZS.Smart.finish(member, "failed", "no_water") end
        end
        d = { kind = "farm", x = target.x + 0.5, y = target.y + 1.5, z = target.z, reach = 1.6,
            pose = "farm_tend", poseMs = math.floor(4000 / math.max(0.5, ZS.Skills.efficiency(member, "farm"))),
            plant = ZS.copy(target), act = task.kind == "water_crop" and "water" or "harvest" }
    elseif task.kind == "clean_up" then
        if not target then return ZS.Smart.finish(member, "completed", "goal_reached") end
        if not ZS.Storage.loaded(settlement) then return ZS.Smart.finish(member, "failed", "stores_unavailable") end
        local why
        d, why = ZS.Clean.directiveAt(settlement, member, target)
        if not d then
            return ZS.Smart.finish(member, why == "no_supplies" and "failed" or "interrupted", why)
        end
    elseif string.sub(task.kind, 1, 7) == "social_" then
        if not target then return ZS.Smart.finish(member, "failed", "target_changed") end
        d = { kind = "smart_social", x = target.x, y = target.y, z = target.z or 0,
            reach = 1.5, poseMs = 4000 }
    elseif task.kind == "patrol_route" then
        if not target then return ZS.Smart.finish(member, "completed", "goal_reached") end
        d = { kind = "smart_patrol", x = target.x, y = target.y, z = target.z or 0, reach = 1.5, poseMs = 1500 }
    end
    if d then
        d.smartTask = task.id
        d.smartIssuedMs = ZS.nowMs()
        task.arrivedMs = nil
        task.lastProgressMs, task.bestDistance = ZS.nowMs(), nil
        ZS.Members.direct(member, d)
    end
end

function Tasks.directiveDone(member, directive, success, reason)
    local task = member.smartTask
    if not task or directive.smartTask ~= task.id then return end
    if success ~= true then
        return ZS.Smart.finish(member, reason == "target_changed" and "interrupted" or "failed", reason or "operation_failed")
    end
    -- the first half of a two-step job (a body picked up, now carried away): not done yet
    if reason == "continues" then ZS.Ledger.touchMember(member.uid); return end
    task.done, task.index = task.done + 1, task.index + 1
    ZS.SmartBoard.invalidate(member.sid, true)
    if task.done >= task.goal then ZS.Smart.finish(member, "completed", "goal_reached")
    else ZS.Ledger.touchMember(member.uid); Tasks.next(member) end
end

function Tasks.workDone(member, kind, amount)
    local task = member and member.smartTask
    if not task or task.kind ~= kind or (tonumber(amount) or 0) <= 0 then return end
    task.done = math.min(task.goal, task.done + amount)
    if task.done >= task.goal then ZS.Smart.finish(member, "completed", "goal_reached")
    else ZS.Ledger.touchMember(member.uid) end
end

function Tasks.workAllowed(member)
    local task = member.smartTask
    if not task then return true end
    local actor = ProjectALife.ActorRegistry.peek(member.uid)
    return actor ~= nil and actor.lifecycle == "active" and actor.generation == task.generation
        and ZS.Smart.enabled and ZS.enabled() and member.status == "active" and member.role == task.role
        and ZS.nowMs() < task.untilMs and ZS.hours() < task.untilHours
end

function Tasks.poll(member)
    local task = member.smartTask
    if not task then return end
    local now = ZS.nowMs()
    local settlement = ZS.Ledger.settlement(member.sid)
    if not settlement then return ZS.Smart.finish(member, "interrupted", "unavailable") end
    if task.kind == "prepare_meal" then
        local food = ZS.Economy.inventory(settlement)
        if food <= 0 then return ZS.Smart.finish(member, "failed", "no_food") end
        if not ZS.Buildings.has(settlement, "stoves") then return ZS.Smart.finish(member, "failed", "no_stove") end
    elseif task.kind == "radio_watch" and not ZS.Buildings.has(settlement, "radios") then
        return ZS.Smart.finish(member, "failed", "no_radio")
    elseif task.kind == "treat_patient" then
        local patient = task.targets[1] and ZS.Ledger.member(task.targets[1].uid)
        if not patient or not ZS.SmartBoard.patientAvailable(settlement, patient)
                or ZS.Work.healthShare(patient) >= ZS.Work.settings.treatBelow then
            return ZS.Smart.finish(member, "interrupted", "target_changed")
        end
        if #ZS.Buildings.medicalItems(settlement) == 0 then return ZS.Smart.finish(member, "failed", "no_meds") end
    end
    if task.kind == "recover" then
        if ZS.get("Fatigue") == false then return ZS.Smart.finish(member, "interrupted", "world_changed") end
        local energy = tonumber(member.needs and member.needs.rest) or 80
        task.done = math.min(task.goal, ZS.round(energy))
        if energy >= task.goal then return ZS.Smart.finish(member, "completed", "goal_reached") end
    end
    if now >= task.untilMs or ZS.hours() >= task.untilHours then
        return ZS.Smart.finish(member, "failed", "deadline")
    end
    local d = member.directive
    if d and d.smartTask == task.id then
        local sx, sy, sz = ZS.position(ZS.shellFor(member.uid))
        if sx then
            local distance = ZS.dist2(sx, sy, d.x, d.y)
            if sz and math.floor(sz) ~= math.floor(d.z or 0) then distance = distance + 10000 end
            local reach = tonumber(d.reach) or 1.5
            if distance <= reach * reach then
                task.arrivedMs = task.arrivedMs or now
                if now - task.arrivedMs > math.max(Tasks.STALLED, (tonumber(d.poseMs) or 0) + 30000) then
                    return ZS.Smart.finish(member, "failed", "no_progress")
                end
                task.lastProgressMs = now
            elseif task.bestDistance == nil or distance < task.bestDistance - 0.5 then
                task.arrivedMs = nil
                task.lastProgressMs = now
                task.bestDistance = distance
            end
        end
        if now - (task.lastProgressMs or now) >= Tasks.STALLED then
            return ZS.Smart.finish(member, "failed", "no_progress")
        end
    else Tasks.next(member) end
    if member.smartTask and task.kind == "recover" then ZS.Ledger.touchMember(member.uid) end
end
return Tasks
