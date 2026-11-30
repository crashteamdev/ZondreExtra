-- The authoritative settlement ledger (Global ModData "ZondreSettlement.v1").
-- Server and singleplayer only; clients get the public view (ZS_State).
--
--   settlements[sid] = { sid, name, founder, createdAtHours, owners = {key=true},
--       safehouseOwners = {key=true}, rects = {...}, depot, hearth, posts = {...},
--       storage = {...}, farmPlots = {...}, economy = {...}, journal = {...}, beds = n }
--   members[uid] = { uid, sid, profileId, factionId, identitySeed, name, register, temperament,
--       joinedAtHours, recruitedBy, status, lastPos, shellState, role, roleParams,
--       traits, motive, plan, loyalty, morale, needs, regard, run, farm, flags }
--   candidates["key|uid"] = { asks = {hours...}, regard, condition, lastAskHours }
--   former[uid] = { sid, status, atHours }   (bounded; stops re-materialization)
--   visitors[uid] = { uid, sid, kind, visitId, name, offers, arrived }   (ZS_Visitors, kin: ZS_Requests)
--   settlement.fame = { value, tier, renown, parts }, settlement.visit, settlement.raid
--   settlement.bonds, settlement.ultimatum (ZS_Bonds), settlement.challenge (ZS_Challenge),
--   settlement.quarantine; member.bite (ZS_Infection, hidden), member.request (ZS_Requests)
--   settlement.rumors, settlement.reports, settlement.guests (ZS_Stories)
--   settlement.buildings (ZS_Buildings); member.skills, member.exhausted (ZS_Skills, ZS_Work)

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Territory"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger or {}
ZS.Ledger = Ledger

Ledger.SCHEMA = 1

local cache

function Ledger.data()
    if cache ~= nil then return cache end
    local store
    if ModData ~= nil and type(ModData.getOrCreate) == "function" then
        local ok, value = pcall(ModData.getOrCreate, ZS.MODDATA)
        if ok and type(value) == "table" then store = value end
    end
    store = store or {}
    store.schema = store.schema or Ledger.SCHEMA
    store.seq = tonumber(store.seq) or 0
    store.settlements = type(store.settlements) == "table" and store.settlements or {}
    store.members = type(store.members) == "table" and store.members or {}
    store.candidates = type(store.candidates) == "table" and store.candidates or {}
    store.former = type(store.former) == "table" and store.former or {}
    store.visitors = type(store.visitors) == "table" and store.visitors or {}
    cache = store
    return store
end

-- tests: forget the cached table (a fresh ModData store follows)
function Ledger.reset()
    cache = nil
end

function Ledger.nextId(prefix)
    local data = Ledger.data()
    data.seq = data.seq + 1
    return tostring(prefix or "s") .. tostring(data.seq)
end

function Ledger.settlement(sid)
    if sid == nil then return nil end
    return Ledger.data().settlements[sid]
end

function Ledger.member(uid)
    if uid == nil then return nil end
    return Ledger.data().members[tostring(uid)]
end

function Ledger.membersOf(sid)
    local result = {}
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.data().members[uid]
        if member.sid == sid then result[#result + 1] = member end
    end
    return result
end

function Ledger.ownersOf(settlement)
    local owners = {}
    if settlement == nil then return owners end
    for key in pairs(settlement.owners or {}) do owners[key] = true end
    for key in pairs(settlement.safehouseOwners or {}) do owners[key] = true end
    return owners
end

function Ledger.isOwner(settlement, playerOrKey)
    if settlement == nil or playerOrKey == nil then return false end
    local owners = Ledger.ownersOf(settlement)
    if type(playerOrKey) == "string" then return owners[playerOrKey] == true end
    local candidates = { ZS.ownerKey(playerOrKey), ZS.username(playerOrKey), ZS.playerKey(playerOrKey) }
    for i = 1, 3 do
        if candidates[i] ~= nil and owners[candidates[i]] == true then return true end
    end
    return false
end

function Ledger.settlementOf(playerOrKey)
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.data().settlements[sid]
        if Ledger.isOwner(settlement, playerOrKey) then return settlement end
    end
    return nil
end

-- journal -------------------------------------------------------------------------

function Ledger.journal(sid, key, vars)
    local settlement = Ledger.settlement(sid)
    if settlement == nil then return end
    settlement.journal = settlement.journal or {}
    local entry = { h = ZS.hours(), k = key, v = vars or {} }
    table.insert(settlement.journal, entry)
    while #settlement.journal > ZS.tuning.journalSize do table.remove(settlement.journal, 1) end
    if ZS.Sync ~= nil then ZS.Sync.journal(sid, entry) end
end

-- public views --------------------------------------------------------------------

local function point(p)
    if type(p) ~= "table" then return nil end
    return { x = p.x, y = p.y, z = p.z or 0, heading = p.heading }
end

-- days of food / water left, to a tenth (nil until the economy has counted)
function Ledger.daysOf(settlement, key)
    local value = settlement.economy and tonumber(settlement.economy[key])
    if value == nil then return nil end
    return math.floor(value * 10 + 0.5) / 10
end

function Ledger.publicTerritory(settlement)
    if settlement == nil then return nil end
    local view = {
        sid = settlement.sid, name = settlement.name,
        owners = Ledger.ownersOf(settlement),
        founder = settlement.founder,
        -- who belongs only through the vanilla safehouse (cannot be removed here)
        safehouseOwners = ZS.copy(settlement.safehouseOwners or {}),
        rects = ZS.copy(settlement.rects or {}),
        -- the size limit (overlaps count once), for the Territory tab
        area = ZS.Territory.unionArea(settlement.rects or {}), maxArea = ZS.getNumber("MaxTerritoryArea"),
        maxRects = ZS.getNumber("MaxRects"),
        depot = point(settlement.depot), hearth = point(settlement.hearth),
        posts = {}, storage = {}, farmPlots = ZS.copy(settlement.farmPlots or {}), dump = ZS.copy(settlement.dump),
        dumpMax = ZS.getNumber("DumpMaxDistance"),
        fame = settlement.fame and ZS.round(settlement.fame.value or 0) or 0,
        fameTier = settlement.fame and settlement.fame.tier or "unknown",
        alert = Ledger.alertOf(settlement),
        quarantine = point(settlement.quarantine),
        buildings = ZS.Buildings ~= nil and ZS.Buildings.public(settlement) or nil,
        smartBoard = ZS.Smart ~= nil and ZS.Smart.enabled and ZS.SmartBoard.public(settlement.sid) or nil,
        -- how long the stores last (the "what is missing" list, the hints)
        foodDays = Ledger.daysOf(settlement, "foodDays"), waterDays = Ledger.daysOf(settlement, "waterDays"),
    }
    local ultimatum = settlement.ultimatum
    if ultimatum ~= nil then
        view.ultimatum = { from = ultimatum.from, against = ultimatum.against, fromName = ultimatum.fromName,
            againstName = ultimatum.againstName, untilHours = ultimatum.untilHours }
    end
    local challenge = settlement.challenge
    if challenge ~= nil then view.challenge = { uid = challenge.uid, name = challenge.name, stage = challenge.stage } end
    if ZS.Stories ~= nil then
        view.rumors = ZS.Stories.publicRumors(settlement)
        view.reports = ZS.copy(settlement.reports or {})
    end
    for i, post in ipairs(settlement.posts or {}) do view.posts[i] = point(post) end
    for i, box in ipairs(settlement.storage or {}) do view.storage[i] = point(box) end
    return view
end

-- what the owners know about a threat: watchers they spotted, a raid under way
function Ledger.alertOf(settlement)
    local raid = settlement.raid
    if type(raid) ~= "table" then return nil end
    if raid.stage == "active" then return "raid" end
    if raid.spotted then return "watchers" end
    return nil
end

function Ledger.moodOf(member)
    local morale = tonumber(member.morale) or 60
    if morale >= 60 then return "good" end
    if morale >= 35 then return "ok" end
    return "bad"
end

-- what the owners can see of a request (it is no secret)
local function publicRequest(request)
    if request == nil then return nil end
    return { kind = request.kind, cat = request.cat, thing = request.thing, who = request.kinWho,
        x = request.x, y = request.y, dir = request.dir, dist = request.dist, untilHours = request.untilHours,
        found = request.found, kin = request.kinName }
end

function Ledger.publicMember(member)
    if member == nil then return nil end
    local bite = member.bite
    local actor = ProjectALife and ProjectALife.ActorRegistry and ProjectALife.ActorRegistry.peek(member.uid)
    return {
        uid = member.uid, sid = member.sid, name = member.name,
        generation = actor and actor.generation or nil,
        role = member.role, params = ZS.copy(member.roleParams or {}),
        smart = ZS.Smart ~= nil and ZS.Smart.enabled == true or false,
        smartJob = member.smartTask and member.smartTask.role or (member.smartLease and member.smartLease.role or nil),
        smartInfo = ZS.Smart ~= nil and ZS.Smart.enabled and ZS.Smart.public(member) or nil,
        status = member.status, mood = Ledger.moodOf(member),
        leader = member.leader, -- follow target (owner key)
        contextPlan = ZS.copy(member.contextPlan), contextLast = ZS.copy(member.contextLast),
        equipment = ZS.copy(member.equipment),
        directive = ZS.copy(member.directive),
        strike = ZS.copy(member.strike),
        -- clues in the journal that name them (right or wrong): no hidden truth in it
        evidence = type(member.evidence) == "table" and (tonumber(member.evidence.points) or 0) > 0
            and member.evidence.points or nil,
        suspect = type(member.evidence) == "table" and (tonumber(member.evidence.points) or 0) > 0 or nil,
        deal = member.deal ~= nil and { untilHours = member.deal.untilHours } or nil,
        run = ZS.Stories ~= nil and ZS.Stories.publicRun(member.run)
            or (member.run ~= nil and { state = member.run.state, cat = member.run.cat } or nil),
        hp = member.shellState ~= nil and member.shellState.health or nil,
        -- a bite shows only as far as anyone noticed
        sick = bite ~= nil and bite.seen == true and bite.known ~= true or nil,
        bitten = bite ~= nil and bite.known == true or nil,
        rivals = ZS.Bonds ~= nil and ZS.Bonds.rivalsOf(member) or nil,
        request = publicRequest(member.request),
        deputy = member.deputy,
        -- worn out by work (ZS_Work): "tired" | "exhausted"
        tired = ZS.Work ~= nil and ZS.Work.tiredness(member) or nil,
        exhausted = member.exhausted or nil,
        formerLeader = member.formerLeader or nil,
        hurt = Ledger.hurt(member) or nil,
        -- in the leader's car (ZS_Ride)
        riding = type(member.ride) == "table" and member.ride.state ~= "boarding" or nil,
    }
end

-- badly hurt (the members list marks them)
function Ledger.hurt(member)
    local state = member.shellState
    if type(state) ~= "table" then return false end
    local health, maximum = tonumber(state.health), tonumber(state.maximumHealth)
    if health == nil or maximum == nil or maximum <= 0 then return false end
    return health / maximum < 0.6
end

function Ledger.publicVisitor(visitor)
    if visitor == nil then return nil end
    -- a spy is a refugee as far as any client can tell
    local kind = visitor.kind == "spy" and "refugee" or visitor.kind
    return { uid = visitor.uid, sid = visitor.sid, kind = kind, name = visitor.name,
        arrived = visitor.arrived, offers = ZS.copy(visitor.offers), of = visitor.of }
end

-- Rebuilds ZS.State from the ledger (server start, tests).
function Ledger.rebuildState()
    ZS.State.reset()
    local data = Ledger.data()
    for sid, settlement in pairs(data.settlements) do
        ZS.State.territories[sid] = Ledger.publicTerritory(settlement)
    end
    for uid, member in pairs(data.members) do
        ZS.State.members[uid] = Ledger.publicMember(member)
    end
    for uid, visitor in pairs(data.visitors) do
        ZS.State.visitors[uid] = Ledger.publicVisitor(visitor)
    end
    ZS.State.revision = ZS.State.revision + 1
end

-- Publish one change to the public view (and queue it for the clients).
function Ledger.touchTerritory(sid)
    local view = Ledger.publicTerritory(Ledger.settlement(sid))
    ZS.State.setTerritory(sid, view)
    if ZS.Sync ~= nil then ZS.Sync.queue("territory", sid, view) end
end

function Ledger.touchMember(uid)
    uid = tostring(uid)
    local view = Ledger.publicMember(Ledger.member(uid))
    ZS.State.setMember(uid, view)
    if ZS.Sync ~= nil then ZS.Sync.queue("member", uid, view) end
end

function Ledger.touchVisitor(uid)
    uid = tostring(uid)
    local view = Ledger.publicVisitor(Ledger.data().visitors[uid])
    ZS.State.setVisitor(uid, view)
    if ZS.Sync ~= nil then ZS.Sync.queue("visitor", uid, view) end
end

function Ledger.removeMember(uid, status)
    uid = tostring(uid)
    local data = Ledger.data()
    local member = data.members[uid]
    if member == nil then return nil end
    data.members[uid] = nil
    data.former[uid] = { sid = member.sid, status = status or "left", atHours = ZS.hours(), name = member.name }
    -- keep the archive bounded
    local count, oldestUid, oldestHours = 0, nil, nil
    for formerUid, entry in pairs(data.former) do
        count = count + 1
        if oldestHours == nil or (entry.atHours or 0) < oldestHours then oldestUid, oldestHours = formerUid, entry.atHours or 0 end
    end
    if count > 200 and oldestUid ~= nil then data.former[oldestUid] = nil end
    ZS.State.setMember(uid, nil)
    if ZS.Sync ~= nil then ZS.Sync.queue("member", uid, nil) end
    return member
end

return Ledger
