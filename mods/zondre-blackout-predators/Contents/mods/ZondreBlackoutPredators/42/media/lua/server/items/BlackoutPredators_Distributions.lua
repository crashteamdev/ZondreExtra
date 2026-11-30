require "Items/ProceduralDistributions"

local locations = {
    "GasStorageMechanics",
    "MechanicShelfElectric",
    "RadioFactoryComponents",
    "StoreShelfElectronics",
    "ToolStoreTools",
}

for _, name in ipairs(locations) do
    local distribution = ProceduralDistributions.list[name]
    if distribution and distribution.items then
        table.insert(distribution.items, "Base.LightBulbPurple")
        table.insert(distribution.items, 2)
    end
end
