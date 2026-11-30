require "ZBP_ForeignActors"
local BP = BlackoutPredators

-- A-Life supplies NPC targeting and its normal bite damage. Blackout retains
-- ownership of its sleep/day/UV states; unknown states fail closed.
function BP.CanALifeHunt(zombie)
    if not BP.IsVolatile(zombie) or not BP.CanControlZombie(zombie)
        or not BP.IsNight() or (BP.IsDawnRetreat and BP.IsDawnRetreat()) then return false end
    local data = zombie:getModData()
    if data.BP_Removing or data.BP_SpawnInitializing
        or (data.BP_State ~= "night" and data.BP_State ~= "ambient-night") then
        return false
    end
    local ok, blocked = pcall(function()
        return zombie:isUseless() == true
            or zombie:getVariableBoolean("BP_Sleeping") == true
            or zombie:getVariableBoolean("ReactUV") == true
    end)
    if not ok or blocked then return false end
    if BP.ZondreClientCombatBlocked and BP.ZondreClientCombatBlocked(zombie) then
        return false
    end
    return true
end

function BP.HasActiveALifeHunt(zombie)
    if not BP.CanALifeHunt(zombie) then return false end
    local horde = ProjectALife and ProjectALife.HordeRelations
    if horde and horde.bites and horde.bites[zombie] then return true end
    local data = zombie:getModData()
    local hold = data.ALifeHold
    if type(hold) ~= "table" or data.ALifeChasePathX == nil
        or not getTimestampMs then return false end
    local age = getTimestampMs() - (tonumber(hold.renewedAtMs) or 0)
    return age >= 0 and age <= 1000
end
