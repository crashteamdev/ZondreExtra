--[[
    PZM_Weeper_Client.lua
    Author: SiaCatty

    Client-side Weeper Dormant lifecycle and Weep presentation.
]]

require "PZTheMutants/PZM_ActionPresentation"
require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Weeper/PZM_Weeper_Shared"

PZTheMutants.WeeperClient = PZTheMutants.WeeperClient or {}

local WeeperClient = PZTheMutants.WeeperClient
local ActionPresentation = PZTheMutants.ActionPresentation
local ClientNetwork = PZTheMutants.ClientNetwork
local WeeperShared = PZTheMutants.WeeperShared
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "WeeperClient"
local IDENTITY_LISTENER_NAME = "WeeperClient"

---@class PZMWeeperClientRuntime
---@field needsInitialSitting boolean

---@type table<IsoZombie, PZMWeeperClientRuntime>
local trackedWeepers = {}

local stateAccumulatorTicks = 0
local panicClockTicks = 0
local nextPanicAllowedTicksByPlayerIndex = {}

WeeperClient.started = WeeperClient.started or false
WeeperClient.trackedWeepers = trackedWeepers

---@param zombie IsoZombie
---@return boolean
---@return string|nil
local function PZM_enterSitting(zombie)
    if zombie == nil then
        return false, "zombie-is-nil"
    end

    local square = zombie:getCurrentSquare()

    if square == nil then
        return false, "missing-square"
    end

    -- Match the client branch of vanilla
    -- ZombiePopulationManager.sitAgainstWall() as closely as Lua permits.
    -- In particular, do not directly force ZombieSittingState/OnFloor.
    if zombie:isSitAgainstWall() then
        return true, nil
    end

    local succeeded, errorMessage = pcall(function()
        zombie:setX(square:getX() + 0.5)
        zombie:setY(square:getY() + 0.5)
        zombie:setSitAgainstWall(true)

        local wallType = square:getWallType()

        if wallType == 0 then
            return
        end

        local directions = {}

        local hasSouth = wallType % 2 >= 1
        local hasNorth = math.floor(wallType / 2) % 2 >= 1
        local hasEast = math.floor(wallType / 4) % 2 >= 1
        local hasWest = math.floor(wallType / 8) % 2 >= 1

        -- Preserve vanilla ZombiePopulationManager.sitAgainstWall() ordering.
        if hasSouth and hasEast then directions[#directions + 1] = IsoDirections.SE end
        if hasSouth and hasWest then directions[#directions + 1] = IsoDirections.SW end
        if hasNorth and hasEast then directions[#directions + 1] = IsoDirections.NE end
        if hasNorth and hasWest then directions[#directions + 1] = IsoDirections.NW end
        if hasSouth then directions[#directions + 1] = IsoDirections.S end
        if hasNorth then directions[#directions + 1] = IsoDirections.N end
        if hasEast then directions[#directions + 1] = IsoDirections.E end
        if hasWest then directions[#directions + 1] = IsoDirections.W end

        if #directions == 0 then
            return
        end

        -- Vanilla uses square parity on clients so repeated sitting alignment is deterministic instead of choosing another random wall direction.
        local index = (square:getX() % 2) + (square:getY() % 2)
        local direction = directions[(index % #directions) + 1]
        zombie:setDir(direction)
        zombie:setForwardDirection(direction:ToVector())
    end)

    if not succeeded then
        return false, tostring(errorMessage)
    end

    return true, nil
end

---@param zombie IsoZombie
---@param mutantType string
---@param source string
local function PZM_onIdentity(zombie, mutantType, source)
    if mutantType ~= PZTheMutants.MutantTypes.WEEPER then
        trackedWeepers[zombie] = nil
        return
    end

    local clientRuntime = {
        needsInitialSitting = true,
    }

    trackedWeepers[zombie] = clientRuntime

    -- Client-side PZ zombie simulation owns the visible sitting/get-up state.
    -- Apply the same realization baseline locally instead of waiting for a server-state round trip. 
    -- If the square is not ready yet, the regular client update retries this first-realization application.
    local entered, reason = PZM_enterSitting(zombie)

    if entered then
        clientRuntime.needsInitialSitting = false
    else
        Logger.trace(
            LOG_SOURCE,
            "Deferred client Weeper sitting application: onlineId=%s source=%s reason=%s",
            tostring(zombie:getOnlineID()),
            tostring(source),
            tostring(reason)
        )
    end
end

---@param zombie IsoZombie
local function PZM_onZombieCreate(zombie)
    -- IsoZombie object references are pooled.  Drop any Weeper identity owned by the previous lifecycle before ClientLifecycle reconciles the new one.
    trackedWeepers[zombie] = nil
end

---@param zombie IsoZombie
local function PZM_onZombieDead(zombie)
    trackedWeepers[zombie] = nil
end

local function PZM_updateDormantStates()
    local stale = nil

    for zombie, clientRuntime in pairs(trackedWeepers) do
        if zombie == nil
            or zombie:isDead()
            or zombie:getCurrentSquare() == nil then
            stale = stale or {}
            stale[#stale + 1] = zombie
        elseif clientRuntime.needsInitialSitting then
            local entered = PZM_enterSitting(zombie)

            if entered then
                clientRuntime.needsInitialSitting = false
            end
        elseif WeeperShared.isIdle(zombie)
            and not WeeperShared.hasLivingPlayerTarget(zombie) then
            PZM_enterSitting(zombie)
        end
    end

    if stale ~= nil then
        for index = 1, #stale do
            trackedWeepers[stale[index]] = nil
        end
    end
end

local function PZM_updateAttackPush()
    for zombie in pairs(trackedWeepers) do
        if zombie ~= nil
            and not zombie:isDead()
            and zombie:isAttacking() then

            local player = zombie:getTarget()

            if player ~= nil
                and instanceof(player, "IsoPlayer")
                and player:isLocalPlayer()
                and not player:isDead() then
                player:attackFromWindowsLunge(zombie)
            end
        end
    end
end

---@param player IsoPlayer
---@param zombie IsoZombie
---@return number|nil
local function PZM_getPanicAmount(player, zombie)
    if player == nil
        or player:isDead()
        or zombie == nil
        or zombie:isDead() then
        return nil
    end

    local playerSquare = player:getCurrentSquare()
    local zombieSquare = zombie:getCurrentSquare()

    if playerSquare == nil or zombieSquare == nil then
        return nil
    end

    local dx = zombie:getX() - player:getX()
    local dy = zombie:getY() - player:getY()
    local dz = (zombie:getZ() - player:getZ()) * 3

    local distanceSquared = dx * dx + dy * dy + dz * dz
    local cryDistance = WeeperShared.Config.CRY_DISTANCE
    local cryDistanceSquared = cryDistance * cryDistance

    -- Cheap rejection first.
    if distanceSquared >= cryDistanceSquared then
        return nil
    end

    -- Actual 3D distance, matching PZ sound's Z weighting.
    local distance = math.sqrt(distanceSquared)
    local distanceFactor = 1 - (distance / cryDistance)

    ---------- Vanilla FileSound-style direct occlusion

    local directOcclude = 0

    if getNumActivePlayers() <= 1 then
        local playerRoom = playerSquare:getRoom()
        local zombieRoom = zombieSquare:getRoom()

        if zombieRoom ~= nil then
            if playerRoom == nil then
                -- Sound source indoors, listener outdoors.
                directOcclude = 0.33

            elseif playerRoom ~= zombieRoom then
                -- Different rooms.
                directOcclude = 0.24
            end

            if playerRoom ~= nil
                and zombieRoom:getBuilding() ~= playerRoom:getBuilding() then
                -- Different buildings.
                directOcclude = 1.0
            end

            if playerRoom ~= nil
                and zombieSquare:getZ() ~= playerSquare:getZ() then
                -- Different floors.
                directOcclude = 0.6
            end

        elseif playerRoom ~= nil then
            -- Sound source outdoors, listener indoors.
            directOcclude = 0.79
        end

        -- Vanilla adds additional obstruction when the source square
        -- is not currently visible to this local player.
        if zombieSquare ~= playerSquare
            and not zombieSquare:isCouldSee(player:getPlayerNum()) then
            directOcclude = directOcclude + 0.4
        end

        if zombieSquare:getZ() ~= playerSquare:getZ() then
            directOcclude = directOcclude * 1.3
        end

        if directOcclude > 0.9 then
            directOcclude = 0.9
        end
    end

    local acousticFactor = 1 - directOcclude

    return WeeperShared.Config.PANIC_AMOUNT
        * distanceFactor
        * acousticFactor
end

local CRY_SOUNDS_OUTDOOR = {
    "PZTheMutants_Weeper_Cry_Outdoor_A",
    "PZTheMutants_Weeper_Cry_Outdoor_B",
    "PZTheMutants_Weeper_Cry_Outdoor_C",
}

local CRY_SOUNDS_INDOOR = {
    "PZTheMutants_Weeper_Cry_Indoor_A",
    "PZTheMutants_Weeper_Cry_Indoor_B",
    "PZTheMutants_Weeper_Cry_Indoor_C",
}

---@param sounds string[]
---@return string|nil
local function PZM_selectRandomSound(sounds)
    if #sounds == 0 then
        return nil
    end

    return sounds[ZombRand(#sounds) + 1]
end

---@param presentation PZMClientActionPresentation
---@return string|nil
local function PZM_selectWeepSound(presentation)
    local zombie = presentation.zombie

    if zombie == nil or zombie:getCurrentSquare() == nil then
        return nil
    end

    if zombie:isInARoom() then
        return PZM_selectRandomSound(CRY_SOUNDS_INDOOR)
    end

    return PZM_selectRandomSound(CRY_SOUNDS_OUTDOOR)
end


---@param presentation PZMClientActionPresentation
local function PZM_onWeepStart(presentation)
    if presentation.state.actionId ~= WeeperShared.ActionId.WEEP then
        return
    end

    local zombie = presentation.zombie

    if zombie == nil then
        return
    end

    for playerIndex = 0, getNumActivePlayers() - 1 do
        local player = getSpecificPlayer(playerIndex)

        local panicAmount = PZM_getPanicAmount(player, zombie)

        if panicAmount ~= nil then
            local nextAllowed =
                nextPanicAllowedTicksByPlayerIndex[playerIndex] or 0

            if panicClockTicks >= nextAllowed then
                player:getBodyDamage():IncreasePanic(panicAmount)

                nextPanicAllowedTicksByPlayerIndex[playerIndex] =
                    panicClockTicks
                    + WeeperShared.Config.PANIC_PULSE_COOLDOWN_TICKS
            end
        end
    end
end

local PRESENTATION = {
    actions = {
        [WeeperShared.ActionId.WEEP] = {
            phases = {
                [WeeperShared.PhaseId.CRY] = {
                    soundSelector = PZM_selectWeepSound,
                },
            },
        },
    },
}

local Controller = {
    onStart = PZM_onWeepStart,
    presentation = PRESENTATION,
}

WeeperClient.Controller = Controller

local function PZM_onTick()
    local gameTime = getGameTime()

    if gameTime == nil then
        return
    end

    local deltaTicks = gameTime:getTimeDelta() * 60

    if deltaTicks <= 0 then
        return
    end

    PZM_updateAttackPush()

    stateAccumulatorTicks = stateAccumulatorTicks + deltaTicks
    panicClockTicks = panicClockTicks + deltaTicks

    if stateAccumulatorTicks
        >= WeeperShared.Config.IDLE_UPDATE_INTERVAL_TICKS then
        stateAccumulatorTicks =
            stateAccumulatorTicks
            % WeeperShared.Config.IDLE_UPDATE_INTERVAL_TICKS

        PZM_updateDormantStates()
    end

end

---@return boolean
function WeeperClient.start()
    if isServer() then
        return false
    end

    if WeeperClient.started then
        return true
    end

    local mutantType = PZTheMutants.MutantTypes.WEEPER
    local registered, registerReason =
        ActionPresentation.registerController(mutantType, Controller)

    if not registered then
        Logger.error(
            LOG_SOURCE,
            "Cannot register Weeper presentation: reason=%s",
            tostring(registerReason)
        )
        return false
    end

    if not ClientNetwork.addIdentityListener(
        IDENTITY_LISTENER_NAME,
        PZM_onIdentity
    ) then
        ActionPresentation.unregisterController(mutantType)
        return false
    end

    Events.OnZombieCreate.Add(PZM_onZombieCreate)
    Events.OnZombieDead.Add(PZM_onZombieDead)
    Events.OnTick.Add(PZM_onTick)

    WeeperClient.started = true

    Logger.debug(
        LOG_SOURCE,
        "Started Weeper client lifecycle: cryDistance=%s panicAmount=%s panicGateTicks=%s outdoorCryVariants=%s indoorCryVariants=%s",
        tostring(WeeperShared.Config.CRY_DISTANCE),
        tostring(WeeperShared.Config.PANIC_AMOUNT),
        tostring(WeeperShared.Config.PANIC_PULSE_COOLDOWN_TICKS),
        tostring(#CRY_SOUNDS_OUTDOOR),
        tostring(#CRY_SOUNDS_INDOOR)
    )

    return true
end
