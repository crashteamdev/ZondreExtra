-- Fake Project Zomboid runtime for running mod Lua under plain Lua 5.1.
--
-- Only the API surface our mods touch is modelled. Every fake object answers
-- unknown method calls with nil (see `permissive`) and records the call, so mod
-- code that probes optional engine APIs keeps working and tests can assert on
-- what was called.
--
--   local PZ = dofile("tools/testlib/pz_env.lua")
--   local world = PZ.newWorld()
--   local env = PZ.newEnv(world, { mode = "sp", searchDirs = { ".../media/lua/shared" } })
--   env.loadFile(".../media/lua/shared/foo.lua")
--   env.fire("OnGameStart")

local PZ = {}

--------------------------------------------------------------------------------
-- helpers
--------------------------------------------------------------------------------

-- NOTE: a missing *field* on a permissive object also resolves to a function,
-- so fake methods must read nil-able fields with rawget().
local function permissive(obj)
    obj._calls = obj._calls or {}
    return setmetatable(obj, {
        __index = function(t, key)
            if type(key) ~= "string" or key:sub(1, 1) == "_" then return nil end
            return function(self, ...)
                local calls = rawget(t, "_calls")
                calls[key] = (calls[key] or 0) + 1
                return nil
            end
        end
    })
end
PZ.permissive = permissive

function PZ.javaList(items)
    local list = { _items = items or {}, __class = "ArrayList" }
    function list:size() return #self._items end
    function list:get(i) return self._items[i + 1] end
    function list:add(v) table.insert(self._items, v) end
    function list:contains(v)
        for _, item in ipairs(self._items) do
            if item == v then return true end
        end
        return false
    end
    return list
end

function PZ.deepCopy(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for k, v in pairs(value) do copy[PZ.deepCopy(k)] = PZ.deepCopy(v) end
    return copy
end

-- Reads `option Namespace.Key { ... default = X ... }` blocks of a
-- sandbox-options.txt into { Namespace = { Key = value } }.
function PZ.readSandboxDefaults(path)
    local result = {}
    local file = assert(io.open(path, "r"))
    local name, optionType
    for line in file:lines() do
        local ns, key = line:match("^option%s+([%w_]+)%.([%w_]+)")
        if ns then
            name = { ns, key }
            optionType = nil
        end
        local t = line:match("type%s*=%s*([%w_]+)")
        if t then optionType = t end
        local default = line:match("default%s*=%s*([^,]+)")
        if default and name then
            default = default:gsub("%s+$", "")
            local value
            if optionType == "boolean" then
                value = default == "true"
            elseif optionType == "string" then
                value = default
            else
                value = tonumber(default)
            end
            result[name[1]] = result[name[1]] or {}
            result[name[1]][name[2]] = value
            name = nil
        end
    end
    file:close()
    return result
end

--------------------------------------------------------------------------------
-- world: zombies, players, clocks
--------------------------------------------------------------------------------

local World = {}
World.__index = World

function PZ.newWorld(opts)
    opts = opts or {}
    local world = setmetatable({
        zombies = {},
        players = {},
        realMs = opts.realMs or 1000000,
        gameMs = opts.gameMs or (10 * 3600000), -- 10:00 on day 0
        msPerTick = opts.msPerTick or 16,
        -- Real time spent by one clock read. Mod loops bounded by a wall-clock
        -- budget (e.g. "<= 1 ms") would otherwise never end inside one frame.
        msPerClockRead = opts.msPerClockRead or 0.02,
        tilesPerTick = opts.tilesPerTick or 0.25,
        nextZombieId = 0,
        seed = opts.seed or 12345,
    }, World)
    world.cell = permissive({})
    function world.cell:getGridSquare(x, y, z)
        return permissive({ x = x, y = y, z = z,
            getX = function(s) return s.x end,
            getY = function(s) return s.y end,
            getZ = function(s) return s.z end,
            isSolidFloor = function() return z == 0 end })
    end
    -- the zombies the engine has loaded (dead or removed ones drop out)
    function world.cell:getZombieList()
        local list = {}
        for _, z in ipairs(world.zombies) do
            if not z.dead and z.exists then table.insert(list, z) end
        end
        return PZ.javaList(list)
    end
    return world
end

function World:random()
    -- Park-Miller LCG: deterministic across runs and interpreters.
    self.seed = (self.seed * 16807) % 2147483647
    return self.seed / 2147483647
end

local Zombie = {}

function World:addZombie(x, y, opts)
    opts = opts or {}
    self.nextZombieId = self.nextZombieId + 1
    local zombie = permissive({
        __class = "IsoZombie",
        _world = self,
        id = self.nextZombieId,
        onlineId = opts.onlineId or self.nextZombieId,
        owner = opts.owner,
        x = x, y = y, z = opts.z or 0,
        modData = opts.modData or {},
        vars = opts.vars or {},
        remote = opts.remote == true,
        dead = false,
        exists = true,
        outside = opts.outside ~= false,
        crawling = opts.crawling == true,
        speedType = opts.speedType or 2,
        target = opts.target,
        thumpTarget = nil,
        eatTarget = nil,
        state = opts.state or "Idle",
        path = nil,
        paths = {},
    })
    for k, v in pairs(Zombie) do zombie[k] = v end
    table.insert(self.zombies, zombie)
    return zombie
end

Zombie.getX = function(z) return z.x end
Zombie.getY = function(z) return z.y end
Zombie.getZ = function(z) return z.z end
Zombie.getID = function(z) return z.id end
Zombie.getModData = function(z) return z.modData end
Zombie.hasModData = function(z) return next(z.modData) ~= nil end
Zombie.GetVariable = function(z, name) return z.vars[name] end
Zombie.getVariableString = function(z, name) return z.vars[name] end
Zombie.SetVariable = function(z, name, value) z.vars[name] = tostring(value) end
Zombie.getOnlineID = function(z) return z.onlineId end
Zombie.getOwnerPlayer = function(z) return rawget(z, "owner") end
-- With an owner set, "remote" depends on the VM asking: the owner's client
-- simulates the zombie, every other client and the server see a remote one.
Zombie.isRemoteZombie = function(z)
    local owner = rawget(z, "owner")
    local env = z._world.currentEnv
    if owner ~= nil and env ~= nil then
        if env.mode == "server" then return true end
        if env.mode == "client" then return env.localPlayer ~= owner end
    end
    return z.remote
end
Zombie.isDead = function(z) return z.dead end
Zombie.isExistInTheWorld = function(z) return z.exists end
Zombie.getCurrentSquare = function(z)
    if not z.exists then return nil end
    return z._world.cell:getGridSquare(z.x, z.y, z.z)
end
Zombie.getTarget = function(z) return rawget(z, "target") end
Zombie.getThumpTarget = function(z) return rawget(z, "thumpTarget") end
Zombie.getEatBodyTarget = function(z) return rawget(z, "eatTarget") end
Zombie.isOutside = function(z) return z.outside end
Zombie.isCrawling = function(z) return z.crawling end
Zombie.getSpeedType = function(z) return z.speedType end
Zombie.isMoving = function(z) return rawget(z, "path") ~= nil end
Zombie.hasPath = function(z) return rawget(z, "path") ~= nil end
Zombie.isClimbing = function() return false end
Zombie.getCell = function(z) return z._world.cell end
Zombie.getCurrentStateName = function(z)
    if rawget(z, "path") ~= nil then return "PathFindState2" end
    return z.state
end

local function recordPath(z, kind, x, y, zz)
    local env = z._world.currentEnv
    z.path = { x = x, y = y, z = zz, kind = kind }
    table.insert(z.paths, { x = x, y = y, z = zz, kind = kind, tick = z._world.tick or 0,
        fromX = z.x, fromY = z.y, by = env and env.name })
end
Zombie.pathToLocation = function(z, x, y, zz) recordPath(z, "location", x, y, zz) end
Zombie.pathToLocationF = function(z, x, y, zz) recordPath(z, "location", x, y, zz) end
Zombie.pathToSound = function(z, x, y, zz) recordPath(z, "sound", x, y, zz) end

-- Moves every zombie with a path a fixed distance towards its goal.
function World:stepMovement()
    for _, z in ipairs(self.zombies) do
        if rawget(z, "path") and not z.dead and not rawget(z, "frozen") then
            local dx, dy = z.path.x - z.x, z.path.y - z.y
            local dist = math.sqrt(dx * dx + dy * dy)
            local step = rawget(z, "speed") or self.tilesPerTick
            if dist <= step then
                z.x, z.y = z.path.x, z.path.y
                z.path = nil
            else
                z.x = z.x + dx / dist * step
                z.y = z.y + dy / dist * step
            end
        end
    end
end

function World:addPlayer(x, y, opts)
    opts = opts or {}
    local player = permissive({
        __class = "IsoPlayer",
        x = x, y = y, z = opts.z or 0,
        hours = opts.hoursSurvived or 100,
        getX = function(p) return p.x end,
        getY = function(p) return p.y end,
        getZ = function(p) return p.z end,
        getHoursSurvived = function(p) return p.hours end,
        isDead = function() return false end,
    })
    table.insert(self.players, player)
    return player
end

-- Clones the persistent part of the world as a fresh server start would see it:
-- new Java objects for every zombie, but their modData survives.
function World:cloneForRestart()
    local clone = PZ.newWorld({ realMs = self.realMs + 600000, gameMs = self.gameMs, seed = self.seed + 1 })
    for _, z in ipairs(self.zombies) do
        if not z.dead then
            clone:addZombie(z.x, z.y, {
                z = z.z, modData = PZ.deepCopy(z.modData), vars = PZ.deepCopy(z.vars),
                speedType = z.speedType, outside = z.outside,
            })
        end
    end
    for _, p in ipairs(self.players) do clone:addPlayer(p.x, p.y, { z = p.z, hoursSurvived = p.hours }) end
    return clone
end

--------------------------------------------------------------------------------
-- env: one Lua global namespace = one PZ VM (server, client or singleplayer)
--------------------------------------------------------------------------------

function PZ.newEnv(world, opts)
    opts = opts or {}
    local mode = opts.mode or "sp" -- "sp" | "client" | "server"

    local env = setmetatable({}, { __index = function(_, key)
        -- Native Project Zomboid Kahlua does not provide Lua 5.1's next().
        -- Never inherit it from the stock test interpreter into a game VM.
        if key == 'next' then return nil end
        return _G[key]
    end })
    env._G = env
    env.mode = mode
    env.name = opts.name or mode
    env.localPlayer = opts.localPlayer
    env.logs = {}
    env.world = world

    -- Events ------------------------------------------------------------------
    local handlers = {}
    env.Events = setmetatable({}, {
        __index = function(t, name)
            handlers[name] = handlers[name] or {}
            local event = {
                Add = function(fn) table.insert(handlers[name], fn) end,
                Remove = function(fn)
                    for i = #handlers[name], 1, -1 do
                        if handlers[name][i] == fn then table.remove(handlers[name], i) end
                    end
                end,
            }
            rawset(t, name, event)
            return event
        end
    })
    function env.fire(name, ...)
        local list = handlers[name] or {}
        local snapshot = {}
        for i, fn in ipairs(list) do snapshot[i] = fn end
        for _, fn in ipairs(snapshot) do fn(...) end
    end
    function env.handlerCount(name) return #(handlers[name] or {}) end

    -- runtime flags -------------------------------------------------------------
    env.isServer = function() return mode == "server" end
    env.isClient = function() return mode == "client" end
    env.isCoopHost = function() return false end
    env.getActivatedMods = function() return PZ.javaList(opts.activatedMods or {}) end

    -- clocks / randomness ---------------------------------------------------------
    local function readClock()
        world.realMs = world.realMs + world.msPerClockRead
        return math.floor(world.realMs)
    end
    env.getTimeInMillis = readClock
    env.getTimestampMs = readClock
    env.getTimestamp = function() return math.floor(world.realMs / 1000) end
    env.ZombRand = function(a, b)
        if b == nil then
            if a <= 0 then return 0 end
            return math.floor(world:random() * a)
        end
        if b <= a then return a end
        return a + math.floor(world:random() * (b - a))
    end
    env.ZombRandFloat = function(a, b) return a + world:random() * (b - a) end

    local calendar = { getTimeInMillis = function() return world.gameMs end }
    local gameTime = {
        getCalender = function() return calendar end,
        getDay = function() return math.floor(world.gameMs / 86400000) end,
        getTimeOfDay = function() return (world.gameMs % 86400000) / 3600000 end,
        getHour = function() return math.floor((world.gameMs % 86400000) / 3600000) end,
        getWorldAgeHours = function() return world.gameMs / 3600000 end,
    }
    env.getGameTime = function() return gameTime end

    -- players / world ---------------------------------------------------------------
    -- a client VM with a localPlayer only sees that player as local
    env.IsoPlayer = { getPlayers = function()
        if env.localPlayer ~= nil then return PZ.javaList({ env.localPlayer }) end
        return PZ.javaList(world.players)
    end }
    env.getPlayer = function() return env.localPlayer or world.players[1] end
    env.getSpecificPlayer = function(i) return world.players[i + 1] end
    env.getNumActivePlayers = function() return #world.players end
    env.getOnlinePlayers = function() return PZ.javaList(world.players) end
    env.getCell = function() return world.cell end
    env.instanceof = function(obj, class)
        return type(obj) == "table" and (obj.__class == class or
            (class == "List" and obj.__class == "ArrayList"))
    end

    -- data ------------------------------------------------------------------------
    local store = opts.modDataStore or {}
    env.ModData = {
        exists = function(k) return store[k] ~= nil end,
        get = function(k) return store[k] end,
        getOrCreate = function(k) store[k] = store[k] or {}; return store[k] end,
        remove = function(k) store[k] = nil end,
        transmit = function() end,
    }
    env.SandboxVars = PZ.deepCopy(opts.sandbox or {})

    -- networking: commands sent by a server env are delivered by the test ---------
    env.sentServerCommands = {}
    env.sendServerCommand = function(a, b, c, d)
        -- sendServerCommand(module, command, args) or (player, module, command, args)
        if type(a) == "string" then
            table.insert(env.sentServerCommands, { module = a, command = b, args = c })
        else
            table.insert(env.sentServerCommands, { player = a, module = b, command = c, args = d })
        end
    end
    -- sendClientCommand(module, command, args) or (player, module, command, args)
    env.sentClientCommands = {}
    env.sendClientCommand = function(a, b, c, d)
        if type(a) == "string" then
            table.insert(env.sentClientCommands, { module = a, command = b, args = c })
        else
            table.insert(env.sentClientCommands, { player = a, module = b, command = c, args = d })
        end
    end

    env.print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        local line = table.concat(parts, "\t")
        table.insert(env.logs, line)
        if os.getenv("VERBOSE") == "1" then io.write("[lua] ", line, "\n") end
    end

    -- module loading ------------------------------------------------------------------
    local searchDirs = opts.searchDirs or {}
    local loaded = {}

    function env.loadFile(path)
        if loaded[path] then return end
        loaded[path] = true
        local chunk = assert(loadfile(path))
        setfenv(chunk, env)
        chunk()
    end

    env.require = function(name)
        for _, dir in ipairs(searchDirs) do
            local path = dir .. "/" .. name .. ".lua"
            local f = io.open(path, "r")
            if f then
                f:close()
                env.loadFile(path)
                return
            end
        end
        -- Vanilla modules (ISUI/..., OptionScreens/...) are not modelled.
    end

    return env
end

return PZ
