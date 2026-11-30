--[[
    PZM_MutantProperties.lua
    Author: SiaCatty

    Server-side realization properties shared by all Mutant types.
]]

if isClient() then
    return
end

require "PZTheMutants/PZM_Definitions"
require "PZTheMutants/PZM_Logger"

PZTheMutants.MutantProperties = PZTheMutants.MutantProperties or {}

local MutantProperties = PZTheMutants.MutantProperties
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "MutantProperties"


---@enum PZMMutantSpeedType
MutantProperties.SpeedType = {
    SPRINTER = 1,
    FAST_SHAMBLER = 2,
    SHAMBLER = 3,
}


---@class PZMMutantPropertyDefinition
---@field speedType PZMMutantSpeedType|nil
---@field crawl boolean|nil
---@field female boolean|nil
---@field health number|nil
---@field noTeeth boolean|nil


--[[
    Static realization properties for all Mutant types.

    These values describe properties that should be reapplied whenever
    a Mutant is realized because vanilla may reroll or reconstruct them
    during zombie creation / virtualization.

    Runtime behavior state does not belong here.
]]
---@type table<string, PZMMutantPropertyDefinition>
local Definitions = {
    [PZTheMutants.MutantTypes.PUKER] = {
        speedType = MutantProperties.SpeedType.SHAMBLER,
        crawl = false,
    },

    [PZTheMutants.MutantTypes.HUSK] = {
        speedType = MutantProperties.SpeedType.FAST_SHAMBLER,
        crawl = false,
        health = 6.0,
    },

    [PZTheMutants.MutantTypes.SKITTER] = {
        speedType = MutantProperties.SpeedType.SHAMBLER,
        crawl = true,
        health = 0.8,
    },

    [PZTheMutants.MutantTypes.WRECKER] = {
        speedType = MutantProperties.SpeedType.FAST_SHAMBLER,
        female = false,
        crawl = false,
        health = 5.0,
    },

    [PZTheMutants.MutantTypes.LEAPER] = {
        speedType = MutantProperties.SpeedType.SPRINTER,
        crawl = false,
        noTeeth = false,
    },

    [PZTheMutants.MutantTypes.WEEPER] = {
        speedType = MutantProperties.SpeedType.SPRINTER,
        crawl = false,
        female = true,
        health = 5.0,
    },
}

---@param speedType unknown
---@return boolean
local function PZM_isValidSpeedType(speedType)
    return speedType == MutantProperties.SpeedType.SPRINTER
        or speedType == MutantProperties.SpeedType.FAST_SHAMBLER
        or speedType == MutantProperties.SpeedType.SHAMBLER
end


---@param properties PZMMutantPropertyDefinition
---@return boolean
---@return string|nil
local function PZM_validateProperties(properties)
    if type(properties) ~= "table" then
        return false, "properties must be a table"
    end

    if properties.speedType ~= nil
        and not PZM_isValidSpeedType(properties.speedType) then
        return false,
            "speedType must be 1 (Sprinter), 2 (Fast Shambler), or 3 (Shambler)"
    end

    if properties.crawl ~= nil
        and type(properties.crawl) ~= "boolean" then
        return false,
            "crawl must be a boolean"
    end

    if properties.female ~= nil
        and type(properties.female) ~= "boolean" then
        return false,
            "female must be a boolean"
    end

    if properties.noTeeth ~= nil
        and type(properties.noTeeth) ~= "boolean" then
        return false,
            "noTeeth must be a boolean"
    end

    if properties.health ~= nil then
        if type(properties.health) ~= "number"
            or properties.health ~= properties.health
            or properties.health == math.huge
            or properties.health == -math.huge
            or properties.health <= 0 then
            return false,
                "health must be a finite number greater than zero"
        end
    end

    return true, nil
end


---@param mutantType string
---@return PZMMutantPropertyDefinition|nil
function MutantProperties.get(mutantType)
    if type(mutantType) ~= "string" then
        return nil
    end

    return Definitions[mutantType]
end



---@param zombie IsoZombie
---@param female boolean
---@return boolean
---@return string|nil
local function PZM_applyFemale(zombie, female)
    local callSucceeded, errorMessage =
        pcall(
            function()
                zombie:setFemaleEtc(female)
            end
        )

    if not callSucceeded then
        return false,
            "gender application failed: "
            .. tostring(errorMessage)
    end

    if zombie:isFemale() ~= female then
        return false,
            string.format(
                "gender verification failed: expectedFemale=%s actualFemale=%s",
                tostring(female),
                tostring(zombie:isFemale())
            )
    end

    return true, nil
end

---@param zombie IsoZombie
---@param noTeeth boolean
---@return boolean
---@return string|nil
local function PZM_applyNoTeeth(zombie, noTeeth)
    local callSucceeded, errorMessage =
        pcall(
            function()
                zombie:setNoTeeth(noTeeth)
            end
        )

    if not callSucceeded then
        return false,
            "noTeeth application failed: "
            .. tostring(errorMessage)
    end

    if zombie:isNoTeeth() ~= noTeeth then
        return false,
            string.format(
                "noTeeth verification failed: expected=%s actual=%s",
                tostring(noTeeth),
                tostring(zombie:isNoTeeth())
            )
    end

    return true, nil
end


---@param zombie IsoZombie
---@param health number
---@return boolean
---@return string|nil
local function PZM_applyHealth(zombie, health)
    local callSucceeded, errorMessage =
        pcall(
            function()
                zombie:setHealth(health)
            end
        )

    if not callSucceeded then
        return false,
            "health application failed: "
            .. tostring(errorMessage)
    end

    local actualHealth = zombie:getHealth()

    if math.abs(actualHealth - health) > 0.001 then
        return false,
            string.format(
                "health verification failed: expected=%.3f actual=%.3f",
                health,
                actualHealth
            )
    end

    return true, nil
end

---Applies properties that must be established before a newly classified Mutant receives its persistent outfit.  
---Gender is the important case: PersistentOutfits encodes the female bit when dressInPersistentOutfit() chooses the outfit ID.
---@param zombie IsoZombie
---@param mutantType string
---@return boolean
---@return string|nil
function MutantProperties.preparePersistentOutfitAssignment(
    zombie,
    mutantType
)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return false, "foreign-owner" end
    if zombie == nil then
        return false, "zombie is nil"
    end

    local properties = Definitions[mutantType]

    if properties == nil or properties.female == nil then
        return true, nil
    end

    local valid, validationError =
        PZM_validateProperties(properties)

    if not valid then
        return false, validationError
    end

    return PZM_applyFemale(zombie, properties.female)
end

---@param zombie IsoZombie
---@param speedType PZMMutantSpeedType
---@return boolean
---@return string|nil
local function PZM_applySpeedType(zombie, speedType)
    local callSucceeded
    local errorMessage


    if zombie:isCrawling() then
        callSucceeded, errorMessage =
            pcall(
                function()
                    zombie:doCrawlerSpeed(speedType)
                end
            )
    elseif speedType == MutantProperties.SpeedType.SPRINTER then
        callSucceeded, errorMessage =
            pcall(
                function()
                    zombie:doSprinter()
                end
            )

    elseif speedType
        == MutantProperties.SpeedType.FAST_SHAMBLER then
        callSucceeded, errorMessage =
            pcall(
                function()
                    zombie:doFastShambler()
                end
            )

    elseif speedType == MutantProperties.SpeedType.SHAMBLER then
        callSucceeded, errorMessage =
            pcall(
                function()
                    zombie:doShambler()
                end
            )

    else
        return false, "unsupported speedType"
    end

    if not callSucceeded then
        return false,
            "vanilla speed initializer failed: "
            .. tostring(errorMessage)
    end

    local actualSpeedType = zombie:getSpeedType()

    if actualSpeedType ~= speedType then
        return false,
            string.format(
                "speedType verification failed: expected=%s actual=%s",
                tostring(speedType),
                tostring(actualSpeedType)
            )
    end

    return true, nil
end

---@param zombie IsoZombie
---@param shouldCrawl boolean
---@return boolean
---@return string|nil
local function PZM_applyCrawl(zombie, shouldCrawl)
    local callSucceeded, errorMessage =
        pcall(
            function()
                -- This flag represents a pending transition into a crawler.
                -- Static Mutant realization owns the final crawl state here.
                zombie:setBecomeCrawler(false)

                if shouldCrawl then
                    zombie:setCanWalk(false)

                    if not zombie:isCrawling() then
                        zombie:setCrawler(true)
                    end

                    zombie:setOnFloor(true)
                    zombie:setFallOnFront(true)

                    -- Normalize to the ordinary crawler variant.
                    -- CrawlerType 2 is mainly used by the vanilla fake-dead path.
                    zombie:setCrawlerType(1)
                else
                    if zombie:isCrawling() then
                        zombie:setCrawler(false)

                        -- These mirror the important standing-side cleanup
                        -- performed by vanilla toggleCrawling().
                        zombie:setKnockedDown(false)
                        zombie:setStaggerBack(false)
                        zombie:setFallOnFront(false)
                        zombie:setOnFloor(false)
                    end

                    zombie:setCanWalk(true)
                end
            end
        )

    if not callSucceeded then
        return false,
            "crawl state application failed: "
            .. tostring(errorMessage)
    end

    if zombie:isCrawling() ~= shouldCrawl then
        return false,
            string.format(
                "crawl verification failed: expected=%s actual=%s",
                tostring(shouldCrawl),
                tostring(zombie:isCrawling())
            )
    end

    if shouldCrawl and zombie:isCanWalk() then
        return false,
            "crawler verification failed: canWalk remained true"
    end

    if not shouldCrawl and not zombie:isCanWalk() then
        return false,
            "standing verification failed: canWalk remained false"
    end

    return true, nil
end


---Applies static realization properties to an already registered Mutant.
---
---This runs once whenever a new active runtime is created after realization.
---Vanilla remains responsible for internal locomotion variation such as walkType and speedMod.
---@param runtime PZMMutantRuntime
---@return boolean
---@return string|nil
function MutantProperties.apply(runtime)
    if type(runtime) == "table" and PZTheMutants.ZondreForeign.isClaimed(runtime.zombie) then
        return false, "foreign-owner"
    end
    if type(runtime) ~= "table" then
        return false, "runtime is invalid"
    end

    local zombie = runtime.zombie

    if zombie == nil then
        return false, "runtime zombie is nil"
    end

    local mutantType = runtime.mutantType

    if type(mutantType) ~= "string"
        or mutantType == "" then
        return false, "runtime mutantType is invalid"
    end

    local properties = Definitions[mutantType]

    -- A Mutant may intentionally have no realization properties.
    if properties == nil then
        return true, nil
    end

    local valid, validationError =
        PZM_validateProperties(properties)

    if not valid then
        return false,
            string.format(
                "invalid property definition for mutantType=%s: %s",
                tostring(mutantType),
                tostring(validationError)
            )
    end

    if properties.female ~= nil then
        local applied, applyError =
            PZM_applyFemale(
                zombie,
                properties.female
            )

        if not applied then
            return false, applyError
        end
    end

    if properties.health ~= nil then
        local applied, applyError =
            PZM_applyHealth(
                zombie,
                properties.health
            )

        if not applied then
            return false, applyError
        end
    end

    if properties.noTeeth ~= nil then
        local applied, applyError =
            PZM_applyNoTeeth(
                zombie,
                properties.noTeeth
            )

        if not applied then
            return false, applyError
        end
    end

    if properties.crawl ~= nil then
        local applied, applyError =
            PZM_applyCrawl(
                zombie,
                properties.crawl
            )

        if not applied then
            return false, applyError
        end
    end

    if properties.speedType ~= nil then
        local applied, applyError =
            PZM_applySpeedType(
                zombie,
                properties.speedType
            )

        if not applied then
            return false, applyError
        end
    end

    Logger.debug(
        LOG_SOURCE,
        "Applied Mutant properties: runtimeId=%s mutantType=%s speedType=%s crawl=%s female=%s health=%s noTeeth=%s onlineId=%s",
        tostring(runtime.runtimeId),
        tostring(mutantType),
        tostring(properties.speedType),
        tostring(properties.crawl),
        tostring(properties.female),
        tostring(properties.health),
        tostring(properties.noTeeth),
        tostring(zombie:getOnlineID())
    )

    return true, nil
end
