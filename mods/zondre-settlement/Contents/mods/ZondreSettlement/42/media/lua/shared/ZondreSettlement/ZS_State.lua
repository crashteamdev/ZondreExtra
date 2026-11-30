-- The public view of all settlements, identical on every side:
--   * the server (and singleplayer) rebuilds it from the ledger,
--   * MP clients receive it as a snapshot plus deltas.
-- A-Life hooks and the decision module read only this view, so the same code
-- runs wherever A-Life executes an NPC brain. Hidden traits/motives never get here.
--
--   territories[sid] = { sid, name, owners = {key=true}, rects = {...}, depot, hearth,
--                        posts = {...}, farmPlots = {...}, storage = {...} }
--   members[uid]     = { uid, sid, name, role, params, status, mood,
--                        directive = {kind, x, y, z, ...}, strike = {victim, untilMs} }
--   visitors[uid]    = { uid, sid, kind, name, offers = {...} }  (strangers at the gate)

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Territory"

local ZS = ZondreSettlement
local T = ZS.Territory

local State = ZS.State or { territories = {}, members = {}, visitors = {}, revision = 0, listeners = {} }
ZS.State = State
State.visitors = State.visitors or {}

function State.reset()
    State.territories, State.members, State.visitors, State.revision = {}, {}, {}, 0
end

function State.member(uid)
    if uid == nil then return nil end
    return State.members[tostring(uid)]
end

function State.visitor(uid)
    if uid == nil then return nil end
    return State.visitors[tostring(uid)]
end

function State.territory(sid)
    if sid == nil then return nil end
    return State.territories[sid]
end

local function keyOf(playerOrKey)
    if type(playerOrKey) == "string" then return playerOrKey end
    return ZS.ownerKey(playerOrKey)
end

function State.isOwner(sid, playerOrKey)
    local territory = State.territories[sid]
    if territory == nil or playerOrKey == nil then return false end
    local owners = territory.owners or {}
    if type(playerOrKey) == "string" then return owners[playerOrKey] == true end
    local candidates = { ZS.ownerKey(playerOrKey), ZS.username(playerOrKey), ZS.playerKey(playerOrKey) }
    for i = 1, 3 do
        if candidates[i] ~= nil and owners[candidates[i]] == true then return true end
    end
    return false
end

-- The settlement a player belongs to (owner or co-owner), if any.
function State.settlementOf(playerOrKey)
    if playerOrKey == nil then return nil end
    for _, sid in ipairs(ZS.keys(State.territories)) do
        if State.isOwner(sid, playerOrKey) then return sid end
    end
    return nil
end

function State.inTerritory(sid, x, y, margin)
    local territory = State.territories[sid]
    if territory == nil then return false end
    return T.contains(territory.rects, x, y, margin)
end

function State.territoryAt(x, y, margin)
    for sid, territory in pairs(State.territories) do
        if T.contains(territory.rects, x, y, margin) then return sid end
    end
    return nil
end

-- Is the member striking (traitor attack) against this player right now?
function State.strikeAgainst(view, playerOrKey)
    if view == nil or type(view.strike) ~= "table" then return false end
    if (tonumber(view.strike.untilMs) or 0) < ZS.nowMs() then return false end
    if playerOrKey == nil then return true end
    local victim = view.strike.victim
    if type(playerOrKey) == "string" then return victim == playerOrKey end
    return victim == ZS.ownerKey(playerOrKey) or victim == ZS.username(playerOrKey)
        or victim == ZS.playerKey(playerOrKey)
end

function State.striking(view)
    return State.strikeAgainst(view, nil)
end

-- A-Life base entries: one per rectangle and owner (A-Life matches one owner).
function State.bases()
    local result = {}
    for _, sid in ipairs(ZS.keys(State.territories)) do
        local territory = State.territories[sid]
        local owners = ZS.keys(territory.owners)
        for index, rect in ipairs(territory.rects or {}) do
            for _, owner in ipairs(owners) do
                result[#result + 1] = { key = "zs:" .. sid .. ":" .. index, x1 = rect.x1, y1 = rect.y1,
                    x2 = rect.x2, y2 = rect.y2, z = 0, owner = owner, zs = true }
            end
        end
    end
    return result
end

-- listeners (panel refresh, module directive refresh) -----------------------------

function State.onChange(fn)
    State.listeners[#State.listeners + 1] = fn
end

local function notify(kind, id, before, after)
    for _, fn in ipairs(State.listeners) do pcall(fn, kind, id, before, after) end
end

-- mutation (server rebuild, client snapshot/delta) ---------------------------------

function State.setTerritory(sid, view)
    local before = State.territories[sid]
    State.territories[sid] = view
    State.revision = State.revision + 1
    notify("territory", sid, before, view)
end

function State.setMember(uid, view)
    uid = tostring(uid)
    local before = State.members[uid]
    State.members[uid] = view
    State.revision = State.revision + 1
    notify("member", uid, before, view)
end

function State.setVisitor(uid, view)
    uid = tostring(uid)
    local before = State.visitors[uid]
    State.visitors[uid] = view
    State.revision = State.revision + 1
    notify("visitor", uid, before, view)
end

function State.snapshot()
    return { territories = ZS.copy(State.territories), members = ZS.copy(State.members),
        visitors = ZS.copy(State.visitors) }
end

function State.applySnapshot(snapshot)
    if type(snapshot) ~= "table" then return end
    local oldMembers = State.members
    State.territories = type(snapshot.territories) == "table" and snapshot.territories or {}
    State.members = type(snapshot.members) == "table" and snapshot.members or {}
    State.visitors = type(snapshot.visitors) == "table" and snapshot.visitors or {}
    State.revision = State.revision + 1
    for uid, view in pairs(State.members) do notify("member", uid, oldMembers[uid], view) end
    for uid, view in pairs(oldMembers) do
        if State.members[uid] == nil then notify("member", uid, view, nil) end
    end
    notify("snapshot", nil, nil, nil)
end

-- delta = { t = "member"|"territory"|"visitor", id = ..., v = view or nil }
function State.applyDelta(delta)
    if type(delta) ~= "table" then return end
    if delta.t == "member" and delta.id ~= nil then
        State.setMember(delta.id, delta.v)
    elseif delta.t == "territory" and delta.id ~= nil then
        State.setTerritory(delta.id, delta.v)
    elseif delta.t == "visitor" and delta.id ~= nil then
        State.setVisitor(delta.id, delta.v)
    end
end

return State
