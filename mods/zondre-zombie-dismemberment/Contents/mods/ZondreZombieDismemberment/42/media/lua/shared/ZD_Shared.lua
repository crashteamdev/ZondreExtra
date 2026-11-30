-- Zondre: shared state helpers of Zombie Dismemberment (fork of ChokoGrimes'
-- Zombie Dismemberment [B42.21]). The state table format of the original
-- ({L, R, LegL, LegR, Head}) and the modData keys ZD_L/ZD_R/ZD_LegL/ZD_LegR/ZD_Head
-- are kept. New: a compact state code for the network, the outfit key used to
-- recognise a zombie after it was unloaded, sandbox access and the list of
-- zombies that belong to other mods.
ZombieDismemberment = ZombieDismemberment or {}
local ZD = ZombieDismemberment

ZD.MODKEY = "ZombieDismembermentB42"
ZD.VERSION = "Zondre 0.1.0"

-- One stump item per cut, all on the multi-item ZedDmg body location.
ZD.VISUALS = {
    ForeArm = {
        L = "ZombieDismemberment.ZD_ForeArm_L",
        R = "ZombieDismemberment.ZD_ForeArm_R",
    },
    UpperArm = {
        L = "ZombieDismemberment.ZD_UpperArm_L",
        R = "ZombieDismemberment.ZD_UpperArm_R",
    },
    WholeLeg = {
        L = "ZombieDismemberment.ZD_Leg_L",
        R = "ZombieDismemberment.ZD_Leg_R",
    },
    Head = { L = "ZombieDismemberment.ZD_Head" },
}

ZD.ALL_VISUALS = {
    "ZombieDismemberment.ZD_Head",
    "ZombieDismemberment.ZD_ForeArm_L",
    "ZombieDismemberment.ZD_ForeArm_R",
    "ZombieDismemberment.ZD_UpperArm_L",
    "ZombieDismemberment.ZD_UpperArm_R",
    "ZombieDismemberment.ZD_Leg_L",
    "ZombieDismemberment.ZD_Leg_R",
}

-- Item type -> state piece, for zombies/corpses that carry stumps as worn
-- items (corpses that reanimate). Includes the original's corpse items.
ZD.CARRIERS = {
    ["ZombieDismemberment.ZD_ForeArm_L"] = {"L", "ForeArm"},
    ["ZombieDismemberment.ZD_ForeArm_R"] = {"R", "ForeArm"},
    ["ZombieDismemberment.ZD_UpperArm_L"] = {"L", "UpperArm"},
    ["ZombieDismemberment.ZD_UpperArm_R"] = {"R", "UpperArm"},
    ["ZombieDismemberment.ZD_Leg_L"] = {"LegL", "WholeLeg"},
    ["ZombieDismemberment.ZD_Leg_R"] = {"LegR", "WholeLeg"},
    ["ZombieDismemberment.ZD_Head"] = {"Head", "Decapitated"},
    ["ZombieDismemberment.ZD_Corpse_ForeArm_L"] = {"L", "ForeArm"},
    ["ZombieDismemberment.ZD_Corpse_ForeArm_R"] = {"R", "ForeArm"},
    ["ZombieDismemberment.ZD_Corpse_UpperArm_L"] = {"L", "UpperArm"},
    ["ZombieDismemberment.ZD_Corpse_UpperArm_R"] = {"R", "UpperArm"},
    ["ZombieDismemberment.ZD_Corpse_Leg_L"] = {"LegL", "WholeLeg"},
    ["ZombieDismemberment.ZD_Corpse_Leg_R"] = {"LegR", "WholeLeg"},
    ["ZombieDismemberment.ZD_Corpse_Head"] = {"Head", "Decapitated"},
}

function ZD.isStumpType(itemType)
    return itemType ~= nil and ZD.CARRIERS[itemType] ~= nil
end

function ZD.validSide(side)
    return side == "L" or side == "R"
end

function ZD.validCut(cut)
    return cut == "ForeArm" or cut == "UpperArm"
end

function ZD.validLeg(cut)
    return cut == "WholeLeg"
end

function ZD.validHead(cut)
    return cut == "Decapitated"
end

function ZD.copyState(state)
    if type(state) ~= "table" then return {} end
    local out = {}
    if ZD.validCut(state.L) then out.L = state.L end
    if ZD.validCut(state.R) then out.R = state.R end
    if ZD.validLeg(state.LegL) then out.LegL = state.LegL end
    if ZD.validLeg(state.LegR) then out.LegR = state.LegR end
    if ZD.validHead(state.Head) then out.Head = state.Head end
    return out
end

function ZD.hasState(state)
    return type(state) == "table" and (ZD.validCut(state.L) or ZD.validCut(state.R)
        or ZD.validLeg(state.LegL) or ZD.validLeg(state.LegR) or ZD.validHead(state.Head))
end

local function strongerArmCut(a, b)
    if a == "UpperArm" or b == "UpperArm" then return "UpperArm" end
    if a == "ForeArm" or b == "ForeArm" then return "ForeArm" end
    return nil
end

-- Cuts only accumulate: a state never loses a cut it had.
function ZD.mergeStates(a, b)
    a = type(a) == "table" and a or {}
    b = type(b) == "table" and b or {}
    local out = {}
    out.L = strongerArmCut(a.L, b.L)
    out.R = strongerArmCut(a.R, b.R)
    if ZD.validLeg(a.LegL) or ZD.validLeg(b.LegL) then out.LegL = "WholeLeg" end
    if ZD.validLeg(a.LegR) or ZD.validLeg(b.LegR) then out.LegR = "WholeLeg" end
    if ZD.validHead(a.Head) or ZD.validHead(b.Head) then out.Head = "Decapitated" end
    return out
end

function ZD.stateSignature(state)
    if type(state) ~= "table" then return "-|-|-|-|-" end
    return table.concat({
        tostring(state.L or "-"),
        tostring(state.R or "-"),
        tostring(state.LegL or "-"),
        tostring(state.LegR or "-"),
        tostring(state.Head or "-"),
    }, "|")
end

-- Network code: L + 3*R + 9*LegL + 18*LegR + 36*Head, arms 0 none/1 fore/2 upper.
local ARM_CODE = { ForeArm = 1, UpperArm = 2 }
local ARM_NAME = { [1] = "ForeArm", [2] = "UpperArm" }
ZD.MAX_CODE = 71

function ZD.encode(state)
    state = ZD.copyState(state)
    return (ARM_CODE[state.L] or 0) + 3 * (ARM_CODE[state.R] or 0)
        + (state.LegL and 9 or 0) + (state.LegR and 18 or 0) + (state.Head and 36 or 0)
end

function ZD.decode(code)
    if type(code) ~= "number" or code ~= math.floor(code) or code < 0 or code > ZD.MAX_CODE then
        return nil
    end
    local out = {}
    if code >= 36 then out.Head = "Decapitated"; code = code - 36 end
    if code >= 18 then out.LegR = "WholeLeg"; code = code - 18 end
    if code >= 9 then out.LegL = "WholeLeg"; code = code - 9 end
    local r = math.floor(code / 3)
    local l = code - 3 * r
    out.L = ARM_NAME[l]
    out.R = ARM_NAME[r]
    return out
end

-- modData (live zombies, corpses) -----------------------------------------------

function ZD.readState(object)
    local md = object:getModData()
    return ZD.copyState({ L = md.ZD_L, R = md.ZD_R, LegL = md.ZD_LegL, LegR = md.ZD_LegR, Head = md.ZD_Head })
end

function ZD.writeState(object, state)
    local md = object:getModData()
    local clean = ZD.copyState(state)
    md.ZD_L = clean.L
    md.ZD_R = clean.R
    md.ZD_LegL = clean.LegL
    md.ZD_LegR = clean.LegR
    md.ZD_Head = clean.Head
    return clean
end

-- Persistent outfit id without the "hat fell off" bit (0x8000): the server
-- sets that bit when a hat falls, the id is otherwise fixed for the zombie and
-- is sent to every client when the zombie is created there.
function ZD.outfitKey(zombie)
    local ok, id = pcall(function() return zombie:getPersistentOutfitID() end)
    if not ok or type(id) ~= "number" or id == 0 then return nil end
    -- low 16 bits via floor: Kahlua's % keeps the sign of a negative
    -- (female) id, unlike Lua 5.1 (checked by tests/native_checks.lua)
    local low = id - math.floor(id / 65536) * 65536
    if low >= 32768 then id = id - 32768 end
    return id
end

-- sandbox ------------------------------------------------------------------------

function ZD.sandbox(name, fallback)
    local root = SandboxVars and SandboxVars.ZombieDismemberment
    if root and root[name] ~= nil then return root[name] end
    return fallback
end

ZD.GEAR_CORPSE = 1
ZD.GEAR_DESTROY = 2
ZD.GEAR_KEEP = 3

function ZD.gearPolicy()
    local value = tonumber(ZD.sandbox("RemovedGear", ZD.GEAR_CORPSE))
    if value == ZD.GEAR_DESTROY or value == ZD.GEAR_KEEP then return value end
    return ZD.GEAR_CORPSE
end

-- zombies that belong to other mods -----------------------------------------------

local function call(object, method, ...)
    local ok, value = pcall(function(...)
        local fn = object[method]
        if fn then return fn(object, ...) end
    end, ...)
    if ok then return value end
end

local function setValue(v)
    return v ~= nil and v ~= false and v ~= "" and tostring(v) ~= "false" and tostring(v) ~= "0"
end

-- NPCs that are IsoZombie shells (Project A-Life, Bandits) are people: they
-- would keep shooting with a cut-off arm. Never dismembered.
function ZD.isNpc(zombie)
    local data = call(zombie, "getModData")
    if type(data) == "table" then
        if data.ProjectALifeOwned == true or data.ProjectALifeActor == true
            or setValue(data.ProjectALifeUID) then return true end
    end
    if setValue(call(zombie, "getVariableString", "ALifeUID"))
        or setValue(call(zombie, "GetVariable", "ALifeUID"))
        or setValue(call(zombie, "GetVariable", "ALifeActor"))
        or call(zombie, "getVariableBoolean", "Bandit") == true then
        return true
    end
    return false
end

-- Special zombies with their own full-body models (The Mutants, Blackout
-- Predators volatiles). Off unless the SpecialZombies sandbox option is on.
function ZD.isSpecial(zombie)
    local api = PZTheMutants and PZTheMutants.API
    if api and type(api.isMutant) == "function" then
        local ok, mutant = pcall(api.isMutant, zombie)
        if ok and mutant == true then return true end
    end
    local data = call(zombie, "getModData")
    if type(data) == "table" and data.BP_IsVolatile == true then return true end
    return false
end

function ZD.canDismember(zombie)
    if not zombie or ZD.isNpc(zombie) then return false end
    if ZD.isSpecial(zombie) and not ZD.sandbox("SpecialZombies", false) then return false end
    return true
end

return ZD
