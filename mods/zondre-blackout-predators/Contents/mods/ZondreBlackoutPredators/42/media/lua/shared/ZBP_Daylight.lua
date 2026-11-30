BlackoutPredators = BlackoutPredators or {}
local BP = BlackoutPredators
local sunClocks = setmetatable({}, {__mode="k"})

function BP.GetSunWindow()
    if getClimateManager then
        local ok,dawn,dusk = pcall(function()
            local climate=getClimateManager()
            local season=climate and climate:getSeason()
            if season then return season:getDawn(),season:getDusk() end
        end)
        if ok and tonumber(dawn) and tonumber(dusk) and dawn>=0 and dusk<=24
            and dawn<dusk then return dawn,dusk end
    end
    -- Test/non-climate fallback only. Normal PZ uses its seasonal sun window.
    return tonumber(BP.GetConfig().DayStartHour) or 6, 18
end

function BP.IsSunUp()
    local clock=getGameTime and getGameTime()
    if not clock then return false end
    local dawn,dusk=BP.GetSunWindow()
    local hour=clock:getTimeOfDay()
    return hour>=dawn and hour<dusk
end

function BP.IsDawnRetreat()
    if not BP.IsNight() then return false end
    local clock = getGameTime and getGameTime()
    if not clock then return false end
    local hour = clock:getTimeOfDay()
    local config = BP.GetConfig()
    local solarDawn=BP.GetSunWindow()
    local retreatDeadline=math.min(tonumber(config.DayStartHour) or 6,solarDawn)
    local untilDawn = (retreatDeadline - hour + 24) % 24
    local lead = math.max(0, math.min(180, tonumber(config.DawnRetreatMinutes) or 60)) / 60
    return BP.IsSunUp() or (untilDawn > 0 and untilDawn <= lead)
end

function BP.IsHuntingTime()
    return BP.IsNight() and not BP.IsDawnRetreat() and not BP.IsSunUp()
end

function BP.IsShelteredSquare(square)
    if not square then return false end
    -- Use the engine's indoor classification, not screen brightness or a lamp.
    -- Roomless outdoor tiles do not count as a safe nest merely by proximity.
    return square:getRoom() ~= nil and square:isOutside() ~= true
end

function BP.HasSunShelter(zombie)
    return zombie and BP.IsShelteredSquare(zombie:getCurrentSquare()) or false
end

-- Bounded loaded-square search; only run on a shelter-route refresh. Never
-- create a shelter, teleport a creature or scan the whole map.
function BP.FindSunShelter(zombie)
    local cell = getCell and getCell()
    if not cell or not zombie then return nil end
    local x, y, z = math.floor(zombie:getX()), math.floor(zombie:getY()), zombie:getZ()
    local radius = math.max(8, math.min(80, tonumber(BP.GetConfig().SunShelterSearchRadius) or 48))
    for r=0,radius,4 do
        local samples = r == 0 and 1 or 24
        for index=0,samples-1 do
            local angle = index * math.pi * 2 / samples
            local tx, ty = math.floor(x + math.cos(angle)*r), math.floor(y + math.sin(angle)*r)
            local square = cell:getGridSquare(tx,ty,z)
            if BP.IsShelteredSquare(square) and square:isFree(false) == true then
                return {x=tx,y=ty,z=z}
            end
        end
    end
    return nil
end

-- Health/death belongs to the native simulation owner. Server mirror health
-- must not fight client health; remote clients never apply solar damage.
-- lookalike=true: the caller verified a strong Volatile appearance on a zombie
-- without an applied BP record (lost sync, expired probe, virtualized body).
function BP.TickSunDamage(zombie, lookalike)
    local eligible = BP.IsVolatile(zombie) or (lookalike == true and zombie
        and not BP.IsForeignActor(zombie) and not BP.IsCorpseDragProxy(zombie))
    if not eligible or not BP.CanControlZombie(zombie) then
        sunClocks[zombie] = nil
        return false
    end
    if isServer and isServer() and zombie.getOwnerPlayer then
        local ok, owner = pcall(function() return zombie:getOwnerPlayer() end)
        if not ok or owner ~= nil then sunClocks[zombie]=nil return false end
    end
    local now = BP.GetWorldHour()
    local data = zombie:getModData()
    local generation = data.BP_Generation
    local previous = sunClocks[zombie]
    sunClocks[zombie] = {at=now,generation=generation}
    if not BP.IsSunUp() or BP.HasSunShelter(zombie) or not previous
        or previous.generation ~= generation then return false end
    -- No accumulated damage after streaming, paused time, ownership handoff or
    -- an indoor interval. A long update gap is bounded to one game minute.
    local delta = math.max(0, math.min(1/60, now-previous.at))
    if delta <= 0 then return false end
    local health = tonumber(zombie:getHealth())
    if not health or health <= 0 then return false end
    local config = BP.GetConfig()
    local minutes = math.max(1, tonumber(config.SunLethalMinutes) or 10)
    local damage = delta * math.max(0.1, tonumber(config.VolatileHealth) or 12) * 60 / minutes
    if health <= damage then
        -- Genuine native death: corpse, replication and OnZombieDead. Do not
        -- mark as removing/recovery, nor ignite buildings with vanilla fire.
        data.BP_SpawnWasHit = true
        zombie:Kill(nil)
        return true
    end
    zombie:setHealth(health-damage)
    return true
end
