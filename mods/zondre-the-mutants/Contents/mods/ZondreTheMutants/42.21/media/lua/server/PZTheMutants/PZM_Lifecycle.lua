--[[
    PZM_Lifecycle.lua
    Author: SiaCatty

    Server-side Mutant identity lifecycle.
]]

require "PZTheMutants/PZM_Classification"
require "PZTheMutants/PZM_Identity"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/PZM_Network"
require "PZTheMutants/PZM_Registry"
require "PZTheMutants/PZM_MutantProperties"
require "PZTheMutants/PZM_MutantVisuals"
require "PZTheMutants/PZM_OutfitPriority"
require "PZTheMutants/PZM_ForeignOwnership"

PZTheMutants.Lifecycle = PZTheMutants.Lifecycle or {}
PZTheMutants.PendingZombies = PZTheMutants.PendingZombies or {}

local Lifecycle = PZTheMutants.Lifecycle
local Classification = PZTheMutants.Classification
local Identity = PZTheMutants.Identity
local Registry = PZTheMutants.Registry
local Network = PZTheMutants.Network
local MutantProperties = PZTheMutants.MutantProperties
local MutantVisuals = PZTheMutants.MutantVisuals
local OutfitPriority = PZTheMutants.OutfitPriority
local ForeignOwnership = PZTheMutants.ForeignOwnership
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "Lifecycle"
local MAX_PENDING_ATTEMPTS = 10
local PENDING_RETRY_INTERVAL_TICKS = 15

---@class PZMPendingZombie
---@field attempts integer
---@field retryTicks integer

---@type table<string, string>
local outfitNameByMutantType = {}

local classificationNotReadyLogged = false
local outfitIndexLookupFailureLogged = false
local outfitIndexLookupReadyLogged = false

---Builds the type-to-outfit relationship from the matching keys in
---MutantTypes and Outfits. This avoids duplicating persistent strings here.
local function PZM_buildOutfitLookup()
    for definitionKey, mutantType in pairs(PZTheMutants.MutantTypes) do
        local outfitName = PZTheMutants.Outfits[definitionKey]

        if outfitName ~= nil then
            outfitNameByMutantType[mutantType] = outfitName
        else
            Logger.warn(
                LOG_SOURCE,
                "Missing outfit definition: definitionKey=%s mutantType=%s",
                tostring(definitionKey),
                tostring(mutantType)
            )
        end
    end
end

---@param zombie IsoZombie
---@return string
local function PZM_getZombieLabel(zombie)
    if zombie == nil then
        return "zombie=nil"
    end

    return string.format(
        "onlineId=%s object=%s",
        tostring(zombie:getOnlineID()),
        tostring(zombie)
    )
end

---@param zombie IsoZombie
---@return boolean ready
---@return string|nil reason
---@return boolean retryable
local function PZM_getReadiness(zombie)
    if zombie == nil then
        return false, "nil-zombie", false
    end

    if zombie:isDead() then
        return false, "dead", false
    end

    if zombie:getCurrentSquare() == nil then
        return false, "missing-square", true
    end

    return true, nil, false
end

---@param zombie IsoZombie
---@param pendingState PZMPendingZombie
local function PZM_requeuePendingZombie(zombie, pendingState)
    -- Never overwrite a newer OnZombieCreate entry for a reused object.
    if PZTheMutants.PendingZombies[zombie] == nil then
        PZTheMutants.PendingZombies[zombie] = pendingState
    end
end

---Returns the canonical persistent ID without dressing an existing MP outfit.
---
---SP creates zombies with persistentOutfitID=0 and resolves the lazy random outfit through getOutfitName(). 
---MP preassigns a non-zero ID, so reading it is sufficient and avoids a full visual rebuild.
---@param zombie IsoZombie
---@return integer
local function PZM_resolvePersistentOutfitID(zombie)
    local persistentOutfitID = zombie:getPersistentOutfitID()

    if persistentOutfitID == 0 and not isServer() then
        zombie:getOutfitName()
        persistentOutfitID = zombie:getPersistentOutfitID()
    end

    return persistentOutfitID
end

---Resolves an already-owned PZTheMutants identity without creating runtime.
---
---handled=true means the persistent identity belongs to this mod and must never be classified again. 
---mutantType=nil means the owned identity is unknown or failed validation and therefore remains fail-closed.
---@param zombie IsoZombie
---@param persistentOutfitID integer
---@return boolean handled
---@return string|nil mutantType
---@return string|nil outfitName
local function PZM_resolveExistingMutant(zombie, persistentOutfitID)
    local outfitName =
        Identity.getOutfitNameForPersistentOutfitID(
            persistentOutfitID
        )

    -- The reconstructed name preserves fail-closed handling for unknown outfits in our namespace without dressing the zombie HumanVisual.
    if not Identity.isOwnedOutfitName(outfitName) then
        return false, nil, outfitName
    end

    local mutantType =
        Identity.getMutantTypeForPersistentOutfitID(
            persistentOutfitID
        )

    if mutantType == nil then
        -- Fail closed: an outfit in our namespace is never rerolled,
        -- even when the current framework version does not recognize it.
        Logger.warn(
            LOG_SOURCE,
            "Unknown owned persistent outfit; classification skipped: outfit=%s %s",
            tostring(outfitName),
            PZM_getZombieLabel(zombie)
        )

        return true, nil, outfitName
    end

    if not Identity.matchesMutantType(zombie, mutantType) then
        Logger.warn(
            LOG_SOURCE,
            "Existing Mutant outfit failed identity validation: outfit=%s mutantType=%s %s",
            tostring(outfitName),
            tostring(mutantType),
            PZM_getZombieLabel(zombie)
        )

        return true, nil, outfitName
    end

    return true, mutantType, outfitName
end

---@param zombie IsoZombie
local function PZM_initializeZombie(zombie)
    local valid, invalidReason = Registry.isWorldValid(zombie)

    if not valid then
        Logger.trace(
            LOG_SOURCE,
            "Discarded invalid pending zombie after readiness check: reason=%s %s",
            tostring(invalidReason),
            PZM_getZombieLabel(zombie)
        )

        return
    end

    if not Identity.ensureOutfitIndexLookup() then
        if not outfitIndexLookupFailureLogged then
            outfitIndexLookupFailureLogged = true

            Logger.error(
                LOG_SOURCE,
                "Persistent outfit index lookup is unavailable; zombie classification disabled"
            )
        end

        return
    end

    if not outfitIndexLookupReadyLogged then
        outfitIndexLookupReadyLogged = true

        Logger.debug(
            LOG_SOURCE,
            "Persistent outfit index lookup ready: Puker=%s",
            tostring(
                Identity.getOutfitIndexForMutantType(
                    PZTheMutants.MutantTypes.PUKER
                )
            )
        )
    end

    local persistentOutfitID =
        PZM_resolvePersistentOutfitID(zombie)

    if persistentOutfitID == 0 then
        Logger.trace(
            LOG_SOURCE,
            "Zombie has no persistent outfit ID; treated as Normal: %s",
            PZM_getZombieLabel(zombie)
        )

        return
    end

    local outfitName =
        Identity.getOutfitNameForPersistentOutfitID(
            persistentOutfitID
        )

    local handledExisting, mutantType, mutantOutfitName =
        PZM_resolveExistingMutant(
            zombie,
            persistentOutfitID
        )

    local sourceVariant = nil
    local isNewAssignment = false

    if handledExisting then
        -- An owned-but-unknown or invalid identity is handled fail-closed and must never be classified again.
        if mutantType == nil then
            return
        end

        -- Gender-locked Mutants must also keep a matching persistent outfit ID.
        local existingProperties = MutantProperties.get(mutantType)

        if existingProperties ~= nil
            and existingProperties.female ~= nil
            and zombie:isFemale() ~= existingProperties.female then
            local prepared, preparationError =
                MutantProperties.preparePersistentOutfitAssignment(
                    zombie,
                    mutantType
                )

            if not prepared then
                Logger.error(
                    LOG_SOURCE,
                    "Existing Mutant gender reconciliation failed: mutantType=%s error=%s %s",
                    tostring(mutantType),
                    tostring(preparationError or "unknown"),
                    PZM_getZombieLabel(zombie)
                )
                return
            end

            zombie:dressInPersistentOutfit(mutantOutfitName)

            if not Identity.matchesMutantType(zombie, mutantType) then
                Logger.error(
                    LOG_SOURCE,
                    "Existing Mutant outfit refresh failed identity validation: mutantType=%s outfit=%s %s",
                    tostring(mutantType),
                    tostring(mutantOutfitName),
                    PZM_getZombieLabel(zombie)
                )
                return
            end

            persistentOutfitID = zombie:getPersistentOutfitID()
            isNewAssignment = true
        end
    else
        if zombie:isReanimatedPlayer()
            or Identity.isExcludedOutfitName(outfitName) then
            Logger.trace(
                LOG_SOURCE,
                "Excluded persistent outfit; treated as Normal: outfit=%s persistentOutfitID=%s %s",
                tostring(outfitName),
                tostring(persistentOutfitID),
                PZM_getZombieLabel(zombie)
            )

            return
        end

        local foreignClaimed, foreignOwner, foreignReason =
            ForeignOwnership.isClaimed(
                zombie,
                outfitName
            )

        if foreignClaimed then
            Logger.debug(
                LOG_SOURCE,
                "Foreign-owned zombie; classification skipped: owner=%s reason=%s outfit=%s persistentOutfitID=%s %s",
                tostring(foreignOwner),
                tostring(foreignReason),
                tostring(outfitName),
                tostring(persistentOutfitID),
                PZM_getZombieLabel(zombie)
            )

            return
        end

        local allowClassification =
            OutfitPriority.shouldAllowClassification(
                outfitName,
                zombie:isFemale()
            )

        if not allowClassification then
            return
        end

        if not Classification.isConfigured() then
            -- Startup order failure is handled non-fatally.
            -- The zombie remains Normal instead of risking a partial identity.
            if not classificationNotReadyLogged then
                classificationNotReadyLogged = true

                Logger.warn(
                    LOG_SOURCE,
                    "Classification table is not configured; pending zombies will be treated as Normal"
                )
            end

            return
        end

        local variant =
            Identity.getPersistentVariant(
                persistentOutfitID
            )

        if variant == nil then
            Logger.trace(
                LOG_SOURCE,
                "Persistent outfit has no usable variant; treated as Normal: outfit=%s outfitIndex=%s persistentOutfitID=%s %s",
                tostring(outfitName),
                tostring(
                    Identity.getPersistentOutfitIndex(
                        persistentOutfitID
                    )
                ),
                tostring(persistentOutfitID),
                PZM_getZombieLabel(zombie)
            )

            return
        end

        mutantType =
            Classification.getTypeForVariant(
                variant
            )

        if mutantType == nil then
            -- Normal zombies permanently leave the framework hot path here.
            return
        end

        mutantOutfitName =
            outfitNameByMutantType[mutantType]

        if mutantOutfitName == nil then
            Logger.warn(
                LOG_SOURCE,
                "Classification returned a Mutant type without an outfit: mutantType=%s variant=%s %s",
                tostring(mutantType),
                tostring(variant),
                PZM_getZombieLabel(zombie)
            )

            return
        end

        local preparedForOutfit, preparationError =
            MutantProperties.preparePersistentOutfitAssignment(
                zombie,
                mutantType
            )

        if not preparedForOutfit then
            Logger.error(
                LOG_SOURCE,
                "Mutant pre-outfit realization properties failed; assignment skipped: mutantType=%s error=%s %s",
                tostring(mutantType),
                tostring(preparationError or "unknown"),
                PZM_getZombieLabel(zombie)
            )

            return
        end

        zombie:dressInPersistentOutfit(
            mutantOutfitName
        )

        if not Identity.matchesMutantType(
            zombie,
            mutantType
        ) then
            -- The outfit application may have partially failed.
            -- Do not create runtime behavior for an unverified identity.
            Logger.warn(
                LOG_SOURCE,
                "Mutant outfit assignment failed validation: mutantType=%s outfit=%s variant=%s persistentOutfitID=%s %s",
                tostring(mutantType),
                tostring(mutantOutfitName),
                tostring(variant),
                tostring(zombie:getPersistentOutfitID()),
                PZM_getZombieLabel(zombie)
            )

            return
        end

        sourceVariant = variant
        isNewAssignment = true
    end

    MutantVisuals.clearVanillaBodyVisuals(zombie)

    -- Existing and newly assigned Mutants converge here.
    -- Runtime creation and realization-property application therefore happen exactly once per successful Mutant realization.
    local runtime =
        Registry.register(
            zombie,
            mutantType
        )

    if runtime == nil then
        return
    end

    local propertiesApplied, propertyError =
        MutantProperties.apply(runtime)

    if not propertiesApplied then
        -- Keep the persistent identity, but remove the active runtime so
        -- subtype behavior cannot run with incomplete realization properties.
        -- A later realization will attempt property application again.
        Registry.unregister(
            zombie,
            "mutant-properties-failed"
        )

        Logger.error(
            LOG_SOURCE,
            "Mutant realization properties failed; runtime removed: mutantType=%s error=%s %s",
            tostring(mutantType),
            tostring(propertyError or "unknown"),
            PZM_getZombieLabel(zombie)
        )

        return
    end

    if isNewAssignment then
        Logger.debug(
            LOG_SOURCE,
            "Assigned new Mutant: mutantType=%s outfit=%s sourceVariant=%s persistentOutfitID=%s %s",
            tostring(mutantType),
            tostring(mutantOutfitName),
            tostring(sourceVariant),
            tostring(zombie:getPersistentOutfitID()),
            PZM_getZombieLabel(zombie)
        )

        Network.sendAssignMutant(
            zombie,
            mutantType
        )

        return
    end

    Logger.debug(
        LOG_SOURCE,
        "Restored existing Mutant: mutantType=%s outfit=%s outfitIndex=%s %s",
        tostring(mutantType),
        tostring(mutantOutfitName),
        tostring(
            Identity.getPersistentOutfitIndex(
                persistentOutfitID
            )
        ),
        PZM_getZombieLabel(zombie)
    )
end

---@param zombie IsoZombie
local function PZM_onZombieCreate(zombie)
    if zombie == nil then
        return
    end

    -- The engine reuses IsoZombie objects. Remove any runtime belonging to the previous lifecycle of the same object reference.
    Registry.unregister(zombie, "object-reference-reused")

    PZTheMutants.PendingZombies[zombie] = {
        attempts = 0,
        retryTicks = 0,
    }

    Logger.trace(
        LOG_SOURCE,
        "Queued zombie for post-create initialization: %s",
        PZM_getZombieLabel(zombie)
    )
end

---@param zombie IsoZombie
local function PZM_onZombieDead(zombie)
    if zombie == nil then
        return
    end

    -- A zombie may die before its deferred initialization tick.
    PZTheMutants.PendingZombies[zombie] = nil

    Registry.unregister(zombie, "zombie-dead")
end

local function PZM_processPendingZombies()
    local currentPending = PZTheMutants.PendingZombies

    if table.isempty(currentPending) then
        return
    end

    -- New OnZombieCreate events raised while this batch is processed are stored in table for the following tick.

    PZTheMutants.PendingZombies = {}

    -- Preserve the existing early-world guard without scanning the zombie list.
    if getCell() == nil then
        for zombie, pendingEntry in pairs(currentPending) do
            PZM_requeuePendingZombie(zombie, pendingEntry)
        end

        Logger.trace(
            LOG_SOURCE,
            "Deferred pending zombie batch because the world cell is unavailable"
        )

        return
    end

    local processedCount = 0
    local attemptedCount = 0
    local deferredCount = 0
    local retriedCount = 0
    local discardedCount = 0

    for zombie, pendingEntry in pairs(currentPending) do
        processedCount = processedCount + 1

        local pendingState = pendingEntry

        -- Accept an old boolean entry safely during Lua hot reload.
        if type(pendingState) ~= "table" then
            pendingState = {
                attempts = 0,
                retryTicks = 0,
            }
        end

        local retryTicks = math.max(
            0,
            math.floor(tonumber(pendingState.retryTicks) or 0)
        )

        if retryTicks > 1 then
            pendingState.retryTicks = retryTicks - 1
            deferredCount = deferredCount + 1
            PZM_requeuePendingZombie(zombie, pendingState)
        else
            pendingState.retryTicks = 0
            attemptedCount = attemptedCount + 1

            local ready, reason, retryable =
                PZM_getReadiness(zombie)

            if ready then
                -- One malformed zombie must not abort the rest of the batch.
                local succeeded, errorMessage = pcall(
                    PZM_initializeZombie,
                    zombie
                )

                if not succeeded then
                    discardedCount = discardedCount + 1

                    Logger.error(
                        LOG_SOURCE,
                        "Unhandled zombie initialization error; pending entry discarded: error=%s %s",
                        tostring(errorMessage),
                        PZM_getZombieLabel(zombie)
                    )
                end
            elseif retryable then
                pendingState.attempts =
                    (tonumber(pendingState.attempts) or 0) + 1

                if pendingState.attempts >= MAX_PENDING_ATTEMPTS then
                    discardedCount = discardedCount + 1

                    Logger.warn(
                        LOG_SOURCE,
                        "Pending zombie readiness timed out and was discarded: attempts=%s reason=%s %s",
                        tostring(pendingState.attempts),
                        tostring(reason),
                        PZM_getZombieLabel(zombie)
                    )
                else
                    -- Most creation races resolve on the following tick.
                    -- Give the first failure one fast retry, then throttle persistent failures.
                    local retryDelayTicks = pendingState.attempts == 1
                        and 1
                        or PENDING_RETRY_INTERVAL_TICKS

                    pendingState.retryTicks = retryDelayTicks
                    retriedCount = retriedCount + 1
                    PZM_requeuePendingZombie(zombie, pendingState)

                    Logger.trace(
                        LOG_SOURCE,
                        "Pending zombie is not ready; retry scheduled: attempt=%s/%s retryInTicks=%s reason=%s %s",
                        tostring(pendingState.attempts),
                        tostring(MAX_PENDING_ATTEMPTS),
                        tostring(retryDelayTicks),
                        tostring(reason),
                        PZM_getZombieLabel(zombie)
                    )
                end
            else
                discardedCount = discardedCount + 1

                Logger.trace(
                    LOG_SOURCE,
                    "Discarded terminal pending zombie: reason=%s %s",
                    tostring(reason),
                    PZM_getZombieLabel(zombie)
                )
            end
        end
    end

    if attemptedCount > 0 then
        Logger.trace(
            LOG_SOURCE,
            "Processed pending zombie batch: count=%s attempted=%s deferred=%s retried=%s discarded=%s",
            tostring(processedCount),
            tostring(attemptedCount),
            tostring(deferredCount),
            tostring(retriedCount),
            tostring(discardedCount)
        )
    end
end

local function PZM_onTick()
    PZM_processPendingZombies()

    -- Registry.update() only scans active Mutants, never every zombie.
    Registry.update()
end

function Lifecycle.start()
    if isClient() then
        return
    end

    if Lifecycle.started then
        return
    end

    PZM_buildOutfitLookup()

    Lifecycle.started = true

    Events.OnZombieCreate.Add(PZM_onZombieCreate)
    Events.OnZombieDead.Add(PZM_onZombieDead)
    Events.OnTick.Add(PZM_onTick)

    Logger.debug(LOG_SOURCE, "Server Mutant lifecycle started")
end
