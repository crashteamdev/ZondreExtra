--[[
    PZM_MutantVisuals.lua
    Author: SiaCatty

    Clears vanilla BodyVisual overlays that conflict with full-body Mutant meshes.
]]

require "PZTheMutants/PZM_Core"
require "PZTheMutants/ZTM_ForeignActors"

PZTheMutants.MutantVisuals = PZTheMutants.MutantVisuals or {}

local MutantVisuals = PZTheMutants.MutantVisuals

---@param zombie IsoZombie
---@return boolean changed
function MutantVisuals.clearVanillaBodyVisuals(zombie)
    if PZTheMutants.ZondreForeign.isClaimed(zombie) then return false end
    if zombie == nil then
        return false
    end

    local humanVisual = zombie:getHumanVisual()

    if humanVisual == nil then
        return false
    end

    local bodyVisuals = humanVisual:getBodyVisuals()

    if bodyVisuals == nil or bodyVisuals:size() == 0 then
        return false
    end

    bodyVisuals:clear()

    -- Dedicated/host server does not need a model rebuild.
    -- SP and MP clients do, otherwise an already-built model may keep displaying the removed BodyVisual until another rebuild occurs.
    if not isServer() then
        zombie:resetModelNextFrame()
    end

    return true
end
