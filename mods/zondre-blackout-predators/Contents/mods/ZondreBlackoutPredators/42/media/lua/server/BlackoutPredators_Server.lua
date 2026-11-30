if isClient() then return end

BlackoutPredators = BlackoutPredators or {}

local BP = BlackoutPredators
local state
local sendVolatileState
local sendVolatileRemoval
local sendVolatileSound
local clientCommandBuckets = setmetatable({}, { __mode = "k" })
local nextFullSyncAt = 0
local nextFullSyncRealAt = 0
local nextProcessRealAt = 0
local ambientScanCursor = 0
local pendingInitCorpses = {}
local corpseCleanupTick = 0
local volatileAppearanceAudits = setmetatable({}, { __mode = "k" })
local volatileUpdateRuntime = setmetatable({}, { __mode = "k" })
local pendingOutfitImpostorRepairs = setmetatable({}, { __mode = "k" })
local pendingMalformedVolatileRetirements = setmetatable({}, { __mode = "k" })
local pendingInactiveNestRetirements = setmetatable({}, { __mode = "k" })
local boundedNonVolatileHolds = setmetatable({}, { __mode = "k" })
local pendingNestSlotRecoveries = {}
-- Zondre: late ownership changes must discard queued work without releasing,
-- redressing, waking or deleting an NPC, or writing into its ModData.
local function forgetForeignActor(zombie)
    if not BP.IsForeignActor(zombie) then return false end
    volatileAppearanceAudits[zombie] = nil
    volatileUpdateRuntime[zombie] = nil
    pendingOutfitImpostorRepairs[zombie] = nil
    pendingMalformedVolatileRetirements[zombie] = nil
    pendingInactiveNestRetirements[zombie] = nil
    boundedNonVolatileHolds[zombie] = nil
    for key, candidate in pairs(pendingNestSlotRecoveries) do
        if candidate == zombie then pendingNestSlotRecoveries[key] = nil end
    end
    return true
end
local legacyUnboundSlotFirstSeen = {}
local migratedLegacyNestStateIds = {}
local nightXpGuards = setmetatable({}, { __mode = "k" })
local appearanceAuditClockMs = 0
local volatileUpdateClockReady = false
local volatileUpdateClockMs = 0
local volatileUpdateWorldHour = 0
local volatileUpdateIsNight = false
local volatileHealthConfigKey = ""
local volatileHealthConfigVersion = 1
local volatileHealthConfigTarget = 12.0
local volatileAnimationConfigKey = ""
local uvDisableCleanupApplied = false
local sandboxConfigSyncPending = false
local repairVolatileOutfitImpostor
local persistNestSlotBinding
local clearNestSlotBinding
local getPersistentOutfitBindingId
local releaseNestSlotRecovery
local nestSlotRecoveryKey
local holdVirtualizedRecoveryCandidate
local releaseVirtualizedRecoveryHold
local queueNestSlotRecovery
local queueInactiveNestRetirement

local activeNestCacheSource
local activeNestCacheCount = -1
local activeNestCacheLimit = -1
local activeNestCache = {}
local activeNestSet = {}

-- Creating an outfitted zombie rebuilds its model and is comparatively
-- expensive. Never let a night transition create every nest/ambient Volatile
-- in one simulation frame.
local NEST_SPAWN_BUDGET = 4
local AMBIENT_SCAN_BUDGET = 32
local AMBIENT_CONVERSION_BUDGET = 2
local SPAWN_INITIALIZATION_GRACE_MS = 5000
local APPEARANCE_AUDIT_RETRY_MS = 750
local APPEARANCE_AUDIT_FINAL_RETRY_MS = 4000
local APPEARANCE_FINGERPRINT_RECHECK_MS = 15000
local OUTFIT_IMPOSTOR_REPAIR_BUDGET = 2
local INACTIVE_NEST_RETIRE_BUDGET = 4
local AUTHORITATIVE_LORE_WATCHDOG_MS = 1000
local VOLATILE_DAY_MAINTENANCE_MS = 250
local VOLATILE_INITIAL_SYNC_RETRY_MS = 100
local VOLATILE_UV_DRIVE_RETRY_MS = 250
local VOLATILE_APPEARANCE_RETRY_MS = 500
local NON_VOLATILE_HOLD_MAX_MS = 8000
local MALFORMED_VOLATILE_RETIRE_BUDGET = 2
local MAX_APPEARANCE_PROBE_TOKEN = 2147483647
local NEST_SLOT_BINDING_VERSION = 2
local NEST_SLOT_BINDING_REFRESH_MS = 1000
local NEST_SLOT_RECOVERY_RADIUS = 24
local LEGACY_NEST_SLOT_RECOVERY_RADIUS = 3.5
local NEST_SLOT_RECOVERY_AMBIGUITY_TILES = 1.0
local OUTFIT_RECOVERY_UNCERTAIN_GRACE_MS = 4000

-- A dragged corpse is represented by an engine-owned IsoZombie that inherits
-- the corpse's BP_* data. Forget only our process-local work for that proxy;
-- never touch its native AI state or durable Volatile identity because B42
-- needs both to turn it back into the same IsoDeadBody when the player drops it.
local function discardCorpseDragProxyRuntime(zombie, repair)
    if not zombie then return end
    repair = repair or pendingOutfitImpostorRepairs[zombie]
    if repair and repair.kind == "nest-recovery" and releaseNestSlotRecovery then
        releaseNestSlotRecovery(zombie, repair)
    end
    volatileAppearanceAudits[zombie] = nil
    volatileUpdateRuntime[zombie] = nil
    pendingOutfitImpostorRepairs[zombie] = nil
    pendingMalformedVolatileRetirements[zombie] = nil
    pendingInactiveNestRetirements[zombie] = nil
    boundedNonVolatileHolds[zombie] = nil

    local data = zombie:getModData()
    if data then
        data.BP_BoundedAppearanceHold = nil
        data.BP_BoundedAppearanceHoldUntilReal = nil
        data.BP_MalformedAppearancePending = nil
        data.BP_InactiveNestRetirementCandidate = nil
        data.BP_InactiveNestId = nil
        data.BP_InactiveNestSlot = nil
    end
end

local CLIENT_COMMAND_LIMITS = {
    RequestSync = { capacity = 1, refillPerSecond = 0.2 },
    ProbeVolatile = { capacity = 12, refillPerSecond = 6 },
    UVReport = { capacity = 16, refillPerSecond = 12 },
    DebugSpawn2 = { capacity = 1, refillPerSecond = 0.2 },
}

local function getState()
    if not state then
        state = ModData.getOrCreate(BP.StateKey)
        state.nests = state.nests or {}
    end
    return state
end

-- Keep a stable, map-wide nest ranking in Global ModData. The hash supplies a
-- well-distributed first order; persisting that order prevents config reordering
-- or newly added coordinates from reshuffling an existing world's active nests.
local function stableNestSelectionScore(nestId)
    nestId = tostring(nestId or "")
    local hash = 5381
    for index = 1, #nestId do
        hash = ((hash * 33) + string.byte(nestId, index)) % 2147483647
    end
    return hash
end

local function resetActiveNestCache()
    activeNestCacheSource = nil
    activeNestCacheCount = -1
    activeNestCacheLimit = -1
    activeNestCache = {}
    activeNestSet = {}
end

local function getActiveNests()
    local config = BP.GetConfig()
    local nests = config.Nests or {}
    local limit = math.floor(tonumber(config.ActiveNestLimit) or #nests)
    limit = math.max(0, math.min(#nests, limit))
    if activeNestCacheSource == nests and activeNestCacheCount == #nests
        and activeNestCacheLimit == limit then
        return activeNestCache, activeNestSet
    end

    local root = getState()
    local savedOrder = type(root.activeNestOrder) == "table"
        and root.activeNestOrder or {}
    local knownById = {}
    for _, nest in ipairs(nests) do
        if nest.id ~= nil then knownById[tostring(nest.id)] = nest end
    end

    local persistedOrder = {}
    local rankedKnownIds = {}
    local seen = {}
    for _, rawId in ipairs(savedOrder) do
        local nestId = tostring(rawId or "")
        if nestId ~= "" and not seen[nestId] then
            seen[nestId] = true
            persistedOrder[#persistedOrder + 1] = nestId
            if knownById[nestId] then
                rankedKnownIds[#rankedKnownIds + 1] = nestId
            end
        end
    end

    local additions = {}
    for nestId in pairs(knownById) do
        if not seen[nestId] then
            additions[#additions + 1] = {
                id = nestId,
                score = stableNestSelectionScore(nestId),
            }
        end
    end
    table.sort(additions, function(left, right)
        if left.score == right.score then return left.id < right.id end
        return left.score < right.score
    end)
    for _, addition in ipairs(additions) do
        persistedOrder[#persistedOrder + 1] = addition.id
        rankedKnownIds[#rankedKnownIds + 1] = addition.id
    end
    root.activeNestOrder = persistedOrder
    root.activeNestOrderVersion = 1

    local selected = {}
    for index = 1, math.min(limit, #rankedKnownIds) do
        selected[rankedKnownIds[index]] = true
    end

    -- Membership follows the persistent ranking, while processing retains the
    -- original config order so the default limit preserves historical behavior.
    local active = {}
    for _, nest in ipairs(nests) do
        local nestId = nest.id ~= nil and tostring(nest.id) or nil
        if nestId and selected[nestId] then active[#active + 1] = nest end
    end

    activeNestCacheSource = nests
    activeNestCacheCount = #nests
    activeNestCacheLimit = limit
    activeNestCache = active
    activeNestSet = selected
    return activeNestCache, activeNestSet
end

local function isNestActive(nestOrId)
    local nestId = type(nestOrId) == "table" and nestOrId.id or nestOrId
    if nestId == nil then return false end
    local stableId = BP.GetStableNestId and BP.GetStableNestId(nestId) or tostring(nestId)
    if not stableId then return false end
    local _, selected = getActiveNests()
    return selected[tostring(stableId)] == true
end

local function currentSnapshotSequence()
    return math.max(0, math.floor(tonumber(getState().snapshotSequence) or 0))
end

local function nextSnapshotSequence()
    local root = getState()
    root.snapshotSequence = currentSnapshotSequence() + 1
    return root.snapshotSequence
end

local function finiteNumber(value)
    value = tonumber(value)
    if not value or value ~= value or value == math.huge or value == -math.huge then
        return nil
    end
    return value
end

local function normalizeAppearanceProbeToken(value)
    value = finiteNumber(value)
    if not value or value < 1 or value > MAX_APPEARANCE_PROBE_TOKEN
        or value ~= math.floor(value) then
        return nil
    end
    return math.floor(value)
end

local function commandNowMilliseconds()
    if getTimestampMs then
        local ok, value = pcall(getTimestampMs)
        value = ok and finiteNumber(value) or nil
        if value then return value end
    end
    return BP.GetWorldHour() * 60 * 60 * 1000
end

local function refreshVolatileUpdateSnapshot(realNow)
    local config = BP.GetConfig()
    local gameTime = getGameTime and getGameTime() or nil
    local hour = gameTime and tonumber(gameTime:getHour()) or 0

    volatileUpdateClockMs = finiteNumber(realNow) or commandNowMilliseconds()
    volatileUpdateWorldHour = gameTime
        and (tonumber(gameTime:getWorldAgeHours()) or 0) or BP.GetWorldHour()

    local nightStart = tonumber(config.NightStartHour) or 21
    local dayStart = tonumber(config.DayStartHour) or 6
    if not gameTime then
        volatileUpdateIsNight = BP.IsNight()
    elseif nightStart > dayStart then
        volatileUpdateIsNight = hour >= nightStart or hour < dayStart
    else
        volatileUpdateIsNight = hour >= nightStart and hour < dayStart
    end

    volatileHealthConfigVersion = math.floor(
        tonumber(config.VolatileLoreVersion) or 1
    )
    volatileHealthConfigTarget = math.max(0.1, math.min(
        BP.MaxNetworkVolatileHealth or 32.0,
        tonumber(config.VolatileHealth) or 12.0
    ))
    volatileHealthConfigKey = tostring(volatileHealthConfigVersion)
        .. ":" .. tostring(volatileHealthConfigTarget)
    volatileAnimationConfigKey = table.concat({
        tostring(volatileHealthConfigVersion),
        tostring(math.floor(tonumber(config.VolatileSpeedType) or 1)),
        tostring(tonumber(config.VolatileSpeedScale) or 0.96),
        tostring(math.floor(tonumber(config.VolatileStrength) or 1)),
        tostring(math.floor(tonumber(config.VolatileToughness) or 1)),
        tostring(math.floor(tonumber(config.VolatileCognition) or 2)),
        tostring(math.floor(tonumber(config.VolatileMemory) or 1)),
        tostring(math.floor(tonumber(config.VolatileSight) or 1)),
        tostring(math.floor(tonumber(config.VolatileHearing) or 1)),
    }, ":")
    volatileUpdateClockReady = true
end

local function getVolatileUpdateSnapshot()
    if not volatileUpdateClockReady then refreshVolatileUpdateSnapshot() end
    return volatileUpdateClockMs, volatileUpdateWorldHour, volatileUpdateIsNight
end

local function invalidateVolatileUpdateRuntime(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if zombie then volatileUpdateRuntime[zombie] = nil end
end

-- Consume the command budget before parsing IDs or scanning the zombie list.
-- This protects both valid and deliberately invalid packets from becoming an
-- unbounded server-side lookup/serialization workload.
local function allowClientCommand(player, command)
    local rule = CLIENT_COMMAND_LIMITS[command]
    if not player or not rule then return false end

    local playerBuckets = clientCommandBuckets[player]
    if not playerBuckets then
        playerBuckets = {}
        clientCommandBuckets[player] = playerBuckets
    end

    local now = commandNowMilliseconds()
    local bucket = playerBuckets[command]
    if not bucket then
        bucket = { tokens = rule.capacity, updatedAt = now }
        playerBuckets[command] = bucket
    end

    local elapsed = math.max(0, now - (finiteNumber(bucket.updatedAt) or now)) / 1000
    bucket.tokens = math.min(
        rule.capacity,
        math.max(0, finiteNumber(bucket.tokens) or 0) + (elapsed * rule.refillPerSecond)
    )
    bucket.updatedAt = now
    if bucket.tokens < 1 then return false end
    bucket.tokens = bucket.tokens - 1
    return true
end

local function ensureVolatileIdentity(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return nil end
    local data = zombie:getModData()
    if not data.BP_Generation then
        local root = getState()
        root.nextGeneration = math.floor(tonumber(root.nextGeneration) or 0) + 1
        data.BP_Generation = root.nextGeneration
    end
    data.BP_StateVersion = math.max(1, math.floor(tonumber(data.BP_StateVersion) or 1))
    return data
end

local function getVolatileUpdateRuntime(zombie, data)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or not data then return nil end
    if not data.BP_Generation then data = ensureVolatileIdentity(zombie) end

    local generation = tonumber(data and data.BP_Generation)
    local runtime = volatileUpdateRuntime[zombie]
    if not runtime or tonumber(runtime.generation) ~= generation then
        local appearanceObservedAt = commandNowMilliseconds()
        local savedAppearanceDeadline = finiteNumber(data.BP_SpawnInitUntilReal)
        local appearanceDeadline = math.max(
            savedAppearanceDeadline or 0,
            appearanceObservedAt + SPAWN_INITIALIZATION_GRACE_MS
        )
        runtime = {
            generation = generation,
            nextAnimationAt = 0,
            nextDayMaintenanceAt = 0,
            nextInitialSyncAt = 0,
            nextUVDriveRealAt = 0,
            nextBindingAt = 0,
            nextAppearanceRetryAt = 0,
            appearanceDeadlineAt = appearanceDeadline,
        }
        volatileUpdateRuntime[zombie] = runtime
    end
    return runtime
end

local function rememberVolatileUpdateState(runtime, data, isNight)
    if not runtime or not data then return end
    runtime.lastState = tostring(data.BP_State or "")
    runtime.lastNight = isNight == true
end

local function setVolatileState(zombie, newState, forceVersion)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local data = ensureVolatileIdentity(zombie)
    if not data then return false end
    local changed = tostring(data.BP_State or "") ~= tostring(newState or "")
    if changed or forceVersion == true then
        data.BP_State = newState
        data.BP_StateVersion = math.floor(tonumber(data.BP_StateVersion) or 0) + 1
        if persistNestSlotBinding then
            persistNestSlotBinding(zombie, nil, nil, true)
        end
        return true
    end
    return false
end

local function setMoveTarget(zombie, x, y, z)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local data = ensureVolatileIdentity(zombie)
    if not data then return false end
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    local changed = tonumber(data.BP_MoveTargetX) ~= x
        or tonumber(data.BP_MoveTargetY) ~= y
        or tonumber(data.BP_MoveTargetZ) ~= z
    if changed then
        data.BP_MoveTargetX = x
        data.BP_MoveTargetY = y
        data.BP_MoveTargetZ = z
        data.BP_StateVersion = math.floor(tonumber(data.BP_StateVersion) or 0) + 1
        if persistNestSlotBinding then
            persistNestSlotBinding(zombie, nil, nil, true)
        end
    end
    return changed
end

local function clearMoveTarget(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local data = ensureVolatileIdentity(zombie)
    if not data then return false end
    local changed = data.BP_MoveTargetX ~= nil or data.BP_MoveTargetY ~= nil
        or data.BP_MoveTargetZ ~= nil
    if changed then
        data.BP_MoveTargetX = nil
        data.BP_MoveTargetY = nil
        data.BP_MoveTargetZ = nil
        data.BP_StateVersion = math.floor(tonumber(data.BP_StateVersion) or 0) + 1
        if persistNestSlotBinding then
            persistNestSlotBinding(zombie, nil, nil, true)
        end
    end
    return changed
end

local function publishVolatile(zombie, changed)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local data = zombie and zombie:getModData() or nil
    if changed and sendVolatileState
        and not (data and data.BP_VirtualizedReplacementPending == true) then
        sendVolatileState(zombie)
    end
end

local function mergeMissingNestState(target, source)
    if not target or not source or target == source then return target end
    target.slots = target.slots or {}

    for key, value in pairs(source) do
        if key == "slots" and type(value) == "table" then
            for slotKey, sourceSlot in pairs(value) do
                local targetSlot = target.slots[slotKey]
                if not targetSlot then
                    target.slots[slotKey] = sourceSlot
                elseif type(targetSlot) == "table" and type(sourceSlot) == "table" then
                    for field, fieldValue in pairs(sourceSlot) do
                        if targetSlot[field] == nil then targetSlot[field] = fieldValue end
                    end
                end
            end
        elseif target[key] == nil then
            target[key] = value
        end
    end
    return target
end

local function migrateLegacyNestState(root, nest, stableId)
    if migratedLegacyNestStateIds[stableId] == true then return end
    local aliases = {}
    if nest.legacyId ~= nil then aliases[#aliases + 1] = nest.legacyId end
    for _, legacyId in ipairs(nest.legacyIds or {}) do
        aliases[#aliases + 1] = legacyId
    end

    for _, alias in ipairs(aliases) do
        local legacyKey = tostring(alias)
        if legacyKey ~= stableId and root.nests[legacyKey] then
            if not root.nests[stableId] then
                root.nests[stableId] = root.nests[legacyKey]
            else
                mergeMissingNestState(root.nests[stableId], root.nests[legacyKey])
            end
            root.nests[legacyKey] = nil
        end
    end
    migratedLegacyNestStateIds[stableId] = true
end

local function getExistingNestState(nest)
    if not nest or nest.id == nil then return nil end
    local root = getState()
    local id = BP.GetStableNestId and BP.GetStableNestId(nest.id) or tostring(nest.id)
    id = id or tostring(nest.id)
    migrateLegacyNestState(root, nest, id)
    local nestState = root.nests[id]
    if nestState then nestState.slots = nestState.slots or {} end
    return nestState
end

local function getNestState(nest)
    local nestState = getExistingNestState(nest)
    if nestState then return nestState end
    local root = getState()
    local id = BP.GetStableNestId and BP.GetStableNestId(nest.id) or tostring(nest.id)
    id = id or tostring(nest.id)
    root.nests[id] = { slots = {} }
    return root.nests[id]
end

local function getSlotState(nest, slot)
    local nestState = getNestState(nest)
    local key = tostring(slot)
    nestState.slots[key] = nestState.slots[key] or {}
    return nestState.slots[key]
end

local function suspendNestSlotForLimit(nest, slot)
    slot = tonumber(slot)
    if not nest or not slot or slot < 1 then return end
    local slotState = getSlotState(nest, slot)
    slotState.spawned = false
    slotState.lastSeenAt = nil
    slotState.respawnAt = nil
    slotState.recoveryPending = nil
    slotState.recoveryDespawnedAt = nil
    slotState.recoveryArmed = nil
    slotState.limitSuspended = true
    slotState.limitSuspendedAt = BP.GetWorldHour()
    clearNestSlotBinding(slotState)

    if nestSlotRecoveryKey then
        local nestId = BP.GetStableNestId(nest.id) or tostring(nest.id)
        local key = nestSlotRecoveryKey(nestId, slot)
        pendingNestSlotRecoveries[key] = nil
        legacyUnboundSlotFirstSeen[key] = nil
    end
end

local function clearInactiveNestRetirementMarker(data)
    if not data then return end
    data.BP_InactiveNestRetirementCandidate = nil
    data.BP_InactiveNestId = nil
    data.BP_InactiveNestSlot = nil
end

queueInactiveNestRetirement = function(zombie, nest, slot, virtualized)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie) then
        return false
    end
    local data = zombie:getModData()
    nest = nest or (data and BP.GetNestById(data.BP_NestId))
    slot = tonumber(slot) or (data and tonumber(data.BP_Slot))
    if not nest or not slot or isNestActive(nest) then return false end

    pendingInactiveNestRetirements[zombie] = {
        nestId = BP.GetStableNestId(nest.id) or tostring(nest.id),
        slot = slot,
        virtualized = virtualized == true,
        outfitId = virtualized == true and getPersistentOutfitBindingId(zombie) or nil,
    }
    if data then
        data.BP_InactiveNestRetirementCandidate = true
        data.BP_InactiveNestId = BP.GetStableNestId(nest.id) or tostring(nest.id)
        data.BP_InactiveNestSlot = slot
    end
    if virtualized == true and holdVirtualizedRecoveryCandidate then
        holdVirtualizedRecoveryCandidate(zombie)
    end
    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)
    return true
end

local bindingFieldNames = {
    "bindingVersion",
    "bindingPersistentOutfitId",
    "bindingRawPersistentOutfitId",
    "bindingX",
    "bindingY",
    "bindingZ",
    "bindingGeneration",
    "bindingStateVersion",
    "bindingState",
    "bindingHealth",
    "bindingUpdatedAt",
}

local function getRawPersistentOutfitId(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or not zombie.getPersistentOutfitID then return nil end
    local raw
    local ok = pcall(function()
        raw = tonumber(zombie:getPersistentOutfitID())
    end)
    if not ok or not raw or raw == 0 or raw ~= math.floor(raw) then return nil end
    return raw
end

-- Bit 15 of PersistentOutfitID is the mutable "hat fallen" flag. Clear it
-- before matching so losing headwear cannot sever a durable nest binding.
-- Keep the sign/female bit and every other outfit/seed bit unchanged.
local function normalizePersistentOutfitId(raw)
    raw = tonumber(raw)
    if not raw or raw == 0 or raw ~= math.floor(raw) then return nil end
    local lowWord = raw % 65536
    if lowWord >= 32768 then raw = raw - 32768 end
    return raw
end

getPersistentOutfitBindingId = function(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    return normalizePersistentOutfitId(getRawPersistentOutfitId(zombie))
end

clearNestSlotBinding = function(slotState)
    if not slotState then return end
    for _, field in ipairs(bindingFieldNames) do slotState[field] = nil end
end

-- B42's population virtualizer preserves only the persistent outfit ID and a
-- few vanilla flags. Keep the authoritative nest identity outside IsoZombie
-- modData so a materialized BP_Volatile appearance can be tied back to exactly
-- one occupied slot after chunk unload or a dedicated-server restart.
persistNestSlotBinding = function(zombie, nest, slot, force)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie) then
        return false
    end
    local data = zombie:getModData()
    if not data or data.BP_IsVolatile ~= true or data.BP_Removing == true then
        return false
    end
    if data.BP_DeferNestBinding == true then return false end

    nest = nest or BP.GetNestById(data.BP_NestId)
    slot = tonumber(slot) or tonumber(data.BP_Slot)
    if not nest or not slot or not isNestActive(nest) then return false end

    local stableNestId = BP.GetStableNestId
        and BP.GetStableNestId(nest.id) or tostring(nest.id)
    if not stableNestId
        or tostring(data.BP_NestId or "") ~= tostring(stableNestId)
        or slot < 1 then return false end

    local rawOutfitId = getRawPersistentOutfitId(zombie)
    local outfitId = normalizePersistentOutfitId(rawOutfitId)
    if not outfitId then return false end

    local slotState = getSlotState(nest, slot)
    local x, y, z = tonumber(zombie:getX()), tonumber(zombie:getY()), tonumber(zombie:getZ())
    if not x or not y or not z then return false end
    local health = nil
    pcall(function() health = tonumber(zombie:getHealth()) end)
    if not health or health <= 0 then health = nil end
    if not health then health = tonumber(slotState.bindingHealth) end
    local changed = force == true
        or tonumber(slotState.bindingVersion) ~= NEST_SLOT_BINDING_VERSION
        or tonumber(slotState.bindingPersistentOutfitId) ~= outfitId
        or tonumber(slotState.bindingRawPersistentOutfitId) ~= rawOutfitId
        or tonumber(slotState.bindingGeneration) ~= tonumber(data.BP_Generation)
        or tonumber(slotState.bindingStateVersion) ~= tonumber(data.BP_StateVersion)
        or tostring(slotState.bindingState or "") ~= tostring(data.BP_State or "")
        or (health and math.abs((tonumber(slotState.bindingHealth) or health) - health) > 0.0001)
        or math.abs((tonumber(slotState.bindingX) or x) - x) > 0.1
        or math.abs((tonumber(slotState.bindingY) or y) - y) > 0.1
        or math.abs((tonumber(slotState.bindingZ) or z) - z) > 0.1
    if not changed then return false end

    slotState.bindingVersion = NEST_SLOT_BINDING_VERSION
    slotState.bindingPersistentOutfitId = outfitId
    slotState.bindingRawPersistentOutfitId = rawOutfitId
    slotState.bindingX = x
    slotState.bindingY = y
    slotState.bindingZ = z
    slotState.bindingGeneration = tonumber(data.BP_Generation)
    slotState.bindingStateVersion = math.max(
        1, math.floor(tonumber(data.BP_StateVersion) or 1)
    )
    slotState.bindingState = tostring(data.BP_State or "")
    slotState.bindingHealth = health
    slotState.bindingUpdatedAt = BP.GetWorldHour()
    return true
end

local function getAssignedSleepSpot(nest, slot)
    if not nest or not slot then return nil end
    local slotState = getSlotState(nest, slot)
    if slotState.sleepX and slotState.sleepY and slotState.sleepZ then
        return {
            x = math.floor(tonumber(slotState.sleepX) or 0),
            y = math.floor(tonumber(slotState.sleepY) or 0),
            z = math.floor(tonumber(slotState.sleepZ) or 0),
        }
    end
    return BP.GetSleepSpot(nest, slot)
end

local function isSquareInsideNest(nest, spot, square)
    if not nest or not spot or not square then return false end
    local cell = getCell()
    local homeSquare = cell and cell:getGridSquare(spot.x, spot.y, spot.z) or nil
    if not homeSquare or square:isOutside() then return false end

    local homeBuilding = homeSquare:getBuilding()
    if homeBuilding then
        return square:getBuilding() == homeBuilding
    end

    local homeRoom = homeSquare:getRoom()
    if homeRoom then
        return square:getRoom() == homeRoom
    end

    local radius = math.max(1, tonumber(nest.sleepRadius) or 4)
    return square:getZ() == spot.z
        and BP.Distance2D(square:getX(), square:getY(), spot.x, spot.y) <= radius
end

local function isObjectInsideNest(nest, spot, object)
    if not object or not object.getCurrentSquare then return false end
    return isSquareInsideNest(nest, spot, object:getCurrentSquare())
end

-- A radius-only/outdoor nest is not daylight shelter. Fail closed when the
-- current square is unloaded; never let a saved sleeper roam in daylight.
local function hasDaylightShelter(zombie)
    return BP.HasSunShelter(zombie)
end

local function getPlayers()
    local result = {}

    if isServer() and getOnlinePlayers then
        local players = getOnlinePlayers()
        for i = 0, players:size() - 1 do
            result[#result + 1] = players:get(i)
        end
    else
        local player = getPlayer and getPlayer() or nil
        if player then result[1] = player end
    end

    return result
end

local function nearestPlayer(zombie, maxDistance)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local nearest
    local nearestDistance = maxDistance or math.huge

    for _, player in ipairs(getPlayers()) do
        if player and not player:isDead() and player:getZ() == zombie:getZ() then
            local distance = BP.Distance2D(zombie:getX(), zombie:getY(), player:getX(), player:getY())
            if distance <= nearestDistance then
                nearest = player
                nearestDistance = distance
            end
        end
    end

    return nearest, nearestDistance
end

local function nearestPlayerInsideNest(zombie, nest, spot, maxDistance)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local nearest
    local nearestDistance = maxDistance or math.huge

    for _, player in ipairs(getPlayers()) do
        if player and not player:isDead() and player:getZ() == zombie:getZ()
            and isObjectInsideNest(nest, spot, player) then
            local distance = BP.Distance2D(zombie:getX(), zombie:getY(), player:getX(), player:getY())
            if distance <= nearestDistance then
                nearest = player
                nearestDistance = distance
            end
        end
    end

    return nearest, nearestDistance
end

local function isType(object, className)
    if not object or not instanceof then return false end
    local ok, result = pcall(instanceof, object, className)
    return ok and result == true
end

local function wakeVolatile(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    BP.ClearZombieAttackOverrides(zombie)
    local data = zombie and zombie:getModData() or nil
    if data then data.BP_DayAttackCancelLatched = nil end
    pcall(function() zombie:setFakeDead(false) end)
    pcall(function() zombie:setKnockedDown(false) end)
    pcall(function() zombie:setUseless(false) end)
    pcall(function() zombie:setVariable("BP_Sleeping", false) end)
    pcall(function() zombie:setVariable("ReactUV", false) end)
    BP.ApplyVolatileLore(zombie, true)
end

local function applyConfiguredVolatileHealth(zombie, data, force)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or not data then return false end

    local config = BP.GetConfig()
    local healthVersion = math.floor(tonumber(config.VolatileLoreVersion) or 1)
    local health = math.max(0.1, math.min(
        BP.MaxNetworkVolatileHealth or 32.0,
        tonumber(config.VolatileHealth) or 12.0
    ))

    local previousTarget = tonumber(data.BP_HealthTarget)
    if force ~= true and previousTarget == health then
        -- The target is a configuration marker, not a regeneration request.
        -- Updating only the version avoids reading or rewriting combat health.
        data.BP_HealthVersion = healthVersion
        return false
    end

    -- Migrate Volatiles created by 1.2.0 without healing ones that have already
    -- taken damage at the unchanged default health. A non-default Sandbox value
    -- is still applied immediately.
    if force ~= true and data.BP_HealthTarget == nil
        and tonumber(data.BP_HealthVersion) == healthVersion
        and health == 12.0 then
        data.BP_HealthTarget = health
        return false
    end

    local currentHealth
    pcall(function() currentHealth = tonumber(zombie:getHealth()) end)
    if force ~= true and currentHealth and currentHealth <= 0 then return false end

    -- A live Volatile that was already damaged must not be healed merely
    -- because a config/lore key was refreshed. A lower configured health may
    -- still clamp the current value, while an increase applies only to an
    -- undamaged Volatile.
    if force ~= true and previousTarget and currentHealth and currentHealth > 0
        and currentHealth < previousTarget - 0.0001 then
        local changed = false
        if health < currentHealth then
            changed = pcall(function() zombie:setHealth(health) end)
        end
        data.BP_HealthTarget = health
        data.BP_HealthVersion = healthVersion
        return changed
    end
    if force ~= true and previousTarget and not currentHealth then return false end

    local ok = pcall(function() zombie:setHealth(health) end)
    if ok then
        data.BP_HealthTarget = health
        data.BP_HealthVersion = healthVersion
    end
    return ok
end

local function beginVolatileSpawnInitialization(data)
    if not data then return end
    data.BP_SpawnInitializing = true
    data.BP_SpawnStabilized = nil
    data.BP_SpawnWasHit = nil
    data.BP_SpawnInitUntilReal = commandNowMilliseconds()
        + SPAWN_INITIALIZATION_GRACE_MS
end

local function stabilizeNewVolatile(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return false end
    local data = zombie:getModData()
    if not data then return false end

    pcall(function() zombie:setFakeDead(false) end)
    pcall(function() zombie:setKnockedDown(false) end)
    pcall(function() zombie:setCrawler(false) end)
    pcall(function() zombie:setCanWalk(true) end)
    pcall(function() zombie:setOnFloor(false) end)
    pcall(function() zombie:setFallOnFront(false) end)
    applyConfiguredVolatileHealth(zombie, data, true)

    local dead = true
    local health = 0
    pcall(function()
        dead = zombie:isDead() == true
        health = tonumber(zombie:getHealth()) or 0
    end)
    local alive = not dead and health > 0
    if alive then data.BP_SpawnStabilized = true end
    return alive
end

local function discardFailedVolatileSpawn(zombie, preserveNestBinding)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return end
    invalidateVolatileUpdateRuntime(zombie)
    local data = zombie:getModData()
    if data then
        data.BP_Removing = true
        local nest = BP.GetNestById(data.BP_NestId)
        local slot = tonumber(data.BP_Slot)
        if preserveNestBinding ~= true and nest and slot and clearNestSlotBinding then
            local slotState = getSlotState(nest, slot)
            -- A factory recovery is initialized while the old materialized
            -- candidate still owns the durable binding. Never erase that old
            -- binding when the new factory object fails before commit.
            if tonumber(slotState.bindingGeneration)
                == tonumber(data.BP_Generation) then
                clearNestSlotBinding(slotState)
            end
        end
    end
    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)
    pcall(function() zombie:removeFromWorld() end)
    pcall(function() zombie:removeFromSquare() end)
end

local function hasCompleteVolatileAppearance(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    return BP.HasCompleteVolatileAppearance
        and BP.HasCompleteVolatileAppearance(zombie) == true
end

local function tryApplyVolatileAppearance(zombie, data)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or not data then return false end
    if hasCompleteVolatileAppearance(zombie) then
        data.BP_AppearanceApplied = true
        return true
    end

    -- The named outfit or its clothing item may still be loading. Never record
    -- success merely because the Java calls did not throw.
    data.BP_AppearanceApplied = nil
    pcall(function() zombie:dressInNamedOutfit(BP.Outfit) end)
    pcall(function() zombie:resetModelNextFrame() end)
    if hasCompleteVolatileAppearance(zombie) then
        data.BP_AppearanceApplied = true
        return true
    end
    return false
end

local function applyVolatile(zombie, nest, slot, newlySpawned)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return nil end

    local data = zombie:getModData()

    data.BP_IsVolatile = true
    data.BP_NestId = (BP.GetStableNestId and BP.GetStableNestId(nest.id)) or tostring(nest.id)
    data.BP_Slot = tonumber(slot)
    ensureVolatileIdentity(zombie)

    tryApplyVolatileAppearance(zombie, data)

    BP.ApplyVolatileLore(zombie, false)
    applyConfiguredVolatileHealth(zombie, data, newlySpawned == true)
    persistNestSlotBinding(zombie, nest, slot, true)

    return zombie
end

local function isVolatileSpawnSquareFree(spot)
    local cell = getCell()
    local square = cell and spot
        and cell:getGridSquare(spot.x, spot.y, spot.z) or nil
    if not square then return false end
    local ok, free = pcall(function() return square:isFree(false) end)
    return ok and free == true
end

local function spawnVolatile(nest, slot, spot)
    if not isNestActive(nest) or not isVolatileSpawnSquareFree(spot) then
        return nil
    end

    local list = BP.SpawnVolatileInOutfit(spot.x, spot.y, spot.z, 0)
    local spawned = list and list:size() > 0 and list:get(0) or nil

    if not spawned or BP.IsForeignActor(spawned) then return nil end

    local data = spawned:getModData()
    beginVolatileSpawnInitialization(data)
    applyVolatile(spawned, nest, slot, true)
    if not stabilizeNewVolatile(spawned) then
        discardFailedVolatileSpawn(spawned)
        return nil
    end
    local slotState = getSlotState(nest, slot)
    slotState.spawned = true
    slotState.lastSeenAt = BP.GetWorldHour()
    slotState.respawnAt = nil
    slotState.recoveryPending = nil
    slotState.recoveryDespawnedAt = nil
    slotState.recoveryArmed = nil
    slotState.limitSuspended = nil
    BP.Debug("Spawned Volatile for " .. tostring(nest.id) .. " slot " .. tostring(slot))
    return spawned
end

local function debugSpawnDirection(player)
    local direction = player and player:getDir() or nil
    if direction == IsoDirections.N then return 0, -1 end
    if direction == IsoDirections.NE then return 1, -1 end
    if direction == IsoDirections.E then return 1, 0 end
    if direction == IsoDirections.SE then return 1, 1 end
    if direction == IsoDirections.S then return 0, 1 end
    if direction == IsoDirections.SW then return -1, 1 end
    if direction == IsoDirections.W then return -1, 0 end
    if direction == IsoDirections.NW then return -1, -1 end
    return 0, 1
end

local function isDebugSpawnSquare(square)
    if not square then return false end
    local ok, valid = pcall(function()
        return square:TreatAsSolidFloor()
            and not square:isSolid()
            and not square:isSolidTrans()
    end)
    return ok and valid == true
end

local function collectDebugSpawnSquares(player)
    local cell = getCell()
    if not cell or not player then return {} end

    local directionX, directionY = debugSpawnDirection(player)
    local centerX = math.floor(player:getX()) + (directionX * 5)
    local centerY = math.floor(player:getY()) + (directionY * 5)
    local z = math.floor(player:getZ())
    local squares = {}

    -- Start at the square exactly five tiles ahead, then fill the surrounding
    -- two-tile area so debug-spawned Volatiles do not occupy one point.
    for radius = 0, 2 do
        for offsetY = -radius, radius do
            for offsetX = -radius, radius do
                if radius == 0
                    or math.abs(offsetX) == radius
                    or math.abs(offsetY) == radius then
                    local square = cell:getGridSquare(centerX + offsetX, centerY + offsetY, z)
                    if isDebugSpawnSquare(square) then
                        squares[#squares + 1] = square
                    end
                end
            end
        end
    end

    return squares
end

local function spawnDebugVolatiles(player, requestedCount)
    if not player or player:isDead() then return 0 end

    local count = math.max(1, math.min(2, math.floor(tonumber(requestedCount) or 2)))
    local squares = collectDebugSpawnSquares(player)
    if #squares == 0 then return 0 end

    local spawnedCount = 0
    local attempts = 0
    local maximumAttempts = count * 4
    while spawnedCount < count and attempts < maximumAttempts do
        attempts = attempts + 1
        local square = squares[((attempts - 1) % #squares) + 1]
        local list = BP.SpawnVolatileInOutfit(
            square:getX(), square:getY(), square:getZ(), 0
        )
        local zombie = list and list:size() > 0 and list:get(0) or nil
        if zombie and not BP.IsForeignActor(zombie) then
            local data = zombie:getModData()
            beginVolatileSpawnInitialization(data)
            data.BP_IsVolatile = true
            data.BP_DebugSpawn = true
            -- Debug Volatiles have no nest, so they must use the same dawn
            -- escape/despawn lifecycle as naturally converted Volatiles.
            data.BP_Ambient = true
            data.BP_NestId = nil
            data.BP_Slot = nil
            data.BP_AppearanceApplied = nil
            tryApplyVolatileAppearance(zombie, data)
            data.BP_SpawnedAt = BP.GetWorldHour()
            ensureVolatileIdentity(zombie)
            setVolatileState(zombie, "ambient-night", true)
            wakeVolatile(zombie)
            if stabilizeNewVolatile(zombie) then
                if sendVolatileState then sendVolatileState(zombie) end
                spawnedCount = spawnedCount + 1
            else
                discardFailedVolatileSpawn(zombie)
            end
        end
    end

    BP.Debug("Debug-spawned " .. tostring(spawnedCount) .. " Volatiles")
    return spawnedCount
end

BP.DebugSpawnVolatiles = spawnDebugVolatiles

local function findOutdoorTarget(nest, spot)
    local cell = getCell()
    if not cell or not spot then return nil end

    local radius = math.max(10, math.floor(tonumber(nest.roamRadius) or tonumber(BP.GetConfig().RoamRadius) or 55))
    local minRadius = math.min(10, radius)

    for _ = 1, 40 do
        local angle = (ZombRand(10000) / 10000) * math.pi * 2
        local distance = ZombRand(minRadius, radius + 1)
        local x = math.floor(spot.x + math.cos(angle) * distance)
        local y = math.floor(spot.y + math.sin(angle) * distance)
        local square = cell:getGridSquare(x, y, spot.z)
        if square and square:getRoom() == nil then
            return { x = x, y = y, z = spot.z }
        end
    end

    return nil
end

local function clearDayMovementTracking(data)
    if not data then return end
    data.BP_DayReturnStartedAt = nil
    data.BP_DayReturnLastProgressAt = nil
    data.BP_DayReturnBestDistance = nil
    data.BP_NextReturnPathAt = nil
    data.BP_DayEscapeStartedAt = nil
    data.BP_DayEscapeOriginX = nil
    data.BP_DayEscapeOriginY = nil
    data.BP_NextDayEscapePathAt = nil
    data.BP_DayAttackCancelLatched = nil
end

local function putToSleep(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local data = zombie:getModData()
    local stateChanged = setVolatileState(zombie, "sleeping")
    local targetChanged = clearMoveTarget(zombie)

    -- B42 ragdoll/fake-dead physics can violently deform custom skinned FBX models.
    -- Keep sleepers dormant through AI state only and repair older saved Volatiles once.
    if data.BP_SafeSleepApplied ~= true then
        pcall(function() zombie:setFakeDead(false) end)
        pcall(function() zombie:setKnockedDown(false) end)
        data.BP_SafeSleepApplied = true
    end

    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)
    BP.CancelZombieAttack(zombie, stateChanged)
    pcall(function() zombie:setPath2(nil) end)
    pcall(function() zombie:getPathFindBehavior2():reset() end)
    pcall(function() zombie:setVariable("ReactUV", false) end)
    pcall(function() zombie:setVariable("BP_Sleeping", true) end)
    pcall(function() zombie:setUseless(true) end)
    data.BP_AlertUntil = nil
    data.BP_LastConfirmedTargetAt = nil
    data.BP_LastSoundX = nil
    data.BP_LastSoundY = nil
    data.BP_LastSoundZ = nil
    clearDayMovementTracking(data)
    publishVolatile(zombie, stateChanged or targetChanged)
end

local function suppressDayAggression(zombie, resetState)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() then return end
    local data = zombie:getModData()
    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)

    -- B42 can leave isZombieAttacking true for several updates after dawn.
    -- Calling setDefaultState on every one of those updates erases the return
    -- path and freezes the zombie in place. Cancel once on the state change,
    -- then once for each genuinely new attack episode.
    local attacking = BP.IsZombieAttacking(zombie)
    local shouldCancel = resetState == true
        or (attacking and data.BP_DayAttackCancelLatched ~= true)
    if shouldCancel then
        BP.CancelZombieAttack(zombie, true, true)
        data.BP_DayAttackCancelLatched = true
    elseif not attacking then
        data.BP_DayAttackCancelLatched = nil
    end

    pcall(function() zombie:setTarget(nil) end)
    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setVariable("ReactUV", false) end)
    pcall(function() zombie:setVariable("BP_Sleeping", false) end)
    -- Like UV flee, the direct PathFindState can move while useless. Keep
    -- vanilla sight/WalkToward AI disabled so it cannot replace the sprint path.
    pcall(function() zombie:setUseless(true) end)
end

local function anyPlayerNearSpot(spot, maximumDistance)
    if not spot then return false end
    maximumDistance = math.max(1, tonumber(maximumDistance) or 35)
    for _, player in ipairs(getPlayers()) do
        if player and not player:isDead()
            and BP.Distance2D(player:getX(), player:getY(), spot.x, spot.y) <= maximumDistance then
            return true
        end
    end
    return false
end

local function retireNestVolatileForRecovery(zombie, nest, slot, spot, now)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or not nest or not slot or not spot then return false end
    local data = zombie:getModData()
    if data.BP_Removing == true then return true end
    data.BP_Removing = true
    invalidateVolatileUpdateRuntime(zombie)

    local slotState = getSlotState(nest, slot)
    slotState.spawned = false
    slotState.lastSeenAt = nil
    slotState.respawnAt = nil
    slotState.recoveryPending = true
    slotState.recoveryDespawnedAt = now
    slotState.recoveryArmed = nil
    clearNestSlotBinding(slotState)
    -- Preserve the exact assigned position so recovery never rerolls the nest.
    slotState.sleepX = spot.x
    slotState.sleepY = spot.y
    slotState.sleepZ = spot.z

    if sendVolatileRemoval then sendVolatileRemoval(zombie) end
    suppressDayAggression(zombie, true)
    pcall(function() zombie:removeFromWorld() end)
    pcall(function() zombie:removeFromSquare() end)
    BP.Debug("Retired stuck daytime Volatile for " .. tostring(nest.id)
        .. " slot " .. tostring(slot))
    return true
end

local function chooseDayEscapeTarget(zombie, spot)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local config = BP.GetConfig()
    local player = nearestPlayer(zombie, math.huge)
    local dx, dy
    if player then
        dx = zombie:getX() - player:getX()
        dy = zombie:getY() - player:getY()
    else
        dx = zombie:getX() - spot.x
        dy = zombie:getY() - spot.y
    end

    local length = math.sqrt((dx * dx) + (dy * dy))
    if length < 0.01 then
        local angle = (ZombRand(10000) / 10000) * math.pi * 2
        dx, dy, length = math.cos(angle), math.sin(angle), 1
    end

    -- A small random bend prevents several nest members from selecting the same
    -- escape line while keeping every route directed away from the player/home.
    local baseAngle = math.atan2(dy, dx)
    local bend = ((ZombRand(10000) / 10000) - 0.5) * 0.7
    local angle = baseAngle + bend
    local distance = math.max(20, tonumber(config.DayEscapeDistance) or 50)
    return zombie:getX() + math.cos(angle) * distance,
        zombie:getY() + math.sin(angle) * distance,
        zombie:getZ()
end

local function driveDayEscape(zombie, nest, slot, spot, now)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() then return "removed" end
    if hasDaylightShelter(zombie) then
        putToSleep(zombie)
        return "sleeping"
    end
    local data = zombie:getModData()
    local config = BP.GetConfig()
    local stateChanged = setVolatileState(zombie, "day-escaping")
    if stateChanged then
        clearDayMovementTracking(data)
        data.BP_DayEscapeStartedAt = now
        data.BP_DayEscapeOriginX = zombie:getX()
        data.BP_DayEscapeOriginY = zombie:getY()
    end
    data.BP_DayEscapeStartedAt = tonumber(data.BP_DayEscapeStartedAt) or now
    data.BP_DayEscapeOriginX = tonumber(data.BP_DayEscapeOriginX) or zombie:getX()
    data.BP_DayEscapeOriginY = tonumber(data.BP_DayEscapeOriginY) or zombie:getY()
    suppressDayAggression(zombie, stateChanged)

    -- Daylight escape no longer virtualizes a living creature. It must reach
    -- physical shelter or die through the native sunlight damage path.

    local retargetHours = math.max(
        0.003, (tonumber(config.DayEscapeRetargetMinutes) or 1) / 60
    )
    local targetChanged = false
    if (tonumber(data.BP_NextDayEscapePathAt) or 0) <= now then
        local shelter = BP.FindSunShelter(zombie) or spot
        local targetX, targetY, targetZ = shelter.x, shelter.y, shelter.z
        targetChanged = setMoveTarget(zombie, targetX, targetY, targetZ)
        BP.DriveVolatileMovement(zombie, targetX, targetY, targetZ)
        data.BP_NextDayEscapePathAt = now + retargetHours
    end
    publishVolatile(zombie, stateChanged or targetChanged)
    return "escaping"
end

local function returnVolatileToNest(zombie, nest, slot, spot)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or not nest or not slot or not spot then return end
    local data = zombie:getModData()
    local now = BP.GetWorldHour()
    if data.BP_State == "day-escaping" then
        return driveDayEscape(zombie, nest, slot, spot, now)
    end
    if data.BP_State == "uv" or data.BP_UVUntil then
        BP.ReleaseUVFlee(zombie)
    end
    local previousState = data.BP_State
    pcall(function() zombie:faceLocation(spot.x + 0.5, spot.y + 0.5) end)
    local stateChanged = setVolatileState(zombie, "returning")
    if previousState ~= "returning" then
        wakeVolatile(zombie)
    end
    suppressDayAggression(zombie, stateChanged)
    local targetChanged = setMoveTarget(zombie, spot.x, spot.y, spot.z)
    data.BP_AlertUntil = nil
    data.BP_LastConfirmedTargetAt = nil
    data.BP_LastSoundX = nil
    data.BP_LastSoundY = nil
    data.BP_LastSoundZ = nil
    local config = BP.GetConfig()
    local distanceHome = BP.Distance2D(zombie:getX(), zombie:getY(), spot.x, spot.y)
    if stateChanged or not tonumber(data.BP_DayReturnStartedAt) then
        data.BP_DayReturnStartedAt = now
        data.BP_DayReturnLastProgressAt = now
        data.BP_DayReturnBestDistance = distanceHome
    else
        local bestDistance = tonumber(data.BP_DayReturnBestDistance) or distanceHome
        local progressTiles = math.max(0.25, tonumber(config.DayReturnProgressTiles) or 0.75)
        if distanceHome <= bestDistance - progressTiles then
            data.BP_DayReturnBestDistance = distanceHome
            data.BP_DayReturnLastProgressAt = now
        end
    end

    local stuckHours = math.max(0.01, (tonumber(config.DayReturnStuckMinutes) or 5) / 60)
    local maximumHours = math.max(stuckHours, (tonumber(config.DayReturnMaximumMinutes) or 20) / 60)
    local sinceProgress = now - (tonumber(data.BP_DayReturnLastProgressAt) or now)
    local returnAge = now - (tonumber(data.BP_DayReturnStartedAt) or now)
    if sinceProgress >= stuckHours or returnAge >= maximumHours then
        return driveDayEscape(zombie, nest, slot, spot, now)
    end

    local repathHours = math.max(
        0.003, (tonumber(config.DayReturnRepathMinutes) or 0.5) / 60
    )
    if (tonumber(data.BP_NextReturnPathAt) or 0) <= now then
        BP.DriveVolatileMovement(zombie, spot.x, spot.y, spot.z)
        data.BP_NextReturnPathAt = now + repathHours
    end
    publishVolatile(zombie, stateChanged or targetChanged)
    return "returning"
end

local function alertVolatile(zombie, now, player, soundX, soundY, soundZ)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() then return end

    local data = zombie:getModData()
    wakeVolatile(zombie)
    local stateChanged = setVolatileState(zombie, "alert")
    local targetChanged = false
    data.BP_AlertUntil = now + (tonumber(BP.GetConfig().DayAlertHours) or 0.5)
    data.BP_LastConfirmedTargetAt = now

    if soundX and soundY and soundZ then
        data.BP_LastSoundX = soundX
        data.BP_LastSoundY = soundY
        data.BP_LastSoundZ = soundZ
    end

    if player and not player:isDead() then
        targetChanged = clearMoveTarget(zombie)
        pcall(function() zombie:setTarget(player) end)
    elseif soundX and soundY and soundZ then
        targetChanged = setMoveTarget(zombie, soundX, soundY, soundZ)
        BP.PathZombieTo(zombie, soundX, soundY, soundZ)
    end
    publishVolatile(zombie, stateChanged or targetChanged)
end

local function onWorldSound(x, y, z, radius, volume, source)
    if BP.IsNight() then return end

    x = tonumber(x)
    y = tonumber(y)
    z = tonumber(z)
    radius = tonumber(radius)
    if not x or not y or not z or not radius or radius <= 0 then return end

    -- Only sounds explicitly emitted by a player may wake a sleeping Volatile.
    -- Alarms, ambient/world sounds, animals and other zombies are ignored.
    local sourcePlayer = isType(source, "IsoPlayer") and source or nil
    if not sourcePlayer or sourcePlayer:isDead() then return end

    -- B42 can retain the player as the owner of a triggered world source (for
    -- example a building alarm). A genuine player action emits from the
    -- player's current position; reject sounds coming from elsewhere.
    local sourceTolerance = tonumber(BP.GetConfig().PlayerSoundSourceTolerance) or 2.5
    if sourcePlayer:getZ() ~= z
        or BP.Distance2D(sourcePlayer:getX(), sourcePlayer:getY(), x, y) > sourceTolerance then
        return
    end

    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return end

    local now = BP.GetWorldHour()
    local config = BP.GetConfig()
    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if BP.IsVolatile(zombie) and not zombie:isDead() and zombie:getZ() == z then
            local data = zombie:getModData()
            if data.BP_State == "sleeping" then
                local nest = BP.GetNestById(data.BP_NestId)
                if nest then
                    local spot = getAssignedSleepSpot(nest, tonumber(data.BP_Slot))
                    local soundSquare = getCell():getGridSquare(math.floor(x), math.floor(y), math.floor(z))
                    if spot and isObjectInsideNest(nest, spot, zombie)
                        and isObjectInsideNest(nest, spot, sourcePlayer)
                        and isSquareInsideNest(nest, spot, soundSquare) then
                        local multiplier = tonumber(nest.noiseWakeMultiplier)
                            or tonumber(config.NoiseWakeMultiplier) or 1.0
                        local maximum = tonumber(nest.noiseWakeMaxRadius)
                            or tonumber(config.NoiseWakeMaxRadius) or 30
                        local wakeDistance = math.min(math.max(0, radius * multiplier), maximum)
                        local distance = BP.Distance2D(zombie:getX(), zombie:getY(), x, y)

                        if distance <= wakeDistance then
                            alertVolatile(zombie, now, sourcePlayer, x, y, z)
                        end
                    end
                end
            end
        end
    end
end

local function refreshUVExposure(zombie, now, isNightNow)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not BP.IsUVMechanicsEnabled() or not zombie then return false end
    -- Dawn always wins over artificial UV so nest Volatiles can start their
    -- authoritative return-home transition at 06:00.
    if isNightNow == nil then isNightNow = BP.IsNight() end
    if not isNightNow then return false end
    local data = zombie:getModData()
    if not data then return false end
    if data.BP_State == "uv" and BP.HasReachedUVTarget(zombie, 2.5) then
        data.BP_UVUntil = nil
        return false
    end
    if (tonumber(data.BP_UVUntil) or 0) > now then return true end
    if data.BP_State ~= "uv" then return false end

    local light = BP.GetStoredUVLight(zombie, 1)
    if not light then return false end

    local lightX = light:getX()
    local lightY = light:getY()
    local lightZ = light:getZ()
    local reacted = BP.FleeFromUV(zombie, lightX, lightY, lightZ)
    if not reacted then
        -- A blocked/missing path must not turn an active UV field into an attack
        -- window. Keep the barrier and retry when the guarded lease expires.
        data.BP_State = "uv"
        data.BP_UVUntil = now + BP.GetUVFleeDurationHours()
        data.BP_UVLightX = lightX
        data.BP_UVLightY = lightY
        data.BP_UVLightZ = lightZ
        data.BP_NextUVDriveAt = nil
        BP.HoldUVGuard(zombie, false)
    end

    data.BP_LastUVReport = now
        + (tonumber(BP.GetConfig().UVReportCooldownHours) or 0.004)
    if reacted then data.BP_NextUVDriveAt = now + 0.003 end
    setVolatileState(zombie, "uv", true)
    if sendVolatileState then sendVolatileState(zombie) end
    return true, reacted == true
end

local function clearDisabledUVStates()
    if BP.IsUVMechanicsEnabled() then return 0 end
    local cell = getCell and getCell() or nil
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return 0 end

    local cleared = 0
    local isNightNow = BP.IsNight()
    for index = 0, zombies:size() - 1 do
        local zombie = zombies:get(index)
        if BP.IsVolatile(zombie) then
            local data = zombie:getModData()
            local hadUV = data.BP_State == "uv" or data.BP_UVUntil ~= nil
                or data.BP_UVTargetX ~= nil or data.BP_UVTargetY ~= nil
                or data.BP_UVTargetZ ~= nil or data.BP_UVLightX ~= nil
                or data.BP_UVLightY ~= nil or data.BP_UVLightZ ~= nil
            -- Cooldowns and retry deadlines must not survive a quick off/on
            -- toggle even when the native UV route already ended.
            data.BP_LastUVReport = nil
            data.BP_NextUVDriveAt = nil
            local runtime = volatileUpdateRuntime[zombie]
            if runtime then runtime.nextUVDriveRealAt = 0 end
            if hadUV then
                BP.ReleaseUVFlee(zombie)
                local nextState
                if isNightNow then
                    nextState = data.BP_Ambient == true and "ambient-night" or "night"
                else
                    nextState = data.BP_Ambient == true
                        and "ambient-escaping" or "returning"
                end
                local changed = setVolatileState(zombie, nextState, true)
                publishVolatile(zombie, changed)
                cleared = cleared + 1
            end
        end
    end
    return cleared
end

local function applySandboxConfigWithUVTransition(forceCleanup)
    local applied, changed = false, 0
    if BP.ApplySandboxConfig then
        applied, changed = BP.ApplySandboxConfig()
    end
    changed = tonumber(changed) or 0
    if changed > 0 then sandboxConfigSyncPending = true end

    if BP.IsUVMechanicsEnabled() then
        uvDisableCleanupApplied = false
    elseif forceCleanup == true or not uvDisableCleanupApplied then
        clearDisabledUVStates()
        uvDisableCleanupApplied = true
    end
    return applied, changed
end

local function processVolatile(zombie, nest, slot, spot, now)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or not nest or not spot then return end


    applyVolatile(zombie, nest, slot)
    local data = zombie:getModData()

    if BP.IsDawnRetreat() then
        local radius = tonumber(BP.GetConfig().ReturnRadius) or 1.75
        if hasDaylightShelter(zombie) and zombie:getZ() == spot.z
            and BP.Distance2D(zombie:getX(),zombie:getY(),spot.x,spot.y) <= radius then
            putToSleep(zombie)
        else
            returnVolatileToNest(zombie,nest,slot,spot)
        end
        return
    end
    if BP.IsNight() then
        local exposed, alreadyDrove = refreshUVExposure(zombie, now, true)
        if exposed then
            if not alreadyDrove and (tonumber(data.BP_NextUVDriveAt) or 0) <= now then
                BP.DriveUVFlee(zombie)
                data.BP_NextUVDriveAt = now + 0.003
            end
            return
        end

        if data.BP_State == "uv" then
            BP.ReleaseUVFlee(zombie)
        end
        wakeVolatile(zombie)

        pcall(function() zombie:setVariable("ReactUV", false) end)
        local stateChanged = setVolatileState(zombie, "night")
        if stateChanged then
            stateChanged = clearMoveTarget(zombie) or stateChanged
        end

        if not zombie:getTarget() and (tonumber(data.BP_NextRoamAt) or 0) <= now then
            local target = findOutdoorTarget(nest, spot)
            if target then
                stateChanged = setMoveTarget(zombie, target.x, target.y, target.z) or stateChanged
                BP.PathZombieTo(zombie, target.x, target.y, target.z)
            end
            data.BP_NextRoamAt = now + ((tonumber(BP.GetConfig().RoamRetargetMinutes) or 10) / 60)
        end
        publishVolatile(zombie, stateChanged)
        return
    end

    local config = BP.GetConfig()
    if data.BP_State == "day-escaping" then
        driveDayEscape(zombie, nest, slot, spot, now)
        return
    end
    if data.BP_State == "returning" then
        local returnRadius = tonumber(config.ReturnRadius) or 1.75
        local distanceHome = BP.Distance2D(zombie:getX(), zombie:getY(), spot.x, spot.y)
        if zombie:getZ() == spot.z and distanceHome <= returnRadius then
            putToSleep(zombie)
        else
            returnVolatileToNest(zombie, nest, slot, spot)
        end
        return
    end
    if not isObjectInsideNest(nest, spot, zombie) then
        returnVolatileToNest(zombie, nest, slot, spot)
        return
    end

    local proximityRadius = tonumber(nest.proximityWakeRadius)
        or tonumber(config.ProximityWakeRadius) or 2
    local player = nearestPlayerInsideNest(zombie, nest, spot, proximityRadius)
    if player then
        alertVolatile(zombie, now, player, player:getX(), player:getY(), player:getZ())
        return
    end

    if data.BP_State == "alert" then
        local target = zombie:getTarget()
        local chaseRadius = tonumber(nest.dayChaseRadius)
            or tonumber(config.DayChaseRadius) or 40
        local targetIsClose = target and not target:isDead()
            and target:getZ() == zombie:getZ()
            and isObjectInsideNest(nest, spot, target)
            and BP.Distance2D(zombie:getX(), zombie:getY(), target:getX(), target:getY()) <= chaseRadius
        local targetVisible = false
        if targetIsClose then
            local visibleOk, visible = pcall(function() return zombie:isTargetVisible() end)
            targetVisible = visibleOk and visible == true
        end

        if targetVisible then
            wakeVolatile(zombie)
            data.BP_LastConfirmedTargetAt = now
            data.BP_AlertUntil = now + (tonumber(config.DayAlertHours) or 0.5)
            return
        end

        local lostSightHours = math.max(0, tonumber(config.DayLostSightHours) or 0.05)
        local lastConfirmed = tonumber(data.BP_LastConfirmedTargetAt)
        if not lastConfirmed then
            -- Migrate alert states created by older versions without allowing
            -- the fallback timestamp to reset on every processing pass.
            lastConfirmed = now
            data.BP_LastConfirmedTargetAt = now
        end
        local maySearchBriefly = targetIsClose and now - lastConfirmed < lostSightHours

        if maySearchBriefly then
            wakeVolatile(zombie)
            return
        end

        if target then
            returnVolatileToNest(zombie, nest, slot, spot)
            return
        end

        if (tonumber(data.BP_AlertUntil) or 0) > now
            and now - lastConfirmed < lostSightHours then
            wakeVolatile(zombie)
            if not target and data.BP_LastSoundX and data.BP_LastSoundY and data.BP_LastSoundZ then
                BP.PathZombieTo(zombie, data.BP_LastSoundX, data.BP_LastSoundY, data.BP_LastSoundZ)
            end
            return
        end

        returnVolatileToNest(zombie, nest, slot, spot)
        return
    end

    local returnRadius = tonumber(BP.GetConfig().ReturnRadius) or 1.75
    local distanceHome = BP.Distance2D(zombie:getX(), zombie:getY(), spot.x, spot.y)

    if zombie:getZ() == spot.z and distanceHome <= returnRadius then
        putToSleep(zombie)
    else
        returnVolatileToNest(zombie, nest, slot, spot)
    end
end

local function removeAmbientVolatile(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return end
    local data = zombie:getModData()
    if data and data.BP_Removing == true then return end
    if data then data.BP_Removing = true end
    invalidateVolatileUpdateRuntime(zombie)

    if sendVolatileRemoval then sendVolatileRemoval(zombie) end

    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)
    pcall(function() zombie:removeFromWorld() end)
    pcall(function() zombie:removeFromSquare() end)
end

local function driveAmbientDayEscape(zombie, now)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() then return "removed" end
    local data = zombie:getModData()
    if not data or data.BP_Removing == true then return "removed" end

    if data.BP_State == "uv" or data.BP_UVUntil then BP.ReleaseUVFlee(zombie) end

    if hasDaylightShelter(zombie) then
        putToSleep(zombie)
        return "sleeping"
    end

    -- Migrate debug Volatiles created by versions that left them outside both
    -- the nest lifecycle and the ambient lifecycle.
    if data.BP_DebugSpawn == true then data.BP_Ambient = true end

    local config = BP.GetConfig()
    local retargetHours = math.max(
        0.003, (tonumber(config.AmbientFleeRetargetMinutes) or 2) / 60
    )

    local stateChanged = setVolatileState(zombie, "ambient-escaping")
    if stateChanged then
        data.BP_DayEscapeStartedAt = now
        data.BP_NextEscapeTargetAt = nil
        wakeVolatile(zombie)
    end
    data.BP_DayEscapeStartedAt = tonumber(data.BP_DayEscapeStartedAt) or now
    suppressDayAggression(zombie, stateChanged)

    -- No daylight distance/timeout despawn. An ambient creature searches
    -- nearby loaded interiors; failing to reach one has real consequences.

    local targetChanged = false
    if (tonumber(data.BP_NextEscapeTargetAt) or 0) <= now then
        local shelter = BP.FindSunShelter(zombie)
        if not shelter then
            -- No known safe route: keep attacks suppressed and retry. Do not
            -- run aimlessly away from players or invent unloaded map squares.
            local changed = clearMoveTarget(zombie)
            pcall(function() zombie:setPath2(nil) end)
            publishVolatile(zombie, stateChanged or changed)
            data.BP_NextEscapeTargetAt = now + retargetHours
            return "searching"
        end
        targetChanged = setMoveTarget(zombie, shelter.x, shelter.y, shelter.z)
        BP.DriveVolatileMovement(zombie, shelter.x, shelter.y, shelter.z)
        data.BP_NextEscapeTargetAt = now + retargetHours
    end

    publishVolatile(zombie, stateChanged or targetChanged)
    return "escaping"
end

local function queueMalformedVolatileSpawn(zombie, data, realNow)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or BP.IsCorpseDragProxy(zombie)
        or not data or data.BP_Removing == true then return false end
    if not pendingMalformedVolatileRetirements[zombie] then
        pendingMalformedVolatileRetirements[zombie] = {
            queuedAt = realNow or commandNowMilliseconds(),
        }
    end
    data.BP_MalformedAppearancePending = true
    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)
    BP.CancelZombieAttack(zombie, true, true)
    pcall(function() zombie:setUseless(true) end)
    return true
end

local function maintainVolatileAppearance(zombie, data, runtime, realNow)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if runtime.appearanceVerified == true then return "ready" end

    if hasCompleteVolatileAppearance(zombie) then
        data.BP_AppearanceApplied = true
        data.BP_MalformedAppearancePending = nil
        pendingMalformedVolatileRetirements[zombie] = nil
        runtime.appearanceVerified = true
        return "ready"
    end

    data.BP_AppearanceApplied = nil
    runtime.appearanceDeadlineAt = tonumber(runtime.appearanceDeadlineAt)
        or tonumber(data.BP_SpawnInitUntilReal)
        or (realNow + SPAWN_INITIALIZATION_GRACE_MS)
    if realNow >= (tonumber(runtime.nextAppearanceRetryAt) or 0) then
        runtime.nextAppearanceRetryAt = realNow + VOLATILE_APPEARANCE_RETRY_MS
        if tryApplyVolatileAppearance(zombie, data) then
            data.BP_MalformedAppearancePending = nil
            pendingMalformedVolatileRetirements[zombie] = nil
            runtime.appearanceVerified = true
            return "ready"
        end
    end

    if realNow >= runtime.appearanceDeadlineAt then
        queueMalformedVolatileSpawn(zombie, data, realNow)
        return "retire"
    end
    return "pending"
end

-- Validate a zombie's appearance immediately after the object starts updating.
-- A few delayed retries cover asynchronous outfit/visual loading, then the
-- existing rotating scan remains the long-term fallback without adding an
-- expensive Java outfit lookup to every zombie update forever.
local function auditVolatileAppearance(zombie, knownAliveNormal)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return false end
    if knownAliveNormal ~= true
        and (zombie:isDead() or BP.IsVolatile(zombie)) then return false end

    local now = appearanceAuditClockMs > 0
        and appearanceAuditClockMs or commandNowMilliseconds()
    local data = zombie:getModData()
    if data and (data.BP_IsVolatile == true
        or data.BP_BoundedAppearanceHold == true
        or data.BP_VirtualizedRecoveryCandidate == true)
        and BP.IsCorpseDragProxy(zombie) then
        discardCorpseDragProxyRuntime(zombie)
        return false
    end

    -- A hot reload or global-data reinitialization replaces the weak runtime
    -- tables but can leave setUseless(true) and the explicit hold token on the
    -- Java zombie. Restore the original, non-renewing deadline so the normal
    -- zombie is released even if its BP visual disappeared in the meantime.
    if data and data.BP_BoundedAppearanceHold == true
        and not boundedNonVolatileHolds[zombie] then
        local maximumRestoredDeadline = now + NON_VOLATILE_HOLD_MAX_MS
        local persistedUntil = finiteNumber(data.BP_BoundedAppearanceHoldUntilReal)
            or maximumRestoredDeadline
        persistedUntil = math.min(persistedUntil, maximumRestoredDeadline)
        data.BP_BoundedAppearanceHoldUntilReal = persistedUntil
        if persistedUntil and now < persistedUntil then
            boundedNonVolatileHolds[zombie] = {
                fingerprint = BP.GetZombieAppearanceFingerprint
                    and BP.GetZombieAppearanceFingerprint(zombie) or tostring(zombie),
                untilAt = persistedUntil,
            }
        elseif releaseVirtualizedRecoveryHold then
            releaseVirtualizedRecoveryHold(zombie)
        end
    end

    -- Exact nest recovery is intentionally fail-closed. Rebuild its reservation
    -- after a runtime-table reset. If its durable outfit identity no longer
    -- selects the saved slot, release the ordinary zombie and reopen that slot
    -- through the existing concealed recovery flow instead of stranding both.
    if data and data.BP_VirtualizedRecoveryCandidate == true
        and not pendingOutfitImpostorRepairs[zombie]
        and queueNestSlotRecovery then
        local queued = queueNestSlotRecovery(zombie) == true
        if not queued then
            local nest = data.BP_RecoveryNestId
                and BP.GetNestById(data.BP_RecoveryNestId) or nil
            local slot = tonumber(data.BP_RecoverySlot)
            if nest and slot then
                local slotState = getSlotState(nest, slot)
                slotState.spawned = false
                slotState.lastSeenAt = nil
                slotState.respawnAt = nil
                slotState.recoveryPending = true
                slotState.recoveryDespawnedAt = BP.GetWorldHour()
                slotState.recoveryArmed = nil
                clearNestSlotBinding(slotState)
            end
            releaseNestSlotRecovery(zombie)
            if releaseVirtualizedRecoveryHold then
                releaseVirtualizedRecoveryHold(zombie)
            end
        end
    end

    local audit = volatileAppearanceAudits[zombie]
    if audit and audit.appearanceConfirmed == true
        and holdVirtualizedRecoveryCandidate then
        local repair = pendingOutfitImpostorRepairs[zombie]
        holdVirtualizedRecoveryCandidate(
            zombie, repair and repair.kind == "nest-recovery"
        )
    end
    if audit and now < (tonumber(audit.nextAt) or 0) then return false end

    local fingerprint = BP.GetZombieAppearanceFingerprint
        and BP.GetZombieAppearanceFingerprint(zombie) or tostring(zombie)
    if audit and audit.fingerprint ~= fingerprint then
        audit = nil
        volatileAppearanceAudits[zombie] = nil
    elseif audit and audit.complete == true then
        audit.nextAt = now + APPEARANCE_FINGERPRINT_RECHECK_MS
        return false
    end

    if BP.HasVolatileAppearance and BP.HasVolatileAppearance(zombie) then
        local repaired = repairVolatileOutfitImpostor
            and repairVolatileOutfitImpostor(zombie) == true
        volatileAppearanceAudits[zombie] = {
            attempts = 0,
            appearanceConfirmed = true,
            fingerprint = fingerprint,
            nextAt = now + APPEARANCE_AUDIT_RETRY_MS,
        }
        return repaired
    end

    local attempts = math.floor(tonumber(audit and audit.attempts) or 0) + 1
    if attempts >= 3 then
        volatileAppearanceAudits[zombie] = {
            complete = true,
            fingerprint = fingerprint,
            nextAt = now + APPEARANCE_FINGERPRINT_RECHECK_MS,
        }
    else
        volatileAppearanceAudits[zombie] = {
            attempts = attempts,
            fingerprint = fingerprint,
            nextAt = now + (attempts == 1
                and APPEARANCE_AUDIT_RETRY_MS
                or APPEARANCE_AUDIT_FINAL_RETRY_MS),
        }
    end
    return false
end

local function authoritativeAwakeLoreHasDrifted(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local speedType
    local walkType = ""
    local ok = pcall(function()
        speedType = tonumber(zombie:getSpeedType())
        walkType = tostring(zombie:getWalkType() or ""):lower()
    end)
    local expectedSpeed = math.floor(
        tonumber(BP.GetConfig().VolatileSpeedType) or 1
    )
    local walkMatches = expectedSpeed ~= 1
        or walkType:sub(1, 6) == "sprint"
    return not ok or speedType ~= expectedSpeed or not walkMatches
end

local function maintainVolatileAnimationAndLore(
    zombie, data, runtime, now, isNightNow, stateChanged, phaseChanged
)
    if not zombie or not data or not runtime then return end
    local volatileState = tostring(data.BP_State or "")
    local awakeAtNight = isNightNow and (
        volatileState == "" or volatileState == "night"
        or volatileState == "ambient-night" or volatileState == "alert"
    )
    local configChanged = runtime.animationConfigKey ~= volatileAnimationConfigKey
    local firstApplication = runtime.animationApplied ~= true
    local watchdogDue = now >= (tonumber(runtime.nextAnimationAt) or 0)
    if not firstApplication and not stateChanged and not phaseChanged
        and not configChanged and not watchdogDue then return end

    if awakeAtNight then
        local drifted = watchdogDue and authoritativeAwakeLoreHasDrifted(zombie)
        if firstApplication or configChanged or drifted then
            BP.ApplyVolatileLore(zombie, true, configChanged or drifted)
        else
            BP.ApplyVolatileAnimationSpeed(zombie)
        end
    else
        BP.ApplyVolatileAnimationSpeed(zombie)
    end
    runtime.animationApplied = true
    runtime.animationConfigKey = volatileAnimationConfigKey
    runtime.nextAnimationAt = now + AUTHORITATIVE_LORE_WATCHDOG_MS
end

local function preserveDirectedDaySafety(zombie, data, volatileState)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local directed = volatileState == "sleeping" or volatileState == "returning"
        or volatileState == "day-escaping"
        or volatileState == "ambient-escaping"
    if not directed then return end

    local target = zombie:getTarget()
    local attacking = BP.IsZombieAttacking(zombie)
    if not attacking then data.BP_DayAttackCancelLatched = nil end
    if not target and not attacking then return end

    if volatileState == "sleeping" then
        putToSleep(zombie)
    else
        suppressDayAggression(zombie, false)
    end
end

local function preserveAlertNestBoundary(zombie, data, volatileState)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if volatileState ~= "alert" then return false end

    local nest = BP.GetNestById(data.BP_NestId)
    local slot = tonumber(data.BP_Slot)
    local spot = nest and slot and getAssignedSleepSpot(nest, slot) or nil
    if not nest or not spot then return false end

    local target = zombie:getTarget()
    local outsideBoundary = not isObjectInsideNest(nest, spot, zombie)
        or (target and not isObjectInsideNest(nest, spot, target))
    if not outsideBoundary then return false end

    -- An intruder leaving the nest is a safety boundary, not ordinary path
    -- maintenance. Preserve the old same-update abandonment guarantee.
    returnVolatileToNest(zombie, nest, slot, spot)
    return true
end

local function enforceVolatileUpdate(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() then return end
    local data = zombie:getModData()
    if data and data.BP_IsVolatile == true and BP.IsCorpseDragProxy(zombie) then
        discardCorpseDragProxyRuntime(zombie)
        return
    end
    if not data or data.BP_IsVolatile ~= true then
        -- The caller already established that this is a live normal zombie;
        -- avoid repeating isDead/getModData inside the appearance audit.
        auditVolatileAppearance(zombie, true)
        return
    end
    local runtime = getVolatileUpdateRuntime(zombie, data)
    if not runtime then return end
    local realNow, now, isNightNow = getVolatileUpdateSnapshot()
    if data.BP_Removing == true then return end
    BP.TickSunDamage(zombie)
    if zombie:isDead() then return end
    -- Begin physically retreating BEFORE dawn. Outside daytime creatures keep
    -- seeking safety while their native owner applies sunlight damage.
    if BP.IsDawnRetreat() or (not isNightNow and not hasDaylightShelter(zombie)) then
        local nest = BP.GetNestById(data.BP_NestId)
        local slot = tonumber(data.BP_Slot)
        local spot = nest and slot and getAssignedSleepSpot(nest, slot) or nil
        if data.BP_Ambient ~= true and data.BP_DebugSpawn ~= true and spot then
            local radius = tonumber(BP.GetConfig().ReturnRadius) or 1.75
            if hasDaylightShelter(zombie) and zombie:getZ() == spot.z
                and BP.Distance2D(zombie:getX(),zombie:getY(),spot.x,spot.y) <= radius then
                putToSleep(zombie)
            else
                returnVolatileToNest(zombie, nest, slot, spot)
            end
        else
            driveAmbientDayEscape(zombie,now)
        end
        return
    end
    if data.BP_Ambient ~= true and data.BP_DebugSpawn ~= true
        and data.BP_NestId ~= nil then
        local assignedNest = BP.GetNestById(data.BP_NestId)
        if assignedNest and not isNestActive(assignedNest) then
            queueInactiveNestRetirement(
                zombie, assignedNest, tonumber(data.BP_Slot), false
            )
            return
        end
    end
    if maintainVolatileAppearance(zombie, data, runtime, realNow) == "retire" then
        -- The OnTick worker performs the actual Java-list mutation.
        return
    end
    local volatileState = tostring(data.BP_State or "")
    local stateChanged = runtime.lastState ~= volatileState
    local phaseChanged = runtime.lastNight == nil
        or runtime.lastNight ~= (isNightNow == true)
    if stateChanged or phaseChanged then
        runtime.nextAnimationAt = 0
        runtime.nextDayMaintenanceAt = 0
    end

    -- Keep health initialization separate from network-ID readiness. A short
    -- real-time grace covers delayed MP replication; OnHitZombie distinguishes
    -- an immediate legitimate combat kill from a factory-created corpse.
    if data.BP_SpawnInitializing == true then
        if data.BP_SpawnStabilized ~= true
            and not stabilizeNewVolatile(zombie) then
            return
        end
        if data.BP_InitialSyncPending == true and sendVolatileState
            and realNow >= (tonumber(runtime.nextInitialSyncAt) or 0) then
            sendVolatileState(zombie)
            runtime.nextInitialSyncAt = realNow + VOLATILE_INITIAL_SYNC_RETRY_MS
        end
        if realNow >= (tonumber(data.BP_SpawnInitUntilReal) or 0) then
            data.BP_SpawnInitializing = nil
            data.BP_SpawnStabilized = nil
            data.BP_SpawnWasHit = nil
            data.BP_SpawnInitUntilReal = nil
        end
    elseif data.BP_InitialSyncPending == true and sendVolatileState
        and realNow >= (tonumber(runtime.nextInitialSyncAt) or 0) then
        -- Retried after B42 assigns a usable online ID to the replicated object.
        sendVolatileState(zombie)
        runtime.nextInitialSyncAt = realNow + VOLATILE_INITIAL_SYNC_RETRY_MS
    end

    -- Health is a config migration, never a per-update regeneration mechanic.
    if runtime.healthConfigKey ~= volatileHealthConfigKey
        and realNow >= (tonumber(runtime.nextHealthRetryAt) or 0) then
        applyConfiguredVolatileHealth(zombie, data)
        if tonumber(data.BP_HealthTarget) == volatileHealthConfigTarget
            and tonumber(data.BP_HealthVersion) == volatileHealthConfigVersion then
            runtime.healthConfigKey = volatileHealthConfigKey
        else
            runtime.nextHealthRetryAt = realNow + AUTHORITATIVE_LORE_WATCHDOG_MS
        end
    end

    if realNow >= (tonumber(runtime.nextBindingAt) or 0) then
        persistNestSlotBinding(zombie, nil, nil, false)
        runtime.nextBindingAt = realNow + NEST_SLOT_BINDING_REFRESH_MS
    end

    -- State/config transitions are immediate. The fallback watchdog is capped
    -- at once per real second instead of writing animator variables every update.
    maintainVolatileAnimationAndLore(
        zombie, data, runtime, realNow, isNightNow, stateChanged, phaseChanged
    )

    local uvTracked = data.BP_State == "uv"
        or (tonumber(data.BP_UVUntil) or 0) > now
    if uvTracked then
        local exposed, alreadyDrove = refreshUVExposure(zombie, now, isNightNow)
        if exposed then
        -- Do this every zombie update, not only on the throttled path refresh.
        -- A sprinter can enter and complete an attack during that smaller gap.
            BP.HoldUVGuard(zombie, false)
            if alreadyDrove then
                runtime.nextUVDriveRealAt = realNow + VOLATILE_UV_DRIVE_RETRY_MS
            elseif (tonumber(data.BP_NextUVDriveAt) or 0) <= now
                and realNow >= (tonumber(runtime.nextUVDriveRealAt) or 0) then
                BP.DriveUVFlee(zombie)
                data.BP_NextUVDriveAt = now + 0.003
                runtime.nextUVDriveRealAt = realNow + VOLATILE_UV_DRIVE_RETRY_MS
            end
            rememberVolatileUpdateState(runtime, data, isNightNow)
            return
        end
    end
    if data.BP_State == "uv" then
        BP.ReleaseUVFlee(zombie)
        local nextState = data.BP_Ambient == true and "ambient-night" or "night"
        local stateChanged = setVolatileState(zombie, nextState)
        publishVolatile(zombie, stateChanged)
        runtime.nextUVDriveRealAt = 0
    end

    if isNightNow then
        rememberVolatileUpdateState(runtime, data, isNightNow)
        return
    end

    volatileState = tostring(data.BP_State or "")
    if preserveAlertNestBoundary(zombie, data, volatileState) then
        rememberVolatileUpdateState(runtime, data, isNightNow)
        return
    end
    preserveDirectedDaySafety(zombie, data, volatileState)
    if realNow < (tonumber(runtime.nextDayMaintenanceAt) or 0) then
        rememberVolatileUpdateState(runtime, data, isNightNow)
        return
    end
    runtime.nextDayMaintenanceAt = realNow + VOLATILE_DAY_MAINTENANCE_MS

    -- Ambient and debug Volatiles have no home coordinate. Start their escape
    -- on the first daylight zombie update instead of waiting for a minute event.
    if data.BP_Ambient == true or data.BP_DebugSpawn == true then
        driveAmbientDayEscape(zombie, now)
        rememberVolatileUpdateState(runtime, data, isNightNow)
        return
    end

    local nest = BP.GetNestById(data.BP_NestId)
    local slot = tonumber(data.BP_Slot)
    local spot = nest and slot and getAssignedSleepSpot(nest, slot) or nil
    if not nest or not spot then
        -- Old saves or interrupted MP ownership transfers can leave a genuine
        -- Volatile without a valid home assignment. Never let that orphan fall
        -- back to daytime vanilla AI: retire it through the normal ambient flee.
        data.BP_Ambient = true
        data.BP_NestId = nil
        data.BP_Slot = nil
        driveAmbientDayEscape(zombie, now)
        rememberVolatileUpdateState(runtime, data, isNightNow)
        return
    end

    local target = zombie:getTarget()
    local insideNest = isObjectInsideNest(nest, spot, zombie)
    local returnRadius = tonumber(BP.GetConfig().ReturnRadius) or 1.75
    local distanceHome = BP.Distance2D(zombie:getX(), zombie:getY(), spot.x, spot.y)

    -- Only a zombie that is actually returning may sleep immediately. An alert
    -- Volatile often starts inside this radius and must remain free to attack.
    if data.BP_State == "returning"
        and zombie:getZ() == spot.z and distanceHome <= returnRadius then
        putToSleep(zombie)
        rememberVolatileUpdateState(runtime, data, isNightNow)
        return
    end

    if data.BP_State == "day-escaping" then
        driveDayEscape(zombie, nest, slot, spot, now)
    elseif data.BP_State == "returning"
        or (data.BP_State ~= "alert" and data.BP_State ~= "sleeping")
        or not insideNest
        or (target and not isObjectInsideNest(nest, spot, target)) then
        returnVolatileToNest(zombie, nest, slot, spot)
    end
    rememberVolatileUpdateState(runtime, data, isNightNow)
end

local function collectLoadedVolatiles()
    local result = {}
    local retired = {}
    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return result end

    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if BP.IsVolatile(zombie) then
            local data = zombie:getModData()
            if data.BP_Removing ~= true then
                local rawNestId = data.BP_NestId
                local stableNestId = rawNestId and BP.GetStableNestId
                    and BP.GetStableNestId(rawNestId) or nil
                local nest = stableNestId and BP.GetNestById(stableNestId) or nil
                local inactiveNest = nest and not isNestActive(nest)
                if stableNestId and tostring(rawNestId) ~= stableNestId then
                    data.BP_NestId = stableNestId
                    local identity = ensureVolatileIdentity(zombie)
                    identity.BP_StateVersion = math.floor(
                        tonumber(identity.BP_StateVersion) or 0
                    ) + 1
                end
                local nestId = tostring(stableNestId or "")
                local slot = tonumber(data.BP_Slot)
                if rawNestId ~= nil and not stableNestId then
                    -- The nest was removed or its stable coordinate changed. Do not
                    -- leave an immortal orphan using obsolete configuration.
                    retired[#retired + 1] = zombie
                elseif inactiveNest then
                    -- A lowered Sandbox limit must not let a loaded nest Volatile
                    -- keep hunting. The bounded OnTick worker removes it and safely
                    -- reopens its persistent slot if that nest is enabled later.
                    queueInactiveNestRetirement(zombie, nest, slot, false)
                elseif nestId ~= "" and slot then
                    result[nestId] = result[nestId] or {}
                    local current = result[nestId][slot]
                    if not current then
                        result[nestId][slot] = zombie
                    else
                        -- Old absence-based recovery could create two persistent
                        -- zombies for one slot. Preserve the oldest generation and
                        -- explicitly retire the later replacement.
                        local currentData = ensureVolatileIdentity(current)
                        local candidateData = ensureVolatileIdentity(zombie)
                        local currentGeneration = tonumber(currentData.BP_Generation) or math.huge
                        local candidateGeneration = tonumber(candidateData.BP_Generation) or math.huge
                        if candidateGeneration < currentGeneration then
                            retired[#retired + 1] = current
                            result[nestId][slot] = zombie
                        else
                            retired[#retired + 1] = zombie
                        end
                    end
                end
            end
        end
    end

    for _, duplicate in ipairs(retired) do
        local data = duplicate and duplicate:getModData() or nil
        if duplicate and not BP.IsForeignActor(duplicate)
            and data and data.BP_Removing ~= true then
            data.BP_Removing = true
            invalidateVolatileUpdateRuntime(duplicate)
            if sendVolatileRemoval then sendVolatileRemoval(duplicate) end
            pcall(function() duplicate:clearAggroList() end)
            pcall(function() duplicate:setTarget(nil) end)
            pcall(function() duplicate:removeFromWorld() end)
            pcall(function() duplicate:removeFromSquare() end)
        end
    end

    return result
end

local function configuredSlotCount(nest, existingNestState)
    local config = BP.GetConfig()
    local hasCountRange = nest.countMin ~= nil or nest.countMax ~= nil
    local minCount = hasCountRange and tonumber(config.NestCountMin) or nil
    local maxCount = hasCountRange and tonumber(config.NestCountMax) or nil
    minCount = minCount or tonumber(nest.countMin)
    maxCount = maxCount or tonumber(nest.countMax)
    if minCount or maxCount then
        minCount = math.max(0, math.floor(minCount or maxCount or 0))
        maxCount = math.max(0, math.floor(maxCount or minCount))
        if maxCount < minCount then
            minCount, maxCount = maxCount, minCount
        end

        local nestState = existingNestState or getNestState(nest)
        local count = tonumber(nestState.desiredCount)
        local rangeKey = tostring(minCount) .. ":" .. tostring(maxCount)
        local rangeChanged = nestState.desiredCountRange ~= nil
            and tostring(nestState.desiredCountRange) ~= rangeKey
        if not count or count < minCount or count > maxCount or rangeChanged then
            count = ZombRand(minCount, maxCount + 1)
            nestState.desiredCount = count
            BP.Debug("Nest " .. tostring(nest.id) .. " rolled " .. tostring(count) .. " Volatiles")
        end
        nestState.desiredCountRange = rangeKey
        return math.floor(count)
    end

    if nest.sleepSpots and #nest.sleepSpots > 0 then
        return #nest.sleepSpots
    end
    return math.max(0, math.floor(tonumber(nest.count) or 0))
end

local function normalizeSpot(spot)
    if not spot or not spot.x or not spot.y then return nil end
    return {
        x = math.floor(tonumber(spot.x) or 0),
        y = math.floor(tonumber(spot.y) or 0),
        z = math.floor(tonumber(spot.z) or 0),
    }
end

local function getResolvedSleepSpot(nest, slot, existingNestState)
    local spots = nest.sleepSpots or {}
    local nestState = existingNestState or getNestState(nest)
    local layoutVersion = math.floor(tonumber(nest.sleepLayoutVersion) or 1)
    local randomLayout = nest.countMin ~= nil or nest.countMax ~= nil

    if tonumber(nestState.sleepLayoutVersion) ~= layoutVersion then
        for key, savedSlot in pairs(nestState.slots or {}) do
            -- Count-range nests use their first coordinate as an indoor anchor,
            -- so every slot must be rerolled when the layout version changes.
            if randomLayout or (tonumber(key) or 0) > #spots then
                savedSlot.sleepX = nil
                savedSlot.sleepY = nil
                savedSlot.sleepZ = nil
            end
        end
        nestState.sleepLayoutVersion = layoutVersion
    end

    local slotKey = tostring(slot)
    nestState.slots[slotKey] = nestState.slots[slotKey] or {}
    local slotState = nestState.slots[slotKey]
    if slotState.sleepX and slotState.sleepY and slotState.sleepZ then
        return {
            x = math.floor(tonumber(slotState.sleepX) or 0),
            y = math.floor(tonumber(slotState.sleepY) or 0),
            z = math.floor(tonumber(slotState.sleepZ) or 0),
        }
    end

    local explicit = not randomLayout and normalizeSpot(spots[slot]) or nil
    if explicit then
        slotState.sleepX = explicit.x
        slotState.sleepY = explicit.y
        slotState.sleepZ = explicit.z
        return explicit
    end

    local anchor = normalizeSpot(spots[1]) or normalizeSpot(nest)
    if not anchor then return nil end

    local cell = getCell()
    local anchorSquare = cell and cell:getGridSquare(anchor.x, anchor.y, anchor.z) or nil
    if not anchorSquare then return nil end

    local used = {}
    local usedSpots = {}
    for _, otherState in pairs(nestState.slots or {}) do
        if otherState.sleepX and otherState.sleepY and otherState.sleepZ then
            local key = tostring(otherState.sleepX) .. ":" .. tostring(otherState.sleepY)
                .. ":" .. tostring(otherState.sleepZ)
            used[key] = true
            usedSpots[#usedSpots + 1] = {
                x = tonumber(otherState.sleepX) or anchor.x,
                y = tonumber(otherState.sleepY) or anchor.y,
            }
        end
    end

    local anchorRoom = anchorSquare:getRoom()
    local anchorBuilding = anchorSquare:getBuilding()
    local radius = math.max(1, math.floor(tonumber(nest.sleepRadius) or 4))
    local candidates = {}

    for dx = -radius, radius do
        for dy = -radius, radius do
            local x = anchor.x + dx
            local y = anchor.y + dy
            local key = tostring(x) .. ":" .. tostring(y) .. ":" .. tostring(anchor.z)
            local square = cell:getGridSquare(x, y, anchor.z)

            local isInside = false
            if square then
                if anchorBuilding then
                    isInside = square:getBuilding() == anchorBuilding and not square:isOutside()
                elseif anchorRoom then
                    isInside = square:getRoom() == anchorRoom and not square:isOutside()
                end
            end

            if square and isInside and not used[key] then
                local freeOk, isFree = pcall(function() return square:isFree(false) end)
                if freeOk and isFree then
                    local score = math.huge
                    for _, usedSpot in ipairs(usedSpots) do
                        local ux = x - usedSpot.x
                        local uy = y - usedSpot.y
                        score = math.min(score, (ux * ux) + (uy * uy))
                    end
                    if #usedSpots == 0 then
                        score = 0
                    end
                    candidates[#candidates + 1] = {
                        x = x,
                        y = y,
                        z = anchor.z,
                        score = score,
                    }
                end
            end
        end
    end

    if #candidates == 0 then return nil end

    -- The first slot may use any valid indoor square. Later slots choose from
    -- the best-spaced quarter, but randomly, preventing both fixed corners and
    -- Volatiles stacking on adjacent tiles.
    if #usedSpots > 0 then
        table.sort(candidates, function(a, b) return a.score > b.score end)
    end
    local poolSize = #candidates
    if #usedSpots > 0 then
        poolSize = math.min(#candidates, math.max(4, math.ceil(#candidates * 0.25)))
    end
    local chosen = candidates[ZombRand(poolSize) + 1]
    slotState.sleepX = chosen.x
    slotState.sleepY = chosen.y
    slotState.sleepZ = chosen.z
    return chosen
end

local function processNests()
    local now = BP.GetWorldHour()
    local loaded = collectLoadedVolatiles()
    local config = BP.GetConfig()
    local cell = getCell()
    local remainingSpawnBudget = NEST_SPAWN_BUDGET
    local activeNests = getActiveNests()

    local function retireConfiguredExcess(zombie)
        -- Zondre: recheck ownership at the final configured-excess deletion.
        if BP.IsForeignActor(zombie) then return end
        if not zombie or zombie:isDead() then return end
        local data = zombie:getModData()
        if data.BP_Removing == true then return end
        data.BP_Removing = true
        invalidateVolatileUpdateRuntime(zombie)
        if sendVolatileRemoval then sendVolatileRemoval(zombie) end
        pcall(function() zombie:clearAggroList() end)
        pcall(function() zombie:setTarget(nil) end)
        pcall(function() zombie:removeFromWorld() end)
        pcall(function() zombie:removeFromSquare() end)
    end

    for _, nest in ipairs(activeNests) do
        if nest.id then
            local nestId = tostring(nest.id)
            local loadedForNest = loaded[nestId]
            local anchor = normalizeSpot((nest.sleepSpots or {})[1]) or normalizeSpot(nest)
            local anchorLoaded = anchor and cell
                and cell:getGridSquare(anchor.x, anchor.y, anchor.z) ~= nil
            local nestState = getExistingNestState(nest)
            local needsRemoteRecoveryMaintenance = false
            for _, savedSlot in pairs(nestState and nestState.slots or {}) do
                if savedSlot.recoveryPending == true
                    and savedSlot.recoveryArmed ~= true
                    and savedSlot.sleepX and savedSlot.sleepY and savedSlot.sleepZ then
                    needsRemoteRecoveryMaintenance = true
                    break
                end
            end

            -- An untouched remote nest needs no save state, population roll,
            -- slot cleanup, or sleep-layout work until its anchor chunk loads.
            if anchorLoaded or loadedForNest or needsRemoteRecoveryMaintenance then
            nestState = nestState or getNestState(nest)
            local count = configuredSlotCount(nest, nestState)

            -- Count reductions must not leave live out-of-config Volatiles or
            -- stale slot tables behind on a persistent server.
            local excessLoaded = {}
            for slot, zombie in pairs(loadedForNest or {}) do
                if tonumber(slot) and tonumber(slot) > count then
                    excessLoaded[#excessLoaded + 1] = { slot = slot, zombie = zombie }
                end
            end
            for _, excess in ipairs(excessLoaded) do
                retireConfiguredExcess(excess.zombie)
                loadedForNest[excess.slot] = nil
            end

            local staleSlotKeys = {}
            for key in pairs(nestState.slots or {}) do
                if tonumber(key) and tonumber(key) > count then
                    staleSlotKeys[#staleSlotKeys + 1] = key
                end
            end
            for _, key in ipairs(staleSlotKeys) do nestState.slots[key] = nil end

            -- Remember that players actually left the nest even if its chunk is
            -- unloaded by the time they return. Recovery can then spawn off-screen
            -- when the home chunk becomes available again.
            local recoveryDistance = math.max(
                5, tonumber(config.DayRecoveryRespawnPlayerDistance) or 35
            )
            for slotKey, savedSlot in pairs(nestState.slots or {}) do
                local recoverySlot = tonumber(slotKey)
                if recoverySlot and recoverySlot >= 1 and recoverySlot <= count
                    and savedSlot.recoveryPending == true
                    and savedSlot.recoveryArmed ~= true
                    and savedSlot.sleepX and savedSlot.sleepY and savedSlot.sleepZ then
                    local savedSpot = {
                        x = tonumber(savedSlot.sleepX),
                        y = tonumber(savedSlot.sleepY),
                        z = tonumber(savedSlot.sleepZ),
                    }
                    if not anyPlayerNearSpot(savedSpot, recoveryDistance) then
                        savedSlot.recoveryArmed = true
                    end
                end
            end

            local function processSlot(slot, allowSpawn)
                local zombie = loadedForNest and loadedForNest[slot] or nil
                -- With an unloaded home chunk, resolve only an actually loaded
                -- zombie. This removes thousands of remote square probes.
                if not zombie and not allowSpawn then return end
                if not zombie and allowSpawn and remainingSpawnBudget <= 0 then
                    return
                end

                local spot = getResolvedSleepSpot(nest, slot, nestState)
                local slotKey = tostring(slot)
                nestState.slots[slotKey] = nestState.slots[slotKey] or {}
                local slotState = nestState.slots[slotKey]
                local recoverySlotKey = nestSlotRecoveryKey(nestId, slot)

                if zombie then
                    legacyUnboundSlotFirstSeen[recoverySlotKey] = nil
                    slotState.spawned = true
                    slotState.lastSeenAt = now
                    slotState.respawnAt = nil
                    slotState.recoveryPending = nil
                    slotState.recoveryDespawnedAt = nil
                    slotState.recoveryArmed = nil
                    slotState.limitSuspended = nil
                    slotState.limitSuspendedAt = nil
                    if spot then processVolatile(zombie, nest, slot, spot, now) end
                elseif allowSpawn and spot and cell:getGridSquare(spot.x, spot.y, spot.z) then
                    -- Saves created before durable slot bindings can already
                    -- contain an outfit-only zombie that an older version
                    -- converted to Generic01. If no recoverable candidate
                    -- materializes during a real-time grace window, reopen the
                    -- legacy occupied slot through the existing concealed
                    -- recovery flow. This migration never spawns in view.
                    local bindingCurrent = tonumber(slotState.bindingVersion)
                        == NEST_SLOT_BINDING_VERSION
                        and tonumber(slotState.bindingPersistentOutfitId) ~= nil
                    if slotState.spawned == true and not bindingCurrent
                        and slotState.recoveryPending ~= true
                        and not pendingNestSlotRecoveries[recoverySlotKey] then
                        local realNow = commandNowMilliseconds()
                        local firstSeen = tonumber(
                            legacyUnboundSlotFirstSeen[recoverySlotKey]
                        )
                        if not firstSeen then
                            legacyUnboundSlotFirstSeen[recoverySlotKey] = realNow
                        elseif realNow - firstSeen
                            >= OUTFIT_RECOVERY_UNCERTAIN_GRACE_MS then
                            slotState.spawned = false
                            slotState.lastSeenAt = nil
                            slotState.respawnAt = nil
                            slotState.recoveryPending = true
                            slotState.recoveryDespawnedAt = now
                            slotState.recoveryArmed = not anyPlayerNearSpot(
                                spot, recoveryDistance
                            )
                            clearNestSlotBinding(slotState)
                            legacyUnboundSlotFirstSeen[recoverySlotKey] = nil
                        end
                    elseif bindingCurrent or slotState.recoveryPending == true then
                        legacyUnboundSlotFirstSeen[recoverySlotKey] = nil
                    end

                    -- An absent zombie may simply be in an unloaded MP chunk.
                    -- Only OnZombieDead is allowed to clear an occupied slot.
                    local recoveryPending = slotState.recoveryPending == true
                    local concealDistance = math.max(
                        5, tonumber(config.DayRecoverySpawnConcealDistance) or 15
                    )
                    local recoveryReady = recoveryPending
                        and slotState.recoveryArmed == true
                        and not anyPlayerNearSpot(spot, concealDistance)
                    local normalRespawnReady = not recoveryPending
                        and slotState.spawned ~= true
                        and (tonumber(slotState.respawnAt) or 0) <= now
                    local spawnSquare = cell:getGridSquare(spot.x, spot.y, spot.z)
                    local daylightSpawnAllowed = BP.IsHuntingTime()
                        or BP.IsShelteredSquare(spawnSquare)
                    if daylightSpawnAllowed and (recoveryReady or normalRespawnReady) then
                        local spawned = spawnVolatile(nest, slot, spot)
                        if spawned then
                            remainingSpawnBudget = remainingSpawnBudget - 1
                            processVolatile(spawned, nest, slot, spot, now)
                        end
                    end
                end
            end

            if anchorLoaded then
                for slot = 1, count do processSlot(slot, true) end
            else
                for slot in pairs(loadedForNest or {}) do
                    slot = tonumber(slot)
                    if slot and slot >= 1 and slot <= count then
                        processSlot(slot, false)
                    end
                end
            end
            end
        end
    end
end

local function convertAmbientVolatile(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie) then
        return false
    end

    local originalData = zombie:getModData()
    if originalData.BP_IsVolatile == true then return false end

    local square = zombie:getCurrentSquare()
    if not square then
        originalData.BP_AmbientSpawnRollVersion = nil
        return false
    end

    -- Vanilla B42 assigns custom outfits at creation time. Replacing the normal
    -- zombie guarantees the BP_Volatile model is created and synchronized in SP/MP.
    local list = BP.SpawnVolatileInOutfit(
        square:getX(), square:getY(), square:getZ(), 50
    )
    local spawned = list and list:size() > 0 and list:get(0) or nil
    if not spawned or BP.IsForeignActor(spawned) then
        originalData.BP_AmbientSpawnRollVersion = nil
        return false
    end

    local data = spawned:getModData()
    beginVolatileSpawnInitialization(data)
    data.BP_IsVolatile = true
    data.BP_Ambient = true
    data.BP_NestId = nil
    data.BP_Slot = nil
    data.BP_AppearanceApplied = nil
    tryApplyVolatileAppearance(spawned, data)
    data.BP_AmbientSpawnRollVersion = math.floor(tonumber(BP.GetConfig().AmbientSpawnRollVersion) or 2)
    data.BP_SpawnedAt = BP.GetWorldHour()
    ensureVolatileIdentity(spawned)
    setVolatileState(spawned, "ambient-night", true)

    wakeVolatile(spawned)
    if not stabilizeNewVolatile(spawned) then
        discardFailedVolatileSpawn(spawned)
        originalData.BP_AmbientSpawnRollVersion = nil
        return false
    end
    if sendVolatileState then sendVolatileState(spawned) end
    pcall(function() zombie:removeFromWorld() end)
    pcall(function() zombie:removeFromSquare() end)
    BP.Debug("Replaced a natural night zombie with an ambient Volatile")
    return true
end

local function considerAmbientZombie(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local config = BP.GetConfig()
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie) then
        return false
    end

    local data = zombie:getModData()
    local rollVersion = math.floor(tonumber(config.AmbientSpawnRollVersion) or 2)
    if data.BP_IsVolatile == true or tonumber(data.BP_AmbientSpawnRollVersion) == rollVersion then
        return false
    end

    -- Do not replace a normal zombie while it is visibly close to any living
    -- player. The roll marker is intentionally left untouched so the zombie
    -- can be considered normally after every player moves outside this radius.
    local nearbyPlayer = nearestPlayer(zombie, 25)
    if nearbyPlayer then return false end

    data.BP_AmbientSpawnRollVersion = rollVersion

    local chance = math.max(0, math.min(100, tonumber(config.AmbientSpawnChancePercent) or 9))
    if ZombRand(10000) < math.floor(chance * 100) then
        return convertAmbientVolatile(zombie)
    end
    return false
end

nestSlotRecoveryKey = function(nestId, slot)
    return tostring(nestId) .. ":" .. tostring(math.floor(tonumber(slot) or 0))
end

holdVirtualizedRecoveryCandidate = function(zombie, failClosed)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie) then
        return false
    end
    local data = zombie:getModData()
    if failClosed == true then
        boundedNonVolatileHolds[zombie] = nil
        data.BP_BoundedAppearanceHold = nil
        data.BP_BoundedAppearanceHoldUntilReal = nil
    else
        local fingerprint = BP.GetZombieAppearanceFingerprint
            and BP.GetZombieAppearanceFingerprint(zombie) or tostring(zombie)
        local hold = boundedNonVolatileHolds[zombie]
        if hold and hold.fingerprint ~= fingerprint then hold = nil end
        if hold and hold.expired == true then return false end
        if not hold then
            hold = {
                fingerprint = fingerprint,
                untilAt = commandNowMilliseconds() + NON_VOLATILE_HOLD_MAX_MS,
            }
            boundedNonVolatileHolds[zombie] = hold
        end
        data.BP_BoundedAppearanceHold = true
        data.BP_BoundedAppearanceHoldUntilReal = hold.untilAt
    end
    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)
    BP.CancelZombieAttack(zombie, true, true)
    pcall(function() zombie:setPath2(nil) end)
    pcall(function() zombie:getPathFindBehavior2():reset() end)
    pcall(function() zombie:setVariable("BP_Sleeping", not BP.IsNight()) end)
    pcall(function() zombie:setUseless(true) end)
    return true
end

releaseVirtualizedRecoveryHold = function(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return end
    if BP.IsCorpseDragProxy(zombie) then
        discardCorpseDragProxyRuntime(zombie)
        return
    end
    local hold = boundedNonVolatileHolds[zombie]
    if not hold or hold.expired ~= true then
        boundedNonVolatileHolds[zombie] = nil
    end
    local data = zombie:getModData()
    if data then
        data.BP_BoundedAppearanceHold = nil
        data.BP_BoundedAppearanceHoldUntilReal = nil
    end
    if BP.IsVolatile(zombie) then return end
    BP.ClearZombieAttackOverrides(zombie)
    pcall(function() zombie:setVariable("BP_Sleeping", false) end)
    pcall(function() zombie:setUseless(false) end)
end

local function processBoundedNonVolatileHolds(now)
    for zombie, hold in pairs(boundedNonVolatileHolds) do
        if forgetForeignActor(zombie) then
            -- Zondre: only process-local reservations are forgotten.
        elseif zombie and BP.IsCorpseDragProxy(zombie) then
            discardCorpseDragProxyRuntime(zombie)
        elseif not zombie or zombie:isDead() then
            boundedNonVolatileHolds[zombie] = nil
        elseif BP.IsVolatile(zombie) then
            boundedNonVolatileHolds[zombie] = nil
            local data = zombie:getModData()
            data.BP_BoundedAppearanceHold = nil
            data.BP_BoundedAppearanceHoldUntilReal = nil
        else
            local repair = pendingOutfitImpostorRepairs[zombie]
            if repair and repair.kind == "nest-recovery" then
                boundedNonVolatileHolds[zombie] = nil
                local data = zombie:getModData()
                data.BP_BoundedAppearanceHold = nil
                data.BP_BoundedAppearanceHoldUntilReal = nil
            elseif hold.expired ~= true
                and now >= (tonumber(hold.untilAt) or 0) then
                hold.expired = true
                if repair then repair.holdExpired = true end
                releaseVirtualizedRecoveryHold(zombie)
            end
        end
    end
end

local function collectRepresentedNestSlots(excludedZombie)
    local represented = {}
    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return represented end

    for index = 0, zombies:size() - 1 do
        local zombie = zombies:get(index)
        if zombie and zombie ~= excludedZombie and BP.IsVolatile(zombie) then
            local data = zombie:getModData()
            if data and data.BP_Removing ~= true
                and data.BP_VirtualizedReplacementPending ~= true then
                local nestId = data.BP_NestId and BP.GetStableNestId(data.BP_NestId) or nil
                local slot = tonumber(data.BP_Slot)
                if nestId and slot then
                    represented[nestSlotRecoveryKey(nestId, slot)] = true
                end
            end
        end
    end
    return represented
end

local function recoveryCandidateDistance(zombie, nest, slot, slotState, legacy)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or not nest or not slotState then return nil end
    local square = zombie:getCurrentSquare()
    if not square then return nil end

    local spot = getAssignedSleepSpot(nest, slot)
    if not spot or math.floor(zombie:getZ()) ~= math.floor(spot.z) then return nil end

    if legacy == true then
        local distance = BP.Distance2D(zombie:getX(), zombie:getY(), spot.x, spot.y)
        if not isObjectInsideNest(nest, spot, zombie)
            and distance > LEGACY_NEST_SLOT_RECOVERY_RADIUS then
            return nil
        end
        return distance, spot
    end

    local bindingX = tonumber(slotState.bindingX)
    local bindingY = tonumber(slotState.bindingY)
    local bindingZ = tonumber(slotState.bindingZ)
    if not bindingX or not bindingY or not bindingZ
        or math.floor(zombie:getZ()) ~= math.floor(bindingZ) then
        return nil
    end
    local distance = BP.Distance2D(zombie:getX(), zombie:getY(), bindingX, bindingY)
    local roamRadius = tonumber(nest.roamRadius)
        or tonumber(BP.GetConfig().RoamRadius) or 55
    local maximumDistance = math.max(NEST_SLOT_RECOVERY_RADIUS, roamRadius + 10)
    if distance > maximumDistance
        and not isObjectInsideNest(nest, spot, zombie) then
        return nil
    end
    return distance, spot
end

-- Persistent outfit seeds are deliberately small and can collide. Resolve a
-- virtualized zombie only when its normalized outfit ID and spatial binding
-- select one unrepresented occupied slot without an ambiguous near-tie.
local function findNestSlotRecovery(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie)
        or BP.IsVolatile(zombie) then return nil end
    local outfitId = getPersistentOutfitBindingId(zombie)
    if not outfitId then return nil end

    local represented = collectRepresentedNestSlots(zombie)
    local exact = {}
    local legacy = {}
    local matchingBoundIdentity = false
    for _, nest in ipairs(getActiveNests()) do
        if nest.id then
            local nestId = BP.GetStableNestId(nest.id) or tostring(nest.id)
            local nestState = getExistingNestState(nest)
            local count = nestState and configuredSlotCount(nest, nestState) or 0
            for slot = 1, count do
                local slotState = nestState.slots[tostring(slot)]
                local key = nestSlotRecoveryKey(nestId, slot)
                local reservation = pendingNestSlotRecoveries[key]
                if slotState and slotState.spawned == true
                    and slotState.recoveryPending ~= true
                    and not represented[key]
                    and (not reservation or reservation == zombie) then
                    local bindingCurrent = tonumber(slotState.bindingVersion)
                        == NEST_SLOT_BINDING_VERSION
                        and tonumber(slotState.bindingPersistentOutfitId) ~= nil
                    local isExact = bindingCurrent
                        and tonumber(slotState.bindingPersistentOutfitId) == outfitId
                    local isLegacy = not bindingCurrent
                    if isExact or isLegacy then
                        if isExact then matchingBoundIdentity = true end
                        local distance, spot = recoveryCandidateDistance(
                            zombie, nest, slot, slotState, isLegacy
                        )
                        if distance then
                            local target = isExact and exact or legacy
                            target[#target + 1] = {
                                nest = nest,
                                nestId = nestId,
                                slot = slot,
                                slotState = slotState,
                                key = key,
                                outfitId = outfitId,
                                distance = distance,
                                spot = spot,
                                legacy = isLegacy,
                            }
                        end
                    end
                end
            end
        end
    end

    local matches = #exact > 0 and exact or legacy
    if #matches == 0 then
        return nil, matchingBoundIdentity and "uncertain" or "none"
    end
    table.sort(matches, function(left, right)
        return left.distance < right.distance
    end)
    if #matches > 1
        and math.abs(matches[2].distance - matches[1].distance)
            <= NEST_SLOT_RECOVERY_AMBIGUITY_TILES then
        return nil, "uncertain"
    end
    return matches[1], "matched"
end

-- A virtualized Volatile can rematerialize with only its outfit identity. When
-- its nest is outside the active Sandbox subset, match the durable binding so
-- it can be removed instead of being rebuilt as a Volatile or a Generic zombie.
local function findInactiveNestSlotRetirement(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie)
        or BP.IsVolatile(zombie) then return nil end
    local outfitId = getPersistentOutfitBindingId(zombie)
    if not outfitId then return nil end

    local matches = {}
    local root = getState()
    for savedNestId, nestState in pairs(root.nests or {}) do
        local nest = BP.GetNestById(savedNestId)
        if nest and type(nestState) == "table" and not isNestActive(nest) then
            for slotKey, slotState in pairs(nestState.slots or {}) do
                local slot = tonumber(slotKey)
                local bindingCurrent = slot and slotState.spawned == true
                    and slotState.recoveryPending ~= true
                    and tonumber(slotState.bindingVersion) == NEST_SLOT_BINDING_VERSION
                    and tonumber(slotState.bindingPersistentOutfitId) == outfitId
                if bindingCurrent then
                    local distance = recoveryCandidateDistance(
                        zombie, nest, slot, slotState, false
                    )
                    if distance then
                        matches[#matches + 1] = {
                            nest = nest,
                            slot = slot,
                            slotState = slotState,
                            distance = distance,
                            outfitId = outfitId,
                        }
                    end
                end
            end
        end
    end

    table.sort(matches, function(left, right)
        return left.distance < right.distance
    end)
    if #matches == 0 then return nil end
    if #matches > 1 and math.abs(matches[2].distance - matches[1].distance)
        <= NEST_SLOT_RECOVERY_AMBIGUITY_TILES then
        return nil
    end
    return matches[1]
end

local function revalidateInactiveNestRetirement(zombie, retirement)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or not retirement then return nil end
    local nest = BP.GetNestById(retirement.nestId)
    local slot = tonumber(retirement.slot)
    if not nest or not slot or slot < 1 or isNestActive(nest) then return nil end

    if retirement.virtualized ~= true then
        local data = zombie:getModData()
        local nestId = data and data.BP_NestId
            and BP.GetStableNestId(data.BP_NestId) or nil
        if data and data.BP_IsVolatile == true
            and nestId == BP.GetStableNestId(nest.id)
            and tonumber(data.BP_Slot) == slot then
            return nest, slot
        end
        return nil
    end

    local nestState = getExistingNestState(nest)
    local slotState = nestState and nestState.slots[tostring(slot)] or nil
    if not slotState or slotState.spawned ~= true
        or slotState.recoveryPending == true
        or tonumber(slotState.bindingVersion) ~= NEST_SLOT_BINDING_VERSION
        or tonumber(slotState.bindingPersistentOutfitId)
            ~= tonumber(retirement.outfitId)
        or getPersistentOutfitBindingId(zombie) ~= tonumber(retirement.outfitId) then
        return nil
    end
    local distance = recoveryCandidateDistance(zombie, nest, slot, slotState, false)
    if not distance then return nil end
    return nest, slot
end

local function processInactiveNestRetirements()
    local processed = 0
    for zombie, retirement in pairs(pendingInactiveNestRetirements) do
        if processed >= INACTIVE_NEST_RETIRE_BUDGET then break end
        processed = processed + 1

        if forgetForeignActor(zombie) then
            -- Zondre: only process-local reservations are forgotten.
        elseif zombie and BP.IsCorpseDragProxy(zombie) then
            discardCorpseDragProxyRuntime(zombie)
            pendingInactiveNestRetirements[zombie] = nil
        elseif not zombie then
            pendingInactiveNestRetirements[zombie] = nil
        else
            local nest = BP.GetNestById(retirement.nestId)
            local slot = tonumber(retirement.slot)
            if nest and isNestActive(nest) then
                local data = zombie:getModData()
                clearInactiveNestRetirementMarker(data)
                if retirement.virtualized == true then
                    releaseVirtualizedRecoveryHold(zombie)
                    volatileAppearanceAudits[zombie] = nil
                end
                pendingInactiveNestRetirements[zombie] = nil
            elseif zombie:isDead() then
                if nest and slot then suspendNestSlotForLimit(nest, slot) end
                clearInactiveNestRetirementMarker(zombie:getModData())
                pendingInactiveNestRetirements[zombie] = nil
            else
                local validNest, validSlot = revalidateInactiveNestRetirement(
                    zombie, retirement
                )
                if validNest then
                    suspendNestSlotForLimit(validNest, validSlot)
                    local data = zombie:getModData()
                    if data then
                        clearInactiveNestRetirementMarker(data)
                        if BP.IsVolatile(zombie) then
                            data.BP_Removing = true
                            invalidateVolatileUpdateRuntime(zombie)
                            if sendVolatileRemoval then sendVolatileRemoval(zombie) end
                        else
                            data.BP_ImpostorRemoving = true
                        end
                    end
                    pcall(function() zombie:clearAggroList() end)
                    pcall(function() zombie:setTarget(nil) end)
                    pcall(function() zombie:removeFromWorld() end)
                    pcall(function() zombie:removeFromSquare() end)
                else
                    local data = zombie:getModData()
                    clearInactiveNestRetirementMarker(data)
                    if retirement.virtualized == true then
                        releaseVirtualizedRecoveryHold(zombie)
                    end
                end
                pendingInactiveNestRetirements[zombie] = nil
            end
        end
    end
end

releaseNestSlotRecovery = function(zombie, repair)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    repair = repair or (zombie and pendingOutfitImpostorRepairs[zombie]) or nil
    local data = zombie and zombie:getModData() or nil
    local nestId = repair and repair.nestId or (data and data.BP_RecoveryNestId)
    local slot = repair and repair.slot or (data and data.BP_RecoverySlot)
    if nestId and slot then
        local key = nestSlotRecoveryKey(nestId, slot)
        if pendingNestSlotRecoveries[key] == zombie then
            pendingNestSlotRecoveries[key] = nil
        end
    end
    if data then
        data.BP_VirtualizedRecoveryCandidate = nil
        data.BP_RecoveryNestId = nil
        data.BP_RecoverySlot = nil
        data.BP_RecoveryOutfitId = nil
    end
end

queueNestSlotRecovery = function(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie)
        or BP.IsVolatile(zombie) then return false end
    local data = zombie:getModData()
    local existing = pendingOutfitImpostorRepairs[zombie]
    if data and data.BP_VirtualizedRecoveryCandidate == true
        and existing and existing.kind == "nest-recovery" then
        holdVirtualizedRecoveryCandidate(zombie, true)
        return true
    end

    local match, matchStatus = findNestSlotRecovery(zombie)
    if not match then return false, matchStatus end
    if pendingNestSlotRecoveries[match.key]
        and pendingNestSlotRecoveries[match.key] ~= zombie then
        return false, "reserved"
    end

    pendingNestSlotRecoveries[match.key] = zombie
    data.BP_VirtualizedRecoveryCandidate = true
    data.BP_RecoveryNestId = match.nestId
    data.BP_RecoverySlot = match.slot
    data.BP_RecoveryOutfitId = match.outfitId
    pendingOutfitImpostorRepairs[zombie] = {
        kind = "nest-recovery",
        nextAt = 0,
        nestId = match.nestId,
        slot = match.slot,
        outfitId = match.outfitId,
        legacy = match.legacy == true,
        bindingVersion = tonumber(match.slotState.bindingVersion),
        bindingGeneration = tonumber(match.slotState.bindingGeneration),
        bindingStateVersion = tonumber(match.slotState.bindingStateVersion),
    }
    holdVirtualizedRecoveryCandidate(zombie, true)
    return true, "matched"
end

local function revalidateNestSlotRecovery(zombie, repair)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or not repair
        or repair.kind ~= "nest-recovery" then return nil end
    local square = zombie:getCurrentSquare()
    if not square then return nil end
    local nest = BP.GetNestById(repair.nestId)
    local slot = tonumber(repair.slot)
    if not nest or not isNestActive(nest) or not slot or slot < 1
        or slot > configuredSlotCount(nest) then
        return nil
    end

    local nestId = BP.GetStableNestId(nest.id) or tostring(nest.id)
    local key = nestSlotRecoveryKey(nestId, slot)
    if pendingNestSlotRecoveries[key] ~= zombie then return nil end
    if getPersistentOutfitBindingId(zombie) ~= tonumber(repair.outfitId) then
        return nil
    end

    local slotState = getSlotState(nest, slot)
    if slotState.spawned ~= true or slotState.recoveryPending == true then return nil end
    if repair.legacy == true then
        if tonumber(slotState.bindingVersion) == NEST_SLOT_BINDING_VERSION
            and tonumber(slotState.bindingPersistentOutfitId) ~= nil then
            return nil
        end
    else
        if tonumber(slotState.bindingVersion) ~= tonumber(repair.bindingVersion)
            or tonumber(slotState.bindingGeneration) ~= tonumber(repair.bindingGeneration)
            or tonumber(slotState.bindingStateVersion) ~= tonumber(repair.bindingStateVersion)
            or tonumber(slotState.bindingPersistentOutfitId) ~= tonumber(repair.outfitId) then
            return nil
        end
    end

    local represented = collectRepresentedNestSlots(zombie)
    if represented[key] then return nil end
    local _, spot = recoveryCandidateDistance(
        zombie, nest, slot, slotState, repair.legacy == true
    )
    if not spot then return nil end
    return nest, slot, spot, slotState
end

local function replaceVirtualizedNestVolatile(zombie, repair, now)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    local nest, slot, spot, slotState = revalidateNestSlotRecovery(zombie, repair)
    if not nest then return "invalid" end
    holdVirtualizedRecoveryCandidate(zombie, true)

    local square = zombie:getCurrentSquare()
    if not square then return "invalid" end
    local female = false
    local direction = nil
    pcall(function() female = zombie:isFemale() == true end)
    pcall(function() direction = zombie:getDir() end)

    -- The factory call runs inside the protected per-Volatile lore window. This
    -- is required because B42 cannot reliably rewrite Strength/Memory after a
    -- vanilla object has already been materialized.
    local list = BP.SpawnVolatileInOutfit(
        square:getX(), square:getY(), square:getZ(), female and 100 or 0
    )
    local spawned = list and list:size() > 0 and list:get(0) or nil
    if not spawned or BP.IsForeignActor(spawned) then return "retry" end

    local data = spawned:getModData()
    data.BP_DeferNestBinding = true
    data.BP_VirtualizedReplacementPending = true
    data.BP_AppearanceApplied = nil
    beginVolatileSpawnInitialization(data)
    applyVolatile(spawned, nest, slot, true)
    if direction then pcall(function() spawned:setDir(direction) end) end
    if not stabilizeNewVolatile(spawned) then
        discardFailedVolatileSpawn(spawned, true)
        return "retry"
    end

    local configuredHealth = math.max(0.1, math.min(
        BP.MaxNetworkVolatileHealth or 32.0,
        tonumber(BP.GetConfig().VolatileHealth) or 12.0
    ))
    local savedHealth = tonumber(slotState.bindingHealth)
    if savedHealth and savedHealth > 0 then
        pcall(function() spawned:setHealth(math.min(savedHealth, configuredHealth)) end)
    end

    -- Saved state can be stale across dawn/midnight. Derive the new state from
    -- the current phase and position, then publish that authoritative result.
    processVolatile(spawned, nest, slot, spot, BP.GetWorldHour())
    data.BP_DeferNestBinding = nil
    if not persistNestSlotBinding(spawned, nest, slot, true) then
        if sendVolatileRemoval then sendVolatileRemoval(spawned) end
        discardFailedVolatileSpawn(spawned, true)
        return "retry"
    end
    data.BP_VirtualizedReplacementPending = nil
    slotState.spawned = true
    slotState.lastSeenAt = BP.GetWorldHour()
    slotState.respawnAt = nil
    slotState.recoveryPending = nil
    slotState.recoveryDespawnedAt = nil
    slotState.recoveryArmed = nil
    if sendVolatileState then sendVolatileState(spawned) end
    -- A full scoped snapshot safely prunes the old online ID without sending a
    -- stale targeted tombstone after B42 may already have reused that ID.
    nextFullSyncAt = 0
    nextFullSyncRealAt = 0

    local originalData = zombie:getModData()
    originalData.BP_ImpostorRemoving = true
    originalData.BP_VirtualizedRecoveryCandidate = nil
    pcall(function() zombie:clearAggroList() end)
    pcall(function() zombie:setTarget(nil) end)
    pcall(function() zombie:removeFromWorld() end)
    pcall(function() zombie:removeFromSquare() end)
    releaseNestSlotRecovery(zombie, repair)
    BP.Debug("Rebuilt virtualized nest Volatile for " .. tostring(nest.id)
        .. " slot " .. tostring(slot))
    return "recovered"
end

local function retireDeadVirtualizedRecoveryCandidate(zombie, repair)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    repair = repair or (zombie and pendingOutfitImpostorRepairs[zombie]) or nil
    local data = zombie and zombie:getModData() or nil
    local nestId = repair and repair.nestId or (data and data.BP_RecoveryNestId)
    local slot = tonumber(repair and repair.slot or (data and data.BP_RecoverySlot))
    local nest = nestId and BP.GetNestById(nestId) or nil
    if nest and slot then
        local key = nestSlotRecoveryKey(
            BP.GetStableNestId(nest.id) or tostring(nest.id), slot
        )
        if pendingNestSlotRecoveries[key] == zombie then
            local slotState = getSlotState(nest, slot)
            slotState.spawned = false
            slotState.lastSeenAt = nil
            slotState.recoveryPending = nil
            slotState.recoveryDespawnedAt = nil
            slotState.recoveryArmed = nil
            slotState.respawnAt = BP.GetWorldHour()
                + (tonumber(BP.GetConfig().RespawnHours) or 24)
            clearNestSlotBinding(slotState)
        end
    end
    releaseNestSlotRecovery(zombie, repair)
    if zombie then pendingOutfitImpostorRepairs[zombie] = nil end
end

repairVolatileOutfitImpostor = function(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or zombie:isDead() or BP.IsCorpseDragProxy(zombie)
        or BP.IsVolatile(zombie) then return false end

    if not BP.HasVolatileAppearance or not BP.HasVolatileAppearance(zombie) then
        return false
    end

    -- Population virtualization keeps this appearance but drops every BP_*
    -- field. Give a matching occupied nest slot first refusal before treating
    -- the object as a vanilla outfit-pool impostor.
    local queued, matchStatus = queueNestSlotRecovery(zombie)
    if queued then return true end

    local inactiveMatch = findInactiveNestSlotRetirement(zombie)
    if inactiveMatch and queueInactiveNestRetirement(
        zombie, inactiveMatch.nest, inactiveMatch.slot, true
    ) then
        return true
    end

    holdVirtualizedRecoveryCandidate(zombie)

    -- Do not mutate the Java zombie list from OnZombieUpdate. Queue the rare
    -- outfit-only impostor and replace it from a bounded OnTick worker instead.
    -- A short grace lets global ModData and population objects finish loading.
    if not pendingOutfitImpostorRepairs[zombie] then
        pendingOutfitImpostorRepairs[zombie] = {
            kind = matchStatus == "uncertain" and "uncertain" or "impostor",
            nextAt = commandNowMilliseconds() + OUTFIT_RECOVERY_UNCERTAIN_GRACE_MS,
        }
    end
    return true
end

local function processMalformedVolatileSpawns()
    local processed = 0
    for zombie in pairs(pendingMalformedVolatileRetirements) do
        if processed >= MALFORMED_VOLATILE_RETIRE_BUDGET then break end
        processed = processed + 1

        if forgetForeignActor(zombie) then
            -- Zondre: only process-local reservations are forgotten.
        elseif zombie and BP.IsCorpseDragProxy(zombie) then
            discardCorpseDragProxyRuntime(zombie)
        elseif not zombie or zombie:isDead() or not BP.IsVolatile(zombie) then
            if zombie then
                local data = zombie:getModData()
                if data then data.BP_MalformedAppearancePending = nil end
            end
            pendingMalformedVolatileRetirements[zombie] = nil
        elseif hasCompleteVolatileAppearance(zombie) then
            local data = zombie:getModData()
            data.BP_AppearanceApplied = true
            data.BP_MalformedAppearancePending = nil
            pendingMalformedVolatileRetirements[zombie] = nil
            local runtime = volatileUpdateRuntime[zombie]
            if runtime then runtime.appearanceVerified = true end
        else
            local data = zombie:getModData()
            data.BP_MalformedAppearancePending = nil
            pendingMalformedVolatileRetirements[zombie] = nil

            local nest = data.BP_NestId and BP.GetNestById(data.BP_NestId) or nil
            local slot = tonumber(data.BP_Slot)
            local spot = nest and slot and getAssignedSleepSpot(nest, slot) or nil
            if nest and slot and spot then
                retireNestVolatileForRecovery(
                    zombie, nest, slot, spot, BP.GetWorldHour()
                )
            else
                removeAmbientVolatile(zombie)
            end
            BP.Debug("Retired a Volatile whose custom appearance did not load")
        end
    end
end

local function processOutfitImpostorRepairs()
    local now = commandNowMilliseconds()
    refreshVolatileUpdateSnapshot(now)
    appearanceAuditClockMs = now
    processInactiveNestRetirements()
    processMalformedVolatileSpawns()
    processBoundedNonVolatileHolds(now)

    local processed = 0
    for zombie, repair in pairs(pendingOutfitImpostorRepairs) do
        if processed >= OUTFIT_IMPOSTOR_REPAIR_BUDGET then break end

        if forgetForeignActor(zombie) then
            -- Zondre: only process-local reservations are forgotten.
        elseif zombie and BP.IsCorpseDragProxy(zombie) then
            discardCorpseDragProxyRuntime(zombie, repair)
        elseif not zombie then
            pendingOutfitImpostorRepairs[zombie] = nil
        elseif zombie:isDead() then
            if repair.kind == "nest-recovery" then
                retireDeadVirtualizedRecoveryCandidate(zombie, repair)
            else
                pendingOutfitImpostorRepairs[zombie] = nil
            end
        elseif BP.IsVolatile(zombie) then
            if repair.kind == "nest-recovery" then
                releaseNestSlotRecovery(zombie, repair)
            end
            pendingOutfitImpostorRepairs[zombie] = nil
        elseif now >= (tonumber(repair.nextAt) or 0) then
            processed = processed + 1

            if repair.kind == "nest-recovery" then
                local result = replaceVirtualizedNestVolatile(zombie, repair, now)
                if result == "recovered" then
                    pendingOutfitImpostorRepairs[zombie] = nil
                elseif result == "retry" then
                    holdVirtualizedRecoveryCandidate(zombie, true)
                    repair.nextAt = now + APPEARANCE_AUDIT_FINAL_RETRY_MS
                else
                    releaseNestSlotRecovery(zombie, repair)
                    if BP.HasVolatileAppearance
                        and BP.HasVolatileAppearance(zombie) then
                        holdVirtualizedRecoveryCandidate(zombie)
                        pendingOutfitImpostorRepairs[zombie] = {
                            kind = "impostor",
                            nextAt = now + OUTFIT_RECOVERY_UNCERTAIN_GRACE_MS,
                        }
                    else
                        releaseVirtualizedRecoveryHold(zombie)
                        pendingOutfitImpostorRepairs[zombie] = nil
                    end
                end
            else
                local queued, matchStatus = queueNestSlotRecovery(zombie)
                local inactiveMatch = not queued
                    and findInactiveNestSlotRetirement(zombie) or nil
                if queued then
                    -- The durable binding became available during the grace
                    -- window. The replacement runs on the next bounded tick.
                elseif inactiveMatch and queueInactiveNestRetirement(
                    zombie, inactiveMatch.nest, inactiveMatch.slot, true
                ) then
                    pendingOutfitImpostorRepairs[zombie] = nil
                elseif repair.kind == "uncertain" and matchStatus == "uncertain" then
                    holdVirtualizedRecoveryCandidate(zombie)
                    repair.nextAt = now + OUTFIT_RECOVERY_UNCERTAIN_GRACE_MS
                elseif repair.kind == "uncertain" then
                    -- The ambiguity disappeared without yielding a valid slot.
                    -- Start the normal impostor grace from this point.
                    repair.kind = "impostor"
                    repair.nextAt = now + OUTFIT_RECOVERY_UNCERTAIN_GRACE_MS
                elseif repair.replacementSpawned == true then
                    pcall(function() zombie:removeFromWorld() end)
                    pcall(function() zombie:removeFromSquare() end)
                    local square = nil
                    pcall(function() square = zombie:getCurrentSquare() end)
                    if square then
                        repair.nextAt = now + APPEARANCE_AUDIT_RETRY_MS
                    else
                        pendingOutfitImpostorRepairs[zombie] = nil
                    end
                elseif not BP.HasVolatileAppearance
                    or not BP.HasVolatileAppearance(zombie) then
                    releaseVirtualizedRecoveryHold(zombie)
                    pendingOutfitImpostorRepairs[zombie] = nil
                else
                    local square = zombie:getCurrentSquare()
                    if not square then
                        releaseVirtualizedRecoveryHold(zombie)
                        pendingOutfitImpostorRepairs[zombie] = nil
                    else
                        local female = false
                        pcall(function() female = zombie:isFemale() == true end)

                        local list = nil
                        local spawnedOk = pcall(function()
                            list = addZombiesInOutfit(
                                square:getX(), square:getY(), square:getZ(),
                                1, "Generic01", female and 100 or 0
                            )
                        end)
                        local spawned = spawnedOk and list and list:size() > 0
                            and list:get(0) or nil

                        if not spawned or BP.IsForeignActor(spawned) then
                            -- Leave the original appearance intact so the next
                            -- bounded retry can still identify and repair it.
                            repair.nextAt = now + APPEARANCE_AUDIT_FINAL_RETRY_MS
                        else
                            local originalData = zombie:getModData()
                            local replacementData = spawned:getModData()
                            replacementData.BP_AmbientSpawnRollVersion =
                                originalData.BP_AmbientSpawnRollVersion
                            pcall(function() spawned:setDir(zombie:getDir()) end)

                            repair.replacementSpawned = true
                            repair.nextAt = now + APPEARANCE_AUDIT_RETRY_MS
                            originalData.BP_ImpostorRemoving = true
                            pcall(function() zombie:removeFromWorld() end)
                            pcall(function() zombie:removeFromSquare() end)
                            BP.Debug("Replaced a vanilla zombie wearing the Volatile appearance")
                        end
                    end
                end
            end
        end
    end
end

local function scanForAmbientVolatiles()
    local config = BP.GetConfig()
    local mayConvert = config.AmbientVolatilesEnabled ~= false and BP.IsHuntingTime()

    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return end

    local zombieCount = zombies:size()
    if zombieCount <= 0 then
        ambientScanCursor = 0
        return
    end

    -- Snapshot only a bounded slice before replacing any zombies. The Java
    -- zombie list mutates during conversion, so processing references after
    -- collection avoids invalid indices while retaining a rotating cursor.
    local candidates = {}
    local scanCount = math.min(zombieCount, AMBIENT_SCAN_BUDGET)
    for _ = 1, scanCount do
        if ambientScanCursor >= zombieCount then ambientScanCursor = 0 end
        candidates[#candidates + 1] = zombies:get(ambientScanCursor)
        ambientScanCursor = ambientScanCursor + 1
    end

    local conversions = 0
    for _, zombie in ipairs(candidates) do
        local repaired = not BP.IsCorpseDragProxy(zombie)
            and repairVolatileOutfitImpostor(zombie) or false
        if mayConvert and not repaired
            and conversions < AMBIENT_CONVERSION_BUDGET
            and considerAmbientZombie(zombie) then
            conversions = conversions + 1
        end
    end
end

local function processAmbientVolatiles()
    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return end

    local now = BP.GetWorldHour()
    for i = zombies:size() - 1, 0, -1 do
        local zombie = zombies:get(i)
        local data = zombie and zombie:getModData() or nil
        if zombie and not zombie:isDead() and data
            and (data.BP_Ambient == true or data.BP_DebugSpawn == true)
            and not BP.IsCorpseDragProxy(zombie) then
            if data.BP_DebugSpawn == true then data.BP_Ambient = true end
            applyConfiguredVolatileHealth(zombie, data)
            if BP.IsHuntingTime() then
                local exposed, alreadyDrove = refreshUVExposure(zombie, now, true)
                if exposed then
                    if not alreadyDrove
                        and (tonumber(data.BP_NextUVDriveAt) or 0) <= now then
                        BP.DriveUVFlee(zombie)
                        data.BP_NextUVDriveAt = now + 0.003
                    end
                else
                    if data.BP_State == "uv" then
                        BP.ReleaseUVFlee(zombie)
                    end
                    local stateChanged = setVolatileState(zombie, "ambient-night")
                    if stateChanged then
                        stateChanged = clearMoveTarget(zombie) or stateChanged
                    end
                    data.BP_DayEscapeStartedAt = nil
                    data.BP_NextEscapeTargetAt = nil
                    wakeVolatile(zombie)
                    publishVolatile(zombie, stateChanged)
                end
            else
                driveAmbientDayEscape(zombie, now)
            end
        end
    end
end

local function buildVolatileEntry(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not BP.IsVolatile(zombie) then return nil end
    local id = BP.GetZombieID(zombie)
    if not BP.IsValidNetworkZombieID(id) then return nil end
    local data = ensureVolatileIdentity(zombie)
    return {
        id = id,
        generation = tonumber(data.BP_Generation),
        stateVersion = tonumber(data.BP_StateVersion) or 1,
        loreVersion = math.floor(tonumber(BP.GetConfig().VolatileLoreVersion) or 1),
        state = tostring(data.BP_State or "night"),
        nestId = data.BP_NestId and tostring(data.BP_NestId) or nil,
        slot = tonumber(data.BP_Slot),
        ambient = data.BP_Ambient == true,
        uvUntil = tonumber(data.BP_UVUntil),
        targetX = tonumber(data.BP_UVTargetX),
        targetY = tonumber(data.BP_UVTargetY),
        targetZ = tonumber(data.BP_UVTargetZ),
        moveX = tonumber(data.BP_MoveTargetX),
        moveY = tonumber(data.BP_MoveTargetY),
        moveZ = tonumber(data.BP_MoveTargetZ),
    }
end

local function getSyncRadius()
    return math.max(1, finiteNumber(BP.GetConfig().SyncRadius) or 120)
end

local function isZombieRelevantToPlayer(player, zombie, zTolerance)
    if not player or not zombie then return false end
    zTolerance = math.max(0, math.floor(finiteNumber(zTolerance) or 0))
    if math.abs(math.floor(player:getZ()) - math.floor(zombie:getZ())) > zTolerance then
        return false
    end
    return BP.Distance2D(player:getX(), player:getY(), zombie:getX(), zombie:getY()) <= getSyncRadius()
end

local function getPlayerScopeId(player)
    if not player then return "default" end
    local ok, id = pcall(function() return player:getOnlineID() end)
    if ok and id ~= nil then return tostring(id) end
    return tostring(player)
end

local function copyNetworkEntry(entry)
    local copy = {}
    for key, value in pairs(entry or {}) do copy[key] = value end
    return copy
end

local function sendToRelevantPlayers(zombie, command, args, zTolerance)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not isServer() or not zombie then return end
    for _, player in ipairs(getPlayers()) do
        if isZombieRelevantToPlayer(player, zombie, zTolerance) then
            sendServerCommand(player, BP.Module, command, args)
        end
    end
end

local function buildSyncEntries(player)
    local entries = {}
    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return entries end

    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if BP.IsVolatile(zombie)
            and (not player or isZombieRelevantToPlayer(player, zombie, 2)) then
            local entry = buildVolatileEntry(zombie)
            if entry then entries[#entries + 1] = entry end
        end
    end

    return entries
end

local function sendConfigSync(player, snapshotSequence)
    if not isServer() or not player then return end
    applySandboxConfigWithUVTransition(false)
    local authoritativeConfig = BP.SerializeAuthoritativeConfig
        and BP.SerializeAuthoritativeConfig(BP.GetConfig()) or { values = {} }
    sendServerCommand(player, BP.Module, "ConfigSync", {
        authoritativeConfig = authoritativeConfig,
        snapshotSequence = snapshotSequence or currentSnapshotSequence(),
    })
end

local function sendSync(player, snapshotSequence)
    if not isServer() or not player then return end
    snapshotSequence = snapshotSequence or nextSnapshotSequence()
    sendServerCommand(player, BP.Module, "VolatileSync", {
        entries = buildSyncEntries(player),
        snapshotSequence = snapshotSequence,
        scopeId = getPlayerScopeId(player),
    })
end

local function sendSyncToAllPlayers()
    if not isServer() then return end
    local players = getPlayers()
    if #players == 0 then return end

    local entriesByPlayer = {}
    for _, player in ipairs(players) do entriesByPlayer[player] = {} end

    -- Scan the server zombie list once, then distribute only Volatile entries
    -- to relevant players. The old path repeated a full zombie scan per player.
    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if zombies then
        for i = 0, zombies:size() - 1 do
            local zombie = zombies:get(i)
            if BP.IsVolatile(zombie) then
                local entry = buildVolatileEntry(zombie)
                if entry then
                    for _, player in ipairs(players) do
                        if isZombieRelevantToPlayer(player, zombie, 2) then
                            local entries = entriesByPlayer[player]
                            entries[#entries + 1] = entry
                        end
                    end
                end
            end
        end
    end

    local snapshotSequence = nextSnapshotSequence()
    for _, player in ipairs(players) do
        sendConfigSync(player, snapshotSequence)
        sendServerCommand(player, BP.Module, "VolatileSync", {
            entries = entriesByPlayer[player],
            snapshotSequence = snapshotSequence,
            scopeId = getPlayerScopeId(player),
        })
    end
end

sendVolatileState = function(zombie, player)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not isServer() then return end
    local entry = buildVolatileEntry(zombie)
    if not entry then
        if BP.IsVolatile(zombie) then
            zombie:getModData().BP_InitialSyncPending = true
        end
        return false
    end
    zombie:getModData().BP_InitialSyncPending = nil
    entry.snapshotSequence = nextSnapshotSequence()
    if player then
        if isZombieRelevantToPlayer(player, zombie, 2) then
            local scopedEntry = copyNetworkEntry(entry)
            scopedEntry.scopeId = getPlayerScopeId(player)
            sendServerCommand(player, BP.Module, "VolatileState", scopedEntry)
        end
    else
        for _, relevantPlayer in ipairs(getPlayers()) do
            if isZombieRelevantToPlayer(relevantPlayer, zombie, 2) then
                local scopedEntry = copyNetworkEntry(entry)
                scopedEntry.scopeId = getPlayerScopeId(relevantPlayer)
                sendServerCommand(relevantPlayer, BP.Module, "VolatileState", scopedEntry)
            end
        end
    end
    return true
end

sendVolatileRemoval = function(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not isServer() or not zombie or BP.IsCorpseDragProxy(zombie) then return end
    local data = ensureVolatileIdentity(zombie)
    if not data then return end
    data.BP_StateVersion = math.floor(tonumber(data.BP_StateVersion) or 0) + 1
    local id = BP.GetZombieID(zombie)
    if not BP.IsValidNetworkZombieID(id) then return end
    local args = {
        id = id,
        generation = tonumber(data.BP_Generation),
        stateVersion = data.BP_StateVersion,
        snapshotSequence = nextSnapshotSequence(),
    }
    sendToRelevantPlayers(zombie, "VolatileRemove", args, 2)
end

sendVolatileSound = function(zombie, kind)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not isServer() or not zombie or BP.IsCorpseDragProxy(zombie)
        or not kind then return end
    local data = ensureVolatileIdentity(zombie)
    if not data then return end
    local id = BP.GetZombieID(zombie)
    if not BP.IsValidNetworkZombieID(id) then return end
    sendToRelevantPlayers(zombie, "VolatileSound", {
        id = id,
        generation = tonumber(data.BP_Generation),
        snapshotSequence = currentSnapshotSequence(),
        kind = tostring(kind),
    }, 1)
end

local function validateUVReport(player, zombie, lightX, lightY, lightZ)
    if not BP.IsUVMechanicsEnabled() or not player
        or not BP.IsVolatile(zombie) or not BP.IsNight() then return false end

    lightX = finiteNumber(lightX)
    lightY = finiteNumber(lightY)
    lightZ = finiteNumber(lightZ)
    if not lightX or not lightY or not lightZ then return false end

    if math.floor(player:getZ()) ~= math.floor(zombie:getZ()) then return false end
    if BP.Distance2D(player:getX(), player:getY(), zombie:getX(), zombie:getY()) > getSyncRadius() then
        return false
    end
    if math.floor(lightZ) ~= math.floor(zombie:getZ()) then return false end
    if BP.Distance2D(zombie:getX(), zombie:getY(), lightX, lightY)
        > (BP.GetUVGuardRadius() + 1) then
        return false
    end

    local cell = getCell()
    local light = cell and cell:getLightSourceAt(
        math.floor(lightX), math.floor(lightY), math.floor(lightZ)
    ) or nil
    return light ~= nil and BP.IsUVLightSource(light)
end

local function findVolatileByIdentity(onlineId, generation)
    local cell = getCell()
    local zombies = cell and cell:getZombieList() or nil
    if not zombies then return nil end

    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if BP.IsVolatile(zombie) and BP.GetZombieID(zombie) == onlineId then
            local data = ensureVolatileIdentity(zombie)
            if tonumber(data.BP_Generation) == generation then return zombie, data end
        end
    end
    return nil
end

-- A client can receive a zombie object after the state delta that identified
-- it, especially when entering the sync radius or taking MP ownership. Resolve
-- only that visible zombie instead of requesting another full-world snapshot.
local function handleVolatileProbe(player, args)
    args = args or {}
    local onlineId = finiteNumber(args.id or args.zombieId)
    local probeToken = normalizeAppearanceProbeToken(args.probeToken)
    if not player or not BP.IsValidNetworkZombieID(onlineId)
        or not probeToken then return end
    -- From this point the echoed field contains only the validated scalar.
    args.probeToken = probeToken

    local zombie = BP.FindZombieByOnlineID(onlineId)
    if not zombie or zombie:isDead()
        or not isZombieRelevantToPlayer(player, zombie, 2) then return end

    if BP.IsCorpseDragProxy(zombie) then
        sendServerCommand(player, BP.Module, "VolatileProbeResult", {
            id = onlineId,
            probeToken = args.probeToken,
            status = "corpse",
        })
        discardCorpseDragProxyRuntime(zombie)
        return
    end

    if BP.IsVolatile(zombie) then
        sendVolatileState(zombie, player)
        local data = ensureVolatileIdentity(zombie)
        sendServerCommand(player, BP.Module, "VolatileProbeResult", {
            id = onlineId,
            generation = data and tonumber(data.BP_Generation) or nil,
            probeToken = args.probeToken,
            status = "volatile",
        })
    elseif BP.HasVolatileAppearance and BP.HasVolatileAppearance(zombie) then
        -- The server owns identity. Durable nest-slot recovery runs before the
        -- ordinary outfit-impostor cleanup; clients never promote appearance.
        local repairing = repairVolatileOutfitImpostor(zombie) == true
        sendServerCommand(player, BP.Module, "VolatileProbeResult", {
            id = onlineId,
            probeToken = args.probeToken,
            status = repairing and "repairing" or "ordinary",
        })
    else
        sendServerCommand(player, BP.Module, "VolatileProbeResult", {
            id = onlineId,
            probeToken = args.probeToken,
            status = "ordinary",
        })
    end
end

local function handleUVReport(player, args)
    if not BP.IsUVMechanicsEnabled() then return end
    args = args or {}
    local onlineId = finiteNumber(args.id or args.zombieId)
    local generation = finiteNumber(args.generation)
    local lightX = finiteNumber(args.lightX)
    local lightY = finiteNumber(args.lightY)
    local lightZ = finiteNumber(args.lightZ)
    if not BP.IsValidNetworkZombieID(onlineId) then return end
    if not generation or generation < 1 or generation ~= math.floor(generation) then return end
    if not lightX or not lightY or not lightZ then return end

    local zombie, data = findVolatileByIdentity(onlineId, generation)
    if not zombie or not data then return end
    if not validateUVReport(player, zombie, lightX, lightY, lightZ) then return end

    local now = BP.GetWorldHour()
    -- Cancel a currently resolving bite before applying the report cooldown or
    -- calculating a new path. This remains server-authoritative.
    if (tonumber(data.BP_LastUVReport) or 0) > now then
        if (tonumber(data.BP_UVUntil) or 0) > now then
            BP.HoldUVGuard(zombie, false)
        end
        return
    end

    BP.HoldUVGuard(zombie, false)

    local reacted, targetX, targetY, targetZ = BP.FleeFromUV(zombie, lightX, lightY, lightZ)
    if reacted and isServer() then
        data.BP_LastUVReport = now
            + (tonumber(BP.GetConfig().UVReportCooldownHours) or 0.004)
        data.BP_UVTargetX = targetX
        data.BP_UVTargetY = targetY
        data.BP_UVTargetZ = targetZ
        data.BP_NextUVDriveAt = now + 0.003
        local runtime = volatileUpdateRuntime[zombie]
        if runtime then
            local realNow = getVolatileUpdateSnapshot()
            runtime.nextUVDriveRealAt = realNow + VOLATILE_UV_DRIVE_RETRY_MS
        end
        setVolatileState(zombie, "uv", true)
        sendVolatileState(zombie)
    else
        -- A validated active lamp must remain fail-closed even when no escape
        -- path can be built. Publish a targetless UV lease; expiry retries it.
        data.BP_State = "uv"
        data.BP_UVUntil = now + BP.GetUVFleeDurationHours()
        data.BP_UVLightX = lightX
        data.BP_UVLightY = lightY
        data.BP_UVLightZ = lightZ
        data.BP_UVTargetX = nil
        data.BP_UVTargetY = nil
        data.BP_UVTargetZ = nil
        data.BP_NextUVDriveAt = nil
        data.BP_LastUVReport = now
            + (tonumber(BP.GetConfig().UVReportCooldownHours) or 0.004)
        BP.HoldUVGuard(zombie, false)
        setVolatileState(zombie, "uv", true)
        sendVolatileState(zombie)
    end
end

local function onClientCommand(module, command, player, args)
    if module ~= BP.Module then return end
    if command == "ProbeVolatile" then
        if not allowClientCommand(player, command) then return end
        handleVolatileProbe(player, args)
    elseif command == "UVReport" then
        if not BP.IsUVMechanicsEnabled() then return end
        if not allowClientCommand(player, command) then return end
        handleUVReport(player, args)
    elseif command == "RequestSync" then
        if not allowClientCommand(player, command) then return end
        local snapshotSequence = nextSnapshotSequence()
        sendConfigSync(player, snapshotSequence)
        sendSync(player, snapshotSequence)
    elseif command == "DebugSpawn2" then
        if not allowClientCommand(player, command) then return end

        local permitted = false
        if Capability and Capability.AnimalCheats then
            local ok, result = pcall(function()
                local role = player:getRole()
                return role and role:hasCapability(Capability.AnimalCheats)
            end)
            permitted = ok and result == true
        end
        if permitted then spawnDebugVolatiles(player, 2) end
    end
end

local function clearVolatileLoot(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if BP.IsCorpseDragProxy(zombie) then return end
    local inventory = zombie and zombie:getInventory()
    if not inventory then return end

    local items = inventory:getItems()
    for index = items:size() - 1, 0, -1 do
        local item = items:get(index)
        if item and item:getFullType() ~= "BlackoutPredators.BP_Volatile" then
            -- Remove ordinary outfit pieces as worn items before deleting them from
            -- the inventory. BP_Volatile stays equipped to preserve the corpse model.
            if zombie.removeWornItem then
                pcall(function() zombie:removeWornItem(item, false) end)
            end
            inventory:Remove(item)
        end
    end
end

local function queueInitCorpseCleanup(zombie, data)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or BP.IsCorpseDragProxy(zombie) or not data then return end
    -- IsoDeadBody copies zombie modData after OnZombieDead returns. Preserve the
    -- live online ID until that engine transition finishes, then remove only the
    -- specifically marked initialization corpse on the following server tick.
    data.BP_InitFailureCorpse = true
    pendingInitCorpses[#pendingInitCorpses + 1] = {
        x = math.floor(zombie:getX()),
        y = math.floor(zombie:getY()),
        z = math.floor(zombie:getZ()),
        generation = tonumber(data.BP_Generation),
        readyTick = corpseCleanupTick + 1,
        expiresAt = commandNowMilliseconds() + 10000,
    }
end

local function processInitCorpseCleanup()
    if #pendingInitCorpses == 0 then return end
    corpseCleanupTick = corpseCleanupTick + 1

    local cell = getCell()
    local now = commandNowMilliseconds()
    for queueIndex = #pendingInitCorpses, 1, -1 do
        local entry = pendingInitCorpses[queueIndex]
        local finished = now >= (tonumber(entry.expiresAt) or 0)
        if cell and corpseCleanupTick >= (tonumber(entry.readyTick) or 0) then
            for offsetY = -1, 1 do
                for offsetX = -1, 1 do
                    local square = cell:getGridSquare(
                        entry.x + offsetX, entry.y + offsetY, entry.z
                    )
                    local objects = square and square:getStaticMovingObjects() or nil
                    if objects then
                        for objectIndex = objects:size() - 1, 0, -1 do
                            local body = objects:get(objectIndex)
                            if isType(body, "IsoDeadBody") then
                                local bodyData = body:getModData()
                                if not BP.IsForeignActor(body)
                                    and bodyData and bodyData.BP_InitFailureCorpse == true
                                    and (not entry.generation
                                        or tonumber(bodyData.BP_Generation)
                                            == entry.generation) then
                                    local bodySquare = body:getSquare() or square
                                    bodySquare:removeCorpse(body, false)
                                    finished = true
                                    break
                                end
                            end
                        end
                    end
                    if finished then break end
                end
                if finished then break end
            end
        end
        if finished then table.remove(pendingInitCorpses, queueIndex) end
    end
end

local function onVolatileHit(zombie, wielder)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie or BP.IsCorpseDragProxy(zombie) then return end
    local data = zombie:getModData()
    if data and data.BP_IsVolatile == true then
        -- A real combat hit during the short factory grace must still count as
        -- a legitimate kill rather than an initialization corpse.
        if data.BP_SpawnInitializing == true then
            data.BP_SpawnWasHit = true
        end

        -- Sleeping Volatiles are intentionally kept outside vanilla AI through
        -- setUseless(true). A direct hit must therefore wake them explicitly;
        -- relying on the next minute-level proximity scan leaves a hittable,
        -- motionless zombie and can let the player kill it without retaliation.
        if data.BP_State == "sleeping" and not zombie:isDead() then
            local attacker = isType(wielder, "IsoPlayer") and wielder or nil
            if attacker and attacker:isDead() then attacker = nil end

            if BP.IsDawnRetreat() then
                local nest = BP.GetNestById(data.BP_NestId)
                local slot = tonumber(data.BP_Slot)
                local spot = nest and slot and getAssignedSleepSpot(nest, slot) or nil
                if spot then returnVolatileToNest(zombie,nest,slot,spot)
                else driveAmbientDayEscape(zombie,BP.GetWorldHour()) end
            elseif BP.IsNight() then
                wakeVolatile(zombie)
                local changed = setVolatileState(zombie, "night")
                changed = clearMoveTarget(zombie) or changed
                if attacker then
                    pcall(function() zombie:setTarget(attacker) end)
                end
                publishVolatile(zombie, changed)
            else
                local nest = BP.GetNestById(data.BP_NestId)
                local slot = tonumber(data.BP_Slot)
                local spot = nest and slot and getAssignedSleepSpot(nest, slot) or nil

                -- Daylight confinement still wins over combat. A player firing
                -- into the nest from outdoors wakes the Volatile but cannot lure
                -- it out; an intruder inside becomes its immediate target.
                if attacker and nest and spot
                    and not isObjectInsideNest(nest, spot, attacker) then
                    attacker = nil
                end
                alertVolatile(
                    zombie, BP.GetWorldHour(), attacker,
                    attacker and attacker:getX() or nil,
                    attacker and attacker:getY() or nil,
                    attacker and attacker:getZ() or nil
                )
            end
        end

        persistNestSlotBinding(zombie, nil, nil, true)
        if sendVolatileSound then sendVolatileSound(zombie, "hit") end
    end
end

local function onZombieDead(zombie)
    -- Zondre: foreign ownership wins over stale BP flags / outfit identity.
    if BP.IsForeignActor(zombie) then return false end
    if not zombie then return end
    if BP.IsCorpseDragProxy(zombie) then
        discardCorpseDragProxyRuntime(zombie)
        return
    end
    local data = zombie:getModData()
    if data and data.BP_InactiveNestRetirementCandidate == true then
        local retirement = pendingInactiveNestRetirements[zombie]
        local nestId = retirement and retirement.nestId or data.BP_InactiveNestId
        local slot = tonumber(
            retirement and retirement.slot or data.BP_InactiveNestSlot
        )
        local nest = nestId and BP.GetNestById(nestId) or nil
        clearVolatileLoot(zombie)
        invalidateVolatileUpdateRuntime(zombie)
        if data.BP_IsVolatile == true and sendVolatileRemoval then
            sendVolatileRemoval(zombie)
        end
        if nest and slot then
            if isNestActive(nest) then
                local slotState = getSlotState(nest, slot)
                clearNestSlotBinding(slotState)
                slotState.spawned = false
                slotState.lastSeenAt = nil
                slotState.recoveryPending = nil
                slotState.recoveryDespawnedAt = nil
                slotState.recoveryArmed = nil
                slotState.respawnAt = BP.GetWorldHour()
                    + (tonumber(BP.GetConfig().RespawnHours) or 24)
            else
                suspendNestSlotForLimit(nest, slot)
            end
        end
        clearInactiveNestRetirementMarker(data)
        pendingInactiveNestRetirements[zombie] = nil
        return
    end
    if data and data.BP_VirtualizedRecoveryCandidate == true then
        -- The native population object died between detection and the bounded
        -- factory swap. Open its occupied slot exactly once instead of leaving
        -- spawned=true forever.
        clearVolatileLoot(zombie)
        retireDeadVirtualizedRecoveryCandidate(zombie)
        return
    end
    if data and data.BP_VirtualizedReplacementPending == true then
        -- A failed factory object never owned the durable slot binding; the old
        -- appearance candidate remains queued for retry.
        invalidateVolatileUpdateRuntime(zombie)
        if sendVolatileRemoval then sendVolatileRemoval(zombie) end
        queueInitCorpseCleanup(zombie, data)
        return
    end
    if not data or data.BP_IsVolatile ~= true then return end
    invalidateVolatileUpdateRuntime(zombie)

    clearVolatileLoot(zombie)

    local spawnInitDeadline = tonumber(data.BP_SpawnInitUntilReal)
    local initializationFailure = data.BP_SpawnInitializing == true
        and data.BP_SpawnWasHit ~= true
        and (not spawnInitDeadline
            or commandNowMilliseconds() <= spawnInitDeadline)
    if initializationFailure then
        -- A factory/network initialization failure is not a player-cleared
        -- nest. Let B42 finish its death packet with the valid online ID, then
        -- remove the marked corpse on the next server tick and retry the slot.
        if sendVolatileRemoval then sendVolatileRemoval(zombie) end
        queueInitCorpseCleanup(zombie, data)
        local failedNest = BP.GetNestById(data.BP_NestId)
        local failedSlot = tonumber(data.BP_Slot)
        if failedNest and failedSlot then
            local failedState = getSlotState(failedNest, failedSlot)
            clearNestSlotBinding(failedState)
            failedState.spawned = false
            failedState.lastSeenAt = nil
            failedState.recoveryPending = nil
            failedState.recoveryDespawnedAt = nil
            failedState.recoveryArmed = nil
            failedState.respawnAt = BP.GetWorldHour() + 0.01
        end
        return
    end

    if sendVolatileSound then sendVolatileSound(zombie, "death") end
    if sendVolatileRemoval then sendVolatileRemoval(zombie) end

    local nest = BP.GetNestById(data.BP_NestId)
    local slot = tonumber(data.BP_Slot)
    if not nest or not slot then return end

    local slotState = getSlotState(nest, slot)
    clearNestSlotBinding(slotState)
    slotState.spawned = false
    slotState.lastSeenAt = nil
    slotState.recoveryPending = nil
    slotState.recoveryDespawnedAt = nil
    slotState.recoveryArmed = nil
    -- A replacement Volatile gets a fresh valid indoor spawn square.
    slotState.sleepX = nil
    slotState.sleepY = nil
    slotState.sleepZ = nil
    slotState.respawnAt = BP.GetWorldHour() + (tonumber(BP.GetConfig().RespawnHours) or 24)
end

local function strengthProteinXpFactor(player, perk)
    local strengthPerk = Perks and Perks.Strength or nil
    local isStrength = strengthPerk ~= nil and perk == strengthPerk
    if not isStrength and perk and perk.getId then
        pcall(function() isStrength = tostring(perk:getId()) == "Strength" end)
    end
    if not isStrength then return 1 end

    local nutrition = nil
    local proteins = nil
    pcall(function() nutrition = player:getNutrition() end)
    if nutrition then
        pcall(function() proteins = finiteNumber(nutrition:getProteins()) end)
    end
    proteins = proteins or 0
    if proteins > 50 and proteins < 300 then return 1.5 end
    if proteins < -300 then return 0.7 end
    return 1
end

-- Events.AddXP is emitted by the authoritative SP/server XP path after all
-- book, trait, protein and Sandbox multipliers have produced the real gain.
-- Add that final gain once more without normal multipliers for an exact 2x
-- total during the configured Volatile hours. The bonus emits AddXP again, so
-- the weak-key guard is essential to prevent recursion for each player.
local function onVolatileNightXp(owner, perk, amount)
    if not owner or not perk or not isType(owner, "IsoPlayer")
        or owner:isDead() then return end
    if nightXpGuards[owner] == true or not BP.IsNight() then return end

    local gain = finiteNumber(amount)
    if not gain or gain <= 0 then return end

    local proteinFactor = strengthProteinXpFactor(owner, perk)
    local rawBonus = gain / proteinFactor
    if not finiteNumber(rawBonus) or rawBonus <= 0 then return end

    nightXpGuards[owner] = true
    local ok, err = pcall(addXpNoMultiplier, owner, perk, rawBonus)
    nightXpGuards[owner] = nil
    if not ok then
        BP.Debug("Could not apply the Volatile-hours XP bonus: " .. tostring(err))
    end
end

local function onInitGlobalModData()
    state = nil
    nextFullSyncAt = 0
    nextFullSyncRealAt = 0
    nextProcessRealAt = 0
    ambientScanCursor = 0
    pendingInitCorpses = {}
    corpseCleanupTick = 0
    volatileAppearanceAudits = setmetatable({}, { __mode = "k" })
    volatileUpdateRuntime = setmetatable({}, { __mode = "k" })
    pendingOutfitImpostorRepairs = setmetatable({}, { __mode = "k" })
    pendingMalformedVolatileRetirements = setmetatable({}, { __mode = "k" })
    pendingInactiveNestRetirements = setmetatable({}, { __mode = "k" })
    boundedNonVolatileHolds = setmetatable({}, { __mode = "k" })
    pendingNestSlotRecoveries = {}
    legacyUnboundSlotFirstSeen = {}
    migratedLegacyNestStateIds = {}
    resetActiveNestCache()
    nightXpGuards = setmetatable({}, { __mode = "k" })
    appearanceAuditClockMs = 0
    volatileUpdateClockReady = false
    volatileUpdateClockMs = 0
    volatileUpdateWorldHour = 0
    volatileUpdateIsNight = false
    volatileHealthConfigKey = ""
    volatileAnimationConfigKey = ""
    uvDisableCleanupApplied = false
    sandboxConfigSyncPending = false
    applySandboxConfigWithUVTransition(true)
    refreshVolatileUpdateSnapshot()
    getState()
end

local function processAndSync()
    local realNow = commandNowMilliseconds()
    if realNow < nextProcessRealAt then return end
    nextProcessRealAt = realNow + 250

    local _, changed = applySandboxConfigWithUVTransition(false)
    local sandboxChanged = math.max(
        tonumber(changed) or 0,
        sandboxConfigSyncPending and 1 or 0
    )
    sandboxConfigSyncPending = false
    refreshVolatileUpdateSnapshot(realNow)
    if sandboxChanged > 0 then nextFullSyncAt = 0 end

    scanForAmbientVolatiles()
    processAmbientVolatiles()
    processNests()
    local now = volatileUpdateWorldHour
    if now >= nextFullSyncAt and realNow >= nextFullSyncRealAt then
        sendSyncToAllPlayers()
        local minutes = math.max(
            1,
            finiteNumber(BP.GetConfig().FullSyncIntervalMinutes) or 5
        )
        nextFullSyncAt = now + (minutes / 60)
        -- MP sleep/time acceleration must not turn game-minute snapshots into
        -- a real-time packet flood.
        nextFullSyncRealAt = realNow + 2000
    end
end

if not BP.ServerEventsRegistered then
    Events.OnInitGlobalModData.Add(onInitGlobalModData)
    Events.EveryOneMinute.Add(processAndSync)
    Events.OnTick.Add(processInitCorpseCleanup)
    Events.OnZombieDead.Add(onZombieDead)
    if Events.OnHitZombie then Events.OnHitZombie.Add(onVolatileHit) end
    Events.OnClientCommand.Add(onClientCommand)
    if Events.OnZombieUpdate then
        Events.OnZombieUpdate.Add(enforceVolatileUpdate)
    end
    if Events.OnWorldSound then
        Events.OnWorldSound.Add(onWorldSound)
    end
    BP.ServerEventsRegistered = true
end

-- Keep new handlers hot-reload-safe even when the main event block was
-- registered by an older version of this file in the same game process.
if Events.OnTick then
    if BP._OutfitImpostorRepairHandler then
        pcall(function()
            Events.OnTick.Remove(BP._OutfitImpostorRepairHandler)
        end)
    end
    BP._OutfitImpostorRepairHandler = processOutfitImpostorRepairs
    Events.OnTick.Add(BP._OutfitImpostorRepairHandler)
end

if Events.AddXP then
    if BP._VolatileNightXpHandler then
        pcall(function() Events.AddXP.Remove(BP._VolatileNightXpHandler) end)
    end
    BP._VolatileNightXpHandler = onVolatileNightXp
    Events.AddXP.Add(BP._VolatileNightXpHandler)
end
