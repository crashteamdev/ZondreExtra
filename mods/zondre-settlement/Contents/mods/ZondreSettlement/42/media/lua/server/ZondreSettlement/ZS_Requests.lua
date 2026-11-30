-- Personal requests. Every few days a settler asks the owners for something:
--
--   item    "I'd kill for a cigarette" - give them one of those (48 h)
--   talk    "can we talk tonight?" - ask how they are holding up (12 h)
--   fetch   "my mother's locket is still in our house" - a spot on the map; go
--           there, then bring it back to them (6 days)
--   kin     "my sister was hiding in town" - a spot on the map; whoever goes there
--           finds her (an A-Life survivor who joins gladly) (5 days)
--
-- Doing it earns a lot of loyalty and a good memory; letting it run out or saying
-- no is remembered too. The request is public: owners see it in the panel.
--
--   member.request = { id, kind, cat, thing, x, y, z, dir, dist, untilHours, found,
--       kinState = nil|spawning|waiting, kinUid, kinName }
--   member.nextRequestHours, member.kinAsked

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Loot"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Memories"
require "ZondreSettlement/ZS_Spawner"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Members = ZS.Members
local Memories = ZS.Memories
local Spawner = ZS.Spawner
local Requests = ZS.Requests or { lastTickMs = 0, adapters = {},
    metrics = { asked = 0, done = 0, expired = 0, declined = 0, kin = 0 } }
ZS.Requests = Requests

Requests.settings = {
    firstMin = 48, firstMax = 96,      -- hours after joining before the first request
    gapMin = 96, gapMax = 192,         -- between requests
    perHour = 0.04,
    maxOpen = 2,                       -- requests open in one settlement at a time
    hours = { item = 48, talk = 12, fetch = 24 * 6, kin = 24 * 5 },
    findReach = 10, kinReach = 70,
    placeMin = 120, placeMax = 350,
    spawnTimeoutHours = 0.5,
}

Requests.weights = { { "item", 40 }, { "talk", 25 }, { "fetch", 20 }, { "kin", 15 } }
Requests.cats = { "smokes", "drink", "reading", "sweets", "medical", "weapons" }
Requests.things = { "locket", "photo", "ring", "diary", "letters" }

local function roll()
    if type(Requests.adapters.roll) == "function" then return Requests.adapters.roll() end
    return ZS.chance()
end

local function say(member, key, vars, opts)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, key, vars, opts) end
end

local function addLoyalty(member, delta)
    member.loyalty = ZS.clamp((tonumber(member.loyalty) or 50) + delta, 0, 100)
end

function Requests.enabled() return ZS.get("PersonalRequests") ~= false end

-- does this item answer an item request?
local KEYWORDS = {
    smokes = { "cigarette", "cigar", "tobacco" },
    drink = { "whiskey", "wine", "beer", "vodka", "rum", "scotch", "bourbon", "champagne", "alcohol", "brandy",
        "gin", "tequila" },
    reading = { "book", "magazine", "comic", "newspaper" },
    sweets = { "chocolate", "candy", "cookie", "cake", "lollipop", "gum", "cupcake", "donut", "marshmallow" },
}

function Requests.matches(cat, item)
    local fullType = string.lower(tostring(ZS.call(item, "getFullType") or ""))
    local category = ZS.call(item, "getDisplayCategory") or ZS.call(item, "getCategory")
    local words = KEYWORDS[cat]
    if words ~= nil then
        for _, word in ipairs(words) do
            if string.find(fullType, word, 1, true) then return true end
        end
        if cat == "reading" and string.find(string.lower(tostring(category or "")), "literature", 1, true) then
            return true
        end
        return false
    end
    return ZS.Loot.kindOf(ZS.call(item, "getFullType"), category, ZS.call(item, "getHungChange")) == cat
end

-- the bearing of (dx, dy) without math.atan2
function Requests.angle(dx, dy)
    if dx == 0 then return dy >= 0 and math.pi / 2 or -math.pi / 2 end
    local a = math.atan(dy / dx)
    if dx < 0 then a = a + math.pi end
    return a
end

-- where the locket / the sister is: out there, toward a town if A-Life knows one
function Requests.place(member, settlement, salt)
    if type(Requests.adapters.place) == "function" then return Requests.adapters.place(member, settlement) end
    local base = Members.anchorOf(settlement)
    if base == nil then return nil end
    local s = Requests.settings
    local seed = ZS.hash(member.uid .. ":" .. tostring(salt))
    local angle = (seed % 360) * math.pi / 180
    local distance = s.placeMin + (seed % (s.placeMax - s.placeMin))
    local x, y = base.x + math.cos(angle) * distance, base.y + math.sin(angle) * distance
    pcall(function()
        local graph = ProjectALife.RoadGraph
        local townId = graph.nearest(x, y, "town")
        local node = townId ~= nil and graph.nodes and graph.nodes[townId] or nil
        if node ~= nil and ZS.dist2(node.x, node.y, x, y) <= 150 * 150 then x, y = node.x, node.y end
    end)
    local dx, dy = x - base.x, y - base.y
    return { x = math.floor(x), y = math.floor(y), z = 0 }, Spawner.compass(Requests.angle(dx, dy)),
        ZS.round(math.sqrt(dx * dx + dy * dy))
end

function Requests.pickKind(member)
    local total, rows = 0, {}
    for _, row in ipairs(Requests.weights) do
        local weight = row[2]
        if row[1] == "kin" and (member.kinAsked or (tonumber((member.traits or {}).sociability) or 50) < 40) then
            weight = 0
        end
        if weight > 0 then
            rows[#rows + 1] = { row[1], weight }
            total = total + weight
        end
    end
    local target = roll() * total
    for _, row in ipairs(rows) do
        target = target - row[2]
        if target < 0 then return row[1] end
    end
    return rows[#rows] and rows[#rows][1] or "talk"
end

function Requests.openIn(sid)
    local count = 0
    for _, member in ipairs(Ledger.membersOf(sid)) do
        if member.request ~= nil then count = count + 1 end
    end
    return count
end

function Requests.start(member, settlement, kind)
    local now = ZS.hours()
    local id = Ledger.nextId("q")
    local request = { id = id, kind = kind, untilHours = now + Requests.settings.hours[kind] }
    local vars = { name = member.name }
    if kind == "item" then
        request.cat = Requests.cats[ZS.randInt(1, #Requests.cats)]
        vars.cat = request.cat
    elseif kind == "fetch" or kind == "kin" then
        local point, dir, dist = Requests.place(member, settlement, id)
        if point == nil then return false end
        request.x, request.y, request.z, request.dir, request.dist = point.x, point.y, point.z, dir, dist
        vars.dir, vars.dist = dir, dist
        if kind == "fetch" then
            request.thing = Requests.things[ZS.randInt(1, #Requests.things)]
            vars.thing = request.thing
        else
            member.kinAsked = true
            request.kinWho = ZS.randInt(1, 4)
            vars.who, vars.rel = request.kinWho, request.kinWho
        end
    end
    member.request = request
    Requests.metrics.asked = Requests.metrics.asked + 1
    Ledger.journal(member.sid, "j_request_" .. kind, vars)
    say(member, "request_" .. kind, vars)
    Ledger.touchMember(member.uid)
    return true
end

local function nextGap()
    local s = Requests.settings
    return s.gapMin + roll() * (s.gapMax - s.gapMin)
end

-- the relative found at the spot is let go if nobody takes them home
local function releaseKin(member, settlement)
    local request = member.request
    if request == nil or request.kinUid == nil then return end
    local visitor = ZS.Visitors and ZS.Visitors.visitorOf(request.kinUid)
    if visitor ~= nil then
        Spawner.release(request.kinUid, settlement, 0)
        ZS.Visitors.forget(request.kinUid)
    end
end

function Requests.complete(member, player)
    local request = member.request
    if request == nil then return false end
    member.request = nil
    member.nextRequestHours = ZS.hours() + nextGap()
    Requests.metrics.done = Requests.metrics.done + 1
    local kin = request.kind == "kin"
    addLoyalty(member, kin and 20 or 10)
    Memories.add(member, kin and "kin_found" or "request_done", { name = request.kinName })
    local key = player ~= nil and ZS.ownerKey(player) or nil
    if key ~= nil then
        member.regard = member.regard or {}
        member.regard[key] = ZS.clamp((member.regard[key] or 0) + 8, -50, 100)
    end
    if kin then
        Ledger.journal(member.sid, "j_request_kin_done", { name = member.name, kin = request.kinName or "?" })
    else
        Ledger.journal(member.sid, "j_request_done", { name = member.name })
        say(member, "request_thanks", nil, { face = player })
    end
    Ledger.touchMember(member.uid)
    return true
end

function Requests.expire(member, settlement)
    local request = member.request
    releaseKin(member, settlement)
    member.request = nil
    member.nextRequestHours = ZS.hours() + nextGap()
    Requests.metrics.expired = Requests.metrics.expired + 1
    addLoyalty(member, -6)
    Memories.add(member, "request_ignored")
    Ledger.journal(member.sid, request.kind == "kin" and "j_request_kin_lost" or "j_request_expired",
        { name = member.name })
    Ledger.touchMember(member.uid)
end

function Requests.decline(player, member)
    if member.request == nil then return false, "no_request" end
    local settlement = Ledger.settlement(member.sid)
    if settlement ~= nil then releaseKin(member, settlement) end
    member.request = nil
    member.nextRequestHours = ZS.hours() + nextGap()
    Requests.metrics.declined = Requests.metrics.declined + 1
    addLoyalty(member, -3)
    Memories.add(member, "request_declined")
    say(member, "request_declined", nil, { face = player })
    Ledger.touchMember(member.uid)
    return true, "request_declined", { name = member.name }
end

-- hooks: a gift (ZS_Recruitment.gift), a talk (askMood), someone joining (ZS_Visitors)

function Requests.onGift(member, player, item)
    local request = member.request
    if request == nil or request.kind ~= "item" or not Requests.matches(request.cat, item) then return false end
    return Requests.complete(member, player)
end

function Requests.onTalk(member, player)
    local request = member.request
    if request == nil or request.kind ~= "talk" then return false end
    say(member, "request_talk_done", nil, { face = player })
    return Requests.complete(member, player)
end

function Requests.onKinJoined(newcomer, visitor)
    local member = Ledger.member(visitor.ofUid)
    if member == nil or member.request == nil or member.request.kinUid ~= visitor.uid then return end
    member.request.kinName = newcomer.name
    local settlement = Ledger.settlement(member.sid)
    if settlement ~= nil and ZS.Bonds ~= nil then ZS.Bonds.family(settlement, member, newcomer) end
    newcomer.loyalty = math.max(tonumber(newcomer.loyalty) or 50, 70)
    Requests.metrics.kin = Requests.metrics.kin + 1
    Requests.complete(member, nil)
end

-- whoever left takes their request with them
function Requests.onGone(member, status)
    if member.request == nil then return end
    local settlement = Ledger.settlement(member.sid)
    if settlement ~= nil then releaseKin(member, settlement) end
    member.request = nil
end

-- the relative is out there: A-Life brings them in when an owner gets close
function Requests.spawnKin(member, settlement, player)
    local request = member.request
    local point = { x = request.x, y = request.y, z = request.z or 0 }
    local factionId = Spawner.faction("friendly", point)
    local ids = Spawner.profiles(1, factionId, true)
    if ids == nil then
        request.kinState = "none"
        return false
    end
    request.kinState = "spawning"
    request.kinRequestedHours = ZS.hours()
    local uid, id, sid = member.uid, request.id, member.sid
    Spawner.group(player, {
        requestId = "zs:kin:" .. sid .. ":" .. id,
        mode = "guard", stance = "guard", profile = "patrol",
        profileIds = ids, factionId = factionId, count = 1,
        x = point.x, y = point.y, z = 0, distance = 0, separation = 2, radius = 6,
        playerStance = "friendly", atomicGroup = true, playerKeepOut = 0,
    }, function(uids)
        local current = Ledger.member(uid)
        local r = current and current.request
        if r == nil or r.id ~= id then
            for _, other in ipairs(uids or {}) do Spawner.release(other, Ledger.settlement(sid), 0) end
            return
        end
        if uids == nil then
            r.kinState = "none"
            return
        end
        local kinUid = uids[1]
        r.kinState, r.kinUid = "waiting", kinUid
        r.kinName = Members.nameOf(kinUid)
        Ledger.data().visitors[kinUid] = { uid = kinUid, sid = sid, kind = "kin", visitId = id, ofUid = uid,
            of = current.name, name = r.kinName, arrived = true }
        Ledger.touchVisitor(kinUid)
        Ledger.journal(sid, "j_request_kin_found", { name = current.name, kin = r.kinName })
        Ledger.touchMember(uid)
    end)
    return true
end

local function ownersNear(settlement, x, y, reach)
    local result = {}
    for _, player in ipairs(ZS.onlinePlayers()) do
        if Ledger.isOwner(settlement, player) then
            local px, py = ZS.position(player)
            if px ~= nil and ZS.dist2(px, py, x, y) <= reach * reach then result[#result + 1] = player end
        end
    end
    return result
end

function Requests.step(member, settlement)
    local request = member.request
    if request.kind == "fetch" then
        if not request.found then
            local finder = ownersNear(settlement, request.x, request.y, Requests.settings.findReach)[1]
            if finder ~= nil then
                request.found = true
                Ledger.journal(member.sid, "j_request_found", { name = member.name, thing = request.thing,
                    by = ZS.username(finder) })
                Ledger.touchMember(member.uid)
            end
        else
            local x, y = ZS.position(ZS.shellFor(member.uid))
            if x ~= nil then
                local giver = ownersNear(settlement, x, y, ZS.tuning.interactReach)[1]
                if giver ~= nil then Requests.complete(member, giver) end
            end
        end
    elseif request.kind == "kin" then
        if request.kinState == nil then
            local finder = ownersNear(settlement, request.x, request.y, Requests.settings.kinReach)[1]
            if finder ~= nil then Requests.spawnKin(member, settlement, finder) end
        elseif request.kinState == "spawning" then
            if ZS.hours() - (request.kinRequestedHours or 0) > Requests.settings.spawnTimeoutHours then
                request.kinState = "none"
            end
        elseif request.kinState == "none" then
            -- nobody there any more, only a note: something to tell them, at least
            local finder = ownersNear(settlement, request.x, request.y, Requests.settings.findReach)[1]
            if finder ~= nil then
                member.request = nil
                member.nextRequestHours = ZS.hours() + nextGap()
                addLoyalty(member, 4)
                Ledger.journal(member.sid, "j_request_kin_note", { name = member.name })
                Ledger.touchMember(member.uid)
            end
        elseif request.kinState == "waiting" then
            local registry = ProjectALife and ProjectALife.ActorRegistry
            local record = registry and registry.peek(request.kinUid)
            if record == nil or record.lifecycle == "dead" then
                ZS.Visitors.forget(request.kinUid)
                member.request = nil
                member.nextRequestHours = ZS.hours() + nextGap()
                Memories.add(member, "friend_died", { name = request.kinName })
                Ledger.journal(member.sid, "j_request_kin_died", { name = member.name, kin = request.kinName or "?" })
                Ledger.touchMember(member.uid)
            end
        end
    end
end

function Requests.memberHour(member, settlement)
    local now = ZS.hours()
    if member.request ~= nil then
        if now >= (tonumber(member.request.untilHours) or now) then Requests.expire(member, settlement) end
        return
    end
    if not Requests.enabled() or member.status ~= "active" then return end
    if settlement.economy ~= nil and settlement.economy.frozen then return end
    local s = Requests.settings
    if member.nextRequestHours == nil then
        local joined = tonumber(member.joinedAtHours) or now
        member.nextRequestHours = joined + s.firstMin + (ZS.hash(member.uid) % (s.firstMax - s.firstMin))
    end
    if now < member.nextRequestHours then return end
    if ZS.Infection ~= nil and ZS.Infection.known(member) then return end
    if Requests.openIn(member.sid) >= s.maxOpen then return end
    if roll() >= s.perHour then return end
    Requests.start(member, settlement, Requests.pickKind(member))
end

function Requests.hourly()
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.member(uid)
        local settlement = member and Ledger.settlement(member.sid)
        if settlement ~= nil then
            local ok, err = pcall(Requests.memberHour, member, settlement)
            if not ok then ZS.log("requests", uid, err) end
        end
    end
end

function Requests.tick(force)
    local now = ZS.nowMs()
    if not force and now - Requests.lastTickMs < 3000 then return end
    Requests.lastTickMs = now
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.member(uid)
        if member ~= nil and member.request ~= nil and (member.request.kind == "fetch" or member.request.kind == "kin") then
            local settlement = Ledger.settlement(member.sid)
            if settlement ~= nil then
                local ok, err = pcall(Requests.step, member, settlement)
                if not ok then ZS.log("request step", uid, err) end
            end
        end
    end
end

return Requests
