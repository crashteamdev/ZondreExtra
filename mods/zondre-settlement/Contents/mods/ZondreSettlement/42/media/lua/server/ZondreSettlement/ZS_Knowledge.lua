-- Epistemic NPC memory. Hear a report != know the world's hidden truth.
if type(isClient) == "function" and isClient() then return end
require "ZondreSettlement/ZS_Core"
local ZS = ZondreSettlement
local K = { LIMIT = 12, SOURCES = 8 }
ZS.Knowledge = K
local function enabled() return ZS.Smart ~= nil and ZS.Smart.enabled end

function K.near(a, b, reach)
    if not a or not b or a.sid ~= b.sid or a.status ~= "active" or b.status ~= "active" then return false end
    local ax, ay, az = ZS.position(ZS.shellFor(a.uid))
    local bx, by, bz = ZS.position(ZS.shellFor(b.uid))
    return ax ~= nil and bx ~= nil and math.floor(az or 0) == math.floor(bz or 0)
        and ZS.dist2(ax, ay, bx, by) <= (reach or 20) ^ 2
end

function K.prune(member)
    local kept = {}
    for _, row in ipairs(member.mindKnowledge or {}) do
        if type(row) == "table" and type(row.id) == "string" and (tonumber(row.untilHours) or 0) > ZS.hours() then
            kept[#kept + 1] = row
        end
    end
    while #kept > K.LIMIT do table.remove(kept, 1) end
    member.mindKnowledge = kept
    return kept
end

function K.get(member, id)
    for _, row in ipairs(K.prune(member)) do if row.id == id then return row end end
end

function K.trust(member, source)
    for _, row in ipairs(member.mindSources or {}) do if row.id == source then return row.value end end
    return 50
end

function K.put(member, row)
    local list = K.prune(member)
    for i = #list, 1, -1 do
        if list[i].id == row.id then
            -- Retellings cannot erase a firsthand observation or reset warnings.
            if list[i].basis == "witness" and row.basis ~= "witness" then return list[i] end
            row.warned = list[i].warned
            table.remove(list, i)
        end
    end
    list[#list + 1] = row
    while #list > K.LIMIT do table.remove(list, 1) end
    member.mindKnowledge = list
    return row
end

function K.hear(member, rumor, source, from)
    if not enabled() or type(rumor.id) ~= "string" then return end
    local sourceId = tostring(source or "unknown") .. ":" .. string.sub(tostring(from or "unknown"), 1, 64)
    -- Explicit field allowlist. NEVER copy rumor.real, den IDs, spy status or hidden motives.
    return K.put(member, { id = rumor.id, topic = rumor.kind, cat = rumor.cat, distance = rumor.dist,
        direction = rumor.dir, source = source or "unknown", sourceId = sourceId, basis = "hearsay",
        confidence = ZS.clamp(K.trust(member, sourceId) + (source == "run" and 10 or source == "deal" and -15 or -5), 10, 85),
        atHours = ZS.hours(), untilHours = tonumber(rumor.untilHours) or ZS.hours() + 48 })
end

function K.publish(settlement, rumor, source, from)
    if not enabled() then return end
    -- The report was made at the settlement, not broadcast telepathically to away NPCs.
    for _, m in ipairs(ZS.Ledger.membersOf(settlement.sid)) do
        local shell = ZS.shellFor(m.uid)
        local x, y = ZS.position(shell)
        if m.status == "active" and m.run == nil and x ~= nil and ZS.Territory.contains(settlement.rects, x, y, 1) then
            K.hear(m, rumor, source, from)
        end
    end
end

function K.observe(member, id, verdict)
    if not enabled() then return end
    local prior = K.get(member, id)
    if not prior then return end
    if prior.basis == "witness" then return prior end -- repeated arrival cannot farm trust
    local sources = member.mindSources or {}
    local found
    for _, row in ipairs(sources) do if row.id == prior.sourceId then found = row end end
    if not found then found = { id = prior.sourceId, value = 50 }; sources[#sources + 1] = found end
    found.value = ZS.clamp(found.value + (verdict and 8 or -15), 5, 95)
    while #sources > K.SOURCES do table.remove(sources, 1) end
    member.mindSources = sources
    local row = ZS.copy(prior)
    row.basis, row.verdict, row.confidence, row.atHours = "witness", verdict == true, 100, ZS.hours()
    row.untilHours = math.max(row.untilHours, ZS.hours() + 48)
    return K.put(member, row)
end

function K.share(member)
    if not enabled() then return end
    for _, other in ipairs(ZS.Ledger.membersOf(member.sid)) do if other.uid ~= member.uid and K.near(member, other) then
        for _, row in ipairs(K.prune(member)) do if row.basis == "witness" and row.verdict ~= nil then
            local heard = { id = row.id, topic = row.topic, cat = row.cat, distance = row.distance, direction = row.direction,
                source = "npc_report", sourceId = "npc:" .. member.uid, basis = "report", verdict = row.verdict,
                confidence = ZS.clamp(K.trust(other, "npc:" .. member.uid) + 15, 15, 90),
                atHours = ZS.hours(), untilHours = row.untilHours }
            K.put(other, heard)
        end end
    end end
end

function K.context(member)
    local text, rows = "", K.prune(member)
    for i = math.max(1, #rows - 3), #rows do
        local row = rows[i]
        local confidence = math.max(5, row.confidence - math.floor((ZS.hours() - row.atHours) / 12) * 5)
        text = text .. " Known " .. tostring(row.topic) .. ": basis=" .. row.basis .. ", source=" .. row.source
            .. ", belief confidence=" .. confidence .. ", ageHours=" .. ZS.round(ZS.hours() - row.atHours)
            .. (row.verdict ~= nil and (", observed/reported outcome=" .. tostring(row.verdict)) or ", UNVERIFIED") .. "."
    end
    return text
end

function K.public(member)
    local result = {}
    for _, row in ipairs(K.prune(member)) do
        result[#result + 1] = { topic = row.topic, basis = row.basis, confidence = row.confidence, verdict = row.verdict }
    end
    return result
end
return K
