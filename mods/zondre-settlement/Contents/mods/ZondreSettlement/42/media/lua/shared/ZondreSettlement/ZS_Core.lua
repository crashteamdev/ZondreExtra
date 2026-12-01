-- ZondreSettlement: State of Decay-like settlements on top of Project A-Life.
-- Core helpers shared by the server, the clients and singleplayer.
--
-- Kahlua notes: no global next(), no goto; every engine call that may be
-- missing on another build is wrapped in pcall.

ZondreSettlement = ZondreSettlement or {}
local ZS = ZondreSettlement

ZS.VERSION = "0.13.1"
ZS.MODULE = "ZondreSettlement"
ZS.MODDATA = "ZondreSettlement.v1"

-- runtime side ------------------------------------------------------------------

function ZS.isServerSide()
    -- dedicated server or singleplayer: the side that owns the ledger
    return not (type(isClient) == "function" and isClient())
end

function ZS.isMPClient()
    return type(isClient) == "function" and isClient() == true
end

function ZS.isMPServer()
    return type(isServer) == "function" and isServer() == true
end

-- logging -----------------------------------------------------------------------

ZS.logs = ZS.logs or {}
function ZS.log(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    local line = "[ZS] " .. table.concat(parts, " ")
    if #ZS.logs >= 200 then table.remove(ZS.logs, 1) end
    ZS.logs[#ZS.logs + 1] = line
    print(line)
end

function ZS.debug(...)
    if ZS.get ~= nil and ZS.get("DebugLog") == true then ZS.log(...) end
end

-- clocks ------------------------------------------------------------------------

function ZS.nowMs()
    if type(getTimestampMs) == "function" then
        local ok, value = pcall(getTimestampMs)
        if ok and value ~= nil then return value end
    end
    return 0
end

function ZS.hours()
    local value = 0
    pcall(function() value = getGameTime():getWorldAgeHours() end)
    return tonumber(value) or 0
end

function ZS.hourOfDay()
    local value = 12
    pcall(function() value = getGameTime():getTimeOfDay() end)
    return tonumber(value) or 12
end

function ZS.isNight()
    local hour = ZS.hourOfDay()
    return hour >= 21 or hour < 6
end

function ZS.day()
    return math.floor(ZS.hours() / 24)
end

-- math --------------------------------------------------------------------------

function ZS.clamp(value, low, high)
    value = tonumber(value) or low
    if value < low then return low end
    if value > high then return high end
    return value
end

function ZS.round(value)
    return math.floor((tonumber(value) or 0) + 0.5)
end

function ZS.dist2(ax, ay, bx, by)
    local dx, dy = (ax or 0) - (bx or 0), (ay or 0) - (by or 0)
    return dx * dx + dy * dy
end

-- djb2 over a string, kept below 2^31 so Kahlua doubles stay exact
function ZS.hash(text)
    text = tostring(text or "")
    local h = 5381
    for i = 1, #text do
        h = (h * 33 + string.byte(text, i)) % 2147483647
    end
    return h
end

-- Deterministic generator (Park-Miller) for traits and noise.
function ZS.rng(seed)
    local state = (tonumber(seed) or 1) % 2147483647
    if state <= 0 then state = state + 2147483646 end
    return function()
        state = (state * 16807) % 2147483647
        return state / 2147483647
    end
end

-- Non-deterministic roll in [0, 1) for gameplay chances.
function ZS.chance()
    if type(ZombRandFloat) == "function" then
        local ok, value = pcall(ZombRandFloat, 0, 1)
        if ok and value ~= nil then return value end
    end
    return math.random()
end

function ZS.randInt(low, high)
    if high <= low then return low end
    return low + math.floor(ZS.chance() * (high - low + 1))
end

-- tables ------------------------------------------------------------------------

function ZS.copy(value, seen)
    if type(value) ~= "table" then return value end
    seen = seen or {}
    if seen[value] then return seen[value] end
    local result = {}
    seen[value] = result
    for key, item in pairs(value) do result[ZS.copy(key, seen)] = ZS.copy(item, seen) end
    return result
end

function ZS.isEmpty(t)
    if type(t) ~= "table" then return true end
    for _ in pairs(t) do return false end
    return true
end

function ZS.count(t)
    local n = 0
    if type(t) == "table" then for _ in pairs(t) do n = n + 1 end end
    return n
end

function ZS.keys(t)
    local result = {}
    if type(t) == "table" then for key in pairs(t) do result[#result + 1] = key end end
    table.sort(result, function(a, b) return tostring(a) < tostring(b) end)
    return result
end

-- engine objects ----------------------------------------------------------------

-- object:method() for a getter that may be missing on this build; nil on any error.
function ZS.call(object, method, ...)
    if object == nil then return nil end
    local fn
    local okLookup = pcall(function() fn = object[method] end)
    if not okLookup or type(fn) ~= "function" then return nil end
    local ok, result = pcall(fn, object, ...)
    if ok then return result end
    return nil
end
ZS.ask = ZS.call

function ZS.username(player)
    if player == nil then return nil end
    if type(player) == "string" then return player end
    local name = ZS.call(player, "getUsername")
    if name ~= nil and tostring(name) ~= "" then return tostring(name) end
    return nil
end

-- The key A-Life uses for reputation/grudges (username in MP, "sp:<n>" in SP).
function ZS.playerKey(player)
    if player == nil then return nil end
    if type(player) == "string" then return player end
    local reputation = ProjectALife and ProjectALife.Reputation
    if reputation ~= nil and type(reputation.playerKey) == "function" then
        local ok, key = pcall(reputation.playerKey, player)
        if ok and key ~= nil then return tostring(key) end
    end
    return ZS.username(player)
end

-- One stable identity per human: the username, else the A-Life key ("sp:<n>").
function ZS.ownerKey(player)
    if player == nil then return nil end
    if type(player) == "string" then return player end
    return ZS.username(player) or ZS.playerKey(player)
end

function ZS.position(object)
    if object == nil then return nil end
    local x, y, z
    local ok = pcall(function() x, y, z = object:getX(), object:getY(), object:getZ() end)
    if not ok or x == nil or y == nil then return nil end
    return tonumber(x), tonumber(y), tonumber(z) or 0
end

function ZS.onlinePlayers()
    local result = {}
    pcall(function()
        local list
        if ZS.isMPServer() or ZS.isMPClient() then list = getOnlinePlayers() else list = IsoPlayer.getPlayers() end
        if list == nil then return end
        for i = 0, list:size() - 1 do
            local player = list:get(i)
            if player ~= nil then result[#result + 1] = player end
        end
    end)
    return result
end

function ZS.playerByKey(key)
    if key == nil then return nil end
    local players = ZS.onlinePlayers()
    for i = 1, #players do
        local player = players[i]
        if ZS.ownerKey(player) == key or ZS.username(player) == key or ZS.playerKey(player) == key then
            return player
        end
    end
    return nil
end

function ZS.isAdmin(player)
    if not ZS.isMPServer() and not ZS.isMPClient() then return true end
    local level = ZS.call(player, "getAccessLevel")
    level = string.lower(tostring(level or ""))
    return level == "admin" or level == "moderator"
end

-- The uid of an A-Life NPC shell (an IsoZombie with A-Life markers).
function ZS.uidOfShell(shell)
    if shell == nil then return nil end
    local uid
    pcall(function()
        local data = shell:getModData()
        if type(data) == "table" and data.ProjectALifeUID ~= nil then uid = tostring(data.ProjectALifeUID) end
    end)
    if uid == nil then
        pcall(function()
            local value = shell:getVariableString("ALifeUID")
            if value ~= nil and value ~= "" then uid = tostring(value) end
        end)
    end
    if uid == nil then
        pcall(function()
            local value = shell:GetVariable("ALifeUID")
            if value ~= nil and tostring(value) ~= "" and tostring(value) ~= "false" then uid = tostring(value) end
        end)
    end
    return uid
end

function ZS.shellFor(uid)
    if uid == nil then return nil end
    local watchdog = ProjectALife and ProjectALife.Watchdog
    local binding = watchdog ~= nil and type(watchdog.bindings) == "table" and watchdog.bindings[uid] or nil
    if binding ~= nil and binding.shell ~= nil then return binding.shell end
    local found
    pcall(function()
        local list = getCell():getZombieList()
        for i = 0, list:size() - 1 do
            local shell = list:get(i)
            if ZS.uidOfShell(shell) == uid then found = shell; return end
        end
    end)
    return found
end

function ZS.shellAlive(shell)
    if shell == nil then return false end
    local ok, dead = pcall(function() return shell:isDead() end)
    return ok and dead ~= true
end

-- language ------------------------------------------------------------------------

function ZS.clientLanguage()
    local lang = "EN"
    pcall(function()
        local value = Translator.getLanguage()
        if value ~= nil then lang = tostring(value) end
    end)
    lang = string.upper(lang)
    if lang ~= "RU" then lang = "EN" end
    return lang
end

-- UI text with a fallback when the key is missing.
function ZS.text(key, fallback, vars)
    local text
    if type(getText) == "function" then
        local ok, value = pcall(getText, key)
        if ok and value ~= nil and value ~= key then text = value end
    end
    text = text or fallback or key
    if type(vars) == "table" then
        text = string.gsub(text, "{(%w+)}", function(name)
            local value = vars[name]
            if value == nil then return "{" .. name .. "}" end
            return tostring(value)
        end)
    end
    return text
end

return ZS
