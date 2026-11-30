-- Zondre fork: zombies owned by other mods' NPC systems.
--
-- NPC mods such as Project A-Life drive their NPCs as IsoZombie "shells".
-- Wandering Zombies must never register, group or path them.
--
-- Project A-Life stamps its shells on the server and on every client
-- (ALifeAnimationClient / ALifeAIFence.markOwned):
--   modData.ProjectALifeOwned = true, modData.ProjectALifeActor = true,
--   animation variables ALifeActor = "true" and ALifeUID = <uid>.
-- This check mirrors ProjectALife.WanderingZombiesAdapter.isOurs.

ZWZForeign = ZWZForeign or {
    -- modData keys that mark a foreign actor when set to true
    markers = { "ProjectALifeOwned", "ProjectALifeActor" },
    -- animation variables that mark a foreign actor when non-empty
    variables = { "ALifeUID", "ALifeActor" },
}

function wzIsForeignActor(zombie)
    if zombie == nil then return false end

    -- Special mutants keep their own AI even when Blackout is not enabled.
    local api = PZTheMutants and PZTheMutants.API
    if api and type(api.isMutant) == "function" then
        local okMutant, claimed = pcall(api.isMutant, zombie)
        if okMutant and claimed == true then return true end
    end

    local ok, data = pcall(zombie.getModData, zombie)
    if ok and type(data) == "table" then
        for _, key in ipairs(ZWZForeign.markers) do
            if data[key] == true then return true end
        end
    end

    for _, name in ipairs(ZWZForeign.variables) do
        local okVar, value = pcall(zombie.GetVariable, zombie, name)
        if okVar and value ~= nil and value ~= "" and value ~= "false" then return true end
    end

    return false
end
