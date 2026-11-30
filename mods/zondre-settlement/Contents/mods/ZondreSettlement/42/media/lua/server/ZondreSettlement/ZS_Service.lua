-- Server entry point: client commands (validated, rate limited), the ticks that
-- drive members / runs / economy / loyalty, and startup.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Protocol"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_TerritoryService"
require "ZondreSettlement/ZS_Recruitment"
require "ZondreSettlement/ZS_Hooks"
require "ZondreSettlement/ZS_Module"
require "ZondreSettlement/ZS_Skills"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_SmartPlanner"
require "ZondreSettlement/ZS_Equipment"

local ZS = ZondreSettlement
local P = ZS.Protocol
local Net = ZS.Net
local Ledger = ZS.Ledger
local Sync = ZS.Sync
local Members = ZS.Members
local TS = ZS.TerritoryService
local R = ZS.Recruitment
local Service = ZS.Service or { lastCommandAt = {}, directiveDone = {}, started = false }
ZS.Service = Service
Service.directiveDone.smart_social = function(member, directive) return ZS.Mind.socialDone(member, directive) end

local function rateLimited(player, command)
    local interval = P.intervals[command] or P.defaultInterval
    local key = tostring(ZS.ownerKey(player)) .. ":" .. command
    local now = ZS.nowMs()
    if now - (Service.lastCommandAt[key] or -1e12) < interval then return true end
    Service.lastCommandAt[key] = now
    return false
end

local function reply(player, ok, key, vars)
    Sync.toast(player, (ok and "ok_" or "err_") .. tostring(key), vars)
end

-- a member the player may command
local function ownMember(player, uid)
    local member = Ledger.member(uid)
    if member == nil then return nil, "not_member" end
    local settlement = Ledger.settlement(member.sid)
    if not Ledger.isOwner(settlement, player) then return nil, "not_owner" end
    return member, nil, settlement
end

local function command(name, fn)
    Net.onServer(name, function(player, args)
        if player == nil then return end
        if rateLimited(player, name) then return end
        if not ZS.enabled() and name ~= "hello" and name ~= "probe" then
            reply(player, false, "disabled")
            return
        end
        fn(player, args)
    end)
end

-- handlers ------------------------------------------------------------------------------

command("hello", function(player, args)
    local key = ZS.ownerKey(player)
    if key ~= nil then Sync.lang[key] = P.lang(args) end
    Sync.snapshotTo(player)
    local settlement = Ledger.settlementOf(player)
    if settlement ~= nil then
        Net.toClient(player, "journal", { sid = settlement.sid, e = settlement.journal or {}, full = true })
    end
end)

command("claimBuilding", function(player, args)
    local point = P.point(args)
    if point == nil then return reply(player, false, "invalid") end
    local def = type(args.def) == "table" and args.def or nil
    local ok, key, _, vars = TS.claimBuilding(player, point, def)
    reply(player, ok, key, vars)
end)

command("claimRect", function(player, args)
    local rect = P.rect(args)
    if rect == nil then return reply(player, false, "invalid") end
    local ok, key, _, vars = TS.claim(player, rect)
    reply(player, ok, key, vars)
end)

command("resizeArea", function(player, args)
    local point = P.point(args)
    if point == nil then return reply(player, false, "invalid") end
    local index = tonumber(args.idx)
    if index ~= nil and (index < 1 or index > 64) then return reply(player, false, "invalid") end
    local ok, key, vars = TS.resize(player, index, point)
    reply(player, ok, key, vars)
end)

command("setArea", function(player, args)
    local rect = P.rect(args)
    local index = tonumber(args.idx)
    if rect == nil or index == nil or index < 1 or index > 64 then return reply(player, false, "invalid") end
    local ok, key, vars = TS.replace(player, index, rect)
    reply(player, ok, key, vars)
end)

command("unclaim", function(player, args)
    local ok, key = TS.unclaim(player, args.idx)
    reply(player, ok, key)
end)

command("abandon", function(player, args)
    local ok, key = TS.abandon(player)
    reply(player, ok, key)
end)

command("setPoint", function(player, args)
    local kind, point = P.pointKind(args), P.point(args)
    if kind == nil or point == nil then return reply(player, false, "invalid") end
    local ok, key = TS.setPoint(player, kind, point, args.heading)
    reply(player, ok, key)
end)

command("farmPlot", function(player, args)
    local rect = P.rect(args)
    if rect == nil then return reply(player, false, "invalid") end
    local ok, key = TS.addFarmPlot(player, rect)
    reply(player, ok, key)
end)

command("dumpZone", function(player, args)
    local rect = P.rect(args)
    if rect == nil then return reply(player, false, "invalid") end
    local ok, key, vars = TS.setDump(player, rect)
    reply(player, ok, key, vars)
end)

command("clearDump", function(player, args)
    local ok, key = TS.setDump(player, nil)
    reply(player, ok, key)
end)

command("addOwner", function(player, args)
    local ok, key = TS.setOwner(player, P.name(args), true)
    reply(player, ok, key)
end)

command("leaveSettlement", function(player, args)
    local ok, key = TS.leave(player)
    reply(player, ok, key)
end)

-- where everyone is (for the map): positions are no secret to the owners
command("locate", function(player, args)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return reply(player, false, "no_settlement") end
    local found = {}
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local x, y, z
        local shell = ZS.shellFor(member.uid)
        if shell ~= nil then x, y, z = ZS.position(shell) end
        if x == nil and member.lastPos ~= nil then x, y, z = member.lastPos.x, member.lastPos.y, member.lastPos.z end
        -- someone simulated out there is wherever the run is
        if member.run ~= nil and member.run.offline and member.run.dest ~= nil then
            x, y, z = member.run.dest.x, member.run.dest.y, member.run.dest.z
        end
        if x ~= nil then
            found[member.uid] = { x = math.floor(x), y = math.floor(y), z = math.floor(z or 0), live = shell ~= nil }
        end
    end
    Net.toClient(player, "locations", { sid = settlement.sid, at = ZS.hours(), m = found, focus = P.uid(args) })
end)

command("runRepeat", function(player, args)
    local on = P.on(args)
    if on == nil then return reply(player, false, "invalid") end
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    member.roleParams = member.roleParams or {}
    member.roleParams.repeatRuns = on
    Ledger.touchMember(member.uid)
    reply(player, true, on and "repeat_on" or "repeat_off", { name = member.name })
end)

command("removeOwner", function(player, args)
    local ok, key = TS.setOwner(player, P.name(args), false)
    reply(player, ok, key)
end)

command("recruitAsk", function(player, args)
    local uid = P.uid(args)
    if uid == nil then return reply(player, false, "invalid") end
    local ok, key = R.invite(player, uid)
    if not ok then reply(player, false, key) end
end)

command('giveEquipment', function(player,args)
    local uid=P.uid(args)
    local gen=tonumber(args.generation)
    local ids=args.itemIds~=nil and P.itemIds(args,ZS.Equipment.batchLimit) or nil
    if args.itemIds==nil then
        local id=tonumber(args.itemId)
        if id and id==id and id%1==0 and id>=-2147483648 and id<=2147483647 then ids={id} end
    end
    if not uid or not ids or not gen or gen~=gen or gen%1~=0 or gen<1 or gen>2147483647 then return reply(player,false,'invalid') end
    local ok,key=ZS.Equipment.give(player,uid,ids,gen)
    reply(player,ok,key)
end)

command('contextDone', function(player,args)
    local m=ownMember(player,P.uid(args))
    if not m or type(args.id)~='string' or #args.id>64 or (args.result~='complete' and args.result~='failed') then return end
    ZS.Companion.done(m,args.id,args.result)
end)

command("recruitGroup", function(player, args)
    local uid = P.uid(args)
    if uid == nil then return reply(player, false, "invalid") end
    local ok, key = R.inviteGroup(player, uid)
    if not ok then reply(player, false, key) end
end)

command("setRole", function(player, args)
    local uid = P.uid(args)
    local role, params = P.role(args)
    if uid == nil or role == nil then return reply(player, false, "invalid") end
    local member, err, settlement = ownMember(player, uid)
    if member == nil then return reply(player, false, err) end
    if role == "guard" and #(settlement.posts or {}) == 0 then return reply(player, false, "no_posts") end
    if role == "scavenger" and settlement.depot == nil and #(settlement.storage or {}) == 0 then
        return reply(player, false, "no_depot")
    end
    if member.run ~= nil and member.run.offline then return reply(player, false, "away") end
    if member.run ~= nil and member.run.state == "trapped" then return reply(player, false, "trapped", { name = member.name }) end
    local shell = ZS.shellFor(uid)
    -- someone who wants to run the place argues with orders (ZS_Challenge)
    if ZS.Challenge ~= nil and ZS.Challenge.refuses(member) then
        if shell ~= nil then Sync.say(shell, "challenge_refuse", nil, { face = player }) end
        return reply(player, false, "refused", { name = member.name })
    end
    Members.setRole(member, role, params, ZS.ownerKey(player))
    if role == "quarantine" and ZS.Infection ~= nil then ZS.Infection.onQuarantine(member) end
    if shell ~= nil then Sync.say(shell, "role_" .. role, nil, { face = player }) end
    reply(player, true, "role_set", { name = member.name })
end)

command("dismiss", function(player, args)
    local uid = P.uid(args)
    local member, err = ownMember(player, uid)
    if member == nil then return reply(player, false, err) end
    local shell = ZS.shellFor(uid)
    if shell ~= nil then Sync.say(shell, "dismiss", nil, { face = player }) end
    Members.leave(member, "dismissed", "j_dismissed")
    reply(player, true, "dismissed", { name = member.name })
end)

command("gift", function(player, args)
    local uid, itemId = P.uid(args), P.itemId(args)
    if uid == nil or itemId == nil then return reply(player, false, "invalid") end
    local ok, key = R.gift(player, uid, itemId)
    reply(player, ok, key)
end)

command("askMood", function(player, args)
    local uid = P.uid(args)
    local record = uid and ProjectALife.ActorRegistry.peek(uid)
    local shell = uid and ZS.shellFor(uid)
    if record == nil or shell == nil then return reply(player, false, "unavailable") end
    R.mood(player, record, shell)
end)

command("confront", function(player, args)
    local uid = P.uid(args)
    local member, err = ownMember(player, uid)
    if member == nil then return reply(player, false, err) end
    if ZS.Loyalty == nil or type(ZS.Loyalty.confront) ~= "function" then return reply(player, false, "unavailable") end
    local ok, key, vars = ZS.Loyalty.confront(member, player)
    vars = vars or {}
    vars.name = member.name
    reply(player, ok, key, vars)
end)

-- a cornered traitor's offer: their crew's den for their freedom (ZS_Plots)
command("dealAnswer", function(player, args)
    local accept = P.accept(args)
    if accept == nil or ZS.Plots == nil then return reply(player, false, "invalid") end
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    local ok, key, vars = ZS.Plots.answerDeal(player, member, accept)
    reply(player, ok, key, vars)
end)

-- guests at the gate
command("trade", function(player, args)
    local uid, index = P.uid(args), P.index(args)
    if uid == nil or index == nil or ZS.Visitors == nil then return reply(player, false, "invalid") end
    local ok, key = ZS.Visitors.trade(player, uid, index)
    reply(player, ok, key)
end)

command("sendAway", function(player, args)
    local uid = P.uid(args)
    if uid == nil or ZS.Visitors == nil then return reply(player, false, "invalid") end
    local ok, key = ZS.Visitors.sendAway(player, uid)
    reply(player, ok, key)
end)

-- inner life: feuds, bites, requests, a challenger
command("mediate", function(player, args)
    local uid, other = P.uid(args), P.other(args)
    if uid == nil or other == nil or ZS.Bonds == nil then return reply(player, false, "invalid") end
    local member, err = ownMember(player, uid)
    if member == nil then return reply(player, false, err) end
    local ok, key, vars = ZS.Bonds.mediate(player, uid, other)
    reply(player, ok, key, vars)
end)

command("examine", function(player, args)
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    if ZS.Infection == nil then return reply(player, false, "unavailable") end
    local ok, key = ZS.Infection.examine(player, member)
    reply(player, ok, key, { name = member.name })
end)

command("declineRequest", function(player, args)
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    if ZS.Requests == nil then return reply(player, false, "unavailable") end
    local ok, key, vars = ZS.Requests.decline(player, member)
    reply(player, ok, key, vars)
end)

command("challengeTalk", function(player, args)
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    if ZS.Challenge == nil then return reply(player, false, "unavailable") end
    local ok, key, vars = ZS.Challenge.talk(player, member)
    reply(player, ok, key, vars)
end)

command("challengeDeputy", function(player, args)
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    if ZS.Challenge == nil then return reply(player, false, "unavailable") end
    local ok, key, vars = ZS.Challenge.deputy(player, member)
    reply(player, ok, key, vars)
end)

-- runs as stories: answer a fork, follow a rumor, send help to someone trapped
command("forkChoice", function(player, args)
    local choice = P.choice(args)
    if choice == nil or ZS.Stories == nil then return reply(player, false, "invalid") end
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    local ok, key = ZS.Stories.choose(member, choice, player)
    reply(player, ok, key, { name = member.name })
end)

command("sendRumor", function(player, args)
    local id = P.rumor(args)
    if id == nil or ZS.Stories == nil then return reply(player, false, "invalid") end
    local member, err = ownMember(player, P.uid(args))
    if member == nil then return reply(player, false, err) end
    local ok, key, vars = ZS.Stories.sendToRumor(player, member, id)
    reply(player, ok, key, vars)
end)

command("sendRescue", function(player, args)
    if ZS.Stories == nil then return reply(player, false, "invalid") end
    local rescuer, err = ownMember(player, P.uid(args))
    if rescuer == nil then return reply(player, false, err) end
    local target, err2 = ownMember(player, P.other(args))
    if target == nil then return reply(player, false, err2) end
    local ok, key, vars = ZS.Stories.sendRescue(player, rescuer, target)
    reply(player, ok, key, vars)
end)

-- The executor finished a directive: the server checks it really happened there.
command("done", function(player, args)
    local uid = P.uid(args)
    local member = uid and Ledger.member(uid)
    if member == nil or type(member.directive) ~= "table" then return end
    if tonumber(args.id) ~= tonumber(member.directive.id) then return end
    local directive = member.directive
    if directive.smartTask and not ZS.Smart.workAllowed(member) then
        ZS.Smart.finish(member, "interrupted", "unavailable")
        return
    end
    local shell = ZS.shellFor(uid)
    local sx, sy, sz = ZS.position(shell)
    local reach = (tonumber(directive.reach) or 1.5) + 2.5
    if sx == nil or ZS.dist2(sx, sy, directive.x, directive.y) > reach * reach then return end
    if directive.smartTask then
        if math.floor(sz or 0) ~= math.floor(directive.z or 0) then return end
        if ZS.nowMs() < (tonumber(directive.smartIssuedMs) or ZS.nowMs()) + (tonumber(directive.poseMs) or 0) then return end
    end
    local handler = Service.directiveDone[directive.kind]
    member.directive = nil
    local result, reason = directive.kind == "smart_patrol", nil
    if handler ~= nil then
        local ok, value, why = pcall(handler, member, directive, shell)
        result, reason = ok and value == true, why
        if not ok then ZS.log("directive", directive.kind, "failed:", value); reason = "operation_failed" end
    end
    ZS.Smart.onDirectiveDone(member, directive, result, reason)
    Ledger.touchMember(uid)
end)
Service.onServer = command

command("detail", function(player, args)
    local settlement = Ledger.settlementOf(player)
    if settlement == nil then return reply(player, false, "no_settlement") end
    local fame = settlement.fame or {}
    local detail = { sid = settlement.sid, economy = ZS.copy(settlement.economy or {}), beds = settlement.beds,
        buildings = ZS.Buildings.public(settlement),
        fame = { value = ZS.round(fame.value or 0), tier = fame.tier, parts = ZS.copy(fame.parts) },
        members = {} }
    local exact = ZS.get("ShowExactStats") == true and ZS.isAdmin(player)
    for _, member in ipairs(Ledger.membersOf(settlement.sid)) do
        local row = { uid = member.uid, morale = ZS.round(member.morale or 60), loyalty = ZS.round(member.loyalty or 50),
            needs = ZS.copy(member.needs), traits = ZS.Traits.describe(member.traits or {}),
            memories = ZS.Memories.list(member), bonds = ZS.Bonds ~= nil and ZS.Bonds.list(member) or nil,
            skills = ZS.Skills.list({ skills = ZS.Work.ensureSkills(member) }) }
        if exact then
            row.exact = { traits = ZS.copy(member.traits), motive = member.motive, plan = ZS.copy(member.plan),
                bite = member.bite ~= nil and ZS.round(member.bite.turnAtHours - ZS.hours()) or nil }
        end
        detail.members[#detail.members + 1] = row
    end
    Net.toClient(player, "detail", detail)
end)

command("probe", function(player, args)
    if not ZS.isAdmin(player) then return end
    local lines = {
        "version=" .. ZS.VERSION,
        "hooks " .. ZS.Hooks.report(),
        "settlements=" .. ZS.count(Ledger.data().settlements) .. " members=" .. ZS.count(Ledger.data().members),
        "poll polls=" .. Members.metrics.polls .. " fixed=" .. Members.metrics.fixed .. " remat=" .. Members.metrics.remat,
        "recruit asked=" .. R.metrics.asked .. " accepted=" .. R.metrics.accepted,
        "laya enabled=" .. tostring(ZS.Smart.enabled) .. " submitted=" .. ZondreAI.metrics.submitted
            .. " accepted=" .. ZondreAI.metrics.accepted .. " rejected=" .. ZondreAI.metrics.rejected
            .. " timeout=" .. ZondreAI.metrics.timeout .. " io=" .. ZondreAI.metrics.io,
        "smart tasks completed=" .. ZS.Smart.metrics.completed .. " failed=" .. ZS.Smart.metrics.failed
            .. " interrupted=" .. ZS.Smart.metrics.interrupted .. " replans=" .. ZS.Smart.metrics.replans,
    }
    if ZS.Visitors ~= nil then
        local m = ZS.Visitors.metrics
        lines[#lines + 1] = "visitors visits=" .. m.visits .. " arrived=" .. m.arrived .. " recruited=" .. m.recruited
            .. " trades=" .. m.trades .. " pursuers=" .. m.pursuers
    end
    if ZS.Raids ~= nil then
        local m = ZS.Raids.metrics
        lines[#lines + 1] = "raids started=" .. m.started .. " spotted=" .. m.spotted .. " calledOff=" .. m.calledOff
            .. " launched=" .. m.launched .. " repelled=" .. m.repelled .. " lost=" .. m.lost .. " far=" .. m.far
    end
    if ZS.Bonds ~= nil and ZS.Infection ~= nil and ZS.Requests ~= nil and ZS.Challenge ~= nil then
        local b, i, q, c = ZS.Bonds.metrics, ZS.Infection.metrics, ZS.Requests.metrics, ZS.Challenge.metrics
        lines[#lines + 1] = "life quarrels=" .. b.quarrels .. " fights=" .. b.fights .. " ultimatums=" .. b.ultimatums
            .. " bitten=" .. i.bitten .. " turned=" .. i.turned .. " requests=" .. q.asked .. "/" .. q.done
            .. " challenges=" .. c.started .. " walkouts=" .. c.walkouts
    end
    if ZS.Stories ~= nil then
        local m = ZS.Stories.metrics
        lines[#lines + 1] = "stories forks=" .. m.forks .. " answered=" .. m.answered .. " trapped=" .. m.trapped
            .. " rescued=" .. m.rescued .. " rumors=" .. m.rumors .. " saved=" .. m.saved .. " reports=" .. m.reports
    end
    if ZS.Plots ~= nil then
        local m, l = ZS.Plots.metrics, ZS.Loyalty.metrics
        lines[#lines + 1] = "plots hints=" .. l.hints .. " misread=" .. m.misread .. " framed=" .. m.framed
            .. " pacts=" .. m.pacts .. " joint=" .. m.joint .. " insiders=" .. m.insiders .. " doors=" .. m.doors
            .. " deals=" .. m.deals .. "/" .. m.dealsKept .. " confessions=" .. l.confessions
    end
    if ZS.Work ~= nil then
        local m, f = ZS.Work.metrics, ZS.Farming.metrics
        lines[#lines + 1] = "work treated=" .. m.treated .. " bites=" .. m.bites .. " meals=" .. m.meals
            .. " boarded=" .. m.boarded .. " heard=" .. m.heard .. " alarms=" .. m.alarms .. " exhausted=" .. m.exhausted
            .. " skillUps=" .. m.skillUps .. " harvested=" .. tostring(f.harvested or 0)
            .. " harvest=" .. tostring(ZS.Farming.harvestProbe and ZS.Farming.harvestProbe() or false)
            .. " scans=" .. ZS.Buildings.metrics.scans
    end
    if ZS.Clean ~= nil then
        local m = ZS.Clean.metrics
        lines[#lines + 1] = "clean hauled=" .. m.hauled .. " washed=" .. m.washed .. " trash=" .. m.trash
            .. " graffiti=" .. m.graffiti .. " dropped=" .. m.dropped .. " sweeps=" .. m.scans
            .. " carrying=" .. ZS.count(ZS.Clean.carrying)
    end
    if ZS.Ride ~= nil then lines[#lines + 1] = ZS.Ride.report() end
    if ZS.Spawner ~= nil then
        local m = ZS.Spawner.metrics
        lines[#lines + 1] = "spawner requested=" .. m.requested .. " spawned=" .. m.spawned .. " failed=" .. m.failed
    end
    local own = Ledger.settlementOf(player)
    if own ~= nil then
        local raid = own.raid
        lines[#lines + 1] = "own fame=" .. ZS.round(own.fame and own.fame.value or 0)
            .. " visit=" .. tostring(own.visit and (own.visit.kind .. ":" .. own.visit.state) or "-")
            .. " raid=" .. tostring(raid and (raid.stage .. " strikeIn=" .. ZS.round((raid.strikeAtHours or 0) - ZS.hours()) .. "h") or "-")
    end
    local okMods, hasALife = pcall(function() return getActivatedMods():contains("ProjectALifeNPCs") end)
    lines[#lines + 1] = "alife=" .. tostring(okMods and hasALife)
    for _, line in ipairs(lines) do ZS.log("probe", line) end
    Net.toClient(player, "probe", { lines = lines })
end)

-- ticks -----------------------------------------------------------------------------------

function Service.tick()
    if not Service.started then return end
    Members.poll()
    ZS.Smart.tick()
    if ZS.Scavenge ~= nil and type(ZS.Scavenge.tick) == "function" then pcall(ZS.Scavenge.tick) end
    if ZS.Visitors ~= nil and type(ZS.Visitors.tick) == "function" then pcall(ZS.Visitors.tick) end
    if ZS.Raids ~= nil and type(ZS.Raids.tick) == "function" then pcall(ZS.Raids.tick) end
    if ZS.Requests ~= nil and type(ZS.Requests.tick) == "function" then pcall(ZS.Requests.tick) end
    if ZS.Stories ~= nil and type(ZS.Stories.tick) == "function" then pcall(ZS.Stories.tick) end
    if ZS.Ride ~= nil and type(ZS.Ride.tick) == "function" then pcall(ZS.Ride.tick) end
    Sync.flush()
end

function Service.everyTenMinutes()
    if not Service.started or not ZS.enabled() then return end
    if ZS.Farming ~= nil and type(ZS.Farming.scan) == "function" then pcall(ZS.Farming.scan) end
    if ZS.Loyalty ~= nil and type(ZS.Loyalty.tenMinutes) == "function" then pcall(ZS.Loyalty.tenMinutes) end
    if ZS.Plots ~= nil and type(ZS.Plots.tenMinutes) == "function" then pcall(ZS.Plots.tenMinutes) end
    if ZS.Work ~= nil and type(ZS.Work.tenMinutes) == "function" then pcall(ZS.Work.tenMinutes) end
    if ZS.Clean ~= nil and type(ZS.Clean.tenMinutes) == "function" then pcall(ZS.Clean.tenMinutes) end
end

function Service.everyHour()
    if not Service.started or not ZS.enabled() then return end
    pcall(TS.refreshAll)
    pcall(R.pruneCandidates)
    if ZS.Economy ~= nil and type(ZS.Economy.hourly) == "function" then
        local ok, err = pcall(ZS.Economy.hourly)
        if not ok then ZS.log("economy failed:", err) end
    end
    for _, name in ipairs({ "Fame", "Raids", "Visitors", "Bonds", "Challenge", "Requests", "Infection", "Stories", "Plots",
            "Work", "Clean" }) do
        local system = ZS[name]
        if system ~= nil and type(system.hourly) == "function" then
            local ok, err = pcall(system.hourly)
            if not ok then ZS.log(name, "failed:", err) end
        end
    end
    if ZS.Loyalty ~= nil and type(ZS.Loyalty.hourly) == "function" then
        local ok, err = pcall(ZS.Loyalty.hourly)
        if not ok then ZS.log("loyalty failed:", err) end
    end
    if ZS.Farming ~= nil and type(ZS.Farming.hourly) == "function" then pcall(ZS.Farming.hourly) end
end

function Service.start()
    if Service.started then return end
    Service.started = true
    Ledger.reset()
    ZS.Smart.start()
    Ledger.rebuildState()
    ZS.Hooks.install()
    if ZS.Ride ~= nil then
        ZS.Ride.start()
        ZS.Ride.install()
    end
    ZS.Module.register()
    ZS.log("server started", "settlements=" .. ZS.count(Ledger.data().settlements),
        "members=" .. ZS.count(Ledger.data().members), "hooks", ZS.Hooks.report())
end

if type(Events) == "table" then
    if Events.OnInitGlobalModData ~= nil then Events.OnInitGlobalModData.Add(function() Ledger.reset() end) end
    if Events.OnServerStarted ~= nil then Events.OnServerStarted.Add(Service.start) end
    if Events.OnGameStart ~= nil then Events.OnGameStart.Add(Service.start) end
    if Events.OnTick ~= nil then Events.OnTick.Add(Service.tick) end
    if Events.EveryTenMinutes ~= nil then Events.EveryTenMinutes.Add(Service.everyTenMinutes) end
    if Events.EveryHours ~= nil then Events.EveryHours.Add(Service.everyHour) end
end

-- the settlement systems register their directive handlers on ZS.Service
require "ZondreSettlement/ZS_Scavenge"
require "ZondreSettlement/ZS_Economy"
require "ZondreSettlement/ZS_Loyalty"
require "ZondreSettlement/ZS_Farming"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Fame"
require "ZondreSettlement/ZS_Raids"
require "ZondreSettlement/ZS_Visitors"
require "ZondreSettlement/ZS_Bonds"
require "ZondreSettlement/ZS_Infection"
require "ZondreSettlement/ZS_Requests"
require "ZondreSettlement/ZS_Challenge"
require "ZondreSettlement/ZS_Stories"
require "ZondreSettlement/ZS_Plots"
require "ZondreSettlement/ZS_Buildings"
require "ZondreSettlement/ZS_Work"
require "ZondreSettlement/ZS_Clean"
require "ZondreSettlement/ZS_Ride"

return Service
