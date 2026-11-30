--[[
    PZM_ForeignOwnership.lua
    Author: SiaCatty

    Server-side compatibility gate for IsoZombie instances owned by other runtime actor
    systems.
]]

require "PZTheMutants/PZM_OutfitPriority"

PZTheMutants.ForeignOwnership = PZTheMutants.ForeignOwnership or {}

local ForeignOwnership = PZTheMutants.ForeignOwnership
local OutfitPriority = PZTheMutants.OutfitPriority

local BANDITS_MOD_ID = "Bandits2"


---@param zombie IsoZombie
---@param persistentOutfitID integer
---@return boolean
local function PZM_matchesBanditsSpawnBrain(
    zombie,
    persistentOutfitID
)
    -- Bandits exposes this global only while its shared runtime is loaded.
    -- Never require Bandits directly: compatibility must remain optional.
    if type(GetBanditClusterData) ~= "function" then
        return false
    end

    local succeeded, cluster =
        pcall(GetBanditClusterData, persistentOutfitID)

    if not succeeded or type(cluster) ~= "table" then
        return false
    end

    local brain = cluster[persistentOutfitID]

    if type(brain) ~= "table"
        or brain.id ~= persistentOutfitID
        or type(brain.bornCoords) ~= "table" then
        return false
    end

    local bornX = tonumber(brain.bornCoords.x)
    local bornY = tonumber(brain.bornCoords.y)
    local bornZ = tonumber(brain.bornCoords.z)

    if bornX == nil or bornY == nil or bornZ == nil then
        return false
    end

    if math.floor(zombie:getX()) ~= math.floor(bornX)
        or math.floor(zombie:getY()) ~= math.floor(bornY)
        or math.floor(zombie:getZ()) ~= math.floor(bornZ) then
        return false
    end

    if type(brain.female) == "boolean"
        and zombie:isFemale() ~= brain.female then
        return false
    end

    return true
end


---@param zombie IsoZombie
---@param outfitName string|nil
---@return boolean claimed
---@return string|nil owner
---@return string|nil reason
local function PZM_isBanditsOwned(zombie, outfitName)
    -- Bandits documents this animation variable as its external runtime marker.
    local markerSucceeded, isBandit =
        pcall(function()
            return zombie:getVariableBoolean("Bandit")
        end)

    if markerSucceeded and isBandit then
        return true, BANDITS_MOD_ID, "runtime-marker"
    end

    -- Bandits creates its NPC shells with its own Naked1..N persistent outfits. 
    -- Unlike normal outfit priority, those technical actor outfits must remain protected regardless of whether Bandits loads before or after PZTheMutants.
    if type(outfitName) == "string"
        and OutfitPriority.isReady() then
        local source =
            OutfitPriority.getSource(
                outfitName,
                zombie:isFemale()
            )

        if source ~= nil and source.modId == BANDITS_MOD_ID then
            return true, BANDITS_MOD_ID, "persistent-outfit-source"
        end
    end

    -- Fallback for startup/source-reconstruction edge cases. 
    -- Bandits writes its brain into the cluster during the same spawn call, while PZM waits until a later tick before classification. 
    -- Match the spawn square as well as the ID so a non-unique persistent ID cannot cause a false claim.
    local persistentOutfitID = zombie:getPersistentOutfitID()

    if type(persistentOutfitID) == "number"
        and persistentOutfitID ~= 0
        and PZM_matchesBanditsSpawnBrain(
            zombie,
            persistentOutfitID
        ) then
        return true, BANDITS_MOD_ID, "cluster-spawn-brain"
    end

    return false, nil, nil
end

---@param zombie IsoZombie
---@param outfitName string|nil
---@return boolean claimed
---@return string|nil owner
---@return string|nil reason
function ForeignOwnership.isClaimed(zombie, outfitName)
    local claimed, owner = PZTheMutants.ZondreForeign.isClaimed(zombie)
    if claimed then return true, owner, "zondre-runtime-owner" end
    if zombie == nil then
        return false, nil, nil
    end

    return PZM_isBanditsOwned(zombie, outfitName)
end
