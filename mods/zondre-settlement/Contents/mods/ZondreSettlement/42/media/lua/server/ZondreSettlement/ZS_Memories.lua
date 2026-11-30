-- What a settler remembers: recent events that colour their mood for a while.
-- Morale is the weighted needs (ZS_Economy) plus the sum of these memories, so
-- a mood can always be explained ("Bob died", "we beat the raiders off").
--
-- member.memories = { { k = kind, v = base value, at = hours, h = duration, n = times, name = ... } }
-- A memory fades from its full value to 40% over its duration, then is gone.
-- The same kind again refreshes it (and stacks up to `stack` times).

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Ledger"

local ZS = ZondreSettlement
local Ledger = ZS.Ledger
local Memories = ZS.Memories or {}
ZS.Memories = Memories

-- v: morale points, h: hours, trait: a trait that scales it (0..100 -> x0.5..x1.5),
-- invert: the trait dampens it instead, stack: how many may pile up
Memories.kinds = {
    mind_supported = { v = 3, h = 12, trait = "sociability" },
    mind_talked = { v = 2, h = 12, trait = "sociability" },
    comrade_died = { v = -14, h = 72, trait = "sociability", stack = 2 },
    someone_left = { v = -3, h = 24, trait = "sociability" },
    newcomer = { v = 2, h = 24, trait = "sociability" },
    good_meal = { v = 3, h = 12 },
    hungry_meal = { v = -6, h = 12, stack = 2 },
    gift = { v = 6, h = 48, stack = 2 },
    saved = { v = 8, h = 72 },
    harmed = { v = -12, h = 48, stack = 2 },
    accused = { v = -10, h = 48 },
    run_success = { v = 4, h = 24 },
    run_hurt = { v = -8, h = 36 },
    betrayed = { v = -10, h = 72 },
    traitor_caught = { v = 4, h = 48 },
    traitor_let_go = { v = -3, h = 48 },
    famous = { v = 3, h = 48 },
    watchers = { v = -6, h = 24, trait = "courage", invert = true },
    raid_repelled = { v = 10, h = 72, trait = "courage" },
    raid_lost = { v = -15, h = 72 },
    turned_away = { v = -4, h = 24 },
    trade = { v = 2, h = 24 },
    -- people they care about (ZS_Bonds)
    new_friend = { v = 3, h = 48 },
    new_love = { v = 8, h = 96 },
    friend_died = { v = -20, h = 120, stack = 2 },
    partner_died = { v = -30, h = 168 },
    friend_left = { v = -6, h = 48, stack = 2 },
    quarrel = { v = -5, h = 24, stack = 3 },
    beaten = { v = -10, h = 48 },
    ultimatum_won = { v = 6, h = 72 },
    made_peace = { v = 4, h = 48 },
    -- bites (ZS_Infection)
    bitten_news = { v = -6, h = 48, trait = "courage", invert = true },
    saw_turn = { v = -14, h = 96, trait = "courage", invert = true },
    quarantined = { v = -8, h = 48 },
    examined = { v = -2, h = 12 },
    -- personal requests (ZS_Requests)
    request_done = { v = 8, h = 96 },
    kin_found = { v = 15, h = 168 },
    request_ignored = { v = -8, h = 72 },
    request_declined = { v = -4, h = 48 },
    -- someone wants to lead (ZS_Challenge)
    unrest = { v = -3, h = 24, stack = 2 },
    respected = { v = 10, h = 168 },
    -- runs as stories (ZS_Stories)
    left_behind = { v = -6, h = 72, trait = "sociability" },
    brought_home = { v = 5, h = 72 },
    rescued = { v = 15, h = 168 },
    abandoned = { v = -14, h = 120 },
    rescue_news = { v = 4, h = 48, trait = "sociability" },
    sent_into_danger = { v = -5, h = 48 },
    -- work (ZS_Work)
    overworked = { v = -6, h = 24, trait = "volatility" },
    treated = { v = 5, h = 48 },
    cooked_meal = { v = 4, h = 12 },
    joined_together = { v = 4, h = 72 },
}

Memories.limit = 10

local function factor(member, kind)
    if kind.trait == nil then return 1 end
    local value = tonumber((member.traits or {})[kind.trait]) or 50
    local f = 0.5 + ZS.clamp(value, 0, 100) / 100
    if kind.invert then f = 2 - f end
    return f
end

-- the value of one memory right now (0 once it has faded out)
function Memories.valueOf(member, memory, now)
    now = now or ZS.hours()
    local kind = Memories.kinds[memory.k]
    if kind == nil then return 0 end
    local duration = tonumber(memory.h) or kind.h
    local age = now - (tonumber(memory.at) or now)
    if age >= duration then return 0 end
    local fade = 1 - 0.6 * ZS.clamp(age / math.max(1, duration), 0, 1)
    return (tonumber(memory.v) or kind.v) * (tonumber(memory.n) or 1) * fade * factor(member, kind)
end

function Memories.prune(member, now)
    now = now or ZS.hours()
    local kept = {}
    for _, memory in ipairs(member.memories or {}) do
        local kind = Memories.kinds[memory.k]
        local duration = tonumber(memory.h) or (kind and kind.h) or 0
        if kind ~= nil and now - (tonumber(memory.at) or now) < duration then kept[#kept + 1] = memory end
    end
    member.memories = kept
    return kept
end

-- opts: { name = "Bob", v = override, h = override }
function Memories.add(member, key, opts)
    if member == nil then return nil end
    local kind = Memories.kinds[key]
    if kind == nil then return nil end
    opts = opts or {}
    local now = ZS.hours()
    Memories.prune(member, now)
    for _, memory in ipairs(member.memories) do
        if memory.k == key then
            memory.at = now
            memory.n = math.min(kind.stack or 1, (tonumber(memory.n) or 1) + 1)
            if opts.name ~= nil then memory.name = opts.name end
            return memory
        end
    end
    local memory = { k = key, at = now, n = 1, v = opts.v, h = opts.h, name = opts.name }
    table.insert(member.memories, memory)
    -- too many: forget the faintest
    while #member.memories > Memories.limit do
        local weakest, weakestIndex
        for index, other in ipairs(member.memories) do
            local value = math.abs(Memories.valueOf(member, other, now))
            if weakest == nil or value < weakest then weakest, weakestIndex = value, index end
        end
        table.remove(member.memories, weakestIndex)
    end
    return memory
end

-- everyone in the settlement (but `exceptUid`); filter(member) may veto
function Memories.addAll(sid, key, opts, exceptUid, filter)
    local count = 0
    for _, member in ipairs(Ledger.membersOf(sid)) do
        if member.uid ~= exceptUid and member.status ~= "dead" and (filter == nil or filter(member)) then
            if Memories.add(member, key, opts) ~= nil then count = count + 1 end
        end
    end
    return count
end

function Memories.effect(member, now)
    local total = 0
    for _, memory in ipairs(member.memories or {}) do total = total + Memories.valueOf(member, memory, now) end
    return ZS.clamp(total, -40, 30)
end

-- for the panel: strongest first, rounded
function Memories.list(member)
    local now = ZS.hours()
    local rows = {}
    for _, memory in ipairs(member.memories or {}) do
        local value = Memories.valueOf(member, memory, now)
        if math.abs(value) >= 0.5 then rows[#rows + 1] = { k = memory.k, v = ZS.round(value), name = memory.name } end
    end
    table.sort(rows, function(a, b) return math.abs(a.v) > math.abs(b.v) end)
    return rows
end

return Memories
