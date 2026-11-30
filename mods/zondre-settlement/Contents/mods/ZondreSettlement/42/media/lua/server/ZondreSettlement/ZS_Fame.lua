-- Fame: how far word about the settlement has spread (0..100).
--
--   people     settlers living there            (5 each, up to 35)
--   wealth     what the storage holds           (up to 25)
--   renown     things people talk about: runs that came back loaded, raids beaten
--              off, guests taken in, trades (decays ~4% a day, up to 30)
--   fortified  A-Life's own base heat of the owners: barricades, walls, hotwired cars
--              (up to 15)
--
-- Fame brings guests to the gate (ZS_Visitors), makes people readier to join
-- (ZS_Recruit "fame" term) and draws raiders: our own staged raids (ZS_Raids)
-- and A-Life's raid encounters through the BaseHeat.target hook (ZS_Hooks).

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Territory"
require "ZondreSettlement/ZS_Ledger"
require "ZondreSettlement/ZS_Memories"

local ZS = ZondreSettlement
local T = ZS.Territory
local Ledger = ZS.Ledger
local Memories = ZS.Memories
local Fame = ZS.Fame or { adapters = {} }
ZS.Fame = Fame

Fame.tiers = { { id = "unknown", min = 0 }, { id = "local", min = 15 }, { id = "known", min = 40 },
    { id = "famous", min = 70 } }

Fame.settings = {
    perSettler = 5, peopleCap = 35,
    wealthScale = 1.25, wealthCap = 25,
    renownCap = 30, renownDecayPerDay = 0.04,
    heatScale = 0.5, heatCap = 15,
}

-- renown for things people talk about
Fame.renown = { run_loaded = 1.5, raid_repelled = 10, raid_far_repelled = 6, watchers_driven_off = 5,
    attackers_beaten = 4, guest_taken_in = 2, trade = 1, rescue = 5, den_raided = 4, survivor_saved = 3 }

function Fame.tierOf(value)
    local tier = Fame.tiers[1].id
    for _, row in ipairs(Fame.tiers) do
        if value >= row.min then tier = row.id end
    end
    return tier
end

local function tierIndex(id)
    for index, row in ipairs(Fame.tiers) do if row.id == id then return index end end
    return 1
end

function Fame.state(settlement)
    settlement.fame = type(settlement.fame) == "table" and settlement.fame or { value = 0, tier = "unknown", renown = 0 }
    return settlement.fame
end

function Fame.value(settlement)
    return settlement and settlement.fame and tonumber(settlement.fame.value) or 0
end

function Fame.add(sid, kind)
    local settlement = Ledger.settlement(sid)
    if settlement == nil then return end
    local fame = Fame.state(settlement)
    local amount = tonumber(kind) or Fame.renown[kind] or 0
    fame.renown = ZS.clamp((tonumber(fame.renown) or 0) + amount, 0, Fame.settings.renownCap)
end

-- A-Life's heat score of the owners standing at this base (original BaseHeat.target,
-- not our wrapper, which itself adds fame)
function Fame.heatScore(settlement)
    if type(Fame.adapters.heatScore) == "function" then return Fame.adapters.heatScore(settlement) end
    local heat = ProjectALife and ProjectALife.BaseHeat
    if heat == nil then return nil end
    local target = rawget(heat, "__zs_target") or heat.target
    if type(target) ~= "function" then return nil end
    local best
    for _, player in ipairs(ZS.onlinePlayers()) do
        if Ledger.isOwner(settlement, player) then
            local x, y = ZS.position(player)
            if x ~= nil and (T.distance(settlement.rects, x, y) or math.huge) <= 30 then
                local ok, result = pcall(target, player)
                if ok and type(result) == "table" then
                    local score = tonumber(result.score) or 0
                    if best == nil or score > best then best = score end
                end
            end
        end
    end
    return best
end

function Fame.compute(settlement, members)
    local s = Fame.settings
    local fame = Fame.state(settlement)
    local present = 0
    for _, member in ipairs(members) do
        if member.status == "active" or member.status == "away" then present = present + 1 end
    end
    local economy = settlement.economy or {}
    local parts = {
        people = math.min(s.peopleCap, present * s.perSettler),
        wealth = math.min(s.wealthCap, (tonumber(economy.wealth) or 0) * s.wealthScale),
        renown = math.min(s.renownCap, tonumber(fame.renown) or 0),
        fortified = math.min(s.heatCap, (tonumber(fame.heat) or 0) * s.heatScale),
    }
    local total = 0
    for _, value in pairs(parts) do total = total + value end
    return ZS.clamp(total, 0, 100), parts
end

function Fame.settlementHour(settlement)
    local fame = Fame.state(settlement)
    local economy = settlement.economy or {}
    if economy.frozen then return end
    fame.renown = (tonumber(fame.renown) or 0) * (1 - Fame.settings.renownDecayPerDay) ^ (1 / 24)
    local heat = Fame.heatScore(settlement)
    if heat ~= nil then fame.heat = heat end
    local before, beforeTier = ZS.round(fame.value or 0), fame.tier or "unknown"
    local value, parts = Fame.compute(settlement, Ledger.membersOf(settlement.sid))
    fame.value, fame.parts = value, parts
    fame.tier = Fame.tierOf(value)
    if tierIndex(fame.tier) > tierIndex(beforeTier) then
        Ledger.journal(settlement.sid, "j_fame_" .. fame.tier, {})
        Memories.addAll(settlement.sid, "famous")
    end
    if ZS.round(value) ~= before or fame.tier ~= beforeTier then Ledger.touchTerritory(settlement.sid) end
end

function Fame.hourly()
    for _, sid in ipairs(ZS.keys(Ledger.data().settlements)) do
        local settlement = Ledger.settlement(sid)
        if settlement ~= nil then
            local ok, err = pcall(Fame.settlementHour, settlement)
            if not ok then ZS.log("fame", sid, err) end
        end
    end
end

return Fame
