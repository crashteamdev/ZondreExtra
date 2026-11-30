--[[
    PZM_BodyLocations.lua
    Author: SiaCatty

    Registers the custom body locations used by Mutant presentation items.
]]

require "NPCs/BodyLocations"

local function setupBodyLocations()
    local group = BodyLocations.getGroup("Human")
    local mutantBodyLocation = ItemBodyLocation.get(ResourceLocation.of("PZTheMutants:MutantBody"))
    local invisibleArmorBodyLocation01 = ItemBodyLocation.get(ResourceLocation.of("PZTheMutants:InvisibleArmor01"))
    local invisibleArmorBodyLocation02 = ItemBodyLocation.get(ResourceLocation.of("PZTheMutants:InvisibleArmor02"))
    local invisibleSensoryBodyLocation = ItemBodyLocation.get(ResourceLocation.of("PZTheMutants:InvisibleSensory"))

    group:getOrCreateLocation(mutantBodyLocation)

    local underwearBottomIndex =
        group:indexOf(ItemBodyLocation.UNDERWEAR_BOTTOM)

    group:moveLocationToIndex(
        mutantBodyLocation,
        underwearBottomIndex
    )
    group:getOrCreateLocation(invisibleArmorBodyLocation01)
    group:getOrCreateLocation(invisibleArmorBodyLocation02)
    group:getOrCreateLocation(invisibleSensoryBodyLocation)
end

Events.OnGameBoot.Add(setupBodyLocations)
