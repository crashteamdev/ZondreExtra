-- Hybrid supply runs.
--
--   outbound   A-Life's own scavenger walks out and loots for real while players
--              are around (it also brings real loot to the depot by itself).
--   offline    once A-Life puts the NPC to sleep (no player within ~60 tiles) the
--              run is simulated: travel + search hours, risk of wounds and death,
--              loot rolled from the chosen category.
--   returning  the NPC reappears ~40 tiles from home and walks to the depot; the
--              server puts the loot into the storage (or straight in, unseen).
--   cooldown   rest, then the next run.
--   trapped    (ZS_Stories) a run gone wrong: they wait out there for help.
--
-- What happens on the road, rumors, rescues and the report back home live in
-- ZS_Stories; this file calls into it at each step.
--
-- member.run = { state, dest, cat, departHours, returnAtHours, offline, pendingLoot,
--                wounded, liveUntilHours, cooldownUntilHours, ... ZS_Stories fields }

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Loot"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Storage"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Skills"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Members = ZS.Members
local Storage = ZS.Storage
local function stories() return ZS.Stories end

local Run = ZS.Scavenge or { lastTickMs = 0, adapters = {}, metrics = { runs = 0, offline = 0, lost = 0, delivered = 0 } }
ZS.Scavenge = Run

Run.settings = {
    tilesPerHour = 300,
    approachTiles = 40,
    liveHours = 8,          -- a live run hands over to the return after this long
    restHours = 6,
    woundedRestHours = 24,
    unseenReturnHours = 1,  -- a returning NPC nobody is around to see walks in on its own
    minDistance = 80,
    maxDistance = 450,
}

local function registry() return ProjectALife and ProjectALife.ActorRegistry end

local function home(settlement)
    return settlement.depot or Members.anchorOf(settlement)
end

-- a destination: the player's choice, else the nearest town, else a point out there
function Run.destination(member, settlement)
    local params = member.roleParams or {}
    if params.dest ~= nil then return { x = params.dest.x, y = params.dest.y, z = params.dest.z or 0 } end
    local base = home(settlement)
    if base == nil then return nil end
    if type(Run.adapters.destination) == "function" then return Run.adapters.destination(base) end
    local found
    pcall(function()
        local graph = ProjectALife.RoadGraph
        local townId = graph.nearest(base.x, base.y, "town")
        local node = townId ~= nil and graph.nodes and graph.nodes[townId] or nil
        if node ~= nil then
            local d = math.sqrt(ZS.dist2(node.x, node.y, base.x, base.y))
            if d >= Run.settings.minDistance and d <= Run.settings.maxDistance * 2 then
                found = { x = node.x, y = node.y, z = 0 }
            end
        end
    end)
    if found ~= nil then return found end
    local angle = (ZS.hash(member.uid .. ":" .. ZS.day()) % 360) * math.pi / 180
    local distance = 150 + ZS.hash(member.uid) % 150
    return { x = base.x + math.cos(angle) * distance, y = base.y + math.sin(angle) * distance, z = 0 }
end

function Run.distance(settlement, dest)
    local base = home(settlement)
    if base == nil or dest == nil then return 0 end
    return math.sqrt(ZS.dist2(base.x, base.y, dest.x, dest.y))
end

-- risk of one run (0..1)
function Run.risk(member, distance)
    local traits = member.traits or {}
    local days = ZS.day()
    local r = 0.05 * (distance / 300) * (1 + days / 30) * (1 - (tonumber(traits.courage) or 50) / 200)
        * (ZS.getNumber("ScavengeRisk") / 100)
    if member.run ~= nil and member.run.wounded then r = r * 1.5 end
    if member.run ~= nil and tonumber(member.run.riskMul) then r = r * member.run.riskMul end
    -- someone who knows the roads gets into less trouble (ZS_Skills)
    if ZS.get("Skills") ~= false then r = r * (1.3 - 0.3 * ZS.Skills.factor(ZS.Skills.of(member, "scav"))) end
    return ZS.clamp(r, 0, 0.8)
end

function Run.searchHours(member)
    local traits = member.traits or {}
    local low, high = ZS.getNumber("ScavengeMinHours"), ZS.getNumber("ScavengeMaxHours")
    if high < low then high = low end
    local diligence = (tonumber(traits.diligence) or 50) / 50
    local base = 2 + ZS.chance() * 3
    return ZS.clamp(base / math.max(0.5, diligence), low / 4, high)
end

function Run.lootCount(member, risk)
    local traits = member.traits or {}
    local n = (2 + ZS.chance() * 3) * (0.6 + (tonumber(traits.diligence) or 50) / 125)
        * (ZS.getNumber("LootMultiplier") / 100) * (1 - risk / 2) * ZS.Skills.efficiency(member, "scav")
    return math.max(1, ZS.round(n))
end

-- start ----------------------------------------------------------------------------------

function Run.start(member)
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return false end
    local dest = Run.destination(member, settlement)
    if dest == nil then return false end
    local cat = (member.roleParams and member.roleParams.supply) or "any"
    member.run = { state = "outbound", dest = dest, cat = cat, departHours = ZS.hours(),
        liveUntilHours = ZS.hours() + Run.settings.liveHours, wounded = member.run and member.run.wounded or nil }
    member.status = "active"
    if stories() ~= nil then stories().onRunStart(member, settlement) end
    Run.metrics.runs = Run.metrics.runs + 1
    Members.sync(member)
    Ledger.touchMember(member.uid)
    Ledger.journal(member.sid, "j_run_depart", { name = member.name, cat = cat })
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, "run_depart") end
    return true
end

function Run.onRoleSet(member)
    if member.role ~= "scavenger" then return end
    if member.run == nil or member.run.state == "idle" then Run.start(member) end
end

-- offline simulation --------------------------------------------------------------------

local function moveRecord(uid, position)
    Members.moveRecord(uid, position)
end

function Run.goOffline(member, settlement)
    local run = member.run
    local distance = Run.distance(settlement, run.dest)
    local travel = distance / Run.settings.tilesPerHour
    local search = Run.searchHours(member)
    run.offline = true
    run.simulated = true
    run.state = "offline"
    run.returnAtHours = ZS.hours() + travel * 2 + search
    -- something may happen out there (ZS_Stories)
    if stories() ~= nil then stories().planFork(member, travel, search) end
    member.status = "away"
    Run.metrics.offline = Run.metrics.offline + 1
    moveRecord(member.uid, run.dest)
    Ledger.touchMember(member.uid)
end

function Run.approachPoint(settlement, dest)
    local base = home(settlement)
    if base == nil then return dest end
    local dx, dy = dest.x - base.x, dest.y - base.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 1 then return { x = base.x + Run.settings.approachTiles, y = base.y, z = 0 } end
    local k = math.min(d, Run.settings.approachTiles) / d
    return { x = base.x + dx * k, y = base.y + dy * k, z = 0 }
end

-- never coming back
function Run.lose(member, journalKey)
    Run.metrics.lost = Run.metrics.lost + 1
    local reg = registry()
    local record = reg and reg.peek(member.uid)
    if record ~= nil and record.lifecycle ~= "active" then pcall(reg.remove, member.uid, record.revision, "zs_run_lost") end
    Members.leave(member, "lost", journalKey or "j_lost")
    if ZS.Loyalty ~= nil and type(ZS.Loyalty.onComradeDied) == "function" then pcall(ZS.Loyalty.onComradeDied, member) end
end

function Run.resolve(member, settlement)
    local run = member.run
    -- a rescuer went for someone, not for loot
    if run.rescueOf ~= nil and stories() ~= nil then return stories().resolveRescue(member, settlement) end
    local risk = Run.risk(member, Run.distance(settlement, run.dest))
    local roll = ZS.chance()
    if roll < risk * 0.3 then
        -- never came back (one in ten does, days later); half of the rest are trapped out there
        local fate = ZS.chance()
        if fate < 0.1 then
            run.state = "missing"
            run.backAtHours = ZS.hours() + 24 + ZS.chance() * 48
            run.pendingLoot = {}
            run.wounded = true
            Ledger.touchMember(member.uid)
            return "missing"
        end
        if fate < 0.6 and stories() ~= nil and stories().trap(member, settlement) then return "trapped" end
        Run.lose(member, "j_lost")
        return "lost"
    end
    if stories() ~= nil then stories().atDestination(member, settlement) end
    local natural = roll < risk
    run.wounded = natural or run.hurt == true
    if natural and type(member.shellState) == "table" and tonumber(member.shellState.health) then
        member.shellState.health = member.shellState.health * (0.5 + ZS.chance() * 0.3)
    end
    -- some wounds are bites, and they will not say (ZS_Infection)
    if natural and ZS.Infection ~= nil then ZS.Infection.expose(member, "run_wounded") end
    local count = Run.lootCount(member, risk)
    ZS.Skills.practice(member, "scav", 3)
    if stories() ~= nil then
        run.pendingLoot = stories().adjustLoot(member, count)
    else
        run.pendingLoot = ZS.Loot.roll(run.cat, count)
    end
    Run.beginReturn(member, settlement)
    return run.wounded and "wounded" or "ok"
end

function Run.beginReturn(member, settlement)
    local run = member.run
    run.state = "returning"
    run.offline = false
    run.returnStartedHours = ZS.hours()
    member.status = "active"
    moveRecord(member.uid, Run.approachPoint(settlement, run.dest))
    Members.sync(member)
    Ledger.touchMember(member.uid)
end

-- delivery ---------------------------------------------------------------------------------

function Run.deliver(member, settlement)
    local run = member.run
    local loot = run.pendingLoot or {}
    local added = 0
    if #loot > 0 then added = Storage.deliver(settlement, loot) end
    if added < #loot then
        -- storage not reachable / full: keep the rest for later
        settlement.pendingLoot = settlement.pendingLoot or {}
        for i = added + 1, #loot do table.insert(settlement.pendingLoot, loot[i]) end
    end
    Run.metrics.delivered = Run.metrics.delivered + added
    if #loot > 0 then
        Ledger.journal(member.sid, "j_run_return", { name = member.name, count = #loot, cat = run.cat })
        ZS.Memories.add(member, "run_success")
        if ZS.Fame ~= nil then ZS.Fame.add(member.sid, "run_loaded") end
    else
        -- a live run: A-Life already carried the real loot to the depot
        Ledger.journal(member.sid, "j_run_back", { name = member.name })
    end
    if run.wounded then
        Ledger.journal(member.sid, "j_run_wounded", { name = member.name })
        ZS.Memories.add(member, "run_hurt")
    end
    if ZS.Loyalty ~= nil and type(ZS.Loyalty.event) == "function" then ZS.Loyalty.event(member, "run_done") end
    -- what they tell back home (ZS_Stories)
    if stories() ~= nil then pcall(stories().report, member, settlement) end
    run.pendingLoot = nil
    run.state = "cooldown"
    run.cooldownUntilHours = ZS.hours() + (run.wounded and Run.settings.woundedRestHours or Run.settings.restHours)
    member.directive = nil
    Members.sync(member)
    Ledger.touchMember(member.uid)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil and stories() == nil then ZS.Sync.say(shell, "run_return") end
    -- a survivor came along; a one-off run (a rumor, a rescue) ends here
    if stories() ~= nil then stories().afterRun(member, settlement) end
end

-- the executor reached the depot
function Run.onDeliverDone(member, directive, shell)
    if member.run == nil or member.run.state ~= "returning" then return end
    local settlement = Ledger.settlement(member.sid)
    if settlement ~= nil then Run.deliver(member, settlement) end
end

-- per-member step --------------------------------------------------------------------------

function Run.step(member)
    local run = member.run
    if run == nil or member.role ~= "scavenger" then return end
    local settlement = Ledger.settlement(member.sid)
    if settlement == nil then return end
    local reg = registry()
    local record = reg and reg.peek(member.uid)
    local lifecycle = record and record.lifecycle or "missing"
    local now = ZS.hours()

    if run.state == "outbound" then
        if lifecycle == "dormant" then
            Run.goOffline(member, settlement)
        elseif now >= (run.liveUntilHours or now) then
            -- long enough out there: come home with whatever A-Life looted for real
            run.pendingLoot = {}
            Run.beginReturn(member, settlement)
        end
    elseif run.state == "offline" then
        if lifecycle == "active" then
            -- a player found them at the destination: back to live looting
            if stories() ~= nil then
                stories().settle(member)
                if member.run ~= run or run.state ~= "offline" then return end
            end
            run.state, run.offline, member.status = "outbound", false, "active"
            run.liveUntilHours = now + 2
            Members.sync(member)
            Ledger.touchMember(member.uid)
        elseif stories() ~= nil and stories().stepOffline(member, settlement) then
            return
        elseif now >= (run.returnAtHours or now) then
            Run.resolve(member, settlement)
        end
    elseif run.state == "trapped" then
        if stories() ~= nil then stories().stepTrapped(member, settlement) end
    elseif run.state == "missing" then
        if now >= (run.backAtHours or now) then
            Ledger.journal(member.sid, "j_back_lost", { name = member.name })
            Run.beginReturn(member, settlement)
        end
    elseif run.state == "returning" then
        local depot = home(settlement)
        if lifecycle == "active" and depot ~= nil then
            local directive = member.directive
            if directive == nil or directive.kind ~= "deliver" then
                Members.direct(member, { kind = "deliver", x = depot.x, y = depot.y, z = depot.z or 0,
                    reach = 2, pose = "search_low", poseMs = 3000 })
            end
        elseif now - (run.returnStartedHours or now) >= Run.settings.unseenReturnHours then
            -- nobody around to watch: they walk in on their own
            if depot ~= nil then moveRecord(member.uid, depot) end
            if Storage.loaded(settlement) or #(run.pendingLoot or {}) == 0 then
                Run.deliver(member, settlement)
            elseif now - (run.returnStartedHours or now) >= 12 then
                Run.deliver(member, settlement)
            end
        end
    elseif run.state == "cooldown" then
        if now >= (run.cooldownUntilHours or now) then
            run.state = "idle"
            if member.roleParams == nil or member.roleParams.repeatRuns ~= false then Run.start(member) end
        end
    end
end

-- loot that could not be stored earlier
function Run.flushPending(settlement)
    if type(settlement.pendingLoot) ~= "table" or #settlement.pendingLoot == 0 then return end
    if not Storage.loaded(settlement) then return end
    local added = Storage.deliver(settlement, settlement.pendingLoot)
    for _ = 1, added do table.remove(settlement.pendingLoot, 1) end
end

function Run.tick(force)
    local now = ZS.nowMs()
    if not force and now - Run.lastTickMs < 5000 then return end
    Run.lastTickMs = now
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.member(uid)
        if member ~= nil and member.role == "scavenger" then
            local ok, err = pcall(Run.step, member)
            if not ok then ZS.log("run step failed", uid, err) end
        end
    end
    for _, settlement in pairs(Ledger.data().settlements) do pcall(Run.flushPending, settlement) end
end

if ZS.Service ~= nil then ZS.Service.directiveDone.deliver = Run.onDeliverDone end

return Run
