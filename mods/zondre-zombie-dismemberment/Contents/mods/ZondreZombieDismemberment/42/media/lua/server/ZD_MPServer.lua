-- Zondre: server side of the fork's protocol (see shared/ZD_Network.lua).
-- Replaces the original's Query handler, which gave every zombie any client
-- asked about a persistent id, kept a record per id in global modData forever,
-- and then processed all those zombies every tick.
require "ZD_Network"
require "ZD_Runtime"
if not isServer() then return end

local N = ZD_Network
local ZD = ZombieDismemberment
local Auth = ZD.Auth

local LOG_MS = 600000
local HEARTBEAT_MS = 10000
local QUIET_AFTER_MS = 60000

N.stats = { states = 0, rosters = 0, entries = 0, sendErrors = 0 }
local lastRoster = 0
local lastLog = 0
local lastNonEmpty = {} -- username -> ms of the last roster with entries
local lastEmpty = {}    -- username -> ms of the last empty roster
local seq = 0

local function players()
    local out = {}
    local list = getOnlinePlayers()
    if list then
        for i = 0, list:size() - 1 do out[#out + 1] = list:get(i) end
    end
    return out
end

local function near(player, x, y, range)
    local dx, dy = player:getX() - x, player:getY() - y
    return dx * dx + dy * dy <= range * range
end

local function send(player, command, args)
    local ok = pcall(sendServerCommand, player, ZD.MODKEY, command, args)
    if not ok then N.stats.sendErrors = N.stats.sendErrors + 1 end
end

-- A cut, or a remembered zombie loaded again: tell the players around it.
function N.publish(zombie, state, impact)
    local entry = N.entry(zombie, state)
    if not entry then return end
    entry.v = N.PROTOCOL
    entry.f = impact
    for _, player in ipairs(players()) do
        if near(player, entry.x, entry.y, N.RANGE) then
            send(player, "State", entry)
            N.stats.states = N.stats.states + 1
        end
    end
end

local function playerKey(player)
    local ok, name = pcall(function() return player:getUsername() end)
    return ok and name or tostring(player)
end

-- After every authority scan: each player gets the dismembered zombies around.
local function roster(now)
    if now - lastRoster < N.ROSTER_MS then return end
    lastRoster = now
    local list = {}
    for zombie in pairs(Auth.live) do
        if not zombie:isDead() then
            local entry = N.entry(zombie, ZD.readState(zombie))
            if entry and ZD.hasState(ZD.decode(entry.c)) then list[#list + 1] = entry end
        end
    end
    seq = seq + 1
    for _, player in ipairs(players()) do
        local entries = {}
        for _, entry in ipairs(list) do
            if #entries >= N.MAX_ENTRIES then break end
            if near(player, entry.x, entry.y, N.RANGE) then entries[#entries + 1] = entry end
        end
        local key = playerKey(player)
        local sendIt = #entries > 0
        if not sendIt and lastNonEmpty[key] and now - lastNonEmpty[key] < QUIET_AFTER_MS
            and now - (lastEmpty[key] or 0) >= HEARTBEAT_MS then
            -- a few empty rosters after the last dismembered zombie went away,
            -- so the client can drop look-alikes (online ids are reused)
            sendIt = true
            lastEmpty[key] = now
        end
        if sendIt then
            if #entries > 0 then lastNonEmpty[key] = now end
            send(player, "Roster", { v = N.PROTOCOL, s = seq, e = entries })
            N.stats.rosters = N.stats.rosters + 1
            N.stats.entries = N.stats.entries + #entries
        end
    end
    if now - lastLog >= LOG_MS then
        lastLog = now
        print(string.format("[ZondreDismemberment] live=%d records=%d cuts=%d restored=%d deaths=%d states=%d rosters=%d entries=%d sendErrors=%d",
            Auth.liveCount(), Auth.recordCount(), Auth.stats.cuts, Auth.stats.restored, Auth.stats.deaths,
            N.stats.states, N.stats.rosters, N.stats.entries, N.stats.sendErrors))
    end
end

Auth.notify = N.publish
Auth.afterScan = roster

Events.OnServerStarted.Add(function()
    print("[ZondreDismemberment] " .. ZD.VERSION .. " server ready (server decides cuts, pushes state to players)")
end)
