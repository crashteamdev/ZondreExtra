-- Zondre: physical A-Life NPCs are IsoZombie shells, not ambient zombies.
-- Never cache a negative answer: Java objects are pooled and ownership may
-- arrive after the first update / network packet.
BlackoutPredators = BlackoutPredators or {}
local BP = BlackoutPredators

local function read(character, method, key)
    local ok, value = pcall(function()
        if character[method] then
            -- Kahlua's Java binding counts a trailing nil as an argument.
            -- Zero-argument getters (getModData) must not receive that nil.
            if key == nil then return character[method](character) end
            return character[method](character, key)
        end
    end)
    if ok then return value end
end

local function uid(value)
    return value ~= nil and value ~= false and tostring(value) ~= ""
        and tostring(value) ~= "0" and tostring(value) ~= "false"
end

function BP.IsALifeNPC(character)
    if not character then return false end
    local data = read(character, "getModData")
    if type(data) == "table" and (data.ProjectALifeOwned == true
        or data.ProjectALifeActor == true or uid(data.ProjectALifeUID)) then
        return true
    end
    -- Probe independently: an unavailable ModData / lowercase accessor must
    -- not hide a native marker provided by A-Life's animation adapter.
    if uid(read(character, "GetVariable", "ALifeUID"))
        or uid(read(character, "getVariableString", "ALifeUID")) then
        return true
    end
    return read(character, "getVariableBoolean", "ALifeActor") == true
        or read(character, "GetVariable", "ALifeActor") == true
        or read(character, "GetVariable", "ALifeActor") == "true"
end

function BP.IsForeignActor(character)
    if not character then return false end
    if BP.IsALifeNPC(character) then return true end
    -- Optional forward compatibility. No dependency on The Mutants is added.
    local api = PZTheMutants and PZTheMutants.API
    if api and type(api.isMutant) == "function" then
        local ok, claimed = pcall(api.isMutant, character)
        if ok and claimed == true then return true end
    end
    return false
end
