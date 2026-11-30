-- Zondre: multiplayer protocol of the fork (replaces the original's
-- client-polled Query/Snapshot protocol).
--
-- The server decides every cut (OnWeaponHitCharacter runs there for every
-- player hit) and is the only one that keeps state. It pushes:
--   "State"  right after a cut, to players within RANGE of the zombie
--            (with the cut part, for the blood burst);
--   "Roster" every ROSTER_MS to each player: all dismembered zombies within
--            RANGE of that player (zombies that came into view, players who
--            joined, zombies the client re-created all catch up from it).
-- Clients never send anything, so no client can change a zombie's state.
--
-- Entry: { i = onlineID, c = state code, x, y, z, o = outfit key }.
-- A client applies an entry only to the zombie with that online id whose
-- outfit key matches and which is within MATCH_TILES of x,y (ids are reused).
require "ZD_Shared"

ZD_Network = ZD_Network or {}
local N = ZD_Network
local ZD = ZombieDismemberment

N.PROTOCOL = 2
N.RANGE = 80
N.ROSTER_MS = 2000
N.MAX_ENTRIES = 64
N.MATCH_TILES = 12
-- a client drops a dismemberment no roster has listed this many times in a
-- row while the zombie was close to the player (an online id reused)
N.MISSES_TO_CLEAR = 3

-- impact flag (which part was just cut): blood burst on clients
N.IMPACT = { Head = 1, ArmL = 2, ArmR = 3, LegL = 4, LegR = 5 }

function N.enabled()
    return isServer() or isClient()
end

function N.number(value, minimum, maximum)
    return type(value) == "number" and value == value and value >= minimum and value <= maximum
end

function N.onlineID(zombie)
    local id = zombie:getOnlineID()
    if id ~= nil and id ~= -1 then return id end
end

function N.entry(zombie, state)
    local id = N.onlineID(zombie)
    if not id then return nil end
    return {
        i = id, c = ZD.encode(state), o = ZD.outfitKey(zombie),
        x = zombie:getX(), y = zombie:getY(), z = zombie:getZ(),
    }
end

function N.validEntry(e)
    return type(e) == "table"
        and N.number(e.i, -32768, 32767) and e.i == math.floor(e.i) and e.i ~= -1
        and ZD.decode(e.c) ~= nil
        and N.number(e.x, -1000000, 1000000) and N.number(e.y, -1000000, 1000000)
        and N.number(e.z, -64, 64)
        and (e.o == nil or N.number(e.o, -2147483648, 2147483647))
end

-- Which part changed between two states (for the blood burst).
function N.impact(old, new)
    if not ZD.validHead(old.Head) and ZD.validHead(new.Head) then return N.IMPACT.Head end
    if old.L ~= new.L and ZD.validCut(new.L) then return N.IMPACT.ArmL end
    if old.R ~= new.R and ZD.validCut(new.R) then return N.IMPACT.ArmR end
    if not ZD.validLeg(old.LegL) and ZD.validLeg(new.LegL) then return N.IMPACT.LegL end
    if not ZD.validLeg(old.LegR) and ZD.validLeg(new.LegR) then return N.IMPACT.LegR end
end

return N
