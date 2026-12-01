-- Followers ride along (ZS_Ride): to the door of a free seat, the door opens,
-- in, the door shuts; the record rides with the car, held out of A-Life's
-- population; out by their own door when the leader gets out.
local H = dofile("mods/zondre-settlement/tests/harness.lua")
local PZ = H.PZ

if not H.alifePresent() then
    describe("ZondreSettlement ride", function()
        it("skipped: alife/ sources are not checked out", function() end)
    end)
    return
end

-- seat 0 driver (front left), 1 front right, 2 rear left, 3 rear right
local OFFSETS = { [0] = { -1.2, -0.4 }, [1] = { 1.2, -0.4 }, [2] = { -1.2, 0.8 }, [3] = { 1.2, 0.8 } }

local function car(t, id, x, y, spec)
    spec = spec or {}
    local v = PZ.permissive({ id = id, x = x, y = y, z = 0, speed = 0, max = spec.seats or 4,
        seats = {}, doors = {}, blocked = spec.blocked or {}, sounds = {}, anims = {}, transmitted = 0 })
    v.getId = function(s) return s.id end
    v.getX = function(s) return s.x end
    v.getY = function(s) return s.y end
    v.getZ = function(s) return s.z end
    v.getCurrentSpeedKmHour = function(s) return s.speed end
    v.getMaxPassengers = function(s) return s.max end
    v.isSeatInstalled = function() return true end
    v.isSeatOccupied = function(s, seat) return s.seats[seat] ~= nil end
    v.getCharacter = function(s, seat)
        local who = s.seats[seat]
        if who == "junk" then return nil end
        return who
    end
    v.isExitBlocked = function(s, seat) return s.blocked[seat] == true end
    v.isRemovedFromWorld = function(s) return rawget(s, "removed") == true end
    v.getPassengerPosition = function(_, seat, kind)
        local offset = OFFSETS[seat]
        if offset == nil or kind ~= "outside" then return nil end
        return { getOffset = function() return offset end }
    end
    v.getWorldPos = function(s, offset, out)
        out._x, out._y = s.x + offset[1], s.y + offset[2]
        return out
    end
    v.getPassengerDoor = function(s, seat) return s.doors[seat] end
    v.transmitPartDoor = function(s) s.transmitted = s.transmitted + 1 end
    v.getPartById = function(s, partId)
        for _, part in pairs(s.doors) do if part.id == partId then return part end end
        return nil
    end
    v.playPartAnim = function(s, part, anim) table.insert(s.anims, part.id .. ":" .. anim) end
    v.playPartSound = function(s, part, _, sound) table.insert(s.sounds, part.id .. ":" .. sound) end
    v.playPassengerSound = function(s, seat, sound) table.insert(s.sounds, "seat" .. seat .. ":" .. sound) end
    for seat = 0, v.max - 1 do
        local door = { open = false, locked = spec.locked ~= nil and spec.locked[seat] == true }
        door.isOpen = function(d) return d.open end
        door.isLocked = function(d) return d.locked end
        door.setOpen = function(d, open) d.open = open end
        door.setLocked = function(d, locked) d.locked = locked end
        local part = PZ.permissive({ id = "Door" .. seat, door = door })
        part.getDoor = function(p) return p.door end
        part.getInventoryItem = function() return {} end
        part.getId = function(p) return p.id end
        v.doors[seat] = part
    end
    t.cars[id] = v
    return v
end

local function has(list, value)
    for _, entry in ipairs(list) do if entry == value then return true end end
    return false
end

local function count(list, value)
    local n = 0
    for _, entry in ipairs(list) do if entry == value then n = n + 1 end end
    return n
end

-- the watchdog / A-Life spawn service the way the game wires them
local function wire(t)
    local W = t.A.Watchdog
    W.adapters = W.adapters or {}
    W.adapters.shellAlive = function(shell) return shell ~= nil and shell.dead ~= true and shell.exists ~= false end
    W.adapters.shellIdentity = function(shell)
        local data = shell:getModData()
        return data.ProjectALifeUID, data.ProjectALifeGeneration
    end
    for uid, binding in pairs(W.bindings) do binding.uid = uid end
    t.A.SpawnService.adapters = {
        shellPosition = function(shell) return { x = shell.x, y = shell.y, z = shell.z } end,
        captureShellState = function(shell) return { health = shell.health, maximumHealth = 1 } end,
        cleanupShell = function(shell) shell.exists = false; return true end,
        detachShell = function() return true end,
    }
    t.spawns = {}
    t.ZS.Ride.adapters.spawn = function(uid, operation)
        if t.spawnFails then return nil, "square_unloaded" end
        local registry = t.A.ActorRegistry
        local current = registry.peek(uid)
        registry.update(uid, current.revision, function(r)
            r.lifecycle = "active"
            r.generation = r.generation + 1
        end)
        current = registry.peek(uid)
        local pos = current.worldPosition
        local shell = t.world:addZombie(pos.x, pos.y, { z = pos.z or 0,
            modData = { ProjectALifeUID = uid, ProjectALifeOwned = true, ProjectALifeGeneration = current.generation },
            vars = { ALifeUID = uid, ALifeActor = "true" } })
        shell.health = 1
        shell.getHealth = function(s) return s.health end
        shell.isDead = function(s) return s.dead == true end
        W.bindings[uid] = { shell = shell, generation = current.generation, uid = uid }
        t.spawns[#t.spawns + 1] = { uid = uid, x = pos.x, y = pos.y, operation = operation, shell = shell }
        return { shell = shell }
    end
end

local function recruit(t, alice, x, y, name)
    local uid, shell = t.npc({ x = x, y = y, name = name })
    t.A.Watchdog.bindings[uid].uid = uid
    t.ZS.Recruitment.candidate(alice, uid, true).regard = 30
    local ax, ay = alice.x, alice.y
    alice.x, alice.y = x - 2, y
    t.ZS.Recruitment.ask(alice, t.record(uid), shell)
    alice.x, alice.y = ax, ay
    assert_eq(t.ZS.Ledger.member(uid).role, "follow")
    return uid, shell
end

-- alice's settlement at (100, 100), out on the road with Bob following her
local function road(spec)
    spec = spec or {}
    local t = H.boot({ mode = "sp", sandbox = spec.sandbox })
    t.cars = {}
    t.env.getVehicleById = function(id) return t.cars[id] end
    t.env.Vector3f = { new = function()
        return { _x = 0, _y = 0, x = function(s) return s._x end, y = function(s) return s._y end }
    end }
    t.env.require("ZondreSettlement/ZS_RideFx")
    local alice = t.player("alice", 104, 104)
    alice.getVehicle = function(p) return rawget(p, "vehicle") end
    t.building(100, 100, 10, 8)
    t.cmd(alice, "claimBuilding", { x = 104, y = 104, z = 0 })
    alice.x, alice.y = 158, 104
    local uid, shell = recruit(t, alice, 160, 104, "Bob")
    wire(t)
    t.ZS.Ledger.member(uid).directive = nil
    return t, alice, uid, shell
end

-- time passes; cars move at their speed
local function tick(t, ms)
    ms = ms or 250
    for _, vehicle in pairs(t.cars or {}) do vehicle.x = vehicle.x + vehicle.speed / 3.6 * ms / 1000 end
    t.advanceMs(ms)
    t.ZS.Ride.tick(true)
end

local function getIn(alice, vehicle)
    alice.vehicle = vehicle
    vehicle.seats[0] = alice
    alice.x, alice.y = vehicle.x, vehicle.y
end

local function getOut(alice, vehicle)
    alice.vehicle = nil
    vehicle.seats[0] = nil
    alice.x, alice.y = vehicle.x - 1.2, vehicle.y - 0.4
end

-- the executor walks the follower to the directive
local function walk(t, uid, shell)
    local directive = t.ZS.Ledger.member(uid).directive
    assert_true(directive ~= nil, "a directive to walk")
    shell.x, shell.y = directive.x, directive.y
end

-- all the way in: walk, door, body gone, door shut
local function board(t, uid, shell)
    tick(t)
    walk(t, uid, shell)
    tick(t)
    tick(t, 500)
    tick(t, 800)
    assert_eq(t.ZS.Ledger.member(uid).ride.state, "riding")
end

describe("getting into the leader's car", function()
    it("leaves an A-Life crew member in their car and follows again once on foot", function()
        local t, alice, uid, shell = road()
        local crewCar = car(t, 8, 160, 104)
        local truck = car(t, 7, 150, 104)
        t.env.require("ProjectALife/Driving/ALifeDrivingSeats")
        shell.getVehicle = function() return crewCar end
        getIn(alice, truck)
        tick(t)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        assert_eq(t.record(uid).lifecycle, "active")
        shell.getVehicle = function() return nil end
        board(t, uid, shell)
    end)

    it("cancels entry if A-Life records a seat before the follower is parked", function()
        local t, alice, uid, shell = road()
        local crewCar = car(t, 8, 152, 104)
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        walk(t, uid, shell)
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "entering")
        t.env.require("ProjectALife/Driving/ALifeDrivingSeats")
        t.A.DrivingSeats.records[shell] = { uid = uid, generation = t.record(uid).generation,
            vehicle = crewCar, seat = 1 }
        tick(t, 500)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        assert_eq(t.record(uid).lifecycle, "active")
        assert_eq(t.ZS.Ride.metrics.why.alife_seated, 1)
        assert_false(has(truck.sounds, "seat1:enter"))
    end)

    it("walks to the nearest free seat's door, the door opens, they get in and it shuts", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        local member = t.ZS.Ledger.member(uid)
        assert_eq(member.ride.state, "boarding")
        assert_eq(member.ride.seat, 1)
        local directive = member.directive
        assert_eq(directive.kind, "ride_board")
        assert_true(math.abs(directive.x - 151.2) < 0.01 and math.abs(directive.y - 103.6) < 0.01)
        assert_eq(directive.faceX, 150)
        -- far from the door: runs
        assert_eq(directive.pace, "run")
        -- not there yet: nothing happens to the car
        tick(t)
        assert_eq(#truck.sounds, 0)

        walk(t, uid, shell)
        tick(t)
        assert_eq(member.ride.state, "entering")
        assert_true(truck.doors[1].door.open)
        assert_true(has(truck.sounds, "Door1:Open"))
        assert_true(has(truck.anims, "Door1:Open"))
        assert_true(truck.transmitted >= 1)
        assert_true(shell.exists ~= false, "still outside while the door opens")

        tick(t, 500)
        assert_eq(member.ride.state, "riding")
        assert_eq(t.record(uid).lifecycle, "dormant")
        assert_eq(shell.exists, false)
        assert_nil(t.A.Watchdog.bindings[uid])
        assert_true(has(truck.sounds, "seat1:enter"))
        assert_nil(member.directive)
        -- still a settler for A-Life: persistent, kept in its save
        local memory = t.memory(uid)
        assert_true(memory.persistent == true and memory.admin.persistent == true)
        assert_eq(memory.shellState.health, 1)
        assert_true(t.ZS.State.member(uid).riding)
        -- the door shuts behind them
        assert_true(truck.doors[1].door.open)
        tick(t, 800)
        assert_false(truck.doors[1].door.open)
        assert_true(has(truck.sounds, "Door1:Close"))
        assert_eq(t.ZS.Ride.metrics.boarded, 1)
    end)

    it("the executor's 'done' at the door counts as arriving", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        local directive = t.ZS.Ledger.member(uid).directive
        -- the server still sees them a step short of the door
        shell.x, shell.y = directive.x + 2, directive.y
        t.cmd(alice, "done", { uid = uid, id = directive.id })
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "entering")
    end)

    it("A-Life's population does not bring a rider back next to the leader", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        assert_false(t.A.Population.nearEnough(uid, 0))
        assert_true(t.A.Population.nearEnough("someone-else", 0))
        assert_eq(t.ZS.Hooks.status["population.nearEnough"], "ok")
    end)

    it("prefers an unlocked door", function()
        local t, alice, uid = road()
        local truck = car(t, 7, 150, 104, { locked = { [1] = true } })
        getIn(alice, truck)
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.seat, 3)
    end)

    it("at a locked door waits and says so, and gets in once it is unlocked", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104, { locked = { [1] = true, [2] = true, [3] = true } })
        getIn(alice, truck)
        tick(t)
        local member = t.ZS.Ledger.member(uid)
        walk(t, uid, shell)
        tick(t)
        assert_eq(member.ride.state, "boarding")
        assert_true(member.ride.lockedMs ~= nil)
        assert_false(truck.doors[member.ride.seat].door.open)
        -- the leader pulls the lock from inside
        truck.doors[member.ride.seat].door.locked = false
        tick(t)
        assert_eq(member.ride.state, "entering")
    end)

    it("gives up at a door that stays locked", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104, { locked = { [1] = true, [2] = true, [3] = true } })
        getIn(alice, truck)
        tick(t)
        walk(t, uid, shell)
        tick(t)
        tick(t, t.ZS.tuning.ride.lockedWaitMs + 100)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        assert_nil(t.ZS.Ledger.member(uid).directive)
    end)

    it("no free seat: says so and keeps following on foot", function()
        local t, alice, uid = road()
        local coupe = car(t, 7, 150, 104, { seats = 2 })
        local carol = t.player("carol", 150, 104)
        coupe.seats[1] = carol
        getIn(alice, coupe)
        tick(t)
        local member = t.ZS.Ledger.member(uid)
        assert_nil(member.ride)
        assert_eq(member.role, "follow")
        assert_eq(t.ZS.Ride.said[uid], "ride_no_room:7")
        -- a seat piled with things is not free either
        coupe.seats[1] = "junk"
        tick(t)
        assert_nil(member.ride)
    end)

    it("does not take the driver's seat", function()
        local t, alice, uid = road()
        local truck = car(t, 7, 150, 104)
        -- alice gets in as a passenger, nobody drives
        alice.vehicle = truck
        truck.seats[1] = alice
        tick(t)
        local seat = t.ZS.Ledger.member(uid).ride.seat
        assert_true(seat == 2 or seat == 3, "seat " .. tostring(seat))
    end)

    it("nobody gets into a moving car; the car drives off while they walk: left behind", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        truck.speed = 25
        tick(t)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        truck.speed = 0
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "boarding")
        truck.speed = 25
        tick(t)
        local member = t.ZS.Ledger.member(uid)
        assert_nil(member.ride)
        assert_nil(member.directive)
        assert_true(shell.exists ~= false)
        -- and does not try again right away
        truck.speed = 0
        tick(t)
        assert_nil(member.ride)
    end)

    it("the leader gets out before they reach the car: they stay out", function()
        local t, alice, uid = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        getOut(alice, truck)
        tick(t)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        assert_nil(t.ZS.Ledger.member(uid).directive)
    end)

    it("a car somewhat further off is walked round to where its door is now", function()
        local t, alice, uid = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        local first = t.ZS.Ledger.member(uid).directive.id
        -- moved up a little, a while ago
        truck.x = 147
        tick(t, 2500)
        local directive = t.ZS.Ledger.member(uid).directive
        assert_true(directive.id ~= first)
        assert_true(math.abs(directive.x - 148.2) < 0.01)
    end)

    it("only followers, near the car, on the same floor; and only when it is on", function()
        local t, alice, uid = road({ sandbox = { FollowersRide = false } })
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        assert_nil(t.ZS.Ledger.member(uid).ride)

        local shell
        t, alice, uid, shell = road()
        truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        -- too far from the car
        shell.x = 175
        tick(t)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        -- upstairs
        shell.x, shell.z = 160, 1
        tick(t)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        -- told to go home
        shell.z = 0
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        tick(t)
        assert_nil(t.ZS.Ledger.member(uid).ride)
    end)
end)

describe("riding and getting out", function()
    it("rides along with the car and gets out by their own door", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        -- on the road
        truck.speed = 60
        truck.x, truck.y = 300, 104
        alice.x = 300
        tick(t, 3100)
        local pos = t.record(uid).worldPosition
        assert_eq(pos.x, truck.x)
        assert_true(truck.x > 300)
        assert_eq(t.ZS.Ledger.member(uid).lastPos.x, truck.x)
        -- far from home and the leader "away": no walking home, no "lost track of you"
        assert_false(t.ZS.Members.lostLeader(t.ZS.Ledger.member(uid), t.record(uid)))
        -- stops, the leader gets out
        truck.speed = 0
        getOut(alice, truck)
        tick(t)
        local member = t.ZS.Ledger.member(uid)
        assert_eq(member.ride.state, "leaving")
        tick(t, 300)
        assert_true(truck.doors[1].door.open)
        assert_true(has(truck.sounds, "seat1:exit"))
        assert_eq(#t.spawns, 0, "the door opens first")
        tick(t, 350)
        assert_eq(#t.spawns, 1)
        assert_true(math.abs(t.spawns[1].x - (truck.x + 1.2)) < 0.01 and math.abs(t.spawns[1].y - 103.6) < 0.01)
        assert_nil(member.ride)
        assert_eq(t.record(uid).lifecycle, "active")
        -- facing away from the car
        assert_true((t.spawns[1].shell._calls.setForwardDirection or 0) >= 1)
        assert_true(t.A.Population.nearEnough(uid, 0))
        tick(t, 800)
        assert_false(truck.doors[1].door.open)
        assert_eq(count(truck.sounds, "Door1:Close"), 2)
        assert_eq(t.ZS.Ride.metrics.exited, 1)
        assert_nil(t.ZS.State.member(uid).riding)
    end)

    it("a blocked door: out by another one", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        truck.blocked[1] = true
        getOut(alice, truck)
        tick(t)
        tick(t, 300)
        tick(t, 350)
        assert_eq(#t.spawns, 1)
        assert_true(math.abs(t.spawns[1].x - 148.8) < 0.01, "x " .. tostring(t.spawns[1].x))
    end)

    it("two followers take two seats and get out one after the other", function()
        local t, alice, uid, shell = road()
        local carlUid, carl = recruit(t, alice, 160, 108, "Carl")
        t.ZS.Ledger.member(carlUid).directive = nil
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        local bob, carlMember = t.ZS.Ledger.member(uid), t.ZS.Ledger.member(carlUid)
        assert_true(bob.ride.seat ~= carlMember.ride.seat)
        walk(t, uid, shell)
        walk(t, carlUid, carl)
        tick(t)
        tick(t, 500)
        assert_eq(bob.ride.state, "riding")
        assert_eq(carlMember.ride.state, "riding")
        getOut(alice, truck)
        tick(t)
        tick(t, 300)
        tick(t, 350)
        assert_eq(#t.spawns, 1)
        tick(t, 550)
        assert_eq(#t.spawns, 1, "one after the other")
        tick(t, 400)
        assert_eq(#t.spawns, 2)
        assert_true(t.spawns[1].uid ~= t.spawns[2].uid)
    end)

    it("ordered elsewhere on the way: out at the next stop", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        truck.speed = 50
        t.cmd(alice, "setRole", { uid = uid, role = "idle" })
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "riding")
        truck.speed = 0
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "leaving")
        tick(t, 300)
        tick(t, 350)
        assert_eq(#t.spawns, 1)
    end)

    it("a moving car the server reads as stopped: nobody gets out", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        t.ZS.Members.setRole(t.ZS.Ledger.member(uid), "idle", {}, nil)
        -- the game's reading says 0, the car covers 2 tiles in a quarter second
        truck.x = truck.x + 2
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "riding")
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "leaving")
    end)

    it("someone else drives off after the leader got out: out when the car stops", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        getOut(alice, truck)
        truck.speed = 30
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "riding")
        truck.speed = 0
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "leaving")
    end)

    it("a player takes their seat: they move over", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        local carol = t.player("carol", 150, 104)
        truck.seats[1] = carol
        tick(t)
        local seat = t.ZS.Ledger.member(uid).ride.seat
        assert_true(seat == 2 or seat == 3, "seat " .. tostring(seat))
    end)

    it("A-Life cannot place them: retries, then leaves it to A-Life's own population", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        getOut(alice, truck)
        t.spawnFails = true
        tick(t)
        tick(t, 300)
        for _ = 1, t.ZS.tuning.ride.spawnTries do tick(t, 900) end
        assert_nil(t.ZS.Ledger.member(uid).ride)
        assert_eq(t.record(uid).lifecycle, "dormant")
        assert_true(t.A.Population.nearEnough(uid, 0))
        tick(t, 800)
        assert_false(truck.doors[1].door.open)
    end)
end)

describe("rides across disconnects and restarts", function()
    it("the leader logs off in the car: riders wait, then stay where the car is", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        table.remove(t.world.players, 1)
        tick(t)
        assert_eq(t.ZS.Ledger.member(uid).ride.state, "riding")
        tick(t, t.ZS.tuning.ride.offlineGraceMs + 100)
        assert_nil(t.ZS.Ledger.member(uid).ride)
        assert_eq(t.record(uid).lifecycle, "dormant")
        assert_eq(t.record(uid).worldPosition.x, 150)
    end)

    it("after a restart the ride goes on in the car the leader sits in", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        -- a new session: the same truck has a new id
        t.cars[7] = nil
        local again = car(t, 31, 150, 104)
        getIn(alice, again)
        t.ZS.Ride.start()
        assert_true(t.ZS.Ledger.member(uid).ride.stale)
        tick(t)
        local ride = t.ZS.Ledger.member(uid).ride
        assert_eq(ride.vid, 31)
        assert_true(ride.seat ~= nil)
        getOut(alice, again)
        tick(t)
        tick(t, 300)
        tick(t, 350)
        assert_eq(#t.spawns, 1)
        assert_true(has(again.sounds, "seat" .. ride.seat .. ":exit"))
    end)

    it("after a restart with the leader on foot: out next to the leader", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        board(t, uid, shell)
        t.cars[7] = nil
        getOut(alice, truck)
        t.ZS.Ride.start()
        tick(t)
        tick(t, 300)
        tick(t, 350)
        assert_eq(#t.spawns, 1)
        local d2 = (t.spawns[1].x - alice.x) ^ 2 + (t.spawns[1].y - alice.y) ^ 2
        assert_true(d2 >= 1 and d2 <= 25, "next to the leader " .. tostring(d2))
    end)

    it("a half-way boarding is dropped on restart", function()
        local t, alice, uid = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        t.ZS.Ride.start()
        assert_nil(t.ZS.Ledger.member(uid).ride)
        assert_nil(t.ZS.Ledger.member(uid).directive)
    end)
end)

describe("the executor at the door", function()
    it("turns to the car on arrival", function()
        local t, alice, uid, shell = road()
        local truck = car(t, 7, 150, 104)
        getIn(alice, truck)
        tick(t)
        local view = t.ZS.State.member(uid)
        shell.x, shell.y = view.directive.x, view.directive.y
        local state = t.ZS.Module.directive(t.record(uid), shell, nil, view)
        assert_eq(state.kind, "idle")
        assert_true((shell._calls.faceLocationF or 0) >= 1)
    end)

    it("the door sounds reach the clients nearby only", function()
        local world = PZ.newWorld({ gameMs = 24 * 3600000 * 5 + 12 * 3600000 })
        local server = H.boot({ mode = "server", world = world, client = false })
        server.cars = {}
        server.env.getVehicleById = function(id) return server.cars[id] end
        local near = server.player("near", 150, 100)
        server.player("far", 400, 400)
        local truck = car(server, 7, 150, 104)
        server.ZS.Ride.fx(truck, "open", "Door1")
        local sent = {}
        for _, message in ipairs(server.env.sentServerCommands) do
            if message.command == "rideFx" then sent[#sent + 1] = message end
        end
        assert_eq(#sent, 1)
        assert_eq(sent[1].player, near)
        assert_eq(sent[1].args.a, "open")
        -- the client plays them
        local client = H.boot({ mode = "client", world = world, localPlayer = near })
        client.env.getVehicleById = function(id) return server.cars[id] end
        client.env.require("ZondreSettlement/ZS_RideFx")
        client.ZS.Net.dispatchClient("rideFx", sent[1].args)
        assert_true(has(truck.sounds, "Door1:Open"))
        assert_true(has(truck.anims, "Door1:Open"))
        client.ZS.Net.dispatchClient("rideFx", { v = 7, a = "enter", s = 3 })
        assert_true(has(truck.sounds, "seat3:enter"))
    end)
end)

describe("words and options", function()
    it("every ride line exists in both languages, and the tag and the sandbox option too", function()
        local t = road()
        local L = t.ZS.Lines
        for _, key in ipairs({ "ride_coming", "ride_no_room", "ride_locked", "ride_left_behind" }) do
            assert_true(L.EN[key] ~= nil, "EN " .. key)
            assert_true(L.RU[key] ~= nil, "RU " .. key)
            assert_eq(#L.EN[key], #L.RU[key], key)
        end
        for _, lang in ipairs({ "EN", "RU" }) do
            local file = io.open(H.LUA .. "shared/Translate/" .. lang .. "/UI.json", "r")
            local text = file:read("*a")
            file:close()
            assert_true(string.find(text, '"UI_ZS_Tag_riding"', 1, true) ~= nil, lang .. " tag")
            file = io.open(H.LUA .. "shared/Translate/" .. lang .. "/Sandbox.json", "r")
            text = file:read("*a")
            file:close()
            assert_true(string.find(text, '"Sandbox_ZondreSettlement_FollowersRide"', 1, true) ~= nil, lang .. " sandbox")
        end
        assert_eq(H.sandbox().ZondreSettlement.FollowersRide, true)
        assert_eq(t.ZS.get("FollowersRide"), true)
    end)
end)
