require "ZWZ_ForeignActors"

function wzPrint(data, msg)
    print("(" .. tostring(data.id) .. ") " .. msg)
end

-- Zondre: dedicated-server network mirrors update current/movingSq, not the
-- legacy square used by isExistInTheWorld(). Only the cell-list scanner may
-- supply listed=true, avoiding a second linear search for every scanned zombie.
function wzIsZombiePresent(zombie, listed)
    if not isServer() then return zombie:isExistInTheWorld() end
    local square = zombie:getCurrentSquare()
    if square == nil then return false end
    if listed == true then return true end
    local moving = square:getMovingObjects()
    if moving ~= nil and moving:contains(zombie) then return true end
    local cell = getCell()
    local zombies = cell ~= nil and cell:getZombieList() or nil
    return zombies ~= nil and zombies:contains(zombie)
end

function wzIsValidZombie(zombie, listed)
    if zombie == nil then return false, "missing" end
    if isClient() and zombie:isRemoteZombie() then return false, "remote" end
    if zombie:isDead() then return false, "dead" end
    if not wzIsZombiePresent(zombie, listed) then return false, "unloaded" end
    if wzIsForeignActor(zombie) then return false, "foreign" end
    return true
end

local destructive, indoorDestructive
function wzSetDestructive(d, id)
    destructive = d
    indoorDestructive = id
end

local hordeDestructive, hordeIndoorDestructive
function wzSetHordeDestructive(d, id)
    hordeDestructive = d
    hordeIndoorDestructive = id
end

local function isDestructive(zombie, inHorde)
    return (inHorde and hordeDestructive and (not hordeIndoorDestructive or not zombie:isOutside())) or
        (not inHorde and destructive and (not indoorDestructive or not zombie:isOutside()))
end

function wzDoPath(zombie, pos, zPos, inHorde)
    -- Zondre: last line of defence, an NPC shell must never receive a WZ path
    if wzIsForeignActor(zombie) then return end

    if isDestructive(zombie, inHorde) then
        zombie:pathToSound(math.floor(pos.x), math.floor(pos.y), zPos)
    else
        zombie:pathToLocation(math.floor(pos.x), math.floor(pos.y), zPos)
    end
end

local fIdx, hordeTarget
function wzDoHordePath(zData, zombiePos, zPos)
    hordeTarget = zData.targetPos or zombiePos
    fIdx = 0
    while fIdx < zData.followers:size() do
        wzDoPath(zData.followers:next().ref.zed, hordeTarget:addRandNoZero(SandboxVars.ZombieConfig.RallyGroupRadius), zPos, true)
        fIdx = fIdx + 1
    end
end

function wzGetZombieSpeed(zombie)
    return (zombie:isCrawling() and 5) or zombie:getSpeedType()
end

function wzIsMatchingSpeed(zombieA, zombieB)
    return not SandboxVars.WanderingZombies.GroupBySpeed or wzGetZombieSpeed(zombieA) == wzGetZombieSpeed(zombieB)
end

-- Zondre: moved here from client/RYUKU_WanderingZombies_Hordes.lua, the server-side horde brain uses it too
function wzIsSpeedAllowed(zombie)
    return wzIsSpeedTypeAllowed(wzGetZombieSpeed(zombie))
end

-- Zondre: the same for a speed already read with wzGetZombieSpeed
function wzIsSpeedTypeAllowed(speed)
    return (speed == 1 and SandboxVars.WanderingZombies.AllowSprinters) or
        (speed == 2 and SandboxVars.WanderingZombies.AllowFastShamblers) or
        (speed == 3 and SandboxVars.WanderingZombies.AllowShamblers) or
        (speed == 5 and SandboxVars.WanderingZombies.AllowCrawlers)
end
