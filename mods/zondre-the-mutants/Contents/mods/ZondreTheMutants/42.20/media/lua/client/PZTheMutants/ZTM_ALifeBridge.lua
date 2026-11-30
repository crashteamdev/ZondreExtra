require "PZTheMutants/PZM_PublicAPI"
PZTheMutants.ZondreBridge = PZTheMutants.ZondreBridge or {}
local Bridge = PZTheMutants.ZondreBridge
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
local Foreign = PZTheMutants.ZondreForeign

-- Ordinary NPC pursuit is supplied by A-Life, not by our player-only abilities.
-- Special action packets and dormant Weepers always outrank A-Life steering.
function Bridge.canHunt(zombie)
    if Foreign.isClaimed(zombie) or not PZTheMutants.API.isMutant(zombie) then return false end
    local ok, allowed = pcall(function()
        if zombie:isDead() or zombie:getCurrentSquare() == nil
            or zombie:isRemoteZombie() or zombie:isUseless()
            or zombie:isSitAgainstWall() then return false end
        local network = PZTheMutants.ClientNetwork
        -- Missing network state at startup is not permission to steal control.
        if not network or not network.getActionState then return false end
        if network.getActionState(zombie:getOnlineID()) ~= nil then return false end
        local presentations = PZTheMutants.ActionPresentation
        if presentations and presentations.getPresentation
            and presentations.getPresentation(zombie:getOnlineID()) then return false end
        local runtime = PZTheMutants.Registry and PZTheMutants.Registry.get(zombie)
        if runtime and runtime.action then return false end
        return true
    end)
    return ok and allowed == true
end

local function relinquish(horde, zombie)
    if horde.bites and horde.bites[zombie] then
        horde.bites[zombie] = nil
        horde.biteCount = math.max(0, (horde.biteCount or 0) - 1)
    end
    if horde.playerClaims then horde.playerClaims[zombie] = nil end
    if horde.sprinting and horde.sprinting[zombie] ~= nil then
        horde.sprinting[zombie] = nil
        horde.sprintCount = math.max(0, (horde.sprintCount or 0) - 1)
        if not Foreign.isClaimed(zombie) and not zombie:isRemoteZombie() then
            zombie:clearVariable("ALifeHordeChase")
        end
    end
    if Foreign.isClaimed(zombie) or zombie:isRemoteZombie() then return end
    local data = zombie:getModData()
    data.ALifeHold = nil
    data.ALifeChasePathX, data.ALifeChasePathY = nil, nil
    data.ALifeChaseTargetId = nil
    data.ALifeChaseLastX, data.ALifeChaseLastY = nil, nil
    data.ALifeChaseProgressAt, data.ALifeChaseRepathAtMs = nil, nil
    -- Do not cancel paths / wake the zombie / release Mutants' action lease.
end

function Bridge.install()
    local horde = ProjectALife and ProjectALife.HordeRelations
    if not horde then return end
    local context = contextFor(horde)
    for _, key in ipairs({ "steersHere", "think", "wake", "applyHold",
        "yieldToPlayer", "pursueStep", "startBite", "landBite",
        "clearChase", "settleStep", "markSprint" }) do
        local original = horde[key]
        local installed = Registry.wrappers[original]
        if type(original) == "function" and not (installed and installed.ZondreTheMutants == context) then
            local wrapped = function(zombie, ...)
                if PZTheMutants.API.isMutant(zombie) and not Bridge.canHunt(zombie) then
                    relinquish(horde, zombie)
                    return false
                end
                return original(zombie, ...)
            end
            local owners = {}
            for owner, token in pairs(installed or {}) do owners[owner] = token end
            owners.ZondreTheMutants = context
            Registry.wrappers[wrapped] = owners
            horde[key] = wrapped
        end
    end
end
Bridge.install()
Events.OnGameStart.Add(Bridge.install)
local ticks = 0
Events.OnTick.Add(function()
    ticks = ticks + 1
    if ticks % 300 == 0 then Bridge.install() end
end)
