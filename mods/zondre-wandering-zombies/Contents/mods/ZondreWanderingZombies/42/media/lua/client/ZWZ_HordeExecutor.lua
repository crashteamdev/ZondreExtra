if not isClient() then return end

-- Zondre fork: executes the orders of the server-side horde brain on the client
-- that owns (simulates) the zombie, and reports back zombies that became busy
-- with vanilla AI, so the server drops them from their hordes.
-- Singleplayer needs none of this: the brain applies its orders directly.

require "ZWZ_Config"
require "ZWZ_HordeOrders"
require "RYUKU_WanderingZombies_Utility"

local Exec = {
    index = {},        -- onlineID -> zombie
    indexedAtMs = -1000000,
    busy = {},         -- onlineID -> true, waiting for the next report
    nextReportMs = 0,
    nextCheckMs = 0,
    stats = { applied = 0, missing = 0, notOwned = 0, busy = 0 },
}
ZWZExecutor = Exec

local CHECK_MS, REPORT_MS, REINDEX_MS = 250, 500, 250

local function nowMs() return getTimestampMs() end

local function reindex(now)
    if now - Exec.indexedAtMs < REINDEX_MS then return end
    Exec.indexedAtMs = now
    Exec.index = {}
    local ok, list = pcall(function() return getCell():getZombieList() end)
    if not ok or list == nil then return end
    for i = 0, list:size() - 1 do
        local zombie = list:get(i)
        local id = zombie and zwzOnlineId(zombie)
        if id ~= nil then Exec.index[id] = zombie end
    end
end

local function find(id, now)
    local zombie = Exec.index[id]
    if zombie == nil or zwzOnlineId(zombie) ~= id then
        reindex(now)
        zombie = Exec.index[id]
        if zombie ~= nil and zwzOnlineId(zombie) ~= id then zombie = nil end
    end
    return zombie
end

local function reportBusy(id)
    if id ~= nil and not Exec.busy[id] then
        Exec.busy[id] = true
        Exec.stats.busy = Exec.stats.busy + 1
    end
end

-- Project Zomboid's Kahlua has pairs(), but no global next().
local function hasBusyReports()
    for _ in pairs(Exec.busy) do return true end
    return false
end

local function apply(order, now)
    local id = tonumber(order.i)
    if id == nil then return end
    local zombie = find(id, now)
    if zombie == nil then
        Exec.stats.missing = Exec.stats.missing + 1
        return
    end

    -- another client simulates it; the server sends to the owner it knows
    if zombie:isRemoteZombie() then
        Exec.stats.notOwned = Exec.stats.notOwned + 1
        zwzUnmanage(zombie)
        return
    end

    if order.k == "r" then
        zwzApplyOrder(zombie, order)
        return
    end

    if not wzIsValidZombie(zombie) or zwzIsBusy(zombie) then
        zwzUnmanage(zombie)
        reportBusy(id)
        return
    end

    zwzApplyOrder(zombie, order)
    Exec.stats.applied = Exec.stats.applied + 1
end

local function onServerCommand(module, command, args)
    if module ~= ZWZ_MODULE or command ~= "orders" or type(args) ~= "table" or type(args.o) ~= "table" then return end
    local now = nowMs()
    for _, order in pairs(args.o) do
        if type(order) == "table" then apply(order, now) end
    end
end

Events.OnServerCommand.Add(onServerCommand)

-- managed zombies that picked a target / were alerted leave their horde
local function onTick()
    local now = nowMs()
    if now >= Exec.nextCheckMs then
        Exec.nextCheckMs = now + CHECK_MS
        local drop = {}
        for zombie, untilMs in pairs(ZWZOrders.managed) do
            if now >= untilMs or zombie:isRemoteZombie() then
                table.insert(drop, { zombie = zombie })
            elseif not wzIsValidZombie(zombie) or zwzIsBusy(zombie) then
                table.insert(drop, { zombie = zombie, busy = true })
            end
        end
        for _, d in ipairs(drop) do
            zwzUnmanage(d.zombie)
            if d.busy then reportBusy(zwzOnlineId(d.zombie)) end
        end
    end

    if now >= Exec.nextReportMs and hasBusyReports() then
        Exec.nextReportMs = now + REPORT_MS
        local ids = {}
        for id in pairs(Exec.busy) do table.insert(ids, id) end
        Exec.busy = {}
        sendClientCommand(ZWZ_MODULE, "busy", { ids = ids })
    end
end

Events.OnTick.Add(onTick)
