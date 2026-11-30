require "BlackoutPredators_Shared"
local BP = BlackoutPredators
BP.ZondreWanderingBridge = BP.ZondreWanderingBridge or { wrappers = {} }
local Bridge = BP.ZondreWanderingBridge

local function excluded(zombie)
    if BP.IsForeignActor(zombie) then return "foreign" end
    if BP.IsVolatile(zombie) or BP.HasVolatileAppearance(zombie) then return "special" end
end

function Bridge.install()
    -- Shared: the Zondre WZ fork has a server-side brain as well as a client
    -- executor. Guard both discovery and the final path write, including
    -- creatures converted after joining a horde.
    if type(wzIsValidZombie) == "function" and not Bridge.wrappers[wzIsValidZombie] then
        local original = wzIsValidZombie
        local wrapped = function(zombie, ...)
            local reason = excluded(zombie)
            if reason then return false, reason end
            return original(zombie, ...)
        end
        Bridge.wrappers[wrapped] = true
        wzIsValidZombie = wrapped
    end
    if type(wzDoPath) == "function" and not Bridge.wrappers[wzDoPath] then
        local original = wzDoPath
        local wrapped = function(zombie, ...)
            if excluded(zombie) then return end
            return original(zombie, ...)
        end
        Bridge.wrappers[wrapped] = true
        wzDoPath = wrapped
    end
end

Bridge.install()
Events.OnGameStart.Add(Bridge.install)
Events.OnInitGlobalModData.Add(Bridge.install)
local ticks = 0
Events.OnTick.Add(function()
    ticks = ticks + 1
    if ticks % 300 == 0 then Bridge.install() end
end)
