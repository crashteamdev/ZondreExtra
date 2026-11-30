-- A-Life decision module "zsSettler". It runs wherever A-Life runs the NPC's
-- brain (the owning client in MP, the server/SP otherwise) and reads only the
-- public view (ZS.State):
--   * re-asserts the memory keys A-Life does not replicate (adminAnchor, supplyDepot,
--     scavengeWanted) because the executing client's copy is the one that sticks;
--   * runs server directives (walk somewhere, do something, report "done");
--   * runs the follow role (never handing a follower back to A-Life's own plans);
--   * walks a member found outside the territory home, one leg at a time;
--   * otherwise returns nil so A-Life's own stance / scavenge modules take over.

require "ProjectALife/Combat/ALifeWeapons"
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_CompanionExecutor"
require "ZondreSettlement/ZS_EquipmentState"

require "ProjectALife/Behaviours/ALifeModuleRegistry"
require "ProjectALife/Loot/ALifeScavenging"

local ZS = ZondreSettlement
local State = ZS.State
local Module = ZS.Module or { work = {}, metrics = { evaluated = 0, directives = 0, done = 0, follow = 0,
    home = 0, why = {} }, noted = {} }
ZS.Module = Module
Module.metrics.why = Module.metrics.why or {}
Module.noted = Module.noted or {}

-- Why the module could not lead a member: counted, and logged once per member and
-- reason, so a live log shows where the chain breaks (see the "hooks" line).
local function note(uid, reason)
    Module.metrics.why[reason] = (Module.metrics.why[reason] or 0) + 1
    local key = tostring(uid) .. ":" .. reason
    if Module.noted[key] then return end
    Module.noted[key] = true
    ZS.log("module", ZS.isMPClient() and "client" or "server", tostring(uid), reason)
end
Module.note = note

function Module.report()
    local parts = {}
    for _, reason in ipairs(ZS.keys(Module.metrics.why)) do
        parts[#parts + 1] = reason .. ":" .. tostring(Module.metrics.why[reason])
    end
    return "evaluated=" .. Module.metrics.evaluated .. " follow=" .. Module.metrics.follow
        .. " home=" .. Module.metrics.home .. " why=" .. (parts[1] and table.concat(parts, ",") or "none")
end

-- extra supply categories for A-Life's scavenger (shared table, both sides)
local function extendKeywords()
    local scavenging = ProjectALife and ProjectALife.Scavenging
    if scavenging == nil or type(scavenging.wantedKeywords) ~= "table" then return end
    local keywords = scavenging.wantedKeywords
    keywords.weapons = keywords.weapons or { "weapon", "bat", "machete", "knife", "pistol", "rifle", "shotgun", "axe", "crowbar" }
    keywords.materials = keywords.materials or { "plank", "nail", "sheet", "wire", "tape", "glue", "screw", "log", "scrap" }
end
extendKeywords()

local function executing()
    if type(isClient) == "function" and isClient() == true then
        local executor = ProjectALife and ProjectALife.Executor
        return executor ~= nil and type(executor.clientAuthority) == "function" and executor.clientAuthority() == true
    end
    return true
end

local function persist(ctx, actor, key, value)
    local memory = type(actor.memory) == "table" and actor.memory or {}
    local current = memory[key]
    if type(value) == "table" and type(current) == "table" then
        if current.x == value.x and current.y == value.y and current.z == value.z then return end
    elseif current == value then
        return
    end
    if ctx ~= nil and type(ctx.persistMemory) == "function" then
        pcall(ctx.persistMemory, actor, key, value)
    else
        memory[key] = value
        actor.memory = memory
    end
end

-- keys A-Life does not mirror server -> client; the executor re-asserts them
function Module.assertMemory(actor, view, ctx)
    persist(ctx, actor, "adminAnchor", true)
    if State.striking(view) then persist(ctx, actor, "targetUsername", view.strike.victim) end
    local territory = State.territory(view.sid)
    if view.role == "scavenger" and territory ~= nil then
        local depot = territory.depot or territory.hearth
        if depot ~= nil then persist(ctx, actor, "supplyDepot", { x = depot.x, y = depot.y, z = depot.z or 0 }) end
        local supply = view.params and view.params.supply or nil
        if supply == "any" then supply = nil end
        persist(ctx, actor, "scavengeWanted", supply)
    end
end

local function shellPosition(shell)
    return ZS.position(shell)
end

local function playerByKey(key)
    return ZS.playerByKey(key)
end

local function idleState(ctx, actor, intent, ms)
    if ctx ~= nil and type(ctx.setActivity) == "function" then pcall(ctx.setActivity, actor, "idle", intent) end
    return { kind = "idle", intent = intent, cooldownUntilMs = (ctx and ctx.now or ZS.nowMs()) + (ms or 800) }
end

local function moveTo(ctx, actor, shell, target, intent, opts)
    if ctx == nil or type(ctx.startMovement) ~= "function" then return nil end
    local ok, state = pcall(ctx.startMovement, actor, shell, target, intent, opts or {})
    if ok then return state end
    return nil
end

local function animate(shell, id)
    local animations = ProjectALife and ProjectALife.Animations
    if animations ~= nil and type(animations.apply) == "function" then pcall(animations.apply, shell, id) end
end

-- follow ---------------------------------------------------------------------------

-- Walks toward target, else straight at fallback, else half way there. A refused
-- path must not hand the member back to A-Life's own plans (that is a settler
-- "doing their own thing" instead of following or going home).
local function moveSomehow(ctx, actor, shell, target, fallback, intent, opts)
    local state = moveTo(ctx, actor, shell, target, intent, opts)
    if state ~= nil then return state end
    if fallback ~= nil and (fallback.x ~= target.x or fallback.y ~= target.y) then
        state = moveTo(ctx, actor, shell, fallback, intent, opts)
        if state ~= nil then return state end
    end
    local sx, sy = shellPosition(shell)
    if sx == nil then return nil end
    local half = { x = (sx + target.x) / 2, y = (sy + target.y) / 2, z = target.z }
    if ZS.dist2(sx, sy, half.x, half.y) < 1 then return nil end
    return moveTo(ctx, actor, shell, half, intent, opts)
end
Module.moveSomehow = moveSomehow

function Module.follow(actor, shell, ctx, view)
    local leader = playerByKey(view.leader)
    if leader == nil then
        note(actor.uid, "no_leader")
        return idleState(ctx, actor, "follow_wait", 1000)
    end
    local lx, ly, lz = ZS.position(leader)
    local sx, sy = shellPosition(shell)
    if lx == nil or sx == nil then
        note(actor.uid, "no_position")
        return idleState(ctx, actor, "follow_wait", 1000)
    end
    local decisions = ProjectALife.DecisionLoop
    local spot = { x = lx, y = ly, z = math.floor(lz or 0) }
    local target = spot
    if decisions ~= nil and type(decisions.followTarget) == "function" then
        local ok, value = pcall(decisions.followTarget, shell, spot)
        if ok and value ~= nil then target = value end
    end
    if target.close == true then return idleState(ctx, actor, "follow_close", 500) end
    Module.metrics.follow = Module.metrics.follow + 1
    local far = ZS.dist2(sx, sy, lx, ly) > ZS.tuning.followRunTiles * ZS.tuning.followRunTiles
    local state = moveSomehow(ctx, actor, shell, target, spot, "follow", { pace = far and "run" or "walk",
        timeoutMs = ZS.tuning.followTimeoutMs })
    if state ~= nil then return state end
    note(actor.uid, "move_refused")
    return idleState(ctx, actor, "follow_wait", 1000)
end

-- going home -------------------------------------------------------------------------
-- Roles that live inside the territory. A-Life's stance walks the whole way in
-- one path and just stands when that path is refused; from afar we walk legs.

Module.awayRoles = { follow = true, scavenger = true, quarantine = true }

function Module.homeLeg(sx, sy, home, legTiles)
    local dx, dy = home.x - sx, home.y - sy
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= legTiles then return { x = home.x, y = home.y, z = home.z or 0 } end
    local k = legTiles / distance
    return { x = sx + dx * k, y = sy + dy * k, z = 0 }
end

function Module.goHome(actor, shell, ctx, view)
    if Module.awayRoles[view.role or ""] or State.striking(view) then return nil end
    local territory = State.territory(view.sid)
    if territory == nil then return nil end
    local sx, sy = shellPosition(shell)
    if sx == nil or State.inTerritory(view.sid, sx, sy, ZS.tuning.homeMargin) then return nil end
    local home = ZS.Territory.anchor(territory)
    if home == nil then return nil end
    Module.metrics.home = Module.metrics.home + 1
    local leg = Module.homeLeg(sx, sy, home, ZS.tuning.homeLegTiles)
    local state = moveSomehow(ctx, actor, shell, leg, nil, "go_home", { pace = "walk", timeoutMs = 20000 })
    if state ~= nil then return state end
    note(actor.uid, "home_refused")
    return idleState(ctx, actor, "go_home_wait", 1500)
end

-- directives -------------------------------------------------------------------------
-- directive = { id, kind, x, y, z, reach, pose, poseMs, pace, faceX, faceY }

function Module.directive(actor, shell, ctx, view)
    local directive = view.directive
    if type(directive) ~= "table" or directive.x == nil then return nil end
    local now = ctx and ctx.now or ZS.nowMs()
    local work = Module.work[actor.uid]
    if work == nil or work.id ~= directive.id then
        work = { id = directive.id, phase = "move" }
        Module.work[actor.uid] = work
        Module.metrics.directives = Module.metrics.directives + 1
    end
    if work.phase == "done" then return idleState(ctx, actor, "directive_wait", 1500) end
    local sx, sy, sz = shellPosition(shell)
    if sx == nil then return nil end
    local reach = tonumber(directive.reach) or 1.5
    local close = ZS.dist2(sx, sy, directive.x, directive.y) <= reach * reach
        and math.floor(sz or 0) == math.floor(directive.z or 0)
    if work.phase == "move" then
        if not close then
            return moveTo(ctx, actor, shell, { x = directive.x, y = directive.y, z = directive.z or 0 },
                directive.kind or "directive", { pace = directive.pace, timeoutMs = 20000 })
        end
        work.phase = "act"
        work.untilMs = now + (tonumber(directive.poseMs) or 0)
        -- turned to what they came for (the car door they get in by)
        if directive.faceX ~= nil and directive.faceY ~= nil then
            pcall(function() shell:faceLocationF(directive.faceX, directive.faceY) end)
        end
        if directive.pose ~= nil then animate(shell, directive.pose) end
    end
    if work.phase == "act" then
        if now < (work.untilMs or 0) then return idleState(ctx, actor, "directive_" .. tostring(directive.kind), 500) end
        work.phase = "done"
        Module.metrics.done = Module.metrics.done + 1
        if directive.pose ~= nil then animate(shell, "stand") end
        ZS.Net.toServer("done", { uid = actor.uid, id = directive.id })
        return idleState(ctx, actor, "directive_done", 1500)
    end
    return nil
end

-- evaluate ---------------------------------------------------------------------------

function Module.evaluate(actor, shell, ctx)
    if type(actor) ~= "table" or actor.uid == nil then return nil end
    local view = State.member(actor.uid)
    if view == nil then return nil end
    if not ZS.enabled() then return nil end
    if view.status ~= "active" then return nil end
    if not executing() then
        note(actor.uid, "not_executing")
        return nil
    end
    Module.metrics.evaluated = Module.metrics.evaluated + 1
    Module.assertMemory(actor, view, ctx)
    ZS.EquipmentState.observe(actor, shell, view)
    -- a traitor's strike: A-Life's manhunt goes after the victim, not after the leader
    if State.striking(view) then return nil end
    if view.directive ~= nil then
        local state = Module.directive(actor, shell, ctx, view)
        if state ~= nil then return state end
    end
    local contextual = ZS.CompanionExecutor.evaluate(actor, shell, ctx, view)
    if contextual ~= nil then return contextual end
    if view.role == "follow" then return Module.follow(actor, shell, ctx, view) end
    return Module.goHome(actor, shell, ctx, view)
end

local function register()
    local registry = ProjectALife and ProjectALife.ModuleRegistry
    if registry == nil or type(registry.register) ~= "function" then return false end
    if type(registry.get) == "function" and registry.get("zsSettler") ~= nil then return true end
    local ok = registry.register({
        id = "zsSettler",
        label = "Settler",
        summary = "ZondreSettlement: roles and orders of settlement members.",
        kind = "orders",
        dispatch = "decision",
        priority = 4,
        evaluate = function(actor, shell, ctx) return Module.evaluate(actor, shell, ctx) end,
    })
    return ok == true
end
Module.register = register
register()
ZS.CompanionExecutor.register()

-- When a member's role or directive changes, drop A-Life's current plan so the
-- new orders apply now instead of after the current walk.
-- Calls A-Life answers before any module (an outpost alarm, a support call):
-- a recruit's old people must not pull them away. The server drops them too,
-- but the executing client's copy is the one A-Life reads.
Module.foreignCalls = { "outpostAlert", "supportRole", "supportSpotlightObjective", "objective" }
function Module.dropForeignCalls(uid)
    local registry = ProjectALife and ProjectALife.ActorRegistry
    if registry == nil or type(registry.peek) ~= "function" or type(registry.updateTransient) ~= "function" then
        return false
    end
    local current = registry.peek(uid)
    if current == nil or type(current.memory) ~= "table" then return false end
    local any = false
    for _, key in ipairs(Module.foreignCalls) do
        if current.memory[key] ~= nil then any = true end
    end
    if not any then return false end
    local ok, done = pcall(registry.updateTransient, uid, current.revision, function(record)
        if type(record.memory) ~= "table" then return end
        for _, key in ipairs(Module.foreignCalls) do record.memory[key] = nil end
    end, true)
    return ok and done ~= nil
end

-- A new member (a recruit) drops whatever A-Life had them doing too.
State.onChange(function(kind, uid, before, after)
    if kind ~= 'member' then return end
    if after == nil then
        Module.work[uid]=nil; ZS.CompanionExecutor.cancel(uid); ZS.EquipmentState.forget(uid)
        return
    end
    local changed = before == nil or before.role ~= after.role or before.status ~= after.status
        or (before.directive and before.directive.id) ~= (after.directive and after.directive.id)
        or (before.params and before.params.supply) ~= (after.params and after.params.supply)
        or (before.contextPlan and before.contextPlan.id) ~= (after.contextPlan and after.contextPlan.id)
    if not changed then return end
    Module.work[uid] = nil
    ZS.CompanionExecutor.cancel(uid)
    if before == nil and executing() then Module.dropForeignCalls(uid) end
    local decisions = ProjectALife and ProjectALife.DecisionLoop
    if decisions ~= nil and type(decisions.refreshDirective) == "function" and executing() then
        pcall(decisions.refreshDirective, uid)
    end
end)

-- once a game day: what the module did on this side (diagnostics for live logs)
local lastReport
local function daily()
    if Module.metrics.evaluated == 0 and ZS.isEmpty(Module.metrics.why) then return end
    local line = Module.report()
    if line == lastReport then return end
    lastReport = line
    ZS.log("module", ZS.isMPClient() and "client" or "server", line)
end
if type(Events) == "table" and Events.EveryDays ~= nil then Events.EveryDays.Add(daily) end

return Module
