local H = {}
local base = "mods/zondre-blackout-predators/"
local lua = base .. "Contents/mods/ZondreBlackoutPredators/42/media/lua/"
function H.loadFile(path, exports)
    if loadTestFile then return loadTestFile(path, exports or "") end
    local file = assert(io.open(path, "r"))
    local source = file:read("*a")
    file:close()
    return assert(loadstring(source .. "\n" .. (exports or ""), "@" .. path))()
end
function H.reset(client)
    BlackoutPredators, ProjectALife, PZTheMutants, wzIsValidZombie, wzDoPath = nil, nil, nil, nil, nil
    H.loadFile(base .. "tests/fixtures.lua")
    isClient = function() return client == true end
    isServer = function() return client ~= true end
    ProbeWorld.zombies = {}
    getCell = function() return {getZombieList=function() return List(ProbeWorld.zombies) end} end
    H.loadFile(lua .. "shared/ZBP_ForeignActors.lua")
    H.loadFile(lua .. "shared/ZBP_CombatPolicy.lua")
    H.loadFile(lua .. "shared/BlackoutPredators_Config.lua")
    H.loadFile(lua .. "shared/BlackoutPredators_Shared.lua")
    H.loadFile(lua .. "shared/ZBP_Daylight.lua")
    H.loadFile(lua .. "shared/ZBP_WanderingBridge.lua")
    if not client then
        H.loadFile(lua .. "server/BlackoutPredators_Server.lua", [[
BPProbe={consider=considerAmbientZombie,convert=convertAmbientVolatile,
 repair=repairVolatileOutfitImpostor,hold=holdVirtualizedRecoveryCandidate,
 update=enforceVolatileUpdate,hit=onVolatileHit,dead=onZombieDead,
 retire=removeAmbientVolatile,work=processOutfitImpostorRepairs,
 pending=pendingOutfitImpostorRepairs,slots=pendingNestSlotRecoveries,
 inactive=pendingInactiveNestRetirements,malformed=pendingMalformedVolatileRetirements,
 holds=boundedNonVolatileHolds,corpseWork=processInitCorpseCleanup,
 corpses=pendingInitCorpses,dayEscape=driveAmbientDayEscape,
 nestReturn=returnVolatileToNest,process=processVolatile,
 shelter=hasDaylightShelter}
]])
    end
    H.loadFile(lua .. "client/BlackoutPredators_Client.lua", [[
BPClientProbe={mark=markKnownZombie,apply=applyEntryToZombie,
 copy=copyAuthoritativeEntryToZombie,clear=clearAuthoritativelyOrdinaryZombie,
 hit=onVolatileHit,weapon=onVolatileWeaponHit,dead=onVolatileDead,
 predictions=uvPredictions,guards=localUVGuards,hold=holdAppearanceCandidate,
 release=releaseAppearanceCandidate}
]])
    H.loadFile(lua .. "client/ZBP_ALifeBridge.lua")
    return BlackoutPredators
end
function H.horde()
    local h={bites={},biteCount=0,sprinting={},sprintCount=0,playerClaims={},calls={}}
    for _, key in ipairs({"steersHere","think","wake","applyHold","yieldToPlayer",
        "pursueStep","startBite","landBite","clearChase","settleStep","markSprint"}) do
        local name = key
        h[name]=function(z)
            h.calls[name]=(h.calls[name] or 0)+1
            if name=="wake" then z:setUseless(false) end
            if name=="applyHold" then z:setTarget(nil) end
            return true
        end
    end
    ProjectALife={HordeRelations=h}
    BlackoutPredators.ZondreBridge.install()
    return h
end
return H
