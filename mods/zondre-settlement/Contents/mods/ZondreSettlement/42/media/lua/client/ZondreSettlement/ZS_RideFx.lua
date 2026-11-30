-- What players nearby see and hear when a settler gets into or out of a car
-- (server: ZS_Ride). The game plays door animations and sounds only on the
-- client of the player who opens the door (ISOpenVehicleDoor: "TODO: sync part
-- animation + sound"), so the server sends them here; the door state itself
-- comes with the game's own transmitPartDoor.
--   rideFx { v = vehicle id, a = "open" | "close" | "enter" | "exit", p = door part id, s = seat }

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Net"

local ZS = ZondreSettlement
local RideFx = ZS.RideFx or { played = 0 }
ZS.RideFx = RideFx

local function listener()
    local player
    pcall(function() player = getPlayer() end)
    return player
end

function RideFx.play(args)
    local vid = tonumber(args.v)
    if vid == nil or type(getVehicleById) ~= "function" then return false end
    local vehicle = getVehicleById(vid)
    if vehicle == nil then return false end
    local action = args.a
    if action == "open" or action == "close" then
        local part = ZS.call(vehicle, "getPartById", tostring(args.p))
        if part == nil then return false end
        local id = action == "open" and "Open" or "Close"
        pcall(function() vehicle:playPartAnim(part, id) end)
        local player = listener()
        if player ~= nil then pcall(function() vehicle:playPartSound(part, player, id) end) end
    elseif action == "enter" or action == "exit" then
        local seat = tonumber(args.s)
        if seat == nil then return false end
        pcall(function() vehicle:playPassengerSound(seat, action) end)
    else
        return false
    end
    RideFx.played = RideFx.played + 1
    return true
end

ZS.Net.onClient("rideFx", RideFx.play)

return RideFx
