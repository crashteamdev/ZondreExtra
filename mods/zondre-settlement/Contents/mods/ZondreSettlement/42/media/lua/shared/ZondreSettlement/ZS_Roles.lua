-- Settlement roles in one place: the order the menus show them in, the skill a
-- role trains and uses, how much it tires, and who counts as "on watch".
-- Pure tables and functions: the server, the panel and the tests share them.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Roles = ZS.Roles or {}
ZS.Roles = Roles

Roles.LIST = { "follow", "idle", "rest", "guard", "patrol", "watch", "farmer", "scavenger", "medic", "cook",
    "builder", "cleaner", "radio", "quarantine" }

-- the skill a role uses (ZS_Skills)
Roles.skill = { guard = "guard", patrol = "guard", watch = "guard", farmer = "farm", scavenger = "scav",
    medic = "medic", cook = "cook", builder = "build", cleaner = "clean", radio = "radio" }

-- rest points an hour of this role costs (negative) or gives back (positive)
Roles.load = { follow = -2.5, idle = 5, rest = 9, guard = -4, patrol = -5, farmer = -3.5, scavenger = 4,
    medic = -2.5, cook = -2.5, builder = -4.5, cleaner = -3.5, radio = -2, quarantine = 3 }

-- roles that are work: an exhausted settler drops them until rested
Roles.work = { guard = true, patrol = true, watch = true, farmer = true, scavenger = true, medic = true,
    cook = true, builder = true, cleaner = true, radio = true }

-- what a building of the base has to have for the role to work (ZS_Buildings)
Roles.needs = { cook = "stoves", radio = "radios" }

-- The night watchman sleeps by day and stands watch by night.
function Roles.onDuty(role, night)
    if role == "guard" or role == "patrol" then return true end
    if role == "watch" then return night == true end
    return false
end

-- Is this settler keeping watch right now (guards, patrols, the watchman at night)?
function Roles.watching(member, night)
    if member == nil then return false end
    if member.exhausted then return false end
    if night == nil then night = ZS.isNight() end
    return Roles.onDuty(member.role, night)
end

-- rest change for one hour (positive = recovers)
function Roles.restDelta(member, night, away)
    local role = member.role or "idle"
    if member.exhausted then return Roles.load.rest end
    if role == "watch" then return night and -5 or 8 end
    if role == "scavenger" and away then return -4 end
    local delta = Roles.load[role] or 0
    -- sleeping at night
    if delta > 0 and night then delta = delta + 3 end
    return delta
end

return Roles
