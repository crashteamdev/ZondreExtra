-- Followers ride along. When the leader gets into a vehicle, the followers close
-- by walk to the door of a free seat, open it, get in and shut it behind them;
-- when the leader gets out they get out the same way, each through their own
-- door, and follow on foot again.
--
-- Settlement keeps its passenger dormant and moves the record with the car.
-- Boarding follows vanilla ISVehicleMenu.onEnterAux / onExitAux: the walk to the
-- seat's "outside" position, the door opening, the passenger's enter/exit sound,
-- the door closing. The game does not sync door animations and sounds (its own
-- TODO), so the server sets the door state and every client nearby plays them
-- (client/ZS_RideFx.lua).
--
-- member.ride = { leader, vid, seat, state = "boarding" | "entering" | "riding" | "leaving", ... }
-- lives in the ledger, so a ride survives a restart (see Ride.start).

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Hooks"

require "ProjectALife/World/ALifeSpawnService"
require "ProjectALife/World/ALifeSpawnPolicy"
require "ProjectALife/World/ALifePopulation"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Members = ZS.Members
local Ride = ZS.Ride or { nextMs = 0, doors = {}, retryAt = {}, said = {}, noted = {}, tracks = {},
    metrics = { boarding = 0, boarded = 0, exited = 0, cancelled = 0, released = 0, held = 0, why = {} } }
ZS.Ride = Ride
Ride.metrics.why = Ride.metrics.why or {}

local function tuning() return ZS.tuning.ride end

local function spawnService() return ProjectALife and ProjectALife.SpawnService end
local function registry() return ProjectALife and ProjectALife.ActorRegistry end

-- engine seams (tests replace them)
Ride.adapters = Ride.adapters or {
    vehicleById = function(id)
        if type(getVehicleById) ~= "function" then return nil end
        return getVehicleById(id)
    end,
    dehydrate = function(uid, reason)
        local service = spawnService()
        if service == nil then return false, "spawn_service_missing" end
        return service.dehydrate(uid, reason)
    end,
    spawn = function(uid, operationId)
        local service = spawnService()
        if service == nil then return nil, "spawn_service_missing" end
        return service.request(uid, operationId, operationId, 2500)
    end,
}

function Ride.enabled()
    return ZS.enabled() and ZS.get("FollowersRide") ~= false
end

-- Why a ride did not happen: counted, logged once per member and reason.
local function note(uid, reason)
    Ride.metrics.why[reason] = (Ride.metrics.why[reason] or 0) + 1
    local key = tostring(uid) .. ":" .. reason
    if Ride.noted[key] then return end
    Ride.noted[key] = true
    ZS.log("ride", tostring(uid), reason)
end

function Ride.report()
    local m = Ride.metrics
    local parts = {}
    for _, reason in ipairs(ZS.keys(m.why)) do parts[#parts + 1] = reason .. ":" .. tostring(m.why[reason]) end
    return "ride boarding=" .. m.boarding .. " boarded=" .. m.boarded .. " exited=" .. m.exited
        .. " cancelled=" .. m.cancelled .. " released=" .. m.released .. " held=" .. m.held
        .. " why=" .. (parts[1] and table.concat(parts, ",") or "none")
end

-- vehicles --------------------------------------------------------------------------------

function Ride.vehicleOf(player)
    if player == nil then return nil end
    return ZS.call(player, "getVehicle")
end

-- A-Life 1.5.4 can own a seat even when the shell has no native vehicle.
local function alreadySeated(shell)
    if shell == nil then return false end
    local seats = ProjectALife and ProjectALife.DrivingSeats
    if seats and type(seats.vehicle) == "function" then
        local ok, vehicle = pcall(seats.vehicle, shell)
        return not ok or vehicle ~= nil -- keep the body if A-Life cannot resolve its seat
    end
    return Ride.vehicleOf(shell) ~= nil
end

function Ride.idOf(vehicle)
    return tonumber(ZS.call(vehicle, "getId"))
end

function Ride.byId(vid)
    if vid == nil then return nil end
    local ok, vehicle = pcall(Ride.adapters.vehicleById, vid)
    if not ok or vehicle == nil then return nil end
    if ZS.call(vehicle, "isRemovedFromWorld") == true then return nil end
    return vehicle
end

-- km/h from how far the car went since the last look: a dedicated server does
-- not drive the car a client drives, so its own reading is only the fallback
-- until there is a measurement.
function Ride.speed(vehicle)
    local reported = math.abs(tonumber(ZS.call(vehicle, "getCurrentSpeedKmHour")) or 0)
    local vid = Ride.idOf(vehicle)
    local x, y = ZS.position(vehicle)
    if vid == nil or x == nil then return reported end
    local now = ZS.nowMs()
    local track = Ride.tracks[vid]
    if track == nil or now - track.ms > tuning().trackStaleMs then
        Ride.tracks[vid] = { x = x, y = y, ms = now }
        return reported
    end
    if now - track.ms >= tuning().trackMinMs then
        local tiles = math.sqrt(ZS.dist2(x, y, track.x, track.y))
        track.kmh = tiles * 3600 / (now - track.ms)
        track.x, track.y, track.ms = x, y, now
    end
    if track.kmh == nil then return reported end
    return track.kmh
end

local scratch
local function vector()
    if scratch == nil then pcall(function() scratch = Vector3f.new() end) end
    return scratch
end

-- Where a player stands to get into this seat: its "outside" position in the
-- world (vanilla ISEnterVehicle:start).
function Ride.doorPoint(vehicle, seat)
    local position = ZS.call(vehicle, "getPassengerPosition", seat, "outside")
    local out = vector()
    if position == nil or out == nil then return nil end
    local x, y
    local ok = pcall(function()
        vehicle:getWorldPos(position:getOffset(), out)
        x, y = out:x(), out:y()
    end)
    if not ok or tonumber(x) == nil or tonumber(y) == nil then return nil end
    local _, _, vz = ZS.position(vehicle)
    return { x = tonumber(x), y = tonumber(y), z = math.floor(vz or 0) }
end

-- The seat's door, when one is fitted (vanilla: getDoor() and an installed item).
function Ride.doorOf(vehicle, seat)
    local part = ZS.call(vehicle, "getPassengerDoor", seat)
    if part == nil then return nil end
    local door = ZS.call(part, "getDoor")
    if door == nil or ZS.call(part, "getInventoryItem") == nil then return nil end
    return part, door
end

-- Door animation and sound for the players nearby; a passenger's enter/exit sound.
function Ride.fx(vehicle, action, partId, seat)
    local vid = Ride.idOf(vehicle)
    local vx, vy = ZS.position(vehicle)
    if vid == nil or vx == nil then return end
    local args = { v = vid, a = action, p = partId, s = seat }
    if not ZS.isMPServer() then
        ZS.Net.dispatchClient("rideFx", args)
        return
    end
    local reach = tuning().fxTiles * tuning().fxTiles
    for _, player in ipairs(ZS.onlinePlayers()) do
        local px, py = ZS.position(player)
        if px ~= nil and ZS.dist2(px, py, vx, vy) <= reach then ZS.Net.toClient(player, "rideFx", args) end
    end
end

local function setDoor(vehicle, part, door, open)
    pcall(function()
        door:setOpen(open)
        vehicle:transmitPartDoor(part)
    end)
    Ride.fx(vehicle, open and "open" or "close", ZS.call(part, "getId"))
end

-- Opens the seat's door if it is shut. From the inside a passenger simply pulls
-- the lock (vanilla queues ISUnlockVehicleDoor); from the outside a locked door
-- stays shut. True when this call opened it (and so should close it again).
function Ride.openDoor(vehicle, seat, fromInside)
    local part, door = Ride.doorOf(vehicle, seat)
    if part == nil or ZS.call(door, "isOpen") == true then return false end
    if ZS.call(door, "isLocked") == true then
        if not fromInside then return false end
        pcall(function() door:setLocked(false) end)
    end
    setDoor(vehicle, part, door, true)
    return true
end

function Ride.closeLater(vid, seat, atMs)
    if vid == nil or seat == nil then return end
    Ride.doors[#Ride.doors + 1] = { vid = vid, seat = seat, atMs = atMs }
end

function Ride.closeDoors(now)
    for index = #Ride.doors, 1, -1 do
        local pending = Ride.doors[index]
        if now >= pending.atMs then
            table.remove(Ride.doors, index)
            local vehicle = Ride.byId(pending.vid)
            local part, door
            if vehicle ~= nil then part, door = Ride.doorOf(vehicle, pending.seat) end
            if part ~= nil and ZS.call(door, "isOpen") == true then setDoor(vehicle, part, door, false) end
        end
    end
end

-- seats ------------------------------------------------------------------------------------

-- seats our riders sit in (or walk to) in this vehicle
function Ride.taken(vid, except)
    local seats = {}
    for uid, member in pairs(Ledger.data().members) do
        local ride = member.ride
        if uid ~= except and type(ride) == "table" and ride.vid == vid and ride.seat ~= nil then
            seats[ride.seat] = uid
        end
    end
    return seats
end

-- The free passenger seat whose door is nearest to (x, y). The driver's seat is
-- never taken (NPCs do not drive); a seat with a player or a pile of things on it
-- is not free (vanilla isSeatOccupied). Locked doors and doors against a wall
-- come last.
function Ride.freeSeat(vehicle, vid, x, y, except)
    local taken = Ride.taken(vid, except)
    local count = tonumber(ZS.call(vehicle, "getMaxPassengers")) or 0
    local best, bestScore
    for seat = 1, count - 1 do
        if taken[seat] == nil and ZS.call(vehicle, "isSeatInstalled", seat) ~= false
                and ZS.call(vehicle, "isSeatOccupied", seat) ~= true then
            local point = Ride.doorPoint(vehicle, seat)
            if point ~= nil then
                local score = ZS.dist2(x, y, point.x, point.y)
                local _, door = Ride.doorOf(vehicle, seat)
                if door ~= nil and ZS.call(door, "isLocked") == true and ZS.call(door, "isOpen") ~= true then
                    score = score + 10000
                end
                if ZS.call(vehicle, "isExitBlocked", seat) == true then score = score + 5000 end
                if bestScore == nil or score < bestScore then
                    best, bestScore = { seat = seat, point = point }, score
                end
            end
        end
    end
    return best
end

-- the record ---------------------------------------------------------------------------------

local function record(uid)
    local reg = registry()
    return reg ~= nil and reg.peek(uid) or nil
end

-- Takes the body out of the world, keeping the record (equipment, health) as
-- A-Life does when nobody is around. Settlers are persistent, which A-Life's
-- dehydrate refuses, so that flag is lifted for the call and put back after.
function Ride.park(member)
    local uid = member.uid
    Members.updateRecord(uid, function(r)
        local memory = type(r.memory) == "table" and r.memory or {}
        r.memory = memory
        memory.persistent, memory.admin = nil, nil
    end)
    local ok, parked, why = pcall(Ride.adapters.dehydrate, uid, "zs_ride")
    Members.sync(member)
    local current = record(uid)
    if ok and parked == true and current ~= nil and current.lifecycle == "dormant" then return true end
    return false, ok and tostring(why or parked) or tostring(parked)
end

-- Riders move along with the car (the map, the walk home after a restart).
function Ride.carry(member, ride, vehicle, now)
    if now - (tonumber(ride.movedMs) or 0) < tuning().carryMs then return end
    ride.movedMs = now
    local x, y, z = ZS.position(vehicle)
    if x == nil then return end
    local last = member.lastPos
    if last ~= nil and ZS.dist2(last.x, last.y, x, y) < 4 then return end
    local pos = { x = x, y = y, z = math.floor(z or 0) }
    if Members.moveRecord(member.uid, pos) then member.lastPos = pos end
end

-- held out of the world: A-Life must not bring the body back by itself
function Ride.holds(uid)
    local member = Ledger.member(uid)
    local ride = member ~= nil and member.ride or nil
    return type(ride) == "table" and (ride.state == "riding" or ride.state == "leaving")
end

-- getting in ------------------------------------------------------------------------------

local function say(member, key)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil and ZS.Sync ~= nil then ZS.Sync.say(shell, key) end
end

-- once per member and car
local function sayOnce(member, key, vid)
    local mark = key .. ":" .. tostring(vid)
    if Ride.said[member.uid] == mark then return end
    Ride.said[member.uid] = mark
    say(member, key)
end

function Ride.cancel(member, why, retryMs)
    local ride = member.ride
    member.ride = nil
    if type(member.directive) == "table" and member.directive.kind == "ride_board" then member.directive = nil end
    if type(ride) == "table" and ride.opened then Ride.closeLater(ride.vid, ride.seat, ZS.nowMs()) end
    Ride.retryAt[member.uid] = ZS.nowMs() + (retryMs or tuning().retryMs)
    Ride.metrics.cancelled = Ride.metrics.cancelled + 1
    note(member.uid, why)
    Ledger.touchMember(member.uid)
end

-- A follower who may get into the leader's car now.
function Ride.candidate(member, now)
    if member.status ~= "active" or member.role ~= "follow" or member.leader == nil then return false end
    if member.directive ~= nil or member.strike ~= nil then return false end
    if member.plan ~= nil and member.plan.phase == "fleeing" then return false end
    return now >= (Ride.retryAt[member.uid] or 0)
end

local function direct(member, ride, vehicle)
    local vx, vy = ZS.position(vehicle)
    local shell = ZS.shellFor(member.uid)
    local sx, sy = ZS.position(shell)
    local far = sx ~= nil and ZS.dist2(sx, sy, ride.x, ride.y) > tuning().runTiles * tuning().runTiles
    Members.direct(member, { kind = "ride_board", x = ride.x, y = ride.y, z = ride.z, reach = tuning().reach,
        pace = far and "run" or "walk", faceX = vx, faceY = vy })
end

-- The followers of `key` near the leader's (stopped) car walk to a free seat each,
-- nearest first.
function Ride.boardFor(key, members, now)
    local leader = ZS.playerByKey(key)
    local vehicle = Ride.vehicleOf(leader)
    if vehicle == nil then
        for _, member in ipairs(members) do Ride.said[member.uid] = nil end
        return 0
    end
    if Ride.speed(vehicle) > tuning().stopKmh then return 0 end
    local vid = Ride.idOf(vehicle)
    local vx, vy, vz = ZS.position(vehicle)
    if vid == nil or vx == nil then return 0 end
    local near = {}
    local reach = tuning().boardTiles * tuning().boardTiles
    for _, member in ipairs(members) do
        local current = record(member.uid)
        local shell = current ~= nil and current.lifecycle == "active" and ZS.shellFor(member.uid) or nil
        local sx, sy, sz = ZS.position(shell)
        if sx ~= nil and ZS.shellAlive(shell) and math.floor(sz or 0) == math.floor(vz or 0) then
            local d2 = ZS.dist2(sx, sy, vx, vy)
            if d2 <= reach and not alreadySeated(shell) then
                near[#near + 1] = { member = member, x = sx, y = sy, d2 = d2 }
            end
        end
    end
    table.sort(near, function(a, b) return a.d2 < b.d2 end)
    local started = 0
    for _, entry in ipairs(near) do
        local member = entry.member
        local pick = Ride.freeSeat(vehicle, vid, entry.x, entry.y, member.uid)
        if pick == nil then
            sayOnce(member, "ride_no_room", vid)
        else
            member.ride = { leader = key, vid = vid, seat = pick.seat, state = "boarding",
                x = pick.point.x, y = pick.point.y, z = pick.point.z, sinceMs = now }
            direct(member, member.ride, vehicle)
            Ride.metrics.boarding = Ride.metrics.boarding + 1
            started = started + 1
            if ZS.chance() < tuning().chatter then sayOnce(member, "ride_coming", vid) end
        end
    end
    return started
end

-- At the door: open it (a locked one: wait and say so), then get in.
function Ride.arrive(member, ride, vehicle, now)
    if ride.state ~= "boarding" then return true end
    local shell = ZS.shellFor(member.uid)
    if alreadySeated(shell) then return Ride.cancel(member, "alife_seated") end
    local _, door = Ride.doorOf(vehicle, ride.seat)
    if door ~= nil and ZS.call(door, "isLocked") == true and ZS.call(door, "isOpen") ~= true then
        if ride.lockedMs == nil then
            ride.lockedMs = now
            say(member, "ride_locked")
        end
        return false
    end
    if shell ~= nil then pcall(function() shell:faceThisObject(vehicle) end) end
    if Ride.openDoor(vehicle, ride.seat, false) then ride.opened = true end
    ride.state = "entering"
    ride.lockedMs = nil
    ride.atMs = now + tuning().enterDelayMs
    Ledger.touchMember(member.uid)
    return true
end

-- the executor reports the follower at the door ("done" of the ride_board directive)
function Ride.onDone(member)
    local ride = member.ride
    if type(ride) ~= "table" or ride.state ~= "boarding" then return true end
    local vehicle = Ride.byId(ride.vid)
    if vehicle == nil then return false end
    Ride.arrive(member, ride, vehicle, ZS.nowMs())
    return true
end

function Ride.stepBoarding(member, ride, now)
    if member.role ~= "follow" or member.leader ~= ride.leader or member.status ~= "active"
            or member.strike ~= nil or not Ride.enabled() then
        return Ride.cancel(member, "orders")
    end
    if member.directive ~= nil and member.directive.kind ~= "ride_board" then return Ride.cancel(member, "other_directive") end
    local leader = ZS.playerByKey(ride.leader)
    local vehicle = Ride.byId(ride.vid)
    local current = Ride.vehicleOf(leader)
    if vehicle == nil or current == nil or Ride.idOf(current) ~= ride.vid then
        return Ride.cancel(member, "leader_out", tuning().rejoinMs)
    end
    if Ride.speed(vehicle) > tuning().leaveKmh then
        say(member, "ride_left_behind")
        return Ride.cancel(member, "driven_off")
    end
    local shell = ZS.shellFor(member.uid)
    local body = record(member.uid)
    if shell == nil or body == nil or body.lifecycle ~= "active" or not ZS.shellAlive(shell) then
        return Ride.cancel(member, "no_body")
    end
    if alreadySeated(shell) then return Ride.cancel(member, "alife_seated") end
    local sx, sy = ZS.position(shell)
    -- someone sat down there meanwhile: the next free seat
    if ZS.call(vehicle, "isSeatOccupied", ride.seat) == true then
        local pick = Ride.freeSeat(vehicle, ride.vid, sx or ride.x, sy or ride.y, member.uid)
        if pick == nil then
            sayOnce(member, "ride_no_room", ride.vid)
            return Ride.cancel(member, "no_room")
        end
        ride.seat, ride.x, ride.y, ride.z = pick.seat, pick.point.x, pick.point.y, pick.point.z
        direct(member, ride, vehicle)
    end
    -- the car moved a little: go round to where the door is now
    local point = Ride.doorPoint(vehicle, ride.seat)
    if point ~= nil and ZS.dist2(point.x, point.y, ride.x, ride.y) > tuning().redirectTiles * tuning().redirectTiles then
        ride.x, ride.y, ride.z = point.x, point.y, point.z
        ride.lockedMs = nil
        direct(member, ride, vehicle)
    end
    local arrive = tuning().arriveTiles
    if sx ~= nil and ZS.dist2(sx, sy, ride.x, ride.y) <= arrive * arrive then
        Ride.arrive(member, ride, vehicle, now)
        if ride.lockedMs ~= nil and now - ride.lockedMs > tuning().lockedWaitMs then
            return Ride.cancel(member, "locked")
        end
        return
    end
    if now - (tonumber(ride.sinceMs) or now) > tuning().boardTimeoutMs then return Ride.cancel(member, "timeout") end
    -- the "done" came while the server still saw them a step away: keep walking
    if member.directive == nil then direct(member, ride, vehicle) end
end

-- The body goes into the car: the passenger's enter sound, the door shuts.
function Ride.stepEntering(member, ride, now)
    if now < (tonumber(ride.atMs) or 0) then return end
    local leader = ZS.playerByKey(ride.leader)
    local vehicle = Ride.byId(ride.vid)
    local current = Ride.vehicleOf(leader)
    if vehicle == nil or current == nil or Ride.idOf(current) ~= ride.vid then
        return Ride.cancel(member, "leader_out", tuning().rejoinMs)
    end
    if member.role ~= "follow" or member.status ~= "active" or member.strike ~= nil then
        return Ride.cancel(member, "orders")
    end
    if ZS.call(vehicle, "isSeatOccupied", ride.seat) == true then return Ride.cancel(member, "seat_taken", 1000) end
    if alreadySeated(ZS.shellFor(member.uid)) then return Ride.cancel(member, "alife_seated") end
    local parked, why = Ride.park(member)
    if not parked then return Ride.cancel(member, "park_failed:" .. tostring(why)) end
    Ride.fx(vehicle, "enter", nil, ride.seat)
    if ride.opened then Ride.closeLater(ride.vid, ride.seat, now + tuning().closeDelayMs) end
    ride.opened, ride.atMs, ride.lockedMs = nil, nil, nil
    ride.state = "riding"
    ride.sinceMs, ride.movedMs = now, 0
    if type(member.directive) == "table" and member.directive.kind == "ride_board" then member.directive = nil end
    Ride.carry(member, ride, vehicle, now)
    Ride.metrics.boarded = Ride.metrics.boarded + 1
    Ledger.touchMember(member.uid)
end

-- riding ---------------------------------------------------------------------------------------

-- The leader is gone for good (offline too long): the record stays where the car
-- was and A-Life brings them back when someone comes by.
function Ride.release(member, why)
    member.ride = nil
    Ride.metrics.released = Ride.metrics.released + 1
    note(member.uid, why)
    Ledger.touchMember(member.uid)
end

function Ride.beginLeaving(member, ride, now)
    local queue = 0
    for uid, other in pairs(Ledger.data().members) do
        local theirs = other.ride
        if uid ~= member.uid and type(theirs) == "table" and theirs.state == "leaving" and theirs.vid == ride.vid then
            queue = queue + 1
        end
    end
    ride.state, ride.phase = "leaving", "door"
    ride.atMs = now + tuning().exitDelayMs + queue * tuning().exitStaggerMs
    Ledger.touchMember(member.uid)
end

function Ride.stepRiding(member, ride, now)
    local current = record(member.uid)
    if current == nil then
        member.ride = nil
        return
    end
    if current.lifecycle ~= "dormant" then
        -- back in the world some other way (A-Life, an admin): nothing to do
        return Ride.release(member, "body_back")
    end
    local leader = ZS.playerByKey(ride.leader)
    if leader == nil then
        ride.offMs = ride.offMs or now
        if now - ride.offMs > tuning().offlineGraceMs then Ride.release(member, "leader_offline") end
        return
    end
    ride.offMs = nil
    local inCar = Ride.vehicleOf(leader)
    if ride.stale then
        -- after a restart vehicle ids are new: the car is the one the leader sits in
        ride.stale = nil
        if inCar ~= nil then
            ride.vid = Ride.idOf(inCar)
            local vx, vy = ZS.position(inCar)
            local pick = vx ~= nil and Ride.freeSeat(inCar, ride.vid, vx, vy, member.uid) or nil
            ride.seat = pick and pick.seat or nil
        else
            ride.vid, ride.seat = nil, nil
        end
    end
    local vehicle = Ride.byId(ride.vid)
    -- measured every tick, so the speed is fresh whenever they want out
    local moving = vehicle ~= nil and Ride.speed(vehicle) > tuning().stopKmh
    local dead = ZS.call(leader, "isDead") == true
    local orders = Ride.enabled() and member.role == "follow" and member.leader == ride.leader
        and member.status == "active"
    if vehicle ~= nil and inCar ~= nil and not dead and Ride.idOf(inCar) == ride.vid and orders then
        Ride.carry(member, ride, vehicle, now)
        -- a player took the seat: still in the car, on another seat if there is one
        if ride.seat ~= nil and ZS.call(vehicle, "getCharacter", ride.seat) ~= nil then
            local vx, vy = ZS.position(vehicle)
            local pick = Ride.freeSeat(vehicle, ride.vid, vx or 0, vy or 0, member.uid)
            ride.seat = pick and pick.seat or nil
        end
        return
    end
    -- getting out: not while the car is moving
    if moving then
        Ride.carry(member, ride, vehicle, now)
        return
    end
    Ride.beginLeaving(member, ride, now)
end

-- getting out ------------------------------------------------------------------------------------

-- A body can only be created on a loaded square. Whether the way out by a door
-- is clear is the game's own isExitBlocked (what it checks for a player).
local function squareLoaded(point)
    local square
    pcall(function()
        square = getCell():getGridSquare(math.floor(point.x), math.floor(point.y), math.floor(point.z or 0))
    end)
    return square ~= nil
end

-- Where the rider steps out: by their own door, else by any other door, else
-- next to the leader (no car: it is gone, or the ride outlived a restart).
function Ride.exitPoint(member, ride, vehicle)
    if vehicle ~= nil then
        local seats = {}
        if ride.seat ~= nil then seats[1] = ride.seat end
        local count = tonumber(ZS.call(vehicle, "getMaxPassengers")) or 0
        for seat = 1, count - 1 do
            if seat ~= ride.seat then seats[#seats + 1] = seat end
        end
        for _, seat in ipairs(seats) do
            if ZS.call(vehicle, "isExitBlocked", seat) ~= true then
                local point = Ride.doorPoint(vehicle, seat)
                if point ~= nil and squareLoaded(point) then
                    point.seat = seat
                    return point
                end
            end
        end
    end
    local leader = ZS.playerByKey(ride.leader)
    local lx, ly, lz = ZS.position(leader)
    local origin
    if lx ~= nil then
        origin = { x = lx, y = ly, z = math.floor(lz or 0) }
    else
        origin = member.lastPos
    end
    if origin == nil then return nil end
    local policy = ProjectALife and ProjectALife.SpawnPolicy
    if policy ~= nil and type(policy.find) == "function" then
        local ok, found = pcall(policy.find, origin, { allowProtected = true, adminPlaced = true, searchRadius = 3,
            playerKeepOut = 0, validator = function(candidate)
                return lx == nil or ZS.dist2(candidate.x, candidate.y, lx, ly) >= 1
            end })
        if ok and type(found) == "table" then return { x = found.x, y = found.y, z = found.z } end
    end
    return { x = origin.x + 1, y = origin.y, z = origin.z or 0 }
end

function Ride.stepLeaving(member, ride, now)
    if now < (tonumber(ride.atMs) or 0) then return end
    local current = record(member.uid)
    if current == nil then
        member.ride = nil
        return
    end
    if current.lifecycle ~= "dormant" then return Ride.release(member, "body_back") end
    local vehicle = Ride.byId(ride.vid)
    if ride.phase == "door" then
        local point = Ride.exitPoint(member, ride, vehicle)
        if point == nil then return Ride.release(member, "no_exit") end
        if vehicle ~= nil and point.seat ~= nil then
            if Ride.openDoor(vehicle, point.seat, true) then ride.opened = true end
            Ride.fx(vehicle, "exit", nil, point.seat)
        end
        ride.exit = { x = point.x, y = point.y, z = point.z or 0, seat = point.seat }
        ride.phase = "appear"
        ride.atMs = now + tuning().appearDelayMs
        return
    end
    local exit = ride.exit or {}
    local pos = { x = exit.x, y = exit.y, z = exit.z or 0 }
    if pos.x == nil then
        ride.phase = "door"
        return
    end
    Members.updateRecord(member.uid, function(r) r.worldPosition = { x = pos.x, y = pos.y, z = pos.z } end)
    current = record(member.uid)
    local generation = (tonumber(current and current.generation) or 0) + 1
    local operation = "zs:ride:" .. tostring(member.uid) .. ":" .. tostring(generation) .. ":" .. tostring(now)
    local ok, request = pcall(Ride.adapters.spawn, member.uid, operation)
    if not ok or type(request) ~= "table" then
        ride.tries = (tonumber(ride.tries) or 0) + 1
        if ride.tries >= tuning().spawnTries then
            -- A-Life places them itself once the hold is gone
            if ride.opened then Ride.closeLater(ride.vid, exit.seat, now) end
            return Ride.release(member, "spawn_failed")
        end
        ride.atMs = now + tuning().spawnRetryMs
        return
    end
    -- facing away from the car, as someone who just stepped out
    local vx, vy = ZS.position(vehicle)
    if request.shell ~= nil and vx ~= nil then
        pcall(function() request.shell:setForwardDirection(pos.x - vx, pos.y - vy) end)
    end
    if ride.opened then Ride.closeLater(ride.vid, exit.seat, now + tuning().closeDelayMs) end
    member.ride = nil
    member.lastPos = pos
    Ride.retryAt[member.uid] = now + tuning().rejoinMs
    Ride.said[member.uid] = nil
    Ride.metrics.exited = Ride.metrics.exited + 1
    Ledger.touchMember(member.uid)
end

-- tick ---------------------------------------------------------------------------------------------

function Ride.step(member, now)
    local ride = member.ride
    if type(ride) ~= "table" then
        member.ride = nil
        return
    end
    if ride.state == "boarding" then return Ride.stepBoarding(member, ride, now) end
    if ride.state == "entering" then return Ride.stepEntering(member, ride, now) end
    if ride.state == "riding" then return Ride.stepRiding(member, ride, now) end
    if ride.state == "leaving" then return Ride.stepLeaving(member, ride, now) end
    member.ride = nil
end

function Ride.tick(force)
    local now = ZS.nowMs()
    if not force and now < Ride.nextMs then return end
    Ride.nextMs = now + tuning().tickMs
    Ride.closeDoors(now)
    for vid, track in pairs(Ride.tracks) do
        if now - track.ms > tuning().trackStaleMs then Ride.tracks[vid] = nil end
    end
    local members = Ledger.data().members
    local followers = {}
    local enabled = Ride.enabled()
    for _, uid in ipairs(ZS.keys(members)) do
        local member = members[uid]
        if member.ride ~= nil then
            local ok, err = pcall(Ride.step, member, now)
            if not ok then
                ZS.log("ride", uid, "failed:", err)
                member.ride = nil
            end
        elseif enabled and Ride.candidate(member, now) then
            followers[member.leader] = followers[member.leader] or {}
            table.insert(followers[member.leader], member)
        end
    end
    for _, key in ipairs(ZS.keys(followers)) do
        local ok, err = pcall(Ride.boardFor, key, followers[key], now)
        if not ok then ZS.log("ride board", key, "failed:", err) end
    end
end

-- After a restart vehicle ids are new and bodies may be anywhere: half-way
-- boardings are dropped, rides continue in the car the leader sits in.
function Ride.start()
    for _, member in pairs(Ledger.data().members) do
        local ride = member.ride
        if type(ride) == "table" then
            if ride.state == "boarding" or ride.state == "entering" then
                member.ride = nil
                if type(member.directive) == "table" and member.directive.kind == "ride_board" then
                    member.directive = nil
                end
            else
                ride.state, ride.phase, ride.exit, ride.atMs, ride.opened = "riding", nil, nil, nil, nil
                ride.stale = true
            end
        end
    end
end

-- A-Life's population would spawn a held rider next to the leader: not while riding.
function Ride.install()
    local population = ProjectALife and ProjectALife.Population
    return ZS.Hooks.wrap("population.nearEnough", population, "nearEnough", function(original)
        return function(uid, distanceSquared)
            if Ride.holds(uid) then
                Ride.metrics.held = Ride.metrics.held + 1
                return false
            end
            return original(uid, distanceSquared)
        end
    end)
end

if ZS.Service ~= nil and type(ZS.Service.directiveDone) == "table" then
    ZS.Service.directiveDone.ride_board = function(member) return Ride.onDone(member) end
end

Ride.install()
if type(Events) == "table" then
    if Events.OnServerStarted ~= nil then Events.OnServerStarted.Add(Ride.install) end
    if Events.OnGameStart ~= nil then Events.OnGameStart.Add(Ride.install) end
end

return Ride
