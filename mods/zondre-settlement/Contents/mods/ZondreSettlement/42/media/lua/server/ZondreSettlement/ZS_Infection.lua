-- A bite nobody talks about. A settler hurt on a supply run or in a fight at the
-- gate may have been bitten and keep it to themselves. Signs show (a cough, a
-- fever, a bandage they will not explain) and reach the journal through whoever
-- noticed; an honest person may own up. The owners can examine someone, put them
-- in quarantine, send them away or end it themselves - there is no cure. A known
-- case with a conscience may walk off to die alone. If nobody does anything, they
-- turn wherever they happen to be, and whoever stands closest may be next.
--
--   member.bite = { atHours, turnAtHours, source, signs, seen, known }   (hidden until known)
--   settlement.quarantine = spot (optional; else the far corner of the territory)

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Sync"
require "ZondreSettlement/ZS_Members"
require "ZondreSettlement/ZS_Memories"

require "ProjectALife/Core/ALifeActorRegistry"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Members = ZS.Members
local Memories = ZS.Memories
local Infection = ZS.Infection or { adapters = {},
    metrics = { bitten = 0, signs = 0, revealed = 0, turned = 0, walkedAway = 0, caught = 0 } }
ZS.Infection = Infection

Infection.settings = {
    minHours = 30, maxHours = 72,   -- from the bite to turning
    signsAfter = 6, signChance = 0.10,
    confessAfter = 4, confessChance = 0.03,
    walkAwayHours = 6, walkAwayChance = 0.2,
    catchReach = 4,
}

-- chance that a wound from this source is a bite
Infection.chances = { run_wounded = 0.35, raid_lost = 0.12, raid_held = 0.06, pursuers = 0.05, turned = 0.25 }

local function roll()
    if type(Infection.adapters.roll) == "function" then return Infection.adapters.roll() end
    return ZS.chance()
end

local function trait(member, name)
    return tonumber((member.traits or {})[name]) or 50
end

local function say(member, key, vars)
    local shell = ZS.shellFor(member.uid)
    if shell ~= nil then ZS.Sync.say(shell, key, vars) end
end

function Infection.enabled() return ZS.get("HiddenBites") ~= false end

function Infection.known(member)
    return member ~= nil and member.bite ~= nil and member.bite.known == true
end

-- A wound that may be a bite. Returns true if it was.
function Infection.expose(member, source, chance)
    if not Infection.enabled() or member == nil or member.bite ~= nil then return false end
    chance = chance or Infection.chances[source] or 0
    if roll() >= chance then return false end
    local s = Infection.settings
    local now = ZS.hours()
    member.bite = { atHours = now, turnAtHours = now + s.minHours + roll() * (s.maxHours - s.minHours),
        source = source, signs = 0 }
    Infection.metrics.bitten = Infection.metrics.bitten + 1
    ZS.debug("bitten", member.uid, source)
    return true
end

-- everyone defending the base: guards and patrols (or all present when none)
function Infection.exposeDefenders(sid, source)
    local defenders, everyone = {}, {}
    for _, member in ipairs(Ledger.membersOf(sid)) do
        if member.status == "active" then
            everyone[#everyone + 1] = member
            if ZS.Roles.onDuty(member.role, true) then defenders[#defenders + 1] = member end
        end
    end
    if #defenders == 0 then defenders = everyone end
    local count = 0
    for _, member in ipairs(defenders) do
        if Infection.expose(member, source) then count = count + 1 end
    end
    return count
end

-- who noticed: another settler at home, else an owner near the base
function Infection.witness(member, settlement)
    for _, other in ipairs(Ledger.membersOf(member.sid)) do
        if other.uid ~= member.uid and other.status == "active" and not Infection.known(other) then
            return other.name
        end
    end
    local owner = ZS.Spawner ~= nil and ZS.Spawner.ownerNear(settlement, 30) or nil
    if owner ~= nil then return ZS.username(owner) end
    return nil
end

local SIGNS = { "j_bite_sign_cough", "j_bite_sign_fever", "j_bite_sign_bandage", "j_bite_sign_pale",
    "j_bite_sign_avoid" }

function Infection.sign(member, settlement)
    local bite = member.bite
    local witness = Infection.witness(member, settlement)
    if witness == nil then return false end
    bite.signs = (bite.signs or 0) + 1
    Infection.metrics.signs = Infection.metrics.signs + 1
    local key = SIGNS[((bite.signs - 1) % #SIGNS) + 1]
    if bite.signs == 1 then key = SIGNS[ZS.randInt(1, #SIGNS)] end
    Ledger.journal(member.sid, key, { name = member.name, witness = witness })
    if not bite.seen then
        bite.seen = true
        Ledger.touchMember(member.uid)
    end
    return true
end

-- how: "confessed" | "found" (by = who examined them)
function Infection.reveal(member, how, by)
    local bite = member.bite
    if bite == nil or bite.known then return false end
    bite.known, bite.seen = true, true
    Infection.metrics.revealed = Infection.metrics.revealed + 1
    if how == "confessed" then
        Ledger.journal(member.sid, "j_bite_confessed", { name = member.name })
        say(member, "bite_confess")
    else
        Ledger.journal(member.sid, "j_bite_found", { name = member.name, by = by or "?" })
    end
    Memories.addAll(member.sid, "bitten_news", { name = member.name }, member.uid)
    Ledger.touchMember(member.uid)
    return true
end

-- an owner looks them over: a bite is found more easily the more it shows
function Infection.examine(player, member)
    local shell = ZS.shellFor(member.uid)
    local px, py = ZS.position(player)
    local sx, sy = ZS.position(shell)
    if px == nil or sx == nil or ZS.dist2(px, py, sx, sy) > ZS.tuning.interactReach ^ 2 then return false, "too_far" end
    local bite = member.bite
    if bite ~= nil and bite.known then return true, "bitten" end
    if bite ~= nil and Infection.enabled() then
        local p = ZS.clamp(0.55 + 0.15 * (bite.signs or 0), 0, 0.95)
        if roll() < p then
            Infection.reveal(member, "found", ZS.username(player))
            ZS.Sync.say(shell, "bite_caught", nil, { face = player })
            return true, "bitten"
        end
        ZS.Sync.say(shell, "examined", nil, { face = player })
        return true, "clean"
    end
    Memories.add(member, "examined")
    ZS.Sync.say(shell, "examined", nil, { face = player })
    return true, "clean"
end

-- put in quarantine: the healthy resent it; a hidden case may own up
function Infection.onQuarantine(member)
    local bite = member.bite
    if bite ~= nil and not bite.known then
        if roll() < 0.4 then Infection.reveal(member, "confessed") end
        return
    end
    if bite == nil then
        Memories.add(member, "quarantined")
        member.loyalty = ZS.clamp((tonumber(member.loyalty) or 50) - 3, 0, 100)
    end
end

-- a spot away from everyone: the marked one, else the corner farthest from home
function Infection.quarantineSpot(settlement)
    if settlement.quarantine ~= nil then
        local q = settlement.quarantine
        return { x = q.x, y = q.y, z = q.z or 0 }
    end
    local home = Members.anchorOf(settlement)
    local best, bestD
    for _, rect in ipairs(settlement.rects or {}) do
        local corners = { { rect.x1 + 1, rect.y1 + 1 }, { rect.x2 - 1, rect.y1 + 1 }, { rect.x1 + 1, rect.y2 - 1 },
            { rect.x2 - 1, rect.y2 - 1 } }
        for _, c in ipairs(corners) do
            local d = home and ZS.dist2(c[1], c[2], home.x, home.y) or 0
            if bestD == nil or d > bestD then best, bestD = { x = c[1] + 0.5, y = c[2] + 0.5, z = 0 }, d end
        end
    end
    return best or home
end

-- killed by an owner after the bite was known: a mercy, not a murder
function Infection.deathKey(member)
    if Infection.known(member) then return "j_bite_mercy" end
    return nil
end

-- turning ---------------------------------------------------------------------------------------

-- The NPC is gone and a zombie stands where they were.
function Infection.turnShell(member, shell, record)
    if type(Infection.adapters.turnShell) == "function" then return Infection.adapters.turnShell(member, shell, record) end
    local x, y, z = ZS.position(shell)
    local female, outfit = false, nil
    pcall(function() female = shell:isFemale() == true end)
    pcall(function() outfit = shell:getOutfitName() end)
    -- the record dies first so A-Life does not bring them back
    local registry = ProjectALife.ActorRegistry
    pcall(registry.markDead, record.uid, record.revision, record.generation, { x = x, y = y, z = z or 0 })
    pcall(function() shell:removeFromWorld() end)
    pcall(function() shell:removeFromSquare() end)
    local spawned = false
    if type(addZombiesInOutfit) == "function" then
        spawned = pcall(addZombiesInOutfit, math.floor(x), math.floor(y), math.floor(z or 0), 1, outfit,
            female and 100 or 0)
    end
    if not spawned and type(createZombie) == "function" then
        pcall(function()
            local zombie = createZombie(x, y, z or 0, nil, 0, IsoDirections.S)
            zombie:dressInRandomOutfit()
        end)
    end
    return true
end

function Infection.turn(member, settlement)
    Infection.metrics.turned = Infection.metrics.turned + 1
    local registry = ProjectALife.ActorRegistry
    local record = registry.peek(member.uid)
    local shell = ZS.shellFor(member.uid)
    if record ~= nil and record.lifecycle == "active" and shell ~= nil and ZS.shellAlive(shell) then
        local x, y = ZS.position(shell)
        Infection.turnShell(member, shell, record)
        local isolated = member.role == "quarantine"
        local sid = member.sid
        Members.leave(member, "dead", isolated and "j_turned_isolated" or "j_turned")
        if not isolated then
            Memories.addAll(sid, "saw_turn", { name = member.name })
            -- whoever stood closest may not have got away
            local nearest, nearestD
            for _, other in ipairs(Ledger.membersOf(sid)) do
                if other.status == "active" and other.lastPos ~= nil and x ~= nil then
                    local d = ZS.dist2(other.lastPos.x, other.lastPos.y, x, y)
                    if d <= Infection.settings.catchReach ^ 2 and (nearestD == nil or d < nearestD) then
                        nearest, nearestD = other, d
                    end
                end
            end
            if nearest ~= nil and Infection.expose(nearest, "turned") then
                Infection.metrics.caught = Infection.metrics.caught + 1
            end
        end
        return "seen"
    end
    -- nobody was around: they simply never show up again
    if record ~= nil then pcall(registry.remove, member.uid, record.revision, "zs_turned") end
    local away = member.run ~= nil and member.run.offline
    Members.leave(member, "dead", away and "j_lost" or "j_turned_unseen")
    return "unseen"
end

-- hourly ----------------------------------------------------------------------------------------

function Infection.memberHour(member, settlement)
    local bite = member.bite
    if bite == nil then return end
    local s = Infection.settings
    local now = ZS.hours()
    -- riding in the leader's car (ZS_Ride): it happens once they are out
    if now >= (tonumber(bite.turnAtHours) or now) and member.ride == nil then
        Infection.turn(member, settlement)
        return
    end
    if member.status ~= "active" then return end
    local age = now - (tonumber(bite.atHours) or now)
    if not bite.known then
        if age >= s.signsAfter and roll() < s.signChance then Infection.sign(member, settlement) end
        if age >= s.confessAfter and roll() < s.confessChance * trait(member, "honesty") / 50 then
            Infection.reveal(member, "confessed")
        end
    elseif member.role ~= "quarantine" and bite.turnAtHours - now <= s.walkAwayHours
            and trait(member, "morality") >= 60 and roll() < s.walkAwayChance then
        -- rather die alone than risk the others
        Infection.metrics.walkedAway = Infection.metrics.walkedAway + 1
        say(member, "bite_farewell")
        Members.release(member, true)
        Members.leave(member, "lost", "j_bite_walked_away")
    end
end

function Infection.hourly()
    for _, uid in ipairs(ZS.keys(Ledger.data().members)) do
        local member = Ledger.member(uid)
        local settlement = member and Ledger.settlement(member.sid)
        if settlement ~= nil and member.bite ~= nil then
            local ok, err = pcall(Infection.memberHour, member, settlement)
            if not ok then ZS.log("infection", uid, err) end
        end
    end
end

return Infection
