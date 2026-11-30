-- Command channel "ZondreSettlement". In singleplayer the server and client
-- handlers live in one VM and are called directly.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Net = ZS.Net or { serverHandlers = {}, clientHandlers = {}, sent = 0, received = 0 }
ZS.Net = Net

function Net.onServer(command, fn) Net.serverHandlers[command] = fn end
function Net.onClient(command, fn) Net.clientHandlers[command] = fn end

local function localPlayer()
    local player
    pcall(function() player = getPlayer() end)
    if player == nil then pcall(function() player = getSpecificPlayer(0) end) end
    return player
end

function Net.dispatchServer(player, command, args)
    local handler = Net.serverHandlers[command]
    if handler == nil then return false end
    Net.received = Net.received + 1
    local ok, err = pcall(handler, player, type(args) == "table" and args or {})
    if not ok then ZS.log("command", command, "failed:", err) end
    return ok
end

function Net.dispatchClient(command, args)
    local handler = Net.clientHandlers[command]
    if handler == nil then return false end
    local ok, err = pcall(handler, type(args) == "table" and args or {})
    if not ok then ZS.log("client command", command, "failed:", err) end
    return ok
end

-- client -> server
function Net.toServer(command, args)
    args = args or {}
    if ZS.isMPClient() then
        if type(sendClientCommand) == "function" then
            local player = localPlayer()
            if player ~= nil then
                pcall(sendClientCommand, player, ZS.MODULE, command, args)
            else
                pcall(sendClientCommand, ZS.MODULE, command, args)
            end
        end
        return true
    end
    return Net.dispatchServer(localPlayer(), command, args)
end

-- server -> one client
function Net.toClient(player, command, args)
    args = args or {}
    Net.sent = Net.sent + 1
    if ZS.isMPServer() then
        if player ~= nil and type(sendServerCommand) == "function" then
            pcall(sendServerCommand, player, ZS.MODULE, command, args)
        end
        return
    end
    Net.dispatchClient(command, args)
end

-- server -> every client
function Net.broadcast(command, args)
    args = args or {}
    Net.sent = Net.sent + 1
    if ZS.isMPServer() then
        if type(sendServerCommand) == "function" then pcall(sendServerCommand, ZS.MODULE, command, args) end
        return
    end
    Net.dispatchClient(command, args)
end

if type(Events) == "table" then
    if ZS.isMPServer() and Events.OnClientCommand ~= nil then
        Events.OnClientCommand.Add(function(module, command, player, args)
            if module ~= ZS.MODULE then return end
            Net.dispatchServer(player, command, args)
        end)
    end
    if ZS.isMPClient() and Events.OnServerCommand ~= nil then
        Events.OnServerCommand.Add(function(module, command, args)
            if module ~= ZS.MODULE then return end
            Net.received = Net.received + 1
            Net.dispatchClient(command, args)
        end)
    end
end

return Net
