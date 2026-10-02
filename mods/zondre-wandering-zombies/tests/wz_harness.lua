-- Boots the Zondre Wandering Zombies fork inside the fake PZ runtime.

local PZ = dofile("tools/testlib/pz_env.lua")

local H = { PZ = PZ }

H.MOD = "mods/zondre-wandering-zombies/Contents/mods/ZondreWanderingZombies/42/media"
H.SHARED = H.MOD .. "/lua/shared"
H.CLIENT = H.MOD .. "/lua/client"
H.SERVER = H.MOD .. "/lua/server"
H.FIXTURES = "mods/zondre-wandering-zombies/tests/fixtures"

local function listLua(dir)
    local files = {}
    local p = io.popen('ls "' .. dir .. '" 2>/dev/null')
    for name in p:lines() do
        if name:match("%.lua$") then table.insert(files, dir .. "/" .. name) end
    end
    p:close()
    table.sort(files)
    return files
end

-- Sandbox used by most tests: defaults from sandbox-options.txt, hordes on,
-- and counters driven by OnTick so tests run in a few hundred ticks.
-- Client-side hordes (ServerHordes = false): the suites written for them keep
-- covering that mode, which stays available as the fallback.
function H.sandbox(overrides)
    local sandbox = PZ.readSandboxDefaults(H.MOD .. "/sandbox-options.txt")
    sandbox.ZombieConfig = { RallyTravelDistance = 20, RallyGroupSize = 20, RallyGroupRadius = 3 }

    local wz = sandbox.WanderingZombies
    wz.Hordes = true
    wz.Counter, wz.NumTicks, wz.RandTicks = 2, 20, 0
    wz.HordeCounter, wz.HordeNumTicks, wz.HordeRandTicks = 2, 20, 0
    wz.UpdateZedLimit = 100
    sandbox.ZondreHordes.ServerHordes = false

    for ns, values in pairs(overrides or {}) do
        sandbox[ns] = sandbox[ns] or {}
        for k, v in pairs(values) do sandbox[ns][k] = v end
    end
    return sandbox
end

-- The same with the server-side horde brain leading hordes.
function H.serverSandbox(overrides)
    local sandbox = H.sandbox(overrides)
    local own = overrides and overrides.ZondreHordes
    if own == nil or own.ServerHordes == nil then sandbox.ZondreHordes.ServerHordes = true end
    return sandbox
end

-- Loads the mod the way PZ does for the given VM: shared, client, server
-- (a dedicated server skips client/, a client's server/ files return early).
function H.boot(world, opts)
    opts = opts or {}
    local mode = opts.mode or "sp"
    local env = PZ.newEnv(world, {
        mode = mode,
        name = opts.name,
        localPlayer = opts.player,
        sandbox = opts.sandbox or H.sandbox(),
        searchDirs = { H.SHARED, H.CLIENT, H.SERVER },
    })
    env.ticksPerGameMinute = opts.ticksPerGameMinute or 30

    world.currentEnv = env
    for _, path in ipairs(listLua(H.SHARED)) do env.loadFile(path) end
    if mode ~= "server" then
        for _, path in ipairs(listLua(H.CLIENT)) do
            if not path:match("_UI%.lua$") then env.loadFile(path) end
        end
    end
    for _, path in ipairs(listLua(H.SERVER)) do env.loadFile(path) end
    for _, path in ipairs(opts.extraFiles or {}) do env.loadFile(path) end

    env.fire("OnGameStart")
    world.currentEnv = nil
    return env
end

-- One engine frame shared by all VMs (server and clients see the same world):
-- game clock, server -> client commands, per-zombie updates, OnTick, movement.
function H.tickAll(envs, n)
    local world = envs[1].world
    local ticksPerMinute = envs[1].ticksPerGameMinute
    for _ = 1, n or 1 do
        world.tick = (world.tick or 0) + 1
        world.realMs = world.realMs + world.msPerTick
        local newMinute = world.tick % ticksPerMinute == 0
        if newMinute then world.gameMs = world.gameMs + 60000 end

        for _, env in ipairs(envs) do
            world.currentEnv = env
            if newMinute then env.fire("EveryOneMinute") end
        end

        -- server -> client: to one player's client, or to every client
        for _, server in ipairs(envs) do
            if server.isServer() then
                local commands = server.sentServerCommands
                server.sentServerCommands = {}
                for _, cmd in ipairs(commands) do
                    for _, client in ipairs(envs) do
                        if client.isClient() and (cmd.player == nil or cmd.player == client.localPlayer) then
                            world.currentEnv = client
                            client.fire("OnServerCommand", cmd.module, cmd.command, H.PZ.deepCopy(cmd.args))
                        end
                    end
                end
            end
        end

        -- client -> server, with the sending client's player
        for _, client in ipairs(envs) do
            if client.isClient() then
                local commands = client.sentClientCommands
                client.sentClientCommands = {}
                for _, cmd in ipairs(commands) do
                    for _, server in ipairs(envs) do
                        if server.isServer() then
                            world.currentEnv = server
                            server.fire("OnClientCommand", cmd.module, cmd.command, client.localPlayer,
                                H.PZ.deepCopy(cmd.args))
                        end
                    end
                end
            end
        end

        for _, env in ipairs(envs) do
            world.currentEnv = env
            if not env.isServer() then
                for _, z in ipairs(world.zombies) do
                    if not z.dead and z.exists then env.fire("OnZombieUpdate", z) end
                end
            end
            env.fire("OnTick", world.tick)
        end
        world.currentEnv = nil
        world:stepMovement()
    end
end

function H.tick(env, n) H.tickAll({ env }, n) end

-- A world with a distant player (WZ assumes at least one local player exists).
function H.newWorld(opts)
    local world = PZ.newWorld(opts)
    world:addPlayer(5000, 5000)
    return world
end

function H.addPack(world, cx, cy, count, opts)
    local list = {}
    for i = 1, count do
        local angle = (i / count) * math.pi * 2
        table.insert(list, world:addZombie(cx + math.cos(angle) * 2, cy + math.sin(angle) * 2, opts))
    end
    return list
end

function H.pathCount(zombie) return #zombie.paths end

function H.hordeStats(env)
    local leaders = env.wzGetNumLeaders and env.wzGetNumLeaders() or 0
    local waiting = env.wzGetNumWaiting and env.wzGetNumWaiting() or 0
    return leaders, waiting
end

-- Number of WZ-managed follower links across all leaders, computed from logs-free
-- state: every zombie that has been told to path "towards a horde" counts.
function H.groupedZombies(world)
    local n = 0
    for _, z in ipairs(world.zombies) do
        if #z.paths > 0 then n = n + 1 end
    end
    return n
end

return H
