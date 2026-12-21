-- Every integration point with Project A-Life. A-Life has no event API, so we
-- wrap functions of its public tables. Each wrapper is installed once, calls the
-- original for everything that is not ours, and is probed and logged:
--   [ZS] hooks relations.status=ok doors.keepsOut=ok ...
-- This file lives in server/ but is loaded by clients too (A-Life runs NPC brains
-- on the owning client), so it must only depend on ZS.State, never the ledger.

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Russian"

require "ProjectALife/Behaviours/ALifeModuleRegistry"
require "ProjectALife/Decisions/ALifeRelations"
require "ProjectALife/Decisions/ALifeReputation"
require "ProjectALife/Decisions/ALifeTargetPolicy"
require "ProjectALife/Movement/ALifeDoorPolicy"
require "ProjectALife/Loot/ALifeScavenging"
require "ProjectALife/World/ALifeBaseHeat"
require "ProjectALife/Core/ALifePersistence"
require "ProjectALife/Talk/ALifeTalkIntents"
require "ProjectALife/Talk/ALifeDialogueData"
require "ProjectALife/Talk/ALifeTalk"
require "ProjectALife/Senses/ALifePerception"
require "ProjectALife/Combat/ALifeCombatApproach"

local ZS = ZondreSettlement
local State = ZS.State
local Hooks = ZS.Hooks or { status = {} }
ZS.Hooks = Hooks
Hooks.metrics = Hooks.metrics or {}

-- module overlay policy for members ------------------------------------------------

Hooks.alwaysOn = { zsSettler = true, stance = true, cover = true, withdraw = true, healing = true, weave = true,
    zsContextResponse = true,
    gunner = true, strafe = true, flanking = true, idleLife = true, panic = true, careful = true, talk = true,
    orders = true, medic = true }
Hooks.alwaysOff = { robbery = true, leader = true, groupMarch = true, regroup = true, spread = true,
    patrolRest = true, patrolAnchor = true, radioman = true, doorstack = true, cqbsweep = true, fortify = true,
    nightHold = true, flee = true }
Hooks.byRole = {
    scavenger = { scavenge = true, investigate = true, search = true },
    guard = { search = true, investigate = true },
    patrol = { search = true, investigate = true },
    watch = { search = true, investigate = true },
    follow = { search = true },
}

local function memberOf(actor)
    if type(actor) ~= "table" or type(rawget(actor, "uid")) ~= "string" then return nil end
    return State.member(actor.uid)
end

local function activeMember(actor)
    local view = memberOf(actor)
    if view == nil then return nil end
    if view.status ~= nil and view.status ~= "active" and view.status ~= "away" then return nil end
    return view
end
Hooks.memberOf = activeMember

-- install helper ---------------------------------------------------------------------

local function wrap(label, tbl, name, make)
    if type(tbl) ~= "table" then Hooks.status[label] = "missing"; return false end
    local original = tbl[name]
    if type(original) ~= "function" then Hooks.status[label] = "missing"; return false end
    local marker = "__zs_" .. name
    if rawget(tbl, marker) ~= nil then Hooks.status[label] = "ok"; return true end
    tbl[name] = make(original)
    rawset(tbl, marker, original)
    Hooks.status[label] = "ok"
    return true
end
Hooks.wrap = wrap

-- 1. which A-Life modules a member may run -----------------------------------------------

local function installAllows()
    local registry = ProjectALife.ModuleRegistry
    return wrap("modules.allows", registry, "allows", function(original)
        return function(actor, id)
            local view = activeMember(actor)
            if view == nil then return original(actor, id) end
            if Hooks.alwaysOff[id] then return false end
            if id == "zsSettler" then return ZS.enabled() end
            if not registry.isEnabled(id) then return false end
            if Hooks.alwaysOn[id] then return true end
            local byRole = Hooks.byRole[view.role or ""]
            if byRole ~= nil and byRole[id] then return true end
            return false
        end
    end)
end

-- 2. relations ------------------------------------------------------------------------------

local function grudgeAgainst(actor, player)
    local memory = type(actor) == "table" and actor.memory or nil
    if type(memory) ~= "table" or type(memory.hostileToPlayerKeys) ~= "table" then return false end
    local key = ZS.playerKey(player)
    return key ~= nil and memory.hostileToPlayerKeys[key] == true
end

-- the settlement owners currently online (used to judge outsiders)
function Hooks.ownersOnline(sid)
    local result = {}
    for _, player in ipairs(ZS.onlinePlayers()) do
        if State.isOwner(sid, player) then result[#result + 1] = player end
    end
    return result
end

local hostileCache = {}
-- Is an outsider NPC hostile to the people of a settlement?
function Hooks.outsiderHostileTo(outsider, sid, originalStance)
    if type(outsider) ~= "table" or type(rawget(outsider, "uid")) ~= "string" then return false end
    local now = ZS.nowMs()
    local key = tostring(outsider.uid) .. "|" .. tostring(sid)
    local cached = hostileCache[key]
    if cached ~= nil and cached.revision == State.revision and now - cached.at < 2000 then
        return cached.value
    end
    local value = false
    local memory = type(outsider.memory) == "table" and outsider.memory or {}
    if memory.hostileOverride == true then
        value = true
    else
        for _, player in ipairs(Hooks.ownersOnline(sid)) do
            local ok, stance = pcall(originalStance, outsider, player)
            if ok and stance == "hostile" then value = true; break end
        end
    end
    hostileCache[key] = { at = now, value = value, revision = State.revision }
    return value
end

local function installRelations()
    local relations = ProjectALife.Relations
    local okStance = wrap("relations.playerStance", relations, "playerStance", function(original)
        return function(actor, player)
            local view = activeMember(actor)
            if view == nil or player == nil then return original(actor, player) end
            if State.strikeAgainst(view, player) then return "hostile" end
            if State.isOwner(view.sid, player) then return "friendly" end
            if grudgeAgainst(actor, player) then return "hostile" end
            local stance = original(actor, player)
            -- settlers do not carry their old faction's war with strangers
            if stance == "hostile" then return "careful" end
            return stance
        end
    end)
    local okHostile = wrap("relations.hostileToPlayer", relations, "hostileToPlayer", function(original)
        return function(actor, player)
            local view = activeMember(actor)
            if view == nil or player == nil then return original(actor, player) end
            if State.strikeAgainst(view, player) then return true end
            if State.isOwner(view.sid, player) then return false end
            return grudgeAgainst(actor, player)
        end
    end)
    local okStatus = wrap("relations.status", relations, "status", function(original)
        return function(source, target)
            local a, b = activeMember(source), activeMember(target)
            if a == nil and b == nil then return original(source, target) end
            if a ~= nil and b ~= nil and a.sid == b.sid then
                if State.striking(a) or State.striking(b) then return "hostile" end
                return "friendly"
            end
            local stanceFn = rawget(relations, "__zs_playerStance") or relations.playerStance
            if a ~= nil and b == nil then
                -- a settler looking at an outsider
                if Hooks.outsiderHostileTo(target, a.sid, stanceFn) then return "hostile" end
                local status = original(source, target)
                if status == "friendly" then return "neutral" end
                return status
            end
            if a == nil and b ~= nil then
                -- an outsider looking at a settler
                if Hooks.outsiderHostileTo(source, b.sid, stanceFn) then return "hostile" end
                local status = original(source, target)
                if status == "friendly" then return "neutral" end
                return status
            end
            return original(source, target)
        end
    end)
    return okStance and okHostile and okStatus
end

-- 3./4. doors and loot inside the settlement ---------------------------------------------------

local function installDoors()
    local doors = ProjectALife.DoorPolicy
    local okDoors = wrap("doors.keepsOut", doors, "keepsOut", function(original)
        return function(actor, x, y, baseOnly)
            local view = activeMember(actor)
            if view ~= nil and State.inTerritory(view.sid, x, y, ZS.tuning.homeMargin) then return false end
            return original(actor, x, y, baseOnly)
        end
    end)
    local scavenging = ProjectALife.Scavenging
    local okLoot = wrap("loot.keptOut", scavenging, "keptOut", function(original)
        return function(actor, target)
            local view = activeMember(actor)
            if view ~= nil and type(target) == "table"
                    and State.inTerritory(view.sid, tonumber(target.x), tonumber(target.y), ZS.tuning.homeMargin) then
                -- never loot our own storage
                return true
            end
            return original(actor, target)
        end
    end)
    return okDoors and okLoot
end

-- 5. settlements are player bases for A-Life (no spawns, outsiders keep out) -------------------

local function withSettlements(list)
    local result = {}
    if type(list) == "table" then
        for _, base in ipairs(list) do result[#result + 1] = base end
    end
    for _, base in ipairs(State.bases()) do result[#result + 1] = base end
    return result
end

local function installBases()
    local okHeat = wrap("bases.heat", ProjectALife.BaseHeat, "bases", function(original)
        return function(...)
            return withSettlements(original(...))
        end
    end)
    local okMirror = wrap("bases.mirror", ProjectALife.DoorPolicy, "mirroredBases", function(original)
        return function(...)
            local list = original(...)
            local result = {}
            for _, base in ipairs(type(list) == "table" and list or {}) do
                -- the mirror may already carry our entries (it reads BaseHeat.bases on the server)
                if not (type(base) == "table" and type(base.key) == "string" and string.sub(base.key, 1, 3) == "zs:") then
                    result[#result + 1] = base
                end
            end
            return withSettlements(result)
        end
    end)
    return okHeat and okMirror
end

-- 5b. a famous settlement draws A-Life's own raids (server: EncounterDirector reads
-- BaseHeat.target to scale raid chance and to aim raids at the base) ----------------------

-- fame 0..100 counts as heat score 0..50 (A-Life: x1 + score/25, anchored from 30)
Hooks.fameHeatScale = 0.5
Hooks.fameHeatReach = 150

function Hooks.fameHeat(player)
    if ZS.get("SettlementRaidHeat") == false then return nil end
    local sid = State.settlementOf(player)
    local territory = sid and State.territory(sid)
    if territory == nil then return nil end
    local fame = tonumber(territory.fame) or 0
    if fame <= 0 then return nil end
    local x, y = ZS.position(player)
    if x == nil or (ZS.Territory.distance(territory.rects, x, y) or math.huge) > Hooks.fameHeatReach then return nil end
    return fame * Hooks.fameHeatScale, ZS.Territory.center(territory.rects)
end

local function installHeat()
    local heat = ProjectALife.BaseHeat
    return wrap("bases.target", heat, "target", function(original)
        return function(player)
            local result = original(player)
            if type(result) ~= "table" then return result end
            local ok, score, center = pcall(Hooks.fameHeat, player)
            if not ok or score == nil or score <= (tonumber(result.score) or 0) then return result end
            result.score = score
            if not result.cooling then
                result.mult = heat.multiplier(score)
                if center ~= nil and score >= (heat.settings and heat.settings.anchorThreshold or 30) then
                    result.x, result.y, result.z, result.anchor = center.x, center.y, 0, true
                end
            end
            return result
        end
    end)
end

-- 6. hurting your own settlers is between you and them ---------------------------------------------

local function victimView(target)
    if type(target) == "table" and type(rawget(target, "uid")) == "string" then return activeMember(target) end
    local uid = ZS.uidOfShell(target)
    return uid ~= nil and activeMember({ uid = uid }) or nil
end

local function installReputation()
    local reputation = ProjectALife.Reputation
    local function guard(kind)
        return function(original)
            return function(player, target)
                local view = victimView(target)
                if view ~= nil and player ~= nil and State.isOwner(view.sid, player) then
                    if ZS.Loyalty ~= nil and type(ZS.Loyalty.onHarm) == "function" then
                        pcall(ZS.Loyalty.onHarm, view.uid, player, kind)
                    end
                    return nil
                end
                return original(player, target)
            end
        end
    end
    local okHit = wrap("reputation.damaged", reputation, "onPlayerDamagedActor", guard("attack"))
    local okKill = wrap("reputation.killed", reputation, "onPlayerKilledActor", guard("kill"))
    return okHit and okKill
end

-- 7. a traitor's victim is not protected by the safehouse during the strike --------------------------

function Hooks.isStrikeVictim(target)
    if target == nil then return false end
    local key = ZS.ownerKey(target)
    if key == nil then return false end
    for _, view in pairs(State.members) do
        if State.strikeAgainst(view, key) then return true end
    end
    return false
end

local function installTargets()
    return wrap("targets.protection", ProjectALife.TargetPolicy, "protection", function(original)
        return function(target, square)
            local reason = original(target, square)
            if reason == "target_safehouse" and Hooks.isStrikeVictim(target) then return nil end
            return reason
        end
    end)
end

-- 8. Talk: our choices, free-text intent and the recruitment handler ------------------------------------

Hooks.choices = {
    { id = "ZS_RECRUIT", text = "Come live at our settlement.", words = "join our settlement", topic = "Personal" },
    { id = "ZS_ASK_MOOD", text = "How are you holding up?", words = "how are you holding up", topic = "Personal" },
    { id = "ZS_RECRUIT_GROUP", text = "All of you - come live with us.", words = "all of you join us", topic = "Personal" },
}

local function installChoices()
    local intents = ProjectALife.TalkIntents
    if type(intents) ~= "table" or type(intents.choices) ~= "table" then
        Hooks.status["talk.choices"] = "missing"
        return false
    end
    for _, choice in ipairs(Hooks.choices) do
        local present = false
        for _, row in ipairs(intents.choices) do
            if row.id == choice.id then present = true; break end
        end
        if not present then
            -- Insert settlement topics before the first A-Life answer.
            local at = #intents.choices + 1
            for index, row in ipairs(intents.choices) do
                if row.answer then at = index; break end
            end
            table.insert(intents.choices, at, choice)
        end
    end
    Hooks.status["talk.choices"] = "ok"
    return true
end

Hooks.patterns = "join our settlement|join my settlement|join our base|join my base|join our camp|join my camp"
    .. "|come live with us|live with us|come live at our|move in with us|join our community|want to join us"

local function installDialogue()
    local data = ProjectALife.DialogueData
    return wrap("talk.dialogue", data, "load", function(original)
        return function(...)
            local wasLoaded = data.loaded == true
            local result = original(...)
            if not wasLoaded or data.intentById == nil or data.intentById.ZS_RECRUIT == nil then
                pcall(data.intent, "ZS_RECRUIT", 80, Hooks.patterns, nil)
                pcall(data.intent, "ZS_ASK_MOOD", 40, "how are you holding up|how are you doing here|are you happy here", nil)
                pcall(data.intent, "ZS_RECRUIT_GROUP", 85, "all of you join|your whole group|your people can join|bring your people", nil)
            end
            return result
        end
    end)
end

-- Russian typed text: A-Life's normalizer keeps a-z only; translate first (ZS_Russian)
local function installRussian()
    return wrap("talk.russian", ProjectALife.TalkIntents, "normalize", function(original)
        return function(text, ...)
            if ZS.Russian.hasCyrillic(text) then
                local english = ZS.Russian.translate(text)
                if english ~= nil then text = english end
            end
            return original(text, ...)
        end
    end)
end

local function installTalk()
    local talk = ProjectALife.Talk
    local okRespond = wrap("talk.respond", talk, "respond", function(original)
        return function(player, listener, text, now, choiceIntent)
            local intent = choiceIntent
            if intent == nil and type(text) == "string" then
                local intents = ProjectALife.TalkIntents
                local ok, classified = pcall(intents.classify, text, false, ProjectALife.DialogueData)
                if ok then intent = classified end
            end
            if type(intent) == "string" and string.sub(intent, 1, 3) == "ZS_"
                    and ZS.Recruitment ~= nil and type(ZS.Recruitment.talk) == "function" then
                local ok, said, reason = pcall(ZS.Recruitment.talk, player, listener, intent, now)
                if ok then return said, reason end
                ZS.log("talk handler failed:", said)
                return nil, "unavailable"
            end
            return original(player, listener, text, now, choiceIntent)
        end
    end)
    local okHelped = wrap("talk.onHelped", talk, "onHelped", function(original)
        return function(player, x, y)
            local result = original(player, x, y)
            if ZS.Recruitment ~= nil and type(ZS.Recruitment.onHelped) == "function" then
                pcall(ZS.Recruitment.onHelped, player, x, y)
            end
            return result
        end
    end)
    return okRespond and okHelped
end

-- 10. A-Life drops most actors from its save; settlers always stay ------------------------------------

local function settlerRecord(record)
    local memory = type(record) == "table" and type(record.memory) == "table" and record.memory or nil
    if memory == nil or record.lifecycle == "dead" then return false end
    local group = memory.groupId
    return type(group) == "string" and string.sub(group, 1, 3) == "zs:"
end

local function installPersistence()
    return wrap("persistence.forSave", ProjectALife.Persistence, "forSave", function(original)
        return function(snapshot)
            if type(snapshot) ~= "table" or type(snapshot.records) ~= "table" then return original(snapshot) end
            -- settlers must not use up A-Life's group cap: filter them out first
            local others, settlers = {}, {}
            for _, record in ipairs(snapshot.records) do
                if settlerRecord(record) then settlers[#settlers + 1] = record else others[#others + 1] = record end
            end
            if #settlers == 0 then return original(snapshot) end
            local filtered = {}
            for key, value in pairs(snapshot) do filtered[key] = value end
            filtered.records = others
            local result = original(filtered)
            if type(result) ~= "table" then return result end
            result.records = result.records or {}
            result.operations = result.operations or {}
            local kept = {}
            for _, record in ipairs(result.records) do kept[record.uid] = true end
            local added = {}
            for _, record in ipairs(settlers) do
                if not kept[record.uid] then
                    result.records[#result.records + 1] = record
                    added[record.uid] = true
                end
            end
            for id, operation in pairs(snapshot.operations or {}) do
                if type(operation) == "table" and added[operation.uid] then result.operations[id] = operation end
            end
            if not ZS.isEmpty(added) then
                result.operationOrder = {}
                for _, id in ipairs(snapshot.operationOrder or {}) do
                    if result.operations[id] then result.operationOrder[#result.operationOrder + 1] = id end
                end
            end
            return result
        end
    end)
end

-- 11. a follower is the leader's bodyguard ------------------------------------------------------------
-- Whatever goes for the leader is the follower's threat too, and the follower
-- does not chase anything further than a short leash from the leader.

local leaderCache = {}
-- the online leader of an active follower, if close enough to guard them
function Hooks.guardedLeader(actor, shell)
    local view = activeMember(actor)
    if view == nil or view.status ~= "active" then return nil end
    local leaderKey = view.role == 'follow' and view.leader or nil
    local plan = view.contextPlan
    if not leaderKey and view.smart and plan and plan.generation == actor.generation and plan.role == view.role
        and ZS.nowMs() < plan.untilMs and (plan.action == 'cover' or plan.action == 'close') then leaderKey = plan.owner end
    if leaderKey == nil then return nil end
    -- turning on us or running off: no bodyguard, no leash (A-Life hunts / runs)
    if view.strike ~= nil or (view.directive ~= nil and view.directive.kind == "flee") then return nil end
    local now = ZS.nowMs()
    local cached = leaderCache[leaderKey]
    local leader
    if cached ~= nil and now - cached.at < 250 and now >= cached.at then
        leader = cached.player
    else
        leader = ZS.playerByKey(leaderKey)
        leaderCache[leaderKey] = { at = now, player = leader }
    end
    if leader == nil then return nil end
    local dead = false
    pcall(function() dead = leader:isDead() == true end)
    if dead then return nil end
    if view.role ~= 'follow' then
        local lx, ly, lz = ZS.position(leader)
        local where = actor.worldPosition
        if not where or not lx or math.floor(where.z or 0) ~= math.floor(lz or 0)
            or ZS.dist2(lx,ly,where.x,where.y)>18^2 then return nil end
    end
    if shell ~= nil then
        local lx, ly = ZS.position(leader)
        local sx, sy = ZS.position(shell)
        local reach = ZS.tuning.followGuardReach
        if lx == nil or sx == nil or ZS.dist2(lx, ly, sx, sy) > reach * reach then return nil end
    end
    return leader
end

local function ownedShell(body)
    local owned = false
    pcall(function()
        local data = body:getModData()
        owned = type(data) == "table" and (data.ProjectALifeOwned == true or data.ProjectALifeUID ~= nil)
    end)
    return owned
end

-- A live zombie going for the leader, or the nearest one right next to them.
function Hooks.leaderThreat(leader, shell)
    local lx, ly, lz = ZS.position(leader)
    if lx == nil then return nil end
    local perception = ProjectALife.Perception
    local snapshot = perception and perception.zombieSnapshot or nil
    local bodies = type(snapshot) == "table" and snapshot.bodies or nil
    if type(bodies) ~= "table" then return nil end
    local guard = ZS.tuning.guardLeaderTiles
    local best, bestScore = nil, math.huge
    for _, sampled in ipairs(bodies) do
        local body = sampled.body
        if body ~= nil and body ~= shell and math.floor(tonumber(sampled.z) or 0) == math.floor(lz or 0) then
            local d2 = ZS.dist2(lx, ly, tonumber(sampled.x) or 0, tonumber(sampled.y) or 0)
            if d2 <= guard * guard then
                local alive, hunting = false, false
                pcall(function()
                    alive = body:isDead() ~= true
                    hunting = body:getTarget() == leader
                end)
                if alive and not ownedShell(body) then
                    local score = hunting and d2 - 1000 or d2
                    if score < bestScore then best, bestScore = body, score end
                end
            end
        end
    end
    return best
end

local function installGuard()
    local okThreat = wrap("perception.findThreat", ProjectALife.Perception, "findThreat", function(original)
        return function(actor, shell, mode)
            local threat, distance, kind = original(actor, shell, mode)
            if threat ~= nil then return threat, distance, kind end
            local leader = Hooks.guardedLeader(actor, shell)
            if leader == nil then return threat, distance, kind end
            local zombie = Hooks.leaderThreat(leader, shell)
            if zombie == nil then return threat, distance, kind end
            local sx, sy = ZS.position(shell)
            local zx, zy = ZS.position(zombie)
            Hooks.metrics.guarded = (Hooks.metrics.guarded or 0) + 1
            return zombie, (sx and zx) and ZS.dist2(sx, sy, zx, zy) or 0, "zombie"
        end
    end)
    local okLeash = wrap("combat.leashFor", ProjectALife.Combat, "leashFor", function(original)
        return function(actor)
            local leader = Hooks.guardedLeader(actor, nil)
            if leader == nil then return original(actor) end
            local lx, ly, lz = ZS.position(leader)
            if lx == nil then return original(actor) end
            return { x = lx, y = ly, z = math.floor(lz or 0) }, ZS.tuning.followLeash
        end
    end)
    return okThreat and okLeash
end

-- install -------------------------------------------------------------------------------------------------

function Hooks.install()
    if type(ProjectALife) ~= "table" then
        Hooks.status.alife = "missing"
        return false
    end
    Hooks.status.alife = "ok"
    installAllows()
    installRelations()
    installDoors()
    installBases()
    installTargets()
    installChoices()
    installDialogue()
    installRussian()
    installGuard()
    if ZS.isServerSide() then
        installHeat()
        installReputation()
        installTalk()
        installPersistence()
    end
    return true
end

function Hooks.report()
    local parts = {}
    for _, key in ipairs(ZS.keys(Hooks.status)) do parts[#parts + 1] = key .. "=" .. tostring(Hooks.status[key]) end
    return table.concat(parts, " ")
end

function Hooks.allOk()
    for _, value in pairs(Hooks.status) do
        if value ~= "ok" then return false end
    end
    return true
end

Hooks.install()

local logged = false
local function reinstall()
    Hooks.install()
    if not logged then
        logged = true
        ZS.log("hooks", ZS.isMPClient() and "client" or "server", Hooks.report())
    end
end

if type(Events) == "table" then
    if Events.OnGameStart ~= nil then Events.OnGameStart.Add(reinstall) end
    if Events.OnServerStarted ~= nil then Events.OnServerStarted.Add(reinstall) end
end

return Hooks
