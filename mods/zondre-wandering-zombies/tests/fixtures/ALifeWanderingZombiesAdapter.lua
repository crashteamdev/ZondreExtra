-- Verbatim copy of Project A-Life (Workshop 3803984183, author: Vice, v1.3.15)
-- 42.20/media/lua/client/ProjectALife/Compat/ALifeWanderingZombiesAdapter.lua
-- Used only to test that the fork stays compatible with A-Life's own adapter.

ProjectALife = ProjectALife or {}

local Adapter = { installed = false }
ProjectALife.WanderingZombiesAdapter = Adapter

function Adapter.isOurs(character)
    local ours = false
    pcall(function()
        local data = character:getModData()
        ours = type(data) == "table" and (data.ProjectALifeOwned == true or data.ProjectALifeActor == true)
        if not ours then
            local uid = character:GetVariable("ALifeUID")
            ours = uid ~= nil and uid ~= ""
        end
    end)
    return ours
end

function Adapter.install()
    if Adapter.installed then return true end
    if type(wzIsValidZombie) ~= "function" then return false end
    local original = wzIsValidZombie
    wzIsValidZombie = function(zombie)
        if zombie ~= nil and Adapter.isOurs(zombie) then return false end
        return original(zombie)
    end
    Adapter.installed = true
    return true
end

if type(Events) == "table" and Events.OnGameStart ~= nil then Events.OnGameStart.Add(Adapter.install) end
Adapter.install()

return Adapter
