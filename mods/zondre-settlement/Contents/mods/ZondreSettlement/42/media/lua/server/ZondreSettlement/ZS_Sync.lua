-- Server -> client replication of the public view: a snapshot on hello, then
-- batched deltas. Journal entries and toasts go to the settlement's owners only.

if ZondreSettlement and ZondreSettlement.isMPClient and ZondreSettlement.isMPClient() then return end

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_State"

local ZS = ZondreSettlement
local Sync = ZS.Sync or { pending = {}, order = {}, lastFlushMs = 0, lang = {}, metrics = { deltas = 0, snapshots = 0 } }
ZS.Sync = Sync

function Sync.reset()
    Sync.pending, Sync.order, Sync.lastFlushMs, Sync.lang = {}, {}, 0, {}
    Sync.metrics = { deltas = 0, snapshots = 0 }
end

function Sync.queue(kind, id, view)
    -- singleplayer shares ZS.State with the client side: nothing to send
    if not ZS.isMPServer() then return end
    local key = kind .. ":" .. tostring(id)
    if Sync.pending[key] == nil then Sync.order[#Sync.order + 1] = key end
    Sync.pending[key] = { t = kind, id = id, v = view }
end

function Sync.flush(force)
    if #Sync.order == 0 then return end
    local now = ZS.nowMs()
    if not force and now - Sync.lastFlushMs < ZS.tuning.deltaFlushMs then return end
    Sync.lastFlushMs = now
    local batch = {}
    for _, key in ipairs(Sync.order) do
        batch[#batch + 1] = Sync.pending[key]
        if #batch >= 40 then
            ZS.Net.broadcast("deltas", { d = batch })
            Sync.metrics.deltas = Sync.metrics.deltas + #batch
            batch = {}
        end
    end
    if #batch > 0 then
        ZS.Net.broadcast("deltas", { d = batch })
        Sync.metrics.deltas = Sync.metrics.deltas + #batch
    end
    Sync.pending, Sync.order = {}, {}
end

function Sync.snapshotTo(player)
    Sync.metrics.snapshots = Sync.metrics.snapshots + 1
    ZS.Net.toClient(player, "snapshot", ZS.State.snapshot())
end

function Sync.languageOf(player)
    local key = ZS.ownerKey(player)
    return key ~= nil and Sync.lang[key] or "EN"
end

local function ownersOnline(sid)
    local result = {}
    local settlement = ZS.Ledger and ZS.Ledger.settlement(sid)
    if settlement == nil then return result end
    for _, player in ipairs(ZS.onlinePlayers()) do
        if ZS.Ledger.isOwner(settlement, player) then result[#result + 1] = player end
    end
    return result
end
Sync.ownersOnline = ownersOnline

function Sync.journal(sid, entry)
    for _, player in ipairs(ownersOnline(sid)) do
        ZS.Net.toClient(player, "journal", { sid = sid, e = { entry } })
    end
end

-- A short notice for one player: key into ZS.Lines or UI text, rendered client side.
function Sync.toast(player, key, vars)
    if player == nil then return end
    ZS.Net.toClient(player, "toast", { k = key, v = vars or {} })
end

function Sync.toastOwners(sid, key, vars)
    for _, player in ipairs(ownersOnline(sid)) do Sync.toast(player, key, vars) end
end

-- An NPC line. In singleplayer it is drawn here in the client's language. On a
-- server only {key, vars, seed} travels: each listener's client renders it (the
-- server cannot: Russian lives in the client's translation files) and draws it
-- through A-Life's own speech path (ZS_ClientCache "say").
function Sync.say(shell, key, vars, opts)
    opts = opts or {}
    if shell == nil or not ZS.shellAlive(shell) then return false end
    local speech = ProjectALife and ProjectALife.Speech
    if speech ~= nil and opts.face ~= nil and type(speech.face) == "function" then
        pcall(speech.face, shell, opts.face)
    end
    local seed = opts.seed
    if not ZS.isMPServer() then
        local text = ZS.Lines.pick(ZS.clientLanguage(), key, vars, seed)
        if text == nil then return false end
        if speech ~= nil and type(speech.say) == "function" then
            local ok, said = pcall(speech.say, shell, text, {})
            if ok and said then return true end
        end
        pcall(function() shell:addLineChatElement(text, 0.9, 0.9, 0.6) end)
        return true
    end
    if ZS.Lines.EN[key] == nil then return false end
    local sx, sy = ZS.position(shell)
    if sx == nil then return false end
    local reach = (opts.earshot or 20) ^ 2
    local uid = ZS.uidOfShell(shell) or ""
    local fixedSeed = seed or ZS.randInt(0, 1000)
    local sent = 0
    for _, player in ipairs(ZS.onlinePlayers()) do
        local px, py = ZS.position(player)
        if px ~= nil and ZS.dist2(px, py, sx, sy) <= reach then
            ZS.Net.toClient(player, "say", { uid = uid, k = key, v = vars or {}, seed = fixedSeed, x = sx, y = sy })
            sent = sent + 1
        end
    end
    return sent > 0
end

-- Text of a line for one player (Talk window replies). On a server this is the
-- English line: the client swaps it for its own language (ZS_ClientCache).
function Sync.lineFor(player, key, vars, seed)
    local lang = ZS.isMPServer() and "EN" or ZS.clientLanguage()
    return ZS.Lines.pick(lang, key, vars, seed)
end

return Sync
