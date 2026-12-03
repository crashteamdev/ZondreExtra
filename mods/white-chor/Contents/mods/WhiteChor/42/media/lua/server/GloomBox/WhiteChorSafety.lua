-- Server-only: no protocol, client assets, profile IDs or item changes.
if not isServer() then return end
local C=GloomBoxWhiteChor
assert(C,'White Choir shared definitions must be loaded first')
function C.safetyFloorProtected(square)
    local floor=square:getFloor()
    if floor==nil then return true end -- fail closed on missing ground
    if floor:hasModData() then
        local md=floor:getModData()
        if md.isMovedThumpable or md.playerConstruction or md.pouredFloor or md.shovelled then return true end
    end
    local sprite=floor:getSpriteName()
    if type(sprite)~='string' then return true end
    -- Native natural terrain and roads, never carpentry or interior floors.
    return not (sprite:match('^blends_natural_01_%d+$')
        or sprite:match('^blends_street_01_%d+$'))
end
