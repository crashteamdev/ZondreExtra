-- Laya cognition: road dilemmas, social acts, durable intentions and uncertain reports.
-- Every proposed action has a fixed server executor; no generated code/coordinates/dialogue.
if type(isClient) == "function" and isClient() then return end
require "ZondreSettlement/ZS_Knowledge"
local ZS = ZondreSettlement
local M = { pending = {}, internal = 0, MAX_RISK = 0.20, MAX_DISTANCE = 450 }
ZS.Mind = M
local function enabled() return ZS.Smart ~= nil and ZS.Smart.enabled end
local function home(m) return ZS.Ledger.settlement(m.sid) end
local function actor(m) return ProjectALife.ActorRegistry.peek(m.uid) end
local function key(m) return "mind:" .. m.uid end
local function own(m) return ZS.Ledger.member(m.uid) == m end
local function close(a, b)
    return ZS.Bonds.close(ZS.Bonds.kindOf(a, b)) or ZS.Knowledge.get(a, "aid:" .. b.uid) ~= nil
end

function M.cancel(m)
    M.pending[m.uid] = nil; ZondreAI.cancel(key(m))
end
function M.endIntent(m, result)
    local intent = m.mindIntent
    if not intent then return end
    local s = home(m)
    if s and intent.rumorId then
        local rumor = ZS.Stories.rumor(s, intent.rumorId)
        if rumor and rumor.mindClaim == m.uid then rumor.mindClaim = nil end
    end
    m.mindLastIntent = { kind = intent.kind, result = result, step = intent.step }
    m.mindIntent, m.mindIntentAfterHours = nil, ZS.hours() + 6
    ZS.Ledger.touchMember(m.uid)
end
function M.onOrder(m)
    M.cancel(m)
    if M.internal == 0 then M.endIntent(m, "player_orders") end
end
function M.orders(fn)
    M.internal = M.internal + 1
    local ok, result = pcall(fn)
    M.internal = M.internal - 1
    if not ok then ZS.log("mind executor failed"); return false end
    return result
end
function M.start()
    M.pending, M.internal = {}, 0
    for _, m in pairs(ZS.Ledger.data().members) do
        ZS.Knowledge.prune(m)
        if m.run and m.run.fork then m.run.fork.mindTried = nil end
        if not enabled() then M.endIntent(m, "disabled") end
    end
end

function M.context(m)
    local text = ZS.Knowledge.context(m)
    local friend, rival = 0, 0
    for _, row in ipairs(ZS.Bonds.of(m)) do
        if ZS.Bonds.close(row.bond.kind) then friend = friend + 1 elseif row.bond.kind == "rivals" then rival = rival + 1 end
    end
    text = text .. " Own relationships: close ties=" .. friend .. ", rivals=" .. rival .. "."
    for i = math.max(1, #(m.memories or {}) - 2), #(m.memories or {}) do
        text = text .. " Remembered personal event=" .. tostring(m.memories[i].k) .. "."
    end
    if m.mindIntent then text = text .. " Persistent intention=" .. m.mindIntent.kind .. ", step=" .. m.mindIntent.step .. "." end
    return text
end

local FORKS = {
    survivor = { a = "Help a encountered survivor; carry less loot home.", b = "Leave the survivor and continue the supply mission." },
    cache = { a = "Risk entering the cache to get supplies; possible injury.", b = "Skip the risky cache and preserve the runner." },
    horde = { a = "Take a safer long detour around the observed horde.", b = "Rush through to return sooner; serious injury/trapping risk." },
    bandits = { a = "Give up half the haul to avoid fighting the bandits.", b = "Fight the bandits for the haul; risk injury and capture." },
    trader = { a = "Trade half the haul for the offered supply category.", b = "Keep the current haul." },
}
function M.requestFork(m)
    if not enabled() or not own(m) then return false end
    local run, s, a = m.run, home(m), actor(m)
    local fork = run and run.fork
    if not fork or not s or not a or not FORKS[fork.kind] then return false end
    if M.pending[m.uid] then return true end
    if fork.mindTried then return false end
    fork.mindTried = true
    local generation, token = a.generation, {}
    local function valid()
        local r = actor(m)
        return enabled() and own(m) and m.role == "scavenger" and m.run == run and run.fork == fork
            and r ~= nil and r.lifecycle ~= "dead" and r.generation == generation
    end
    local function fallback()
        if M.pending[m.uid] ~= token then return end
        M.pending[m.uid] = nil
        if valid() then
            ZS.Stories.choose(m, nil, nil, true)
        end
    end
    local tr, needs = m.traits or {}, m.needs or {}
    local state = "Runner must decide an OBSERVED road event=" .. fork.kind .. ". Existing owner response has priority."
        .. " Own health=" .. ZS.round(ZS.Work.healthShare(m) * 100) .. "; energy=" .. ZS.round(needs.rest or 80)
        .. "; courage=" .. ZS.round(tr.courage or 50) .. "; sociability=" .. ZS.round(tr.sociability or 50)
        .. "; diligence=" .. ZS.round(tr.diligence or 50) .. "; supply category=" .. tostring(run.cat or "any")
        .. "; currently hurt=" .. tostring(run.hurt == true or run.wounded == true)
        .. "; settlement departure food days=" .. tostring((run.mindStock or {}).foodDays or "unknown")
        .. "; settlement departure water days=" .. tostring((run.mindStock or {}).waterDays or "unknown")
        .. M.context(m)
    M.pending[m.uid] = token
    local submitted = ZondreAI.submit("settlement_story", key(m), state, FORKS[fork.kind], valid, function(choice)
        if M.pending[m.uid] ~= token or not valid() then return false end
        M.pending[m.uid] = nil
        local ok = ZS.Stories.choose(m, choice, nil, true)
        m.mindLastChoice = { domain = "road", event = fork.kind, action = choice }
        ZS.Ledger.touchMember(m.uid)
        return ok == true
    end, fallback)
    if not submitted then M.pending[m.uid] = nil end
    return submitted
end

function M.road(m, allow)
    if not enabled() or not m.run or not m.run.fork then return false end
    if #ZS.Sync.ownersOnline(m.sid) > 0 and ZS.hours() < m.run.fork.untilHours then return true end
    if allow ~= false and not M.requestFork(m) then ZS.Stories.choose(m, nil, nil, true) end
    return true
end

local function plan(kind, uid, reason)
    return { cognitive = true, kind = kind, key = kind .. ":" .. tostring(uid), fingerprint = tostring(uid),
        targetUid = uid, reason = reason, priority = 50 }
end
local function eligiblePeer(m, other, far)
    local r = actor(other)
    return other.uid ~= m.uid and other.sid == m.sid and other.status == "active" and other.role ~= "follow"
        and other.role ~= "quarantine" and not other.run and not other.directive and not other.strike
        and r ~= nil and r.lifecycle == "active" and r.activity ~= "combat"
        and r.activity ~= "retreat" and r.activity ~= "fleeing"
        and (far or ZS.Knowledge.near(m, other, 15))
end

function M.safeRun(m, s, dest, multiplier)
    if not dest or not s or (not s.depot and #(s.storage or {}) == 0) then return false end
    local d = ZS.Scavenge.distance(s, dest)
    return d >= ZS.Scavenge.settings.minDistance and d <= M.MAX_DISTANCE
        and ZS.Scavenge.risk(m, d) * (multiplier or 1) <= M.MAX_RISK and ZS.Work.healthShare(m) >= 0.75
        and (tonumber((m.needs or {}).rest) or 80) >= 60 and s.raid == nil
end

function M.send(m, params)
    local s = home(m)
    if not M.safeRun(m, s, params.dest, params.rumor and 1.2 or 1) then return false end
    params.back = { role = "idle", params = {} }; params.repeatRuns = false; params.mindOwned = true
    local ok = M.orders(function() return ZS.Stories.sendOneOff(m, s, params) end)
    if ok and m.run then m.run.mindOwned = true; m.run.mindIntentId = m.mindIntent and m.mindIntent.id end
    return ok == true
end

function M.intentPlan(m, s, intent)
    if ZS.hours() < (intent.pausedHours or 0) then return nil end
    if intent.kind == "care_friend" then
        local target = ZS.Ledger.member(intent.targetUid)
        if not target or target.sid ~= m.sid or not ZS.SmartBoard.patientAvailable(s, target) then return nil end
        if ZS.Work.healthShare(target) >= ZS.Work.settings.treatBelow then return nil end
        local meds = ZS.Storage.loaded(s) and #ZS.Buildings.medicalItems(s) or 0
        if meds == 0 then
            if intent.attempts >= 1 then return nil end
            local dest = ZS.Scavenge.destination(m, s)
            if not M.safeRun(m, s, dest) then return nil end
            local p = plan("intent_acquire", target.uid, "care_friend"); p.dest = dest; return p
        end
        for _, other in ipairs(ZS.Ledger.membersOf(s.sid)) do
            if other.role == "medic" and other.status == "active" and not other.exhausted then return nil end
            if other.uid ~= target.uid and ZS.Work.healthShare(other) < 0.4 and ZS.Work.healthShare(target) >= 0.4 then return nil end
        end
        local p = plan("intent_treat", target.uid, "care_friend")
        p.medCount, p.health = meds, ZS.Work.healthShare(target); return p
    elseif intent.kind == "prepare_home" then
        local choices, plans = ZS.Smart.choicesBase(m, s)
        local p = intent.step == "fortify" and plans.builder or intent.step == "patrol" and plans.patrol
        if p then local goal = plan("intent_task", intent.id, "prepare_home"); goal.task = p; return goal end
    end
end

function M.offers(m, s, choices, plans)
    if not enabled() then return end
    local intent = m.mindIntent
    if intent and (ZS.hours() >= intent.untilHours or intent.status == "done") then M.endIntent(m, "expired"); intent = nil end
    if intent then
        local p = M.intentPlan(m, s, intent)
        if p then plans.pursue_intent = p; choices.pursue_intent = "Advance the persistent intention " .. intent.kind .. ": " .. p.kind .. "." end
        plans.pause_intent = plan("intent_pause", intent.id, "intention_deferred")
        choices.pause_intent = "Defer this intention temporarily; keep it remembered, choose other work later."
    elseif ZS.hours() >= (m.mindIntentAfterHours or 0) then
        if ZS.Bonds.enabled() then
            for _, other in ipairs(ZS.Ledger.membersOf(s.sid)) do
                if eligiblePeer(m, other) and close(m, other) and ZS.Work.healthShare(other) < ZS.Work.settings.treatBelow then
                    plans.care_friend = plan("intent_care", other.uid, "care_friend")
                    choices.care_friend = "Adopt a goal to help an injured close resident: find safe supplies if needed, treat, check the result."
                    break
                end
            end
        end
        local _, jobs = ZS.Smart.choicesBase(m, s)
        if jobs.builder then
            plans.prepare_home = plan("intent_home", s.sid, "prepare_home")
            choices.prepare_home = "Adopt a goal: protect selected windows, then complete one perimeter circuit and check completion."
        end
    end
    if ZS.Bonds.enabled() and ZS.hours() >= (m.mindSocialAfterHours or 0) then
        for _, other in ipairs(ZS.Ledger.membersOf(s.sid)) do if eligiblePeer(m, other) then
            local kind = ZS.Bonds.kindOf(m, other)
            if ZS.Bonds.close(kind) and ((other.needs or {}).social or 60) < 40 then
                plans.support = plan("social_support", other.uid, "friend_support")
                choices.support = "Visit a nearby close resident feeling isolated and offer emotional support."
            elseif kind == "rivals" then
                local p = plan("social_reconcile", other.uid, "rival_contacts")
                plans.reconcile = p; choices.reconcile = "Try a peaceful conversation with a nearby rival; they may decline."
                plans.distance = plan("social_distance", other.uid, "rival_contacts")
                choices.distance = "Keep distance from the rival by walking to another safe point inside home."
            end
            if ZS.Bonds.close(kind) and (ZS.Work.healthShare(m) < 0.85 or ((m.needs or {}).rest or 80) < 35) then
                plans.ask_help = plan("social_request", other.uid, "need_help")
                choices.ask_help = "Tell a close resident that you need help; do not commandeer their orders or conjure resources."
            end
        end end
    end
    for _, belief in ipairs(ZS.Knowledge.prune(m)) do
        local rumor = ZS.Stories.rumor(s, belief.id)
        if rumor then
            if not belief.warned and not (s.mindWarnings or {})[belief.id] and belief.verdict ~= true then
                plans.warn_rumor = plan("rumor_warn", belief.id, "uncertain_report")
                choices.warn_rumor = "Warn the settlement about an unverified or disproven report; label the basis honestly."
            end
            if not intent and belief.basis ~= "witness" and rumor.kind == "cache" and not rumor.mindClaim
                    and rumor.state == nil and M.safeRun(m, s, { x = rumor.x, y = rumor.y, z = 0 }, 1.2) then
                plans.verify_rumor = plan("rumor_verify", belief.id, "verify_report")
                choices.verify_rumor = "Make one bounded supply run to check a heard cache report. Truth is UNKNOWN until arrival."
            end
            if plans.warn_rumor or plans.verify_rumor then break end
        end
    end
end

function M.apply(m, p, decision)
    local s = home(m)
    if not enabled() or not own(m) or not s then return false end
    local freshChoices, fresh = {}, {}
    M.offers(m, s, freshChoices, fresh)
    local matching
    for _, candidate in pairs(fresh) do if candidate.kind == p.kind and candidate.key == p.key then matching = candidate end end
    if not matching then return false end
    p = matching
    if p.kind == "intent_care" or p.kind == "intent_home" then
        m.mindIntent = { id = ZS.Ledger.nextId("intent"), kind = p.kind == "intent_care" and "care_friend" or "prepare_home",
            targetUid = p.kind == "intent_care" and p.targetUid or nil, step = p.kind == "intent_care" and "acquire" or "fortify",
            attempts = 0, untilHours = ZS.hours() + 48, initialHealth = p.kind == "intent_care" and ZS.Work.healthShare(ZS.Ledger.member(p.targetUid)) or nil }
    elseif p.kind == "intent_pause" then
        m.mindIntent.pausedHours = ZS.hours() + 1
    elseif p.kind == "intent_acquire" then
        m.mindIntent.attempts = m.mindIntent.attempts + 1; m.mindIntent.step = "acquire"
        if not M.send(m, { dest = p.dest, supply = "medical" }) then M.endIntent(m, "run_failed"); return false end
    elseif p.kind == "intent_treat" then
        local target = ZS.Ledger.member(p.targetUid)
        m.mindIntent.step = "treat"
        local task = { role = "medic", kind = "treat_patient", key = "patient:" .. target.uid,
            fingerprint = p.medCount .. ":" .. ZS.round(p.health * 100), targets = { { uid = target.uid, key = "patient:" .. target.uid } },
            goal = 1, priority = p.health < 0.4 and 100 or 80, reason = "care_friend", hours = 3,
            intentId = m.mindIntent.id }
        return ZS.SmartTasks.start(m, task, actor(m).generation, decision)
    elseif p.kind == "intent_task" then
        p.task.intentId = m.mindIntent.id
        return ZS.SmartTasks.start(m, p.task, actor(m).generation, decision)
    elseif p.kind == "rumor_warn" then
        local belief = ZS.Knowledge.get(m, p.targetUid)
        belief.warned = true
        s.mindWarnings = s.mindWarnings or {}
        if not s.mindWarnings[p.targetUid] then
            s.mindWarnings[p.targetUid] = ZS.hours()
            ZS.Ledger.journal(s.sid, "j_mind_warning", { name = m.name })
            ZS.Sync.say(ZS.shellFor(m.uid), "mind_warning")
        end
        -- Keep a bounded warning ledger, not a history of every rumor ever created.
        local ids = ZS.keys(s.mindWarnings); while #ids > 12 do s.mindWarnings[ids[1]] = nil; table.remove(ids, 1) end
    elseif p.kind == "rumor_verify" then
        local rumor = ZS.Stories.rumor(s, p.targetUid)
        rumor.mindClaim = m.uid
        m.mindIntent = { id = ZS.Ledger.nextId("intent"), kind = "verify_report", rumorId = rumor.id, step = "verify",
            attempts = 1, untilHours = ZS.hours() + 48 }
        if not M.send(m, { dest = { x = rumor.x, y = rumor.y, z = 0 }, supply = rumor.cat or "any", rumor = ZS.copy(rumor) }) then
            M.endIntent(m, "run_failed"); return false
        end
    elseif string.sub(p.kind, 1, 7) == "social_" then
        m.mindSocialAfterHours = ZS.hours() + 6
        local other = ZS.Ledger.member(p.targetUid)
        local x, y, z = ZS.position(ZS.shellFor(other.uid))
        if p.kind == "social_distance" then
            local rect = s.rects[1]
            local one = { x = rect.x1 + 1, y = rect.y1 + 1 }; local two = { x = rect.x2 - 1, y = rect.y2 - 1 }
            local spot = ZS.dist2(x, y, one.x, one.y) > ZS.dist2(x, y, two.x, two.y) and one or two
            x, y, z = spot.x, spot.y, 0
        end
        return ZS.SmartTasks.start(m, { role = "idle", kind = p.kind, key = p.key, fingerprint = p.fingerprint,
            targets = { { uid = other.uid, generation = actor(other).generation, x = x, y = y, z = z,
                key = "social:" .. other.uid } }, goal = 1, hours = 2, priority = 45, reason = p.reason }, actor(m).generation, decision)
    end
    ZS.Smart.status(m, "idle", p.reason)
    ZS.Ledger.touchMember(m.uid)
    return true
end

function M.socialDone(m, d)
    local t = m.smartTask
    if not t or d.smartTask ~= t.id then return false, "target_changed" end
    local target = t.targets[1]; local other = target and ZS.Ledger.member(target.uid)
    local r = other and actor(other)
    if not other or not r or r.generation ~= target.generation or not eligiblePeer(m, other, t.kind == "social_distance") then return false, "target_changed" end
    if t.kind == "social_distance" then
        local x, y = ZS.position(ZS.shellFor(m.uid))
        if not x or not ZS.Territory.contains(home(m).rects, x, y, 0) or ZS.Knowledge.near(m, other, 6) then
            return false, "target_changed"
        end
    end
    if t.kind ~= "social_distance" and not ZS.Knowledge.near(m, other, 6) then return false, "target_changed" end
    local s = home(m)
    if t.kind == "social_support" then
        other.needs = other.needs or {}; other.needs.social = ZS.clamp((other.needs.social or 50) + 6, 0, 100)
        ZS.Memories.add(other, "mind_supported", { name = m.name }); ZS.Bonds.change(s, m, other, 3)
        ZS.Sync.say(ZS.shellFor(m.uid), "mind_support", { other = other.name })
    elseif t.kind == "social_reconcile" then
        local bond = ZS.Bonds.get(s, m, other, false)
        if not bond or bond.kind ~= "rivals" then return false, "target_changed" end
        local chance = ZS.clamp(0.35 + (((m.traits or {}).sociability or 50) + ((other.traits or {}).sociability or 50) - 100) / 200, 0.1, 0.8)
        if ZS.chance() >= chance then m.mindSocialAfterHours = ZS.hours() + 6; return false, "social_declined" end
        ZS.Bonds.change(s, m, other, 5); ZS.Memories.add(m, "mind_talked", { name = other.name })
        ZS.Sync.say(ZS.shellFor(m.uid), "mind_reconcile", { other = other.name })
    elseif t.kind == "social_request" then
        ZS.Knowledge.put(other, { id = "aid:" .. m.uid, topic = "aid_request", targetUid = m.uid,
            basis = "witness", source = "npc_request", confidence = 100, atHours = ZS.hours(), untilHours = ZS.hours() + 12 })
        ZS.Sync.say(ZS.shellFor(m.uid), "mind_request")
    end
    m.mindSocialAfterHours = ZS.hours() + 6
    ZS.Ledger.touchMember(other.uid)
    return true
end

function M.taskResult(m, task, result)
    local i = m.mindIntent
    if not i or task.intentId ~= i.id then return end
    if result ~= "completed" then M.endIntent(m, result); return end
    if i.kind == "care_friend" then
        i.step = "check"
        local target = ZS.Ledger.member(i.targetUid)
        M.endIntent(m, target and ZS.Work.healthShare(target) > i.initialHealth and "goal_reached" or "not_improved")
    elseif i.kind == "prepare_home" then
        if i.step == "fortify" then i.step = "patrol" else i.step = "check"; M.endIntent(m, "goal_reached") end
    end
end

function M.afterRun(m, s)
    if not enabled() or not m.run or not m.run.mindOwned then return end
    local i, run = m.mindIntent, m.run
    ZS.Knowledge.share(m)
    if i and ZS.hours() >= i.untilHours then M.endIntent(m, "expired"); return end
    if i and i.id == run.mindIntentId then
        if i.kind == "care_friend" then
            i.step = "treat"
            if not ZS.Storage.loaded(s) or #ZS.Buildings.medicalItems(s) == 0 then M.endIntent(m, "no_meds") end
        elseif i.kind == "verify_report" then
            local known = ZS.Knowledge.get(m, i.rumorId)
            if known and known.basis == "witness" then
                ZS.Stories.forgetRumor(s, i.rumorId)
                M.endIntent(m, known.verdict and "report_confirmed" or "report_disproved")
            else M.endIntent(m, "not_verified") end
        end
    end
end

function M.public(m)
    local i = m.mindIntent
    return { intent = i and { kind = i.kind, step = i.step, targetUid = i.targetUid } or nil,
        lastIntent = ZS.copy(m.mindLastIntent), lastChoice = ZS.copy(m.mindLastChoice), knowledge = ZS.Knowledge.public(m) }
end
return M
