-- Members on the server: how a role becomes A-Life memory, the poll that keeps
-- the A-Life record in line with the ledger, re-materialization of lost records,
-- and leaving (dismissed / left / fled / dead).

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Roles"

require "ProjectALife/Core/ALifeActorRegistry"
require "ProjectALife/Offline/ALifeSquadLedger"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members or { cursor = 0, lastPollMs = 0, metrics = { polls = 0, fixed = 0, remat = 0, lost = 0 } }
ZS.Members = Members

local function registry() return ProjectALife and ProjectALife.ActorRegistry end

-- memory keys an encounter / squad / outpost may carry that a settler must drop
Members.clearKeys = { "groupRole", "groupIndex", "groupSize", "squadId", "outpostSquadId", "outpostId",
    "encounter", "encounterKind", "encounterPersistent", "targetUsername", "support", "role",
    "supportForGroupId", "sessionOnly", "robbery", "robberyTruce", "travelLeg", "lootPhase", "lootDone",
    "lootBuildings", "offlineTask", "garrisonRest", "stanceSchedule", "debugSpawn", "natural",
    -- A-Life runs these before any module: an outpost alarm or a support call
    -- would pull a recruit back to their old people instead of following us
    "outpostAlert", "supportRole", "supportSpotlightObjective", "objective" }

-- role-owned keys, cleared before each role writes its own
Members.roleKeys = { "stance", "stanceAnchor", "stanceRole", "stanceRoute", "stanceRouteOneWay", "stanceRouteIndex",
    "stanceHeading", "stanceFace", "garrisonPost", "garrisonBounds", "holdPost", "scavengeArea", "stancePost",
    "stancePostUntilMs" }

function Members.anchorOf(settlement)
    if settlement == nil then return nil end
    return T.anchor(settlement)
end

local function postOf(settlement, index)
    local posts = settlement.posts or {}
    local post = posts[math.max(1, math.min(#posts, tonumber(index) or 1))]
    if post ~= nil then return { x = post.x, y = post.y, z = post.z or 0 }, post.heading end
    return Members.anchorOf(settlement), nil
end

local function farmCenter(settlement)
    local plots = settlement.farmPlots or {}
    if #plots > 0 then
        local c = T.center(plots)
        if c ~= nil then return c end
    end
    return Members.anchorOf(settlement)
end

-- Writes the A-Life memory for a member's role. Pure: memory is a table.
function Members.applyRole(memory, member, settlement)
    for _, key in ipairs(Members.roleKeys) do memory[key] = nil end
    local anchor = Members.anchorOf(settlement)
    memory.groupId = "zs:" .. tostring(member.sid)
    memory.persistent = true
    memory.admin = { persistent = true }
    memory.adminAnchor = true
    memory.home = anchor
    memory.behaviorProfile = "patrol"
    memory.supplyDepot = nil
    memory.scavengeWanted = nil
    local bounds = T.bounds(settlement and settlement.rects or {})
    local role = member.role or "idle"
    local params = member.roleParams or {}
    -- worked to exhaustion: sleeps it off whatever the orders (ZS_Work)
    if member.exhausted and ZS.Roles.work[role] and role ~= "scavenger" then role = "rest" end
    -- the night watchman sleeps by day
    if role == "watch" then
        if ZS.isNight() then
            if #(settlement.posts or {}) > 0 then
                role = "guard"
            else
                role = "patrol"
            end
        else
            role = "rest"
        end
    end
    if role == "idle" or role == "rest" or role == "medic" or role == "cook" or role == "radio" or role == "builder"
            or role == "cleaner" then
        -- work at home (the zsSettler module walks them to a job when there is one)
        memory.stance = "camp"
        memory.stanceAnchor = anchor
    elseif role == "guard" then
        local post, heading = postOf(settlement, params.post)
        memory.stance = "guard"
        memory.stanceAnchor = post
        memory.stanceHeading = heading
        memory.home = post
    elseif role == "patrol" then
        local route = T.perimeterRoute(settlement.rects, 1, anchor and anchor.z or 0)
        if #route > 0 then
            memory.stance = "route"
            memory.stanceRoute = route
            memory.stanceRouteIndex = 1
            memory.stanceAnchor = route[1]
        else
            memory.stance = "guard"
            memory.stanceAnchor = anchor
        end
    elseif role == "quarantine" then
        -- kept apart from everyone (ZS_Infection)
        local spot = ZS.Infection ~= nil and ZS.Infection.quarantineSpot(settlement) or anchor
        memory.stance = "guard"
        memory.stanceAnchor = spot
        memory.home = spot
    elseif role == "farmer" then
        memory.stance = "garrison"
        memory.stanceRole = "farm"
        memory.stanceAnchor = farmCenter(settlement)
        if bounds ~= nil then memory.garrisonBounds = { x1 = bounds.x1, y1 = bounds.y1, x2 = bounds.x2, y2 = bounds.y2 } end
    elseif role == "scavenger" then
        memory.behaviorProfile = "scavenger"
        local depot = settlement.depot or anchor
        memory.supplyDepot = depot and { x = depot.x, y = depot.y, z = depot.z or 0 } or nil
        local supply = params.supply
        if supply ~= nil and supply ~= "any" then memory.scavengeWanted = supply end
        local run = member.run
        if run ~= nil and run.dest ~= nil then
            memory.scavengeArea = { x = run.dest.x, y = run.dest.y, z = run.dest.z or 0 }
        end
        if run == nil or run.state == "idle" or run.state == "cooldown" or run.state == "returning" then
            -- between runs: rest at home
            memory.behaviorProfile = "patrol"
            memory.stance = "camp"
            memory.stanceAnchor = anchor
        elseif run.state == "trapped" and run.spot ~= nil then
            -- cut off out there (ZS_Stories): hold the spot and wait for help
            local spot = { x = run.spot.x, y = run.spot.y, z = run.spot.z or 0 }
            memory.behaviorProfile = "patrol"
            memory.supplyDepot, memory.scavengeWanted, memory.scavengeArea = nil, nil, nil
            memory.stance = "guard"
            memory.stanceAnchor = spot
            memory.home = { x = spot.x, y = spot.y, z = spot.z }
        end
    end
    -- follow: no stance, the zsSettler module walks after the leader
    return memory
end

-- Registry update with one retry on a revision conflict.
function Members.updateRecord(uid, mutate)
    local reg = registry()
    if reg == nil then return nil, "registry_missing" end
    for _ = 1, 2 do
        local current = reg.peek(uid)
        if current == nil then return nil, "actor_not_found" end
        local updated, err = reg.update(uid, current.revision, mutate)
        if updated ~= nil then return updated end
        if err ~= "actor_revision_conflict" then return nil, err end
    end
    return nil, "actor_revision_conflict"
end

function Members.ownerKeys(settlement)
    local keys = {}
    for key in pairs(Ledger.ownersOf(settlement)) do keys[#keys + 1] = key end
    return keys
end

-- Pushes the member's role and invariants into the A-Life record.
function Members.sync(member)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return false end
    local ownerKeys = Members.ownerKeys(settlement)
    local updated = Members.updateRecord(member.uid, function(record)
        record.memory = type(record.memory) == "table" and record.memory or {}
        local memory = record.memory
        for _, key in ipairs(Members.clearKeys) do memory[key] = nil end
        Members.applyRole(memory, member, settlement)
        if member.strike ~= nil and member.strike.violent then
            memory.hostileOverride = true
            memory.behaviorProfile = "manhunt"
            memory.targetUsername = member.strike.victim
            memory.stance = nil
        else
            memory.hostileOverride = nil
        end
        -- owners are never on a settler's grudge list
        if type(memory.hostileToPlayerKeys) == "table" then
            for _, key in ipairs(ownerKeys) do memory.hostileToPlayerKeys[key] = nil end
        end
        if type(memory.carefulPlayerKeys) == "table" then
            for _, key in ipairs(ownerKeys) do memory.carefulPlayerKeys[key] = nil end
        end
    end)
    return updated ~= nil
end

-- Removes the uid from the offline squad that rendered it, so the squad does not
-- take our settler away when it renders out.
function Members.detachFromSquad(uid, squadId)
    local squads = ProjectALife and ProjectALife.SquadLedger
    if squadId == nil or squads == nil or type(squads.read) ~= "function" then return true end
    local squad = squads.read(squadId)
    if squad == nil then return true end
    local updated, err = squads.update(squadId, squad.revision, function(q)
        local rendered = q.renderedUids or {}
        for index = #rendered, 1, -1 do
            if rendered[index] == uid then
                table.remove(rendered, index)
                if type(q.members) == "table" and q.members[index] ~= nil then table.remove(q.members, index) end
            end
        end
    end)
    if updated == nil then ZS.log("squad detach failed", squadId, err) end
    return updated ~= nil
end

-- The name on the NPC's ID card (A-Life keeps it as shell metadata).
function Members.nameOf(uid, shell, record)
    shell = shell or ZS.shellFor(uid)
    local name
    local speech = ProjectALife and ProjectALife.Speech
    if shell ~= nil and speech ~= nil and type(speech.variable) == "function" then
        local ok, value = pcall(speech.variable, shell, "ALifeIdentityName")
        if ok and value ~= nil and tostring(value) ~= "" then name = tostring(value) end
    end
    if name == nil and shell ~= nil then
        pcall(function()
            local data = shell:getModData()
            if type(data) == "table" and data.ALifeIdentityName ~= nil then name = tostring(data.ALifeIdentityName) end
        end)
    end
    if name == nil then
        local first = { "Alex", "Sam", "Jordan", "Casey", "Morgan", "Riley", "Jamie", "Taylor", "Drew", "Robin" }
        local seed = ZS.hash(uid)
        name = first[(seed % #first) + 1] .. " #" .. tostring(seed % 1000)
    end
    return name
end

-- leaving ------------------------------------------------------------------------------

-- Turns the record back into an ordinary A-Life NPC.
function Members.release(member, awayFrom)
    local reg = registry()
    if reg == nil or reg.peek(member.uid) == nil then return end
    local settlement = Ledger.settlement(member.sid)
    local far
    if settlement ~= nil and awayFrom ~= false then
        local c = T.center(settlement.rects) or Members.anchorOf(settlement)
        if c ~= nil then
            local angle = (ZS.hash(member.uid) % 360) * math.pi / 180
            far = { x = c.x + math.cos(angle) * 80, y = c.y + math.sin(angle) * 80, z = 0 }
        end
    end
    Members.updateRecord(member.uid, function(record)
        local memory = type(record.memory) == "table" and record.memory or {}
        record.memory = memory
        for _, key in ipairs(Members.roleKeys) do memory[key] = nil end
        memory.groupId, memory.persistent, memory.admin, memory.adminAnchor = nil, nil, nil, nil
        memory.supplyDepot, memory.scavengeWanted = nil, nil
        memory.behaviorProfile = "patrol"
        memory.home = far
        memory.spawnOrigin = far
        if member.strike == nil then memory.hostileOverride = nil end
    end)
end

-- status: "dismissed" | "left" | "fled" | "dead" | "lost"
function Members.leave(member, status, journalKey)
    if member == nil then return end
    if ZS.Smart ~= nil then ZS.Smart.clear(member, false) end
    if status ~= "dead" and status ~= "lost" then Members.release(member, true) end
    if journalKey ~= nil then Ledger.journal(member.sid, journalKey, { name = member.name }) end
    Ledger.removeMember(member.uid, status)
    -- the others remember it
    if status == "dead" or status == "lost" then
        ZS.Memories.addAll(member.sid, "comrade_died", { name = member.name })
    elseif status == "left" or status == "fled" then
        ZS.Memories.addAll(member.sid, "someone_left", { name = member.name })
    end
    if ZS.Raids ~= nil and type(ZS.Raids.onMemberGone) == "function" then pcall(ZS.Raids.onMemberGone, member, status) end
    -- partners may follow, requests and feuds end with them
    for _, name in ipairs({ "Requests", "Challenge", "Bonds" }) do
        local system = ZS[name]
        if system ~= nil and type(system.onGone) == "function" then
            local ok, err = pcall(system.onGone, member, status)
            if not ok then ZS.log(name, "onGone failed:", err) end
        end
    end
end

-- re-materialization -------------------------------------------------------------------

function Members.rematerialize(member)
    local reg = registry()
    if reg == nil or type(reg.create) ~= "function" then return false end
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return false end
    member.remat = member.remat or { count = 0, day = ZS.day() }
    if member.remat.day ~= ZS.day() then member.remat.count, member.remat.day = 0, ZS.day() end
    if member.remat.count >= ZS.tuning.remat.maxPerDay then return false end
    member.remat.count = member.remat.count + 1
    local position = member.lastPos or Members.anchorOf(settlement)
    if position == nil then return false end
    local memory = { identitySeed = member.identitySeed, shellState = ZS.copy(member.shellState),
        dialogueRole = member.dialogueRole }
    for _, key in ipairs(Members.clearKeys) do memory[key] = nil end
    Members.applyRole(memory, member, settlement)
    local record, err = reg.create({
        operationId = "zs:remat:" .. member.uid .. ":" .. tostring(ZS.day()) .. ":" .. tostring(member.remat.count),
        fingerprint = "zs:" .. member.uid,
        uid = member.uid,
        profileId = member.profileId,
        factionId = member.factionId,
        worldPosition = { x = position.x, y = position.y, z = position.z or 0 },
        memory = memory,
    })
    if record == nil then
        ZS.log("re-materialize failed", member.uid, err)
        return false
    end
    Members.metrics.remat = Members.metrics.remat + 1
    ZS.log("re-materialized", member.uid, member.name)
    return true
end

-- on their own ------------------------------------------------------------------------------

-- Puts an unloaded A-Life record somewhere else (it shows up there when loaded).
function Members.moveRecord(uid, position)
    return Members.updateRecord(uid, function(record)
        record.worldPosition = { x = position.x, y = position.y, z = position.z or 0 }
    end) ~= nil
end

-- Striking, running off (a traitor) or busy with an order: not coming home now.
function Members.busyElsewhere(member)
    return member.strike ~= nil or member.directive ~= nil
        or (member.plan ~= nil and member.plan.phase == "fleeing")
end

-- Roles that do not live inside the territory (the rest walk home when outside).
Members.awayRoles = { follow = true, scavenger = true, quarantine = true }
Members.walkTilesPerHour = 300

-- A member with a home role, outside the territory, nobody around to see them:
-- they walk home on their own, as long as the way takes.
function Members.walkHome(member, settlement, record)
    local home = Members.anchorOf(settlement)
    local pos = member.lastPos
    local stay = record.lifecycle == "active" or Members.awayRoles[member.role or "idle"]
        or member.ride ~= nil or member.status ~= "active" or Members.busyElsewhere(member) or home == nil or pos == nil
        or T.contains(settlement.rects, pos.x, pos.y, ZS.tuning.homeMargin)
    if stay then
        -- loaded again: the executor walks them (ZS_Module.goHome)
        member.homeTrip = nil
        return false
    end
    local now = ZS.hours()
    local trip = member.homeTrip
    if trip == nil then
        local tiles = math.sqrt(ZS.dist2(pos.x, pos.y, home.x, home.y))
        member.homeTrip = { startHours = now, etaHours = now + tiles / Members.walkTilesPerHour }
        return false
    end
    if now < (tonumber(trip.etaHours) or now) then return false end
    member.homeTrip = nil
    if not Members.moveRecord(member.uid, home) then return false end
    member.lastPos = { x = home.x, y = home.y, z = home.z or 0 }
    Members.metrics.walkedHome = (Members.metrics.walkedHome or 0) + 1
    Ledger.journal(member.sid, "j_walked_home", { name = member.name })
    return true
end

-- A follower who lost the leader (offline, or far away and out of sight for a
-- while) stops waiting and heads home.
function Members.lostLeader(member, record)
    -- riding in the leader's car: ZS_Ride knows where they are
    if member.role ~= "follow" or Members.busyElsewhere(member) or member.ride ~= nil then
        member.lostSince = nil
        return false
    end
    local leader = ZS.playerByKey(member.leader)
    local lost = leader == nil
    if not lost then
        if record.lifecycle == "active" then
            member.lostSince = nil
            return false
        end
        local lx, ly = ZS.position(leader)
        local pos = member.lastPos
        local reach = ZS.tuning.lostLeaderTiles
        lost = lx == nil or pos == nil or ZS.dist2(lx, ly, pos.x, pos.y) > reach * reach
    end
    if not lost then
        member.lostSince = nil
        return false
    end
    local now = ZS.hours()
    member.lostSince = member.lostSince or now
    if now - member.lostSince < ZS.tuning.lostLeaderHours then return false end
    member.lostSince = nil
    member.arriving = nil
    Members.setRole(member, "idle", {}, nil)
    Ledger.journal(member.sid, "j_follow_lost", { name = member.name })
    return true
end

-- poll ------------------------------------------------------------------------------------

local function memoryDrift(memory, member, settlement)
    if memory.groupId ~= "zs:" .. tostring(member.sid) then return true end
    if memory.persistent ~= true or type(memory.admin) ~= "table" or memory.admin.persistent ~= true then return true end
    local expected = Members.applyRole({}, member, settlement)
    if memory.stance ~= expected.stance or memory.behaviorProfile ~= expected.behaviorProfile then
        if not (member.strike ~= nil and member.strike.violent) then return true end
    end
    if memory.adminAnchor ~= true and memory.stance ~= nil then return true end
    return false
end

function Members.pollOne(member)
    local reg = registry()
    if reg == nil then return end
    local record = reg.peek(member.uid)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then
        Members.leave(member, "left", nil)
        return
    end
    if record == nil then
        if member.status == "away" and member.run ~= nil and member.run.offline then return end
        if not Members.rematerialize(member) then
            if (member.remat and member.remat.count or 0) >= ZS.tuning.remat.maxPerDay then
                Members.metrics.lost = Members.metrics.lost + 1
                Members.leave(member, "lost", "j_lost")
            end
        end
        return
    end
    if record.lifecycle == "dead" then
        local key = ZS.Infection ~= nil and ZS.Infection.deathKey(member) or nil
        Members.leave(member, "dead", key or "j_died")
        if ZS.Loyalty ~= nil and type(ZS.Loyalty.onComradeDied) == "function" then
            pcall(ZS.Loyalty.onComradeDied, member)
        end
        return
    end
    local changed = false
    if record.worldPosition ~= nil then
        member.lastPos = { x = record.worldPosition.x, y = record.worldPosition.y, z = record.worldPosition.z or 0 }
    end
    local memory = type(record.memory) == "table" and record.memory or {}
    if type(memory.shellState) == "table" then
        local wasHurt = Ledger.hurt(member)
        member.shellState = ZS.copy(memory.shellState)
        if Ledger.hurt(member) ~= wasHurt then Ledger.touchMember(member.uid) end
    end
    member.lifecycle = record.lifecycle
    if record.lifecycle == "active" then
        local shell = ZS.shellFor(member.uid)
        if shell ~= nil then
            local x, y, z = ZS.position(shell)
            if x ~= nil then member.lastPos = { x = x, y = y, z = z or 0 } end
            if member.nameFromShell ~= true then
                local name = Members.nameOf(member.uid, shell, record)
                if name ~= nil and name ~= member.name and string.find(name, "#", 1, true) == nil then
                    member.name, member.nameFromShell, changed = name, true, true
                end
            end
            local hp
            pcall(function() hp = shell:getHealth() end)
            if hp ~= nil then member.hp = tonumber(hp) end
        end
    end
    if memoryDrift(memory, member, settlement) or (record.lifecycle ~= "active" and memory.adminAnchor ~= true) then
        if Members.sync(member) then Members.metrics.fixed = Members.metrics.fixed + 1 end
    end
    -- a recruit following us home settles in on arrival
    if member.arriving and member.role == "follow" and ZS.get("AutoIdleOnArrival") == true and member.lastPos ~= nil
            and T.contains(settlement.rects, member.lastPos.x, member.lastPos.y, 0) then
        member.arriving = nil
        member.role, member.roleParams, member.leader = "idle", {}, nil
        Members.sync(member)
        changed = true
    end
    if Members.lostLeader(member, record) then changed = true end
    if Members.walkHome(member, settlement, record) then changed = true end
    if changed then Ledger.touchMember(member.uid) end
end

function Members.poll(force)
    local now = ZS.nowMs()
    if not force and now - Members.lastPollMs < ZS.tuning.pollIntervalMs then return end
    Members.lastPollMs = now
    Members.metrics.polls = Members.metrics.polls + 1
    local uids = ZS.keys(Ledger.data().members)
    if #uids == 0 then return end
    local budget = force and #uids or math.min(#uids, ZS.tuning.pollBudget)
    for _ = 1, budget do
        Members.cursor = (Members.cursor % #uids) + 1
        local member = Ledger.member(uids[Members.cursor])
        if member ~= nil then
            local ok, err = pcall(Members.pollOne, member)
            if not ok then ZS.log("poll failed", member.uid, err) end
        end
    end
end

-- role changes ----------------------------------------------------------------------------

function Members.setRole(member, role, params, leaderKey)
    if ZS.Smart ~= nil then ZS.Smart.onOrder(member) end
    member.role = role
    member.roleParams = params or {}
    member.leader = role == "follow" and leaderKey or nil
    member.directive = nil
    if role ~= "scavenger" then member.run = nil end
    Members.sync(member)
    Ledger.touchMember(member.uid)
    if role == "scavenger" and ZS.Scavenge ~= nil and type(ZS.Scavenge.onRoleSet) == "function" then
        pcall(ZS.Scavenge.onRoleSet, member)
    end
end

-- The directive the member's executor should carry out next (see ZS_Module).
function Members.direct(member, directive)
    if directive ~= nil then
        Ledger.data().seq = Ledger.data().seq + 1
        directive.id = Ledger.data().seq
    end
    member.directive = directive
    Ledger.touchMember(member.uid)
end

return Members
