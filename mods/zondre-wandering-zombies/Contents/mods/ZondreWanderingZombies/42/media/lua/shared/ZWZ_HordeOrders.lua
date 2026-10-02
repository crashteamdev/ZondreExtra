-- Zondre fork: orders of the server-side horde brain.
--
-- In B42 multiplayer a zombie is simulated by the client that owns it, so a path
-- set on the server does not move it. The brain (server/ZWZ_HordeBrain.lua)
-- decides, and sends orders to the owning client (client/ZWZ_HordeExecutor.lua),
-- which applies them with the usual wzDoPath. In singleplayer, and for zombies
-- nobody owns, the brain applies the order itself through zwzApplyOrder.
--
-- order = { i = onlineID, k = kind, x = x, y = y, z = z }
--   k = "p"  path to x, y, z (horde member)
--       "h"  hold: managed by a horde, don't drive it (leader between moves, loner about to be recruited)
--       "m"  keep-alive of the managed mark
--       "r"  release: back to the normal loner logic
--
-- A managed mark expires after ManagedTtlMs without news from the brain.

require "ZWZ_Config"
require "RYUKU_WanderingZombies_Utility"

ZWZ_MODULE = "ZondreHordes"

ZWZOrders = ZWZOrders or {}
ZWZOrders.managed = ZWZOrders.managed or setmetatable({}, { __mode = "k" })

local function nowMs()
    return getTimestampMs()
end

-- onlineID shared by the server and the clients, nil when not assigned
function zwzOnlineId(zombie)
    local ok, id = pcall(zombie.getOnlineID, zombie)
    id = ok and tonumber(id) or nil
    if id == nil or id < 0 then return nil end
    return id
end

-- the zombie is busy with vanilla AI: it has a target or was alerted
function zwzIsBusy(zombie)
    return zombie:getTarget() ~= nil or zombie:getThumpTarget() ~= nil or zombie:getEatBodyTarget() ~= nil or
        zombie:getCurrentStateName() == "ZombieTurnAlerted"
end

-- players the brain steers hordes by: everyone online on a server, local players otherwise
function zwzAllPlayers()
    if isServer() and getOnlinePlayers ~= nil then return getOnlinePlayers() end
    return IsoPlayer:getPlayers()
end

function zwzIsManaged(zombie)
    local untilMs = ZWZOrders.managed[zombie]
    if untilMs == nil then return false end
    if nowMs() >= untilMs then
        ZWZOrders.managed[zombie] = nil
        return false
    end
    return true
end

function zwzUnmanage(zombie)
    ZWZOrders.managed[zombie] = nil
end

-- applies one order to a zombie this VM simulates
function zwzApplyOrder(zombie, order)
    if order.k == "r" then
        ZWZOrders.managed[zombie] = nil
        return
    end

    ZWZOrders.managed[zombie] = nowMs() + ZWZConfig.server.ManagedTtlMs
    if order.k == "p" then
        wzDoPath(zombie, order, order.z, true)
    end
end
