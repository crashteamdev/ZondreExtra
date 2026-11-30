-- Test harness for ZondreSettlement: boots the real Project A-Life sources (from
-- the git-ignored alife/ checkout) and our mod inside tools/testlib/pz_env.lua.
--
--   local H = dofile("mods/zondre-settlement/tests/harness.lua")
--   local t = H.boot({ mode = "sp" })        -- or "server" / "client"
--   local alice = t.player("alice", 100, 100)
--   local uid, shell = t.npc({ x = 105, y = 100 })

local PZ = dofile("tools/testlib/pz_env.lua")
local H = {}

H.ROOT = "mods/zondre-settlement/"
H.LUA = H.ROOT .. "Contents/mods/ZondreSettlement/42/media/lua/"
H.SANDBOX = H.ROOT .. "Contents/mods/ZondreSettlement/42/media/sandbox-options.txt"
H.ALIFE = "alife/ProjectALifeNPCs/42.20/media/lua/"

function H.alifePresent()
    local f = io.open(H.ALIFE .. "server/ProjectALife/Core/ALifeActorRegistry.lua", "r")
    if f then f:close() return true end
    return false
end

function H.sandbox(overrides)
    local defaults = PZ.readSandboxDefaults(H.SANDBOX)
    for key, value in pairs(overrides or {}) do defaults.ZondreSettlement[key] = value end
    return defaults
end

-- a fake IsoPlayer with a username
function H.addPlayer(world, name, x, y, opts)
    opts = opts or {}
    local player = world:addPlayer(x, y, opts)
    player.username = name
    player.getUsername = function(p) return p.username end
    player.getAccessLevel = function() return opts.admin and "admin" or "None" end
    player.getDisplayName = function(p) return p.username end
    player.inventoryItems = {}
    local inventory = PZ.permissive({})
    inventory.getItems = function() return PZ.javaList(player.inventoryItems) end
    inventory.getItemWithID = function(_, id)
        for _, item in ipairs(player.inventoryItems) do if item.id == id then return item end end
        return nil
    end
    inventory.Remove = function(_, item)
        for i, other in ipairs(player.inventoryItems) do
            if other == item then table.remove(player.inventoryItems, i) return end
        end
    end
    player.getInventory = function() return inventory end
    player.getForwardDirection = function() return { getX = function() return 1 end, getY = function() return 0 end } end
    return player
end

-- a fake item
local itemSeq = 1000
function H.item(fullType, opts)
    opts = opts or {}
    itemSeq = itemSeq + 1
    local item = PZ.permissive({ id = itemSeq, fullType = fullType })
    item.getID = function(i) return i.id end
    item.getFullType = function(i) return i.fullType end
    item.getType = function(i) return string.match(i.fullType, "%.(.+)$") or i.fullType end
    item.getDisplayCategory = function() return opts.category end
    item.getCategory = function() return opts.category or "Item" end
    item.getHungChange = function() return opts.hunger or 0 end
    item.getModData = function(i) i.md = i.md or {} return i.md end
    item.getContainer = function(i) return i.container end
    item.isRotten = function() return opts.rotten == true end
    item.getAge = function() return opts.age or 0 end
    item.getOffAgeMax = function() return opts.offAgeMax or 1000 end
    return item
end

-- a fake ItemContainer (storage, NPC inventory)
function H.container(items)
    local box = PZ.permissive({ items = items or {} })
    for _, item in ipairs(box.items) do item.container = box end
    box.getItems = function(b) return PZ.javaList(b.items) end
    box.AddItem = function(b, what)
        local item = what
        if type(what) == "string" then item = H.item(what) end
        item.container = b
        table.insert(b.items, item)
        return item
    end
    box.addItem = box.AddItem
    box.Remove = function(b, item)
        for i, other in ipairs(b.items) do
            if other == item then table.remove(b.items, i) item.container = nil return end
        end
    end
    box.DoRemoveItem = box.Remove
    box.contains = function(b, item)
        for _, other in ipairs(b.items) do if other == item then return true end end
        return false
    end
    box.countTypes = function(b)
        local counts = {}
        for _, item in ipairs(b.items) do counts[item.fullType] = (counts[item.fullType] or 0) + 1 end
        return counts
    end
    return box
end

-- The translated speech and journal lines (UI_ZSL_*) of a language, read from the
-- mod's own Translate/<lang>/UI.json the way the game's getText would.
H.translations = {}
function H.translation(lang)
    if H.translations[lang] ~= nil then return H.translations[lang] end
    local result = {}
    local file = io.open(H.LUA .. "shared/Translate/" .. lang .. "/UI.json", "r")
    if file ~= nil then
        for line in file:lines() do
            local key, value = string.match(line, '^%s*"(UI_ZSL_[%w_]+)":%s*"(.*)"%s*,?%s*$')
            if key ~= nil then
                value = string.gsub(value, '\\(.)', function(c)
                    if c == "n" then return "\n" end
                    return c
                end)
                result[key] = value
            end
        end
        file:close()
    end
    H.translations[lang] = result
    return result
end

function H.boot(opts)
    opts = opts or {}
    local mode = opts.mode or "sp"
    local world = opts.world or PZ.newWorld({ gameMs = opts.gameMs or (24 * 3600000 * 5 + 12 * 3600000) })
    local store = opts.modDataStore or {}
    local searchDirs = {
        H.LUA .. "shared", H.LUA .. "server", H.LUA .. "client",
        H.ALIFE .. "shared", H.ALIFE .. "server", H.ALIFE .. "client",
    }
    local env = PZ.newEnv(world, { mode = mode, searchDirs = searchDirs, sandbox = H.sandbox(opts.sandbox),
        modDataStore = store, localPlayer = opts.localPlayer, name = opts.name })
    world.currentEnv = env

    -- engine bits the fake runtime does not model
    local squares = {}
    env.squares = squares
    local baseGet = world.cell.getGridSquare
    world.cell.getGridSquare = function(cell, x, y, z)
        local key = math.floor(x) .. "," .. math.floor(y) .. "," .. math.floor(z or 0)
        local square = squares[key]
        if square == nil then
            square = baseGet(cell, math.floor(x), math.floor(y), math.floor(z or 0))
            square.isFree = function() return true end
            square.TreatAsSolidFloor = function(s) return s:getZ() == 0 end
            square.objects = {}
            square.getObjects = function(s) return PZ.javaList(s.objects) end
            square.getBuilding = function(s) return rawget(s, "building") end
            squares[key] = square
        end
        return square
    end
    env.getScriptManager = function() return { FindItem = function() return {} end } end
    env.getClimateManager = function()
        return { getRainIntensity = function() return opts.rain or 0 end, getTemperature = function() return 15 end }
    end
    env.Translator = { getLanguage = function() return opts.lang or "EN" end }
    local lines = H.translation("RU")
    env.getText = function(key) return lines[key] or key end
    env.getTextManager = function() return PZ.permissive({}) end
    env.sendAddItemToContainer = function() end
    env.sendRemoveItemFromContainer = function() end
    env.sendItemStats = function() end
    env.SafeHouse = { getSafehouseList = function() return PZ.javaList(opts.safehouses or {}) end,
        getSafeHouse = function() return nil end,
        getSafehouseOverlapping = function() return nil end,
        isSafeHouse = function() return nil end }

    local t = { env = env, world = world, store = store, mode = mode }

    -- load A-Life the way the game does (shared, then server) and then our mod
    env.require("ProjectALife/Core/ALifeTelemetry")
    env.require("ProjectALife/Core/ALifeActorRegistry")
    env.require("ProjectALife/Core/ALifeWatchdog")
    env.require("ProjectALife/Talk/ALifeSpeech")
    env.require("ProjectALife/Talk/ALifeTalk")
    env.require("ProjectALife/Shells/ALifeShellState")
    env.require("ProjectALife/Decisions/ALifeDecisionLoop")
    env.require("ProjectALife/Offline/ALifeSquadLedger")
    env.require("ProjectALife/Behaviours/ALifeModuleStances")
    env.require("ProjectALife/Behaviours/ALifeModuleScavengeRun")
    env.require("ProjectALife/Outposts/ALifeOutpostRegistry")
    env.require("ProjectALife/World/ALifeSpawnPolicy")

    env.require("ZondreSettlement/ZS_Core")
    env.require("ZondreSettlement/ZS_Config")
    env.require("ZondreSettlement/ZS_Net")
    env.require("ZondreSettlement/ZS_State")
    if mode ~= "client" then
        env.require("ZondreSettlement/ZS_Service")
        for _, name in ipairs(opts.extraServer or {}) do env.require(name) end
    else
        env.require("ZondreSettlement/ZS_Hooks")
        env.require("ZondreSettlement/ZS_Module")
    end
    if opts.client ~= false and mode ~= "server" then
        env.require("ZondreSettlement/ZS_ClientCache")
    end
    env.fire(mode == "server" and "OnServerStarted" or "OnGameStart")

    t.ZS = env.ZondreSettlement
    t.A = env.ProjectALife

    -- speed up: poll every call
    t.ZS.tuning.pollIntervalMs = 0
    t.ZS.tuning.deltaFlushMs = 0

    function t.player(name, x, y, popts)
        local player = H.addPlayer(world, name, x, y, popts)
        return player
    end

    local npcSeq = 0
    -- an active A-Life actor with a shell next to (x, y)
    function t.npc(spec)
        spec = spec or {}
        npcSeq = npcSeq + 1
        local registry = t.A.ActorRegistry
        local memory = spec.memory or {}
        local record, err = registry.create({
            operationId = "test:" .. npcSeq .. ":" .. tostring(spec.uid or ""),
            fingerprint = "test:" .. npcSeq,
            uid = spec.uid,
            profileId = spec.profileId or "survivor",
            factionId = spec.factionId or "survivors",
            worldPosition = { x = spec.x or 0, y = spec.y or 0, z = spec.z or 0 },
            memory = memory,
        })
        assert(record, "npc create failed: " .. tostring(err))
        local uid = record.uid
        local current = registry.peek(uid)
        registry.update(uid, current.revision, function(r) r.lifecycle = "active"; r.generation = 1 end)
        local shell = world:addZombie(spec.x or 0, spec.y or 0, { z = spec.z or 0,
            modData = { ProjectALifeUID = uid, ProjectALifeOwned = true, ProjectALifeGeneration = 1 },
            vars = { ALifeUID = uid, ALifeActor = "true" } })
        shell.health = spec.health or 1
        shell.getHealth = function(s) return s.health end
        shell.inventory = H.container({})
        shell.getInventory = function(s) return s.inventory end
        shell.getVariableString = function(s, name) return s.vars[name] end
        shell.isDead = function(s) return s.dead == true end
        if spec.name then shell.vars.ALifeIdentityName = spec.name end
        t.A.Watchdog.bindings = t.A.Watchdog.bindings or {}
        t.A.Watchdog.bindings[uid] = { shell = shell, generation = 1 }
        return uid, shell
    end

    function t.record(uid) return t.A.ActorRegistry.peek(uid) end

    function t.memory(uid)
        local record = t.A.ActorRegistry.peek(uid)
        return record and record.memory or nil
    end

    -- a building at (x, y) of w x h tiles: squares inside report it
    function t.building(x, y, w, h)
        local def = { getX = function() return x end, getY = function() return y end,
            getW = function() return w end, getH = function() return h end }
        local building = { getDef = function() return def end }
        for i = x, x + w - 1 do
            for j = y, y + h - 1 do
                local square = world.cell:getGridSquare(i, j, 0)
                square.building = building
            end
        end
        return building
    end

    -- server command as if sent by `player`
    function t.cmd(player, command, args)
        world.realMs = world.realMs + 5000 -- past every rate limit
        return t.ZS.Net.dispatchServer(player, command, args or {})
    end

    function t.advanceHours(hours)
        world.gameMs = world.gameMs + hours * 3600000
    end

    function t.advanceMs(ms)
        world.realMs = world.realMs + ms
    end

    function t.toasts()
        local result = {}
        for _, sent in ipairs(env.sentServerCommands) do
            if sent.module == "ZondreSettlement" and sent.command == "toast" then result[#result + 1] = sent.args.k end
        end
        return result
    end

    return t
end

-- Connects a server env and client envs: delivers what the server sent.
function H.deliver(server, client)
    local sent = server.env.sentServerCommands
    server.delivered = server.delivered or 0
    for i = server.delivered + 1, #sent do
        local message = sent[i]
        if message.module == "ZondreSettlement" and (message.player == nil or message.player == client.player) then
            client.env.ZondreSettlement.Net.dispatchClient(message.command, PZ.deepCopy(message.args))
        end
    end
    server.delivered = #sent
end

H.PZ = PZ
return H
