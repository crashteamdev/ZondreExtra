require "BlackoutPredators_Shared"
require "ZBP_CombatPolicy"
require "ZBP_WanderingBridge"
local BP = BlackoutPredators
BP.ZondreBridge = BP.ZondreBridge or {}
local Bridge = BP.ZondreBridge
-- Shared provenance: independently idempotent adapters otherwise wrap each
-- other's outer function on every retry. Weak maps retain no obsolete chains.
ZondreALifeBridgeRegistry = ZondreALifeBridgeRegistry or {
    wrappers = setmetatable({}, { __mode = "k" }),
    contexts = setmetatable({}, { __mode = "k" }),
    sequence = 0,
}
local Registry = ZondreALifeBridgeRegistry
local function contextFor(horde)
    if not Registry.contexts[horde] then
        Registry.sequence = Registry.sequence + 1
        Registry.contexts[horde] = Registry.sequence
    end
    return Registry.contexts[horde]
end

local function dataOf(zombie)
    local ok, data = pcall(function() return zombie:getModData() end)
    if ok and type(data) == "table" then return data end
end

-- A-Life 1.3.15 exposes the bite ledger/count but no cancellation API. Drop
-- its bookkeeping on handoff; never cancel a newly constructed BP UV path.
local function relinquish(horde, zombie)
    if horde.bites and horde.bites[zombie] then
        horde.bites[zombie] = nil
        horde.biteCount = math.max(0, (horde.biteCount or 0) - 1)
    end
    if horde.playerClaims then horde.playerClaims[zombie] = nil end
    if horde.sprinting and horde.sprinting[zombie] ~= nil then
        local raised = horde.sprinting[zombie]
        horde.sprinting[zombie] = nil
        horde.sprintCount = math.max(0, (horde.sprintCount or 0) - 1)
        if raised and BP.CanControlZombie(zombie) then
            pcall(function() zombie:clearVariable("ALifeHordeChase") end)
        end
    end
    if not BP.CanControlZombie(zombie) then return end
    local data = dataOf(zombie)
    if not data then return end
    data.ALifeHold = nil
    data.ALifeChasePathX, data.ALifeChasePathY = nil, nil
    data.ALifeChaseTargetId = nil
    data.ALifeChaseLastX, data.ALifeChaseLastY = nil, nil
    data.ALifeChaseProgressAt, data.ALifeChaseRepathAtMs = nil, nil
end

local function intercepted(zombie)
    -- Ordinary zombies, corpse proxies and all NPCs keep A-Life's own rules.
    return BP.IsVolatile(zombie) and not BP.CanALifeHunt(zombie)
end

local function wrap(horde, name)
    local original = horde[name]
    if type(original) ~= "function" then return end
    local context = contextFor(horde)
    local installed = Registry.wrappers[original]
    if installed and installed.ZondreBlackoutPredators == context then return end
    local wrapped = function(zombie, ...)
        if intercepted(zombie) then
            relinquish(horde, zombie)
            return false
        end
        return original(zombie, ...)
    end
    local owners = {}
    for owner, token in pairs(installed or {}) do owners[owner] = token end
    owners.ZondreBlackoutPredators = context
    Registry.wrappers[wrapped] = owners
    horde[name] = wrapped
end

function Bridge.install()
    local horde = ProjectALife and ProjectALife.HordeRelations
    if horde then
        -- Registered callbacks dereference these public helpers dynamically.
        for _, name in ipairs({ "steersHere", "think", "wake", "applyHold",
            "yieldToPlayer", "pursueStep", "startBite", "landBite",
            "clearChase", "settleStep", "markSprint" }) do
            wrap(horde, name)
        end
    end
    BP.ZondreWanderingBridge.install()
end

Bridge.install()
Events.OnGameStart.Add(Bridge.install)
-- A-Life and its own WZ adapter may load after us. Retry slowly, idempotently;
-- also detects replacement tables / functions after a runtime re-registration.
local ticks = 0
Events.OnTick.Add(function()
    ticks = ticks + 1
    if ticks % 300 == 0 then Bridge.install() end
end)
