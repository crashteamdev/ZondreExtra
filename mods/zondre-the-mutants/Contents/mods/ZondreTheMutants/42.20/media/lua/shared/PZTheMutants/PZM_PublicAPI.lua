--[[
    PZM_PublicAPI.lua
    Author: SiaCatty

    Small read-only compatibility API for other mods.
]]

require "PZTheMutants/PZM_Identity"

PZTheMutants.API = PZTheMutants.API or {}

local API = PZTheMutants.API
local Identity = PZTheMutants.Identity

-- Public API contract version. Increment only if the public contract changes.
API.VERSION = 1


---Returns the established PZTheMutants Mutant type for an IsoZombie.
---
---This reads the zombie's canonical persistent outfit identity. 
---It does not predict deferred classification for a newly-created normal zombie.
---@param zombie IsoZombie
---@return string|nil mutantType
function API.getMutantType(zombie)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return nil end
    if zombie == nil then
        return nil
    end

    local persistentOutfitID = zombie:getPersistentOutfitID()

    return Identity.getMutantTypeForPersistentOutfitID(
        persistentOutfitID
    )
end


---Returns true only when the IsoZombie already has an established
---PZTheMutants persistent Mutant identity.
---@param zombie IsoZombie
---@return boolean
function API.isMutant(zombie)
    return API.getMutantType(zombie) ~= nil
end
