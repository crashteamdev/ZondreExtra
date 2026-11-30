--[[
    PZM_ClientLifecycle.lua
    Author: SiaCatty

    Client-side Mutant identity lifecycle.
]]

require "PZTheMutants/PZM_ClientNetwork"
require "PZTheMutants/PZM_Identity"
require "PZTheMutants/PZM_MutantVisuals"
require "PZTheMutants/PZM_Logger"

PZTheMutants.ClientLifecycle = PZTheMutants.ClientLifecycle or {}

local ClientLifecycle = PZTheMutants.ClientLifecycle
local ClientNetwork = PZTheMutants.ClientNetwork

local Identity = PZTheMutants.Identity
local MutantVisuals = PZTheMutants.MutantVisuals
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "ClientLifecycle"
local MAX_PENDING_ATTEMPTS = 10
local PENDING_RETRY_INTERVAL_TICKS = 15
local MUTANT_TYPE_VARIABLE = "PZTheMutants_MutantType"
local outfitIndexLookupFailureLogged = false
local outfitIndexLookupReadyLogged = false

---@class PZMPendingClientZombie
---@field attempts integer
---@field retryTicks integer

---@type table<IsoZombie, PZMPendingClientZombie>
local pendingClientZombies = {}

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
---@param pendingState PZMPendingClientZombie
local function PZM_requeuePendingZombie(zombie, pendingState)
    -- Never overwrite a newer OnZombieCreate entry for a reused object.
    if pendingClientZombies[zombie] == nil then
        pendingClientZombies[zombie] = pendingState
    end
end

---@param zombie IsoZombie
local function PZM_initializeExistingIdentity(zombie)
    local persistentOutfitID = zombie:getPersistentOutfitID()

    if persistentOutfitID == 0 then
        return
    end

    local outfitName =
        Identity.getOutfitNameForPersistentOutfitID(
            persistentOutfitID
        )

    local mutantType =
        Identity.getMutantTypeForPersistentOutfitID(
            persistentOutfitID
        )

    if mutantType == nil then
        if Identity.isOwnedOutfitName(outfitName) then
            Logger.warn(
                LOG_SOURCE,
                "Unknown owned client outfit; presentation disabled: outfit=%s outfitIndex=%s %s",
                tostring(outfitName),
                tostring(
                    Identity.getPersistentOutfitIndex(
                        persistentOutfitID
                    )
                ),
                PZM_getZombieLabel(zombie)
            )
        end

        return
    end

    -- MP remote zombies can receive the persistent outfit ID before vanilla
    -- ModelManager has actually dressed that outfit. 
    -- Force the persistent outfit now so BodyVisual are created before cleanup;
    if not zombie:isPersistentOutfitInit() then
        zombie:dressInPersistentOutfitID(persistentOutfitID)
    end

    if not Identity.matchesMutantType(
        zombie,
        mutantType
    ) then
        Logger.warn(
            LOG_SOURCE,
            "Existing client Mutant failed identity validation: mutantType=%s outfit=%s outfitIndex=%s %s",
            tostring(mutantType),
            tostring(outfitName),
            tostring(
                Identity.getPersistentOutfitIndex(
                    persistentOutfitID
                )
            ),
            PZM_getZombieLabel(zombie)
        )

        return
    end
    
    MutantVisuals.clearVanillaBodyVisuals(zombie)

    -- Keep subtype identity available to vanilla AnimSet states that are not owned by a custom Mutant Action (e.g. climbfence/climbwindow).
    zombie:setVariable(MUTANT_TYPE_VARIABLE, mutantType)
    ClientNetwork.notifyIdentity(
        zombie,
        mutantType,
        "persistent"
    )

    Logger.debug(
        LOG_SOURCE,
        "Detected existing client Mutant: mutantType=%s outfit=%s outfitIndex=%s %s",
        tostring(mutantType),
        tostring(outfitName),
        tostring(
            Identity.getPersistentOutfitIndex(
                persistentOutfitID
            )
        ),
        PZM_getZombieLabel(zombie)
    )
end

---@param zombie IsoZombie
local function PZM_initializeZombie(zombie)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return end
    if not Identity.ensureOutfitIndexLookup() then
        if not outfitIndexLookupFailureLogged then
            outfitIndexLookupFailureLogged = true

            Logger.error(
                LOG_SOURCE,
                "Persistent outfit index lookup is unavailable; client Mutant presentation disabled"
            )
        end

        -- Action state is independently server-authoritative and can still be presented even if the cosmetic outfit lookup is unavailable.
        ClientNetwork.reconcileActionState(zombie)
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

    -- Network correction takes priority over the identity that arrived through the vanilla zombie packet.
    local assignmentApplied =
        ClientNetwork.consumePendingAssignment(zombie)

    if not assignmentApplied then
        -- If the server identity was already included in the initial vanilla packet, no custom correction message is required.
        PZM_initializeExistingIdentity(zombie)
    end

    -- ActionState may have arrived before OnZombieCreate. Replaying it here starts presentation without any continuous world scan.
    ClientNetwork.reconcileActionState(zombie)
end

---@param zombie IsoZombie
local function PZM_onZombieCreate(zombie)
    if zombie == nil then
        return
    end
    -- Always uncache zombie before creating. Vanilla java sometimes recycles IsoZombie object to create a new one.
    ClientNetwork.uncacheZombie(zombie)
    -- IsoZombie objects may be recycled. Never let a previous Mutant identity leak into the new object's AnimSet selection while reconciliation waits.
    zombie:clearVariable(MUTANT_TYPE_VARIABLE)

    -- OnZombieCreate may occur before the object's creation sequence is completely observable from Lua.
    -- Retryable readiness failures are polled sparsely to avoid per-tick initialization churn.
    pendingClientZombies[zombie] = {
        attempts = 0,
        retryTicks = 0,
    }

    Logger.trace(
        LOG_SOURCE,
        "Queued client zombie for reconciliation: %s",
        PZM_getZombieLabel(zombie)
    )
end

---@param zombie IsoZombie
local function PZM_onZombieDead(zombie)
    if zombie == nil then
        return
    end

    pendingClientZombies[zombie] = nil
    ClientNetwork.uncacheZombie(zombie)
    zombie:clearVariable(MUTANT_TYPE_VARIABLE)
end

local function PZM_processPendingZombies()
    if table.isempty(pendingClientZombies) then
        return
    end

    local currentPending = pendingClientZombies
    pendingClientZombies = {}

    if getCell() == nil then
        for zombie, pendingState in pairs(currentPending) do
            PZM_requeuePendingZombie(zombie, pendingState)
        end

        Logger.trace(
            LOG_SOURCE,
            "Deferred pending client zombie batch because the world cell is unavailable"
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
                local succeeded, errorMessage = pcall(
                    PZM_initializeZombie,
                    zombie
                )

                if not succeeded then
                    discardedCount = discardedCount + 1

                    Logger.error(
                        LOG_SOURCE,
                        "Unhandled client zombie initialization error; pending entry discarded: error=%s %s",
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
                        "Pending client zombie readiness timed out and was discarded: attempts=%s reason=%s %s",
                        tostring(pendingState.attempts),
                        tostring(reason),
                        PZM_getZombieLabel(zombie)
                    )
                else
                    local retryDelayTicks = pendingState.attempts == 1
                        and 1
                        or PENDING_RETRY_INTERVAL_TICKS

                    pendingState.retryTicks = retryDelayTicks
                    retriedCount = retriedCount + 1
                    PZM_requeuePendingZombie(zombie, pendingState)

                    Logger.trace(
                        LOG_SOURCE,
                        "Pending client zombie is not ready; retry scheduled: attempt=%s/%s retryInTicks=%s reason=%s %s",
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
                    "Discarded terminal pending client zombie: reason=%s %s",
                    tostring(reason),
                    PZM_getZombieLabel(zombie)
                )
            end
        end
    end

    if attemptedCount > 0 then
        Logger.trace(
            LOG_SOURCE,
            "Processed client zombie batch: count=%s attempted=%s deferred=%s retried=%s discarded=%s",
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
    ClientNetwork.update()
end

function ClientLifecycle.start()
    if ClientLifecycle.started then
        return true
    end

    ClientLifecycle.started = true

    Events.OnZombieCreate.Add(PZM_onZombieCreate)
    Events.OnZombieDead.Add(PZM_onZombieDead)
    Events.OnTick.Add(PZM_onTick)

    Logger.debug(
        LOG_SOURCE,
        "Client Mutant lifecycle started"
    )

    return true
end
