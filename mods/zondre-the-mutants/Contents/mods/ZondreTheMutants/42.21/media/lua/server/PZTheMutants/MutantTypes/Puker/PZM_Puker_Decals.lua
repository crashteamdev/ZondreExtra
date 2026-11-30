--[[
    PZM_Puker_Decals.lua
    Author: SiaCatty

    Server-authoritative lifecycle for persistent Puker floor decals.
]]

require "PZTheMutants/PZM_Core"
require "PZTheMutants/PZM_Logger"

PZTheMutants.PukerDecals = PZTheMutants.PukerDecals or {}

local PukerDecals = PZTheMutants.PukerDecals
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "PukerDecals"

local SPRITE_PREFIX = "overlay_grime_PZTheMutants_Puke_"
local EXPIRES_MODDATA_KEY = "PZTheMutants_PukeExpiresAtHours"

PukerDecals.Config = PukerDecals.Config or {
    LIFETIME_HOURS = 6,
}

PukerDecals.FullSprites = PukerDecals.FullSprites or {
    "overlay_grime_PZTheMutants_Puke_Full_01_0",
    "overlay_grime_PZTheMutants_Puke_Full_02_0",
    "overlay_grime_PZTheMutants_Puke_Full_03_0",
    "overlay_grime_PZTheMutants_Puke_Full_04_0",
    "overlay_grime_PZTheMutants_Puke_Full_05_0",
    "overlay_grime_PZTheMutants_Puke_Full_06_0",
}

PukerDecals.EdgeSprites = PukerDecals.EdgeSprites or {
    "overlay_grime_PZTheMutants_Puke_Edge_01_0",
    "overlay_grime_PZTheMutants_Puke_Edge_02_0",
    "overlay_grime_PZTheMutants_Puke_Edge_03_0",
    "overlay_grime_PZTheMutants_Puke_Edge_04_0",
    "overlay_grime_PZTheMutants_Puke_Edge_05_0",
    "overlay_grime_PZTheMutants_Puke_Edge_06_0",
}

PukerDecals.started = PukerDecals.started or false

-- Runtime-only set. Persistent recovery comes from floor ModData +
-- LoadGridsquare, not from this table.
PukerDecals.activeFloors = PukerDecals.activeFloors or {}

---@param value unknown
---@return boolean
local function PZM_isFiniteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

---@param name unknown
---@return boolean
local function PZM_isPukeSpriteName(name)
    return type(name) == "string"
        and string.sub(name, 1, #SPRITE_PREFIX)
            == SPRITE_PREFIX
end

---@param floor IsoObject
---@return boolean
local function PZM_hasPukeSprite(floor)
    local attached = floor:getAttachedAnimSprite()

    if attached == nil then
        return false
    end

    for index = 0, attached:size() - 1 do
        local instance = attached:get(index)
        local sprite =
            instance and instance:getParentSprite() or nil

        local name =
            sprite and sprite:getName() or nil

        if PZM_isPukeSpriteName(name) then
            return true
        end
    end

    return false
end

---@param floor IsoObject
---@return integer removedCount
local function PZM_removePukeSprites(floor)
    local attached = floor:getAttachedAnimSprite()

    if attached == nil then
        return 0
    end

    local removedCount = 0

    -- Remove backwards because RemoveAttachedAnim mutates the Java list.
    for index = attached:size() - 1, 0, -1 do
        local instance = attached:get(index)
        local sprite =
            instance and instance:getParentSprite() or nil

        local name =
            sprite and sprite:getName() or nil

        if PZM_isPukeSpriteName(name) then
            floor:RemoveAttachedAnim(index)
            removedCount = removedCount + 1
        end
    end

    return removedCount
end

---@param floor IsoObject
local function PZM_clearExpiry(floor)
    if not floor:hasModData() then
        return
    end

    floor:getModData()[EXPIRES_MODDATA_KEY] = nil
end

---@param floor IsoObject
---@return number|nil
local function PZM_getExpiry(floor)
    if not floor:hasModData() then
        return nil
    end

    local value = floor:getModData()[EXPIRES_MODDATA_KEY]

    if not PZM_isFiniteNumber(value) then
        return nil
    end

    return value
end

---@param floor IsoObject
---@param expiresAtHours number
local function PZM_setExpiry(floor, expiresAtHours)
    floor:getModData()[EXPIRES_MODDATA_KEY] =
        expiresAtHours
end

---@param floor IsoObject
local function PZM_transmitFloorSprite(floor)
    if isServer() then
        floor:transmitUpdatedSpriteToClients()
    end
end

---@param floor IsoObject
---@param transmit boolean
---@return integer removedCount
local function PZM_removeFromFloor(floor, transmit)
    local removedCount =
        PZM_removePukeSprites(floor)

    PZM_clearExpiry(floor)
    PukerDecals.activeFloors[floor] = nil

    if transmit and removedCount > 0 then
        PZM_transmitFloorSprite(floor)
    end

    return removedCount
end

---@param pool string[]
---@return string|nil
local function PZM_chooseSpriteName(pool)
    local count = #pool

    if count <= 0 then
        return nil
    end

    return pool[ZombRand(count) + 1]
end

---@param floor IsoObject
---@param spriteName string
---@return boolean
local function PZM_attachSprite(floor, spriteName)
    -- Static registered tile sprites do not need AttachExistingAnim().
    -- addAttachedAnimSpriteByName() creates a sprite instance without mutating shared IsoSprite animation/offset fields.
    floor:addAttachedAnimSpriteByName(spriteName)

    return PZM_hasPukeSprite(floor)
end

---@param square IsoGridSquare
---@param isEdge boolean
---@param expiresAtHours number
---@return boolean
local function PZM_addToSquare(
    square,
    isEdge,
    expiresAtHours
)
    local floor = square:getFloor()

    if floor == nil then
        return false
    end

    -- One Puke decal per floor. A new release refreshes both its visual variation and its lifetime instead of stacking attachments forever.
    PZM_removePukeSprites(floor)

    local pool =
        isEdge
        and PukerDecals.EdgeSprites
        or PukerDecals.FullSprites

    local spriteName =
        PZM_chooseSpriteName(pool)

    if spriteName == nil then
        PZM_clearExpiry(floor)
        PukerDecals.activeFloors[floor] = nil

        return false
    end

    if not PZM_attachSprite(
        floor,
        spriteName
    ) then
        PZM_clearExpiry(floor)
        PukerDecals.activeFloors[floor] = nil

        Logger.warn(
            LOG_SOURCE,
            "Failed to attach registered Puke sprite=%s at (%d,%d,%d)",
            tostring(spriteName),
            square:getX(),
            square:getY(),
            square:getZ()
        )

        return false
    end

    PZM_setExpiry(floor, expiresAtHours)
    PukerDecals.activeFloors[floor] = true

    PZM_transmitFloorSprite(floor)

    return true
end

---@param floor IsoObject
---@param nowHours number
local function PZM_reconcileLoadedFloor(
    floor,
    nowHours
)
    local hasPuke = PZM_hasPukeSprite(floor)

    if not hasPuke then
        -- Clear stale expiry only if this floor already has ModData.
        PZM_clearExpiry(floor)

        PukerDecals.activeFloors[floor] = nil
        return
    end

    local expiresAtHours = PZM_getExpiry(floor)

    -- Defensive migration/recovery path. A Puke attachment with no saved timestamp receives a fresh lifetime rather than becoming permanent.
    if expiresAtHours == nil then
        expiresAtHours = nowHours + PukerDecals.Config.LIFETIME_HOURS

        PZM_setExpiry(
            floor,
            expiresAtHours
        )
    end

    if expiresAtHours <= nowHours then
        PZM_removeFromFloor(
            floor,
            true
        )

        return
    end

    PukerDecals.activeFloors[floor] = true
end

---@param square IsoGridSquare
local function PZM_onLoadGridsquare(square)
    if square == nil then
        return
    end

    local floor = square:getFloor()

    if floor == nil then
        return
    end

    local nowHours =
        getGameTime():getWorldAgeHours()

    PZM_reconcileLoadedFloor(
        floor,
        nowHours
    )
end

local function PZM_updateExpirations()
    local nowHours =
        getGameTime():getWorldAgeHours()

    -- Snapshot because reconciliation removes entries from activeFloors.
    local floors = {}

    for floor in pairs(
        PukerDecals.activeFloors
    ) do
        floors[#floors + 1] = floor
    end

    for i = 1, #floors do
        local floor = floors[i]
        local square = floor:getSquare()

        -- Unloaded objects leave the runtime set. Their saved ModData and
        -- attachment will be reconciled by LoadGridsquare if realized again.
        if square == nil or square:getFloor() ~= floor then
            PukerDecals.activeFloors[floor] = nil
        elseif not PZM_hasPukeSprite(floor) then
            -- Covers vanilla Clean Blood / removeGrime() without requiring
            -- a custom cleaning hook.
            PZM_clearExpiry(floor)
            PukerDecals.activeFloors[floor] = nil
        else
            local expiresAtHours =
                PZM_getExpiry(floor)

            if expiresAtHours == nil then
                -- Defensive recovery if ModData was lost while the sprite
                -- itself survived.
                expiresAtHours =
                    nowHours
                    + PukerDecals.Config.LIFETIME_HOURS

                PZM_setExpiry(
                    floor,
                    expiresAtHours
                )
            end

            if expiresAtHours <= nowHours then
                PZM_removeFromFloor(
                    floor,
                    true
                )
            end
        end
    end
end

---@class PZMPukerConeCell
---@field coverage number
---@field isEdge boolean

---@param coneCells table<IsoGridSquare, PZMPukerConeCell>
---@return integer addedCount
function PukerDecals.addCone(coneCells)
    if isClient()
        or type(coneCells) ~= "table" then
        return 0
    end

    local gameTime = getGameTime()

    if gameTime == nil then
        return 0
    end

    local expiresAtHours =
        gameTime:getWorldAgeHours()
        + PukerDecals.Config.LIFETIME_HOURS

    local addedCount = 0

    for square, cellData in pairs(coneCells) do
        if square ~= nil
            and type(cellData) == "table"
            and PZM_addToSquare(
                square,
                cellData.isEdge == true,
                expiresAtHours
            ) then
            addedCount = addedCount + 1
        end
    end

    return addedCount
end

---@param square IsoGridSquare
---@return integer removedCount
function PukerDecals.removeFromSquare(square)
    if isClient()
        or square == nil then
        return 0
    end

    local floor = square:getFloor()

    if floor == nil then
        return 0
    end

    return PZM_removeFromFloor(
        floor,
        true
    )
end

---@return boolean
---@return string|nil
function PukerDecals.start()
    -- Singleplayer is authoritative and has isClient() == false.
    if isClient() then
        return false, "client-environment"
    end

    if PukerDecals.started then
        return true, nil
    end

    local lifetimeHours =
        PukerDecals.Config.LIFETIME_HOURS

    if not PZM_isFiniteNumber(lifetimeHours)
        or lifetimeHours <= 0 then
        return false, "invalid decal lifetime"
    end

    if #PukerDecals.FullSprites == 0 then
        return false, "no Full Puke sprites configured"
    end

    if #PukerDecals.EdgeSprites == 0 then
        return false, "no Edge Puke sprites configured"
    end

    Events.EveryTenMinutes.Add(
        PZM_updateExpirations
    )

    Events.LoadGridsquare.Add(
        PZM_onLoadGridsquare
    )

    PukerDecals.started = true

    Logger.debug(
        LOG_SOURCE,
        "Started Puke decal lifecycle lifetimeHours=%.2f fullSprites=%d edgeSprites=%d",
        lifetimeHours,
        #PukerDecals.FullSprites,
        #PukerDecals.EdgeSprites
    )

    return true, nil
end