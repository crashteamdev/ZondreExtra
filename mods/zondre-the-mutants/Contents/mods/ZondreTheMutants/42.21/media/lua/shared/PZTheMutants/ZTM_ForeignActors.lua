-- Zondre: live ownership fence. No negative cache; IsoZombie objects are reused.
PZTheMutants = PZTheMutants or {}
PZTheMutants.ZondreForeign = PZTheMutants.ZondreForeign or {}
local Foreign = PZTheMutants.ZondreForeign

local function read(z, method, key)
    local ok, value = pcall(function()
        if z[method] then
            if key == nil then return z[method](z) end
            return z[method](z, key)
        end
    end)
    if ok then return value end
end
local function uid(v)
    return v ~= nil and v ~= false and tostring(v) ~= ""
        and tostring(v) ~= "false" and tostring(v) ~= "0"
end

function Foreign.isClaimed(z)
    if not z then return false end
    local data = read(z, "getModData")
    if type(data) == "table" then
        if data.ProjectALifeOwned == true or data.ProjectALifeActor == true
            or uid(data.ProjectALifeUID) then return true, "ProjectALifeNPCs" end
    end
    if uid(read(z, "GetVariable", "ALifeUID"))
        or uid(read(z, "getVariableString", "ALifeUID"))
        or read(z, "getVariableBoolean", "ALifeActor") == true
        or read(z, "GetVariable", "ALifeActor") == "true"
        or read(z, "GetVariable", "ALifeActor") == true then
        return true, "ProjectALifeNPCs"
    end
    if read(z, "getVariableBoolean", "Bandit") == true then return true, "Bandits2" end
    -- Never call BP.IsVolatile here: it calls our public API, causing recursion.
    if type(data) == "table" and data.BP_IsVolatile == true then
        return true, "ZondreBlackoutPredators"
    end
    local identity = PZTheMutants.Identity
    -- Ownership probing must not prematurely initialize/poison the outfit index.
    if identity and identity.isOutfitIndexLookupReady()
        and identity.getOutfitNameForPersistentOutfitID then
        local id = read(z, "getPersistentOutfitID")
        local name = identity.getOutfitNameForPersistentOutfitID(id)
        if name == "BP_Volatile" then return true, "ZondreBlackoutPredators" end
    end
    return false
end
