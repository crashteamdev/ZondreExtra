-- Server-wide opt-in Laya adapter: goal-driven tasks, character and event replanning.
if type(isClient) == "function" and isClient() then return end
require "ZondreAI/ZA_Bridge"
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_SmartBoard"
require "ZondreSettlement/ZS_SmartTasks"
require "ZondreSettlement/ZS_Mind"
require "ZondreSettlement/ZS_Companion"
local ZS, AI = ZondreSettlement, ZondreAI
local Ledger, Members, Board, Tasks = ZS.Ledger, ZS.Members, ZS.SmartBoard, ZS.SmartTasks
local Smart = { enabled = false, cursor = 0, lastTick = 0, due = {}, pending = {}, scenes = {},
    metrics = { completed = 0, failed = 0, interrupted = 0, replans = 0 } }
ZS.Smart = Smart
Smart.INTERVAL, Smart.LEASE = 60000, Tasks.WALL_LIMIT -- LEASE kept as watchdog-limit compatibility, NOT normal completion.
Smart.MODEL_WEIGHT = 0.10 -- normalized board score + lambda * log p; heuristic, not calibrated truth

function Smart.selectWork(plans, probabilities)
    local best, bestScore
    for _, action in ipairs(ZS.keys(plans)) do
        local p = plans[action]
        if not p.cognitive and not p.contextChoice then
            local score = (p.fitScore or (p.priority * 0.7 + (p.affinity or 50) * 0.3)) / 100
            if probabilities then score = score + Smart.MODEL_WEIGHT * math.log(math.max(0.000001, probabilities[action] or 0)) end
            if not best or score > bestScore then best, bestScore = action, score end
        end
    end
    return best
end

function Smart.decision(info, action, baseline, source)
    info = info or {}
    if not info.id then
        AI.seq = AI.seq + 1
        info.id = AI.session .. "-f-" .. AI.seq
    end
    return { id = info.id, kind = info.kind or "settlement", action = action,
        model_choice = info.action or "unknown", baseline = baseline or "none", source = source }
end

function Smart.startWork(member, plan, generation, decision)
    local ok = Tasks.start(member, plan, generation, decision)
    if ok and string.sub(decision.source, 1, 6) == "board_" then AI.metrics.workFallbacks = AI.metrics.workFallbacks + 1 end
    return ok == true
end

local function record(member) return ProjectALife.ActorRegistry.peek(member.uid) end
local function blocked(member, settlement, actor, running)
    if not ZS.enabled() or member.status ~= "active" or member.run or member.strike or member.bite
            or member.exhausted or settlement.raid or not actor or actor.lifecycle ~= "active" then return "unavailable" end
    if actor.activity == "combat" or actor.activity == "retreat" or actor.activity == "fleeing" then return "danger" end
    if not running and member.directive then return "player_orders" end
    if not running and member.role ~= "idle" then return "player_orders" end
    local shell = ZS.shellFor(member.uid)
    if not shell or not ZS.shellAlive(shell) then return "unavailable" end
    local x, y = ZS.position(shell)
    if not running and (not x or not ZS.Territory.contains(settlement.rects, x, y, 0)) then return "away" end
    local p = ProjectALife.Perception
    if not p or type(p.findThreat) ~= "function" then return "unavailable" end
    local ok, threat = pcall(p.findThreat, actor, shell, "patrol")
    if not ok then return "unavailable" end
    if threat ~= nil then return "danger" end
    return nil
end

function Smart.status(member, state, reason)
    local old = member.smartStatus or {}
    if old.state == state and old.reason == reason then return end
    member.smartStatus = { state = state, reason = reason }
    Ledger.touchMember(member.uid)
end

function Smart.clear(member, restore)
    AI.cancel("settlement:" .. member.uid)
    Smart.pending[member.uid] = nil
    local task = member.smartTask or member.smartLease
    member.smartTask, member.smartLease = nil, nil
    Board.release(member)
    if task == nil then return end
    local d = member.directive
    if d and d.smartTask == task.id then member.directive = nil end
    if restore and member.role == task.role and not member.leader and member.status == "active"
            and not member.strike and (member.roleParams == nil or ZS.isEmpty(member.roleParams)) then
        member.role, member.roleParams = "idle", {}
        Members.sync(member)
    end
    Ledger.touchMember(member.uid)
end

function Smart.finish(member, result, reason)
    local task = member.smartTask
    if not task then return end
    Board.remember(member, task, result, reason)
    ZS.Mind.taskResult(member, task, result)
    Smart.metrics[result] = (Smart.metrics[result] or 0) + 1
    Smart.clear(member, true)
    Smart.due[member.uid] = ZS.nowMs() + (result == "completed" and 5000 or 15000)
    Smart.status(member, result == "failed" and "blocked" or "idle", reason)
    Board.invalidate(member.sid, true)
end

function Smart.onOrder(member)
    ZS.Companion.clear(member, 'player_orders')
    ZS.Mind.onOrder(member)
    if member.smartTask then Board.remember(member, member.smartTask, "interrupted", "player_orders") end
    Smart.clear(member, false)
    if not Smart.enabled then return end
    Smart.due[member.uid] = ZS.nowMs() + Smart.INTERVAL
    Smart.status(member, "manual", "player_orders")
end

function Smart.onEvent(sid, reason, detail)
    if not Smart.enabled then return end
    Board.invalidate(sid, detail)
end

function Smart.scene(settlement)
    local board = Board.refresh(settlement)
    local previous = Smart.scenes[settlement.sid]
    if previous ~= board.signature then
        Smart.scenes[settlement.sid] = board.signature
        Smart.metrics.replans = Smart.metrics.replans + 1
        for _, m in ipairs(Ledger.membersOf(settlement.sid)) do
            if Smart.pending[m.uid] then AI.cancel("settlement:" .. m.uid) end
            if previous ~= nil and not m.smartTask and m.role == "idle" then
                Smart.due[m.uid] = math.min(Smart.due[m.uid] or math.huge, ZS.nowMs() + 2000)
            end
        end
        Ledger.touchTerritory(settlement.sid)
    end
    return board
end

function Smart.start()
    Smart.enabled = ZS.enabled() and ZS.get("SmartNPCEnabled") == true
    Smart.due, Smart.pending, Smart.scenes = {}, {}, {}
    Board.boards, Board.claims = {}, {}
    local data = Ledger.data()
    data.smartSession = (tonumber(data.smartSession) or 0) + 1
    data.smartMetrics = data.smartMetrics or {}
    AI.start(Smart.enabled, tostring(data.smartSession) .. "-" .. tostring(math.floor(ZS.nowMs())), ZS.nowMs, data.smartMetrics)
    for _, m in pairs(data.members) do
        -- Never resume an old VM's physical directive or credit it as completed.
        if m.smartTask then Board.remember(m, m.smartTask, "interrupted", "restart") end
        Smart.clear(m, true)
        m.smartStatus = nil
        if type(m.smartMemory) == "table" then
            while #m.smartMemory > Board.MEMORY do table.remove(m.smartMemory, 1) end
        end
    end
    ZS.Mind.start()
    ZS.Companion.start()
    ZS.log("smart NPCs", Smart.enabled and "enabled" or "disabled", "server startup setting; goal-driven tasks")
end

function Smart.choicesBase(member, settlement)
    local board = Board.refresh(settlement)
    local plans = Board.offersFor(member, board)
    local choices = { continue = "Keep free time. Do not change player orders." }
    for role, plan in pairs(plans) do
        choices[role] = "Complete task " .. plan.kind .. ", goal=" .. tostring(plan.goal)
            .. "; observed need=" .. plan.reason .. ". Use available supplies and current skills."
    end
    return choices, plans, board
end

function Smart.choices(member, settlement)
    local choices, plans, board = Smart.choicesBase(member, settlement)
    local original = ZS.keys(plans)
    if not board.offers[1] or board.offers[1].priority < 95 then
        ZS.Mind.offers(member, settlement, choices, plans)
        local context = ZS.Companion.observe(member)
        if context and ZS.Companion.eligible(member) then
            local nearby, options = ZS.Companion.choices(member, context)
            for action, plan in pairs(options) do if action ~= 'keep' then
                local key = 'near_' .. action
                plan.contextChoice, plan.snapshot = true, context
                choices[key], plans[key] = nearby[action], plan
            end end
        end
    end
    -- The transport has a hard limit; keep the original work offers first.
    local count = 1
    local order, seen = {}, {}
    for _,action in ipairs(original) do order[#order+1]=action; seen[action]=true end
    for _,action in ipairs(ZS.keys(plans)) do if not seen[action] then order[#order+1]=action end end
    for _, action in ipairs(order) do
        count = count + 1
        if count > 12 then plans[action], choices[action] = nil, nil end
    end
    return choices, plans, board
end

function Smart.consider(member, allowRequest)
    if not Smart.enabled then return end
    local now, settlement = ZS.nowMs(), Ledger.settlement(member.sid)
    if not settlement then return end
    local actor = record(member)
    local board = Smart.scene(settlement)
    local task = member.smartTask
    if task then
        if member.directive and member.directive.smartTask ~= task.id then
            return Smart.finish(member, "interrupted", "player_orders")
        end
        if member.role ~= task.role or not actor or actor.generation ~= task.generation then
            return Smart.finish(member, "interrupted", "unavailable")
        end
        local reason = blocked(member, settlement, actor, true)
        if reason then return Smart.finish(member, "interrupted", reason) end
        if (task.kind == "patrol_route" or task.kind == "radio_watch") and board.offers[1]
                and board.offers[1].priority >= task.priority + 40 then
            return Smart.finish(member, "interrupted", "higher_priority")
        end
        return Tasks.poll(member)
    end
    if ZS.Mind.road(member, allowRequest) then return end
    if ZS.Companion.consider(member, allowRequest, board) then return end
    local why = blocked(member, settlement, actor, false)
    if why then Smart.status(member, "blocked", why); return end
    if allowRequest == false then return end
    if Smart.pending[member.uid] or now < (Smart.due[member.uid] or 0) then return end
    local choices, plans, snapshot = Smart.choices(member, settlement)
    if ZS.count(plans) == 0 then
        Smart.status(member, "idle", "no_work")
        Smart.due[member.uid] = now + Smart.INTERVAL
        return
    end
    local uid, sid, generation, ticket = member.uid, member.sid, actor.generation, {}
    local baseline = Smart.selectWork(plans)
    local tr, needs = member.traits or {}, member.needs or {}
    local state = "Free resident at home, no immediate danger. Energy=" .. tostring(ZS.round(needs.rest or 80))
        .. "; food satisfaction=" .. tostring(ZS.round(needs.food or 80)) .. "; morale=" .. tostring(ZS.round(member.morale or 60))
        .. "; settlement food days=" .. (snapshot.loaded and tostring(ZS.round(snapshot.foodDays)) or "unknown")
        .. "; water days=" .. (snapshot.loaded and tostring(ZS.round(snapshot.waterDays)) or "unknown")
        .. "; injured residents=" .. snapshot.patients .. "; weather=" .. snapshot.weather
        .. "; critical injured residents=" .. snapshot.criticalPatients
        .. "; lowest observed patient health=" .. snapshot.worstPatientHealth
        .. "; own health=" .. ZS.round(ZS.Work.healthShare(member) * 100)
        .. "; stored planks=" .. (snapshot.loaded and tostring(snapshot.planks) or "unknown")
        .. "; medical supplies=" .. (snapshot.loaded and tostring(snapshot.meds) or "unknown")
        .. "; observed unboarded windows=" .. (snapshot.details.windowAPI and tostring(#snapshot.details.windows) or "unknown")
        .. "; time=" .. ZS.round(ZS.hourOfDay()) .. "; courage=" .. ZS.round(tr.courage or 50)
        .. "; sociability=" .. ZS.round(tr.sociability or 50) .. "; diligence=" .. ZS.round(tr.diligence or 50)
        .. ". All personal values are 0..100. Favor urgent needs, use skills/preferences, recover if tired."
    for _, skill in ipairs(ZS.Skills.names) do
        state = state .. " Skill " .. skill .. "=" .. ZS.Skills.level(ZS.Skills.of(member, skill)) .. "."
    end
    local memory = member.smartMemory or {}
    for i = math.max(1, #memory - 2), #memory do
        local row = memory[i]; state = state .. " Previous " .. row.kind .. ":" .. row.result .. ":" .. row.reason .. "."
    end
    state = state .. ZS.Mind.context(member)
    local nearby = ZS.Companion.observe(member)
    if nearby then state = state .. ZS.Companion.context(member, nearby) end
    local function eligible()
        local m = Ledger.member(uid)
        local r = m and record(m)
        if not Smart.enabled or m ~= member or m.sid ~= sid or m.role ~= "idle" or not r or r.generation ~= generation
                or blocked(m, settlement, r, false) then return false end
        return true
    end
    local function valid()
        return eligible() and Board.refresh(settlement, true).signature == snapshot.signature
    end
    local function fallback(reason, info)
        if not eligible() then return false end
        local fresh = Board.offersFor(member, Board.refresh(settlement, true))
        local action = Smart.selectWork(fresh)
        if not action then return false end
        local trace = Smart.decision(info, action, baseline or action, "board_" .. reason)
        return Smart.startWork(member, fresh[action], generation, trace), action, trace.source
    end
    Smart.due[uid] = now + Smart.INTERVAL
    Smart.pending[uid] = ticket
    local submitted, errorKey = AI.submit("settlement", "settlement:" .. uid, state, choices, valid, function(action, info)
        if Smart.pending[uid] ~= ticket then return false end
        ticket.applying = true
        Smart.pending[uid] = nil
        local function resolved(ok, selected, source)
            -- Failed application has already consumed the mailbox ticket. Do not
            -- depend on onFailure (which must ignore resolved/newer tickets).
            if member.smartStatus and member.smartStatus.state == "thinking" then
                if ok == true then Smart.status(member, "idle", "free_time")
                else
                    Smart.status(member, "idle", "world_changed")
                    Smart.due[uid] = ZS.nowMs() + 5000
                end
            end
            return ok, selected, source
        end
        if not valid() then
            Smart.status(member, "idle", "world_changed"); Smart.due[uid] = ZS.nowMs() + 2000
            return false
        end
        if not info.decisive then return resolved(fallback("uncertain", info)) end
        if action == "continue" then Smart.status(member, "idle", "free_time"); return true end
        local plan = plans[action]
        local trace = Smart.decision(info, action, baseline, "laya")
        if plan and plan.contextChoice then return resolved(ZS.Companion.apply(member, plan.snapshot, plan, trace)) end
        if plan and plan.cognitive then return resolved(ZS.Mind.apply(member, plan, trace)) end
        if info.probabilities then
            action = Smart.selectWork(plans, info.probabilities)
            plan = plans[action]
            trace = Smart.decision(info, action, baseline, "hybrid")
        end
        local fresh = Board.offersFor(member, Board.refresh(settlement, true))[action]
        if not plan or not fresh or fresh.key ~= plan.key or fresh.fingerprint ~= plan.fingerprint then return resolved(false) end
        return resolved(Smart.startWork(member, fresh, generation, trace), action, trace.source)
    end, function(reason, info)
        if Smart.pending[uid] ~= ticket then
            -- apply may throw after consuming its ticket. Never alter newer work/orders.
            if ticket.applying and Smart.pending[uid] == nil and Ledger.member(uid) == member
                    and member.smartStatus and member.smartStatus.state == "thinking" then
                Smart.status(member, "idle", "world_changed"); Smart.due[uid] = ZS.nowMs() + 5000
            end
            return
        end
        Smart.pending[uid] = nil
        if (reason == "timeout" or reason == "uncertain") and fallback(reason, info) then return end
        Smart.due[uid] = ZS.nowMs() + ((reason == "cancelled" or reason == "stale") and 2000 or 5000)
        Smart.status(member, "idle", reason == "timeout" and "laya_unavailable"
            or reason == "uncertain" and "uncertain" or reason == "cancelled" and "world_changed" or "world_changed")
    end, { soft = true, baseline = baseline or "none" })
    if submitted then Smart.status(member, "thinking", "choosing")
    else
        Smart.pending[uid] = nil
        if (errorKey == "io" or errorKey == "backoff" or errorKey == "queue_busy") and fallback(errorKey) then return end
        Smart.due[uid] = ZS.nowMs() + 5000
        Smart.status(member, "idle", errorKey == "io" and "laya_unavailable" or errorKey == "backoff" and "laya_unavailable" or "queue_busy")
    end
end

Smart.onDirectiveDone, Smart.workDone, Smart.workAllowed = Tasks.directiveDone, Tasks.workDone, Tasks.workAllowed

function Smart.public(member)
    local task, info = member.smartTask, member.smartStatus or { state = "idle", reason = "no_work" }
    local view = { state = info.state, reason = info.reason }
    view.mind = ZS.Mind.public(member)
    if task then
        view.task = { kind = task.kind, done = task.done, goal = task.goal, priority = task.priority, reason = task.reason }
    end
    local memory = member.smartMemory or {}
    local last = memory[#memory]
    if last then view.last = { kind = last.kind, result = last.result, reason = last.reason, done = last.done, goal = last.goal } end
    return view
end

function Smart.tick()
    if not Smart.enabled then return end
    AI.tick()
    if ZS.nowMs() - Smart.lastTick < 2000 then return end
    Smart.lastTick = ZS.nowMs()
    ZS.Companion.prune()
    for uid in pairs(Smart.due) do if not Ledger.member(uid) then
        AI.cancel("settlement:" .. uid); Smart.due[uid], Smart.pending[uid] = nil, nil
    end end
    for sid in pairs(Board.boards) do if not Ledger.settlement(sid) then
        Board.boards[sid], Board.claims[sid], Smart.scenes[sid] = nil, nil, nil
    end end
    local uids = ZS.keys(Ledger.data().members)
    if #uids == 0 then return end
    local submitted = AI.metrics.submitted
    -- More frequent progress checks without increasing inference admission rate.
    for _ = 1, math.min(4, #uids) do
        Smart.cursor = Smart.cursor % #uids + 1
        local ok, err = pcall(Smart.consider, Ledger.member(uids[Smart.cursor]), AI.metrics.submitted == submitted)
        if not ok then ZS.log("smart tick failed", tostring(err)) end
    end
end
return Smart
