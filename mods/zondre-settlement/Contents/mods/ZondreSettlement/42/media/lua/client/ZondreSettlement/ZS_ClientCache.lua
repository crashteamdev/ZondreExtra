-- Client side of the replication: says hello (with the UI language), applies the
-- snapshot / deltas to ZS.State, keeps the journal of our settlement and shows
-- notices. In singleplayer the state is shared with the server code already.

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Lines"

local ZS = ZondreSettlement
local Net = ZS.Net
local State = ZS.State
local Client = ZS.Client or { journal = {}, detail = nil, probe = nil, helloAtMs = nil, synced = false,
    listeners = {}, unread = {}, quiet = 0 }
ZS.Client = Client

-- English fallbacks for notices (UI_ZS_<key> in Translate/*/UI.json wins)
Client.notices = {
    ok_founded = "Settlement founded.", ok_claimed = "Area added to the settlement.",
    ok_unclaimed = "Area removed.", ok_abandoned = "Settlement abandoned.",
    ok_point_depot = "Depot set.", ok_point_hearth = "Home spot set.", ok_point_post = "Guard post added.",
    ok_point_storage = "Container added to the settlement storage.", ok_point_unpost = "Guard post removed.",
    ok_point_unstorage = "Container removed from the storage.", ok_farm_plot = "Farm plot marked.",
    ok_dump_set = "Dump for bodies marked.", ok_dump_cleared = "Dump removed.",
    err_dump_overlap = "The dump must lie outside the settlement.",
    err_dump_too_far = "The dump must be within {dist} tiles of the settlement.",
    err_dump_too_large = "The dump can be at most {max} tiles.",
    ok_owner_added = "Co-owner added.", ok_owner_removed = "Co-owner removed.",
    ok_role_set = "{name}: new orders.", ok_dismissed = "{name} was sent away.",
    ok_gift_member = "Gift given.", ok_gift_candidate = "Gift given.", ok_condition_met = "They seem satisfied.",
    ok_run_started = "{name} heads out.",
    ok_confess = "{name} confessed.", ok_innocent = "{name} is offended.", ok_fled = "{name} ran off!",
    ok_attacked = "{name} attacks!", ok_calm = "{name} shrugs it off.",
    err_disabled = "Settlements are disabled on this server.", err_invalid = "That did not work.",
    err_too_far = "Get closer first.", err_too_many_areas = "The settlement has too many areas.",
    err_too_large = "The settlement would be too large: {area} of {max} tiles.",
    err_farm_too_large = "A farm plot can be at most 400 tiles.",
    err_already_claimed = "That is already part of the settlement.",
    ok_resized = "The area is now {w} x {h} tiles ({area} of {max}).", err_overlap_settlement = "That overlaps another settlement.",
    err_overlap_outpost = "That overlaps an A-Life outpost.", err_overlap_safehouse = "That overlaps someone else's safehouse.",
    err_no_building = "There is no building here.", err_no_settlement = "You have no settlement.",
    err_not_founder = "Only the founder can do that.", err_outside = "That spot is outside the settlement.",
    err_too_many_posts = "Too many guard posts.", err_too_many_storage = "Too many storage containers.",
    err_already = "Already marked.", err_not_member = "They are not part of your settlement.",
    err_not_owner = "That is not your settlement.", err_no_posts = "Mark a guard post first.",
    err_no_depot = "Mark a storage container or depot first.", err_away = "They are away on a supply run.",
    err_unavailable = "That person is not available.", err_no_item = "You do not have that item.",
    ok_traded = "Trade done.", ok_sent_away = "You sent them away.",
    err_cant_afford = "You do not have enough to pay.", err_offer_gone = "That offer is no longer on the table.",
    ok_point_quarantine = "Quarantine spot set.",
    ok_mediated = "{a} and {b} made peace.", ok_mediate_failed = "{a} and {b} would not listen.",
    err_mediated_today = "You already tried to make peace between them today.",
    ok_bitten = "{name} has been bitten.", ok_clean = "You found nothing on {name}.",
    ok_request_done = "You did what they asked.", ok_request_declined = "You turned down {name}'s request.",
    err_no_request = "They have not asked for anything.",
    ok_challenge_backed = "{name} backed down.", ok_challenge_talk_failed = "{name} would not listen.",
    ok_challenge_deputy = "{name} now has a say.", err_no_challenge = "Nobody is challenging you right now.",
    err_talked_recently = "You talked about it recently. Give it time.",
    err_refused = "{name} refuses to follow that order.",
    ok_fork_chosen = "{name} got your answer.",
    err_no_fork = "They are not waiting for an answer.",
    ok_rumor_sent = "{name} heads out after the rumor.",
    ok_rescue_sent = "{name} goes to the rescue.",
    err_not_trapped = "They are not trapped.",
    err_busy = "{name} is busy right now.",
    err_already_sent = "Someone is already on the way.",
    err_no_rumor = "That rumor is gone.",
    err_trapped = "{name} is trapped out there. Go and get them.",
    err_no_evidence = "You have nothing on them yet. Watch the journal.",
    ok_framed = "{name} is offended, and says {other} started the talk.",
    ok_deal = "{name} wants to make a deal.",
    ok_deal_accepted = "{name} told you where their crew hides and left.",
    ok_deal_refused = "{name} runs!", ok_deal_attacked = "{name} attacks!",
    err_no_deal = "There is no deal on the table.",
    ok_left_settlement = "You left the settlement.", err_founder_abandon = "The founder cannot leave: abandon the settlement instead.",
    err_safehouse_owner = "You belong here through the safehouse; leave the safehouse instead.",
    err_owner_elsewhere = "That player already belongs to another settlement.",
    err_not_owner_name = "That player is not a co-owner.",
    ok_repeat_on = "{name} will keep going out.", ok_repeat_off = "{name} will stay home after this run.",
}

function Client.noticeText(key, vars)
    return ZS.text("UI_ZS_" .. tostring(key), Client.notices[key] or tostring(key), vars)
end

function Client.localPlayer()
    local player
    pcall(function() player = getPlayer() end)
    return player
end

function Client.notify(text)
    local player = Client.localPlayer()
    local shown = false
    if player ~= nil then
        shown = pcall(function() HaloTextHelper.addText(player, text, HaloTextHelper.getColorWhite()) end)
        if not shown then shown = pcall(function() player:setHaloNote(text, 220, 220, 180, 300) end) end
    end
    if not shown then print("[ZS] " .. tostring(text)) end
    Client.lastNotice = text
end

-- this player's settings, kept with the character (popups, hints, the HUD button)
function Client.prefs()
    local prefs
    local player = Client.localPlayer()
    if player ~= nil then
        pcall(function()
            local data = player:getModData()
            if type(data.ZondreSettlement) ~= "table" then data.ZondreSettlement = {} end
            prefs = data.ZondreSettlement
        end)
    end
    if prefs == nil then
        Client.memoryPrefs = Client.memoryPrefs or {}
        prefs = Client.memoryPrefs
    end
    return prefs
end

-- Journal entries that pop up over the player's head; the rest only go to the
-- journal (and the unread count). Prefixes of journal keys.
Client.IMPORTANT = { "j_raid_", "j_watch_alarm", "j_attack", "j_died", "j_lost", "j_left", "j_owner_left",
    "j_trapped", "j_fork_", "j_rescue", "j_back_lost", "j_partner_ran", "j_theft", "j_turned", "j_bite_found",
    "j_bite_confessed", "j_bite_walked_away", "j_starving", "j_ultimatum", "j_challenge_open", "j_challenge_walkout",
    "j_challenge_split", "j_deal_", "j_spy_", "j_pursuers", "j_visit_", "j_joined", "j_group_joined", "j_fight",
    "j_run_wounded", "j_request_", "j_cleaner_no_dump" }

function Client.isImportant(key)
    key = tostring(key or "")
    for _, prefix in ipairs(Client.IMPORTANT) do
        if string.sub(key, 1, #prefix) == prefix then return true end
    end
    return false
end

-- "important" (default) | "all" | "none"
function Client.popupMode()
    local mode = Client.prefs().popups
    if mode == "all" or mode == "none" then return mode end
    return "important"
end

function Client.shouldPop(key)
    local mode = Client.popupMode()
    if mode == "all" then return true end
    if mode == "none" then return false end
    return Client.isImportant(key)
end

function Client.unreadOf(sid)
    return sid ~= nil and Client.unread[sid] or 0
end

function Client.markRead(sid)
    if sid == nil or (Client.unread[sid] or 0) == 0 then return end
    Client.unread[sid] = 0
    Client.changed("unread")
end

-- journal lines are rendered in our language ({cat}, {dir}, {thing}... are keys
-- that ZS.Lines turns into words)
function Client.renderEntry(entry)
    return ZS.Lines.pick(ZS.clientLanguage(), entry.k, entry.v or {}, 0) or tostring(entry.k)
end

function Client.onChange(fn) Client.listeners[#Client.listeners + 1] = fn end
local function changed(what)
    for _, fn in ipairs(Client.listeners) do pcall(fn, what) end
end
Client.changed = changed

State.onChange(function() changed("state") end)

-- handlers -------------------------------------------------------------------------

Net.onClient("snapshot", function(args)
    if not ZS.isMPClient() then return end
    State.applySnapshot(args)
    Client.synced = true
end)

Net.onClient("deltas", function(args)
    if not ZS.isMPClient() then return end
    for _, delta in ipairs(type(args.d) == "table" and args.d or {}) do State.applyDelta(delta) end
end)

Net.onClient("journal", function(args)
    local sid = args.sid
    if sid == nil then return end
    if args.full == true or Client.journal[sid] == nil then Client.journal[sid] = {} end
    local list = Client.journal[sid]
    for _, entry in ipairs(type(args.e) == "table" and args.e or {}) do
        list[#list + 1] = entry
        if args.full ~= true then
            Client.unread[sid] = (Client.unread[sid] or 0) + 1
            if Client.shouldPop(entry.k) then
                Client.notify(Client.renderEntry(entry))
            else
                Client.quiet = Client.quiet + 1
            end
        end
    end
    while #list > 60 do table.remove(list, 1) end
    changed("journal")
end)

Net.onClient("toast", function(args)
    Client.notify(Client.noticeText(args.k, args.v))
    -- the mouse tool waits for the answer to what it sent
    if ZS.ClaimTool ~= nil and ZS.ClaimTool.onNotice ~= nil then ZS.ClaimTool.onNotice(args.k, args.v) end
end)

Net.onClient("detail", function(args)
    Client.detail = args
    changed("detail")
end)

-- An NPC line from the server: rendered here in our language and drawn through
-- A-Life's speech path (over the head, and into an open Talk window). The Talk
-- reply the server sends next is the English line: the open Talk window swaps it.
Client.spoken = Client.spoken or {}

function Client.patchTalk()
    local menu = ProjectALife and ProjectALife.TalkMenu
    local panel = menu and menu.instance
    if type(panel) ~= "table" or panel.zsPatched or type(panel.append) ~= "function" then return false end
    panel.zsPatched = true
    local append = panel.append
    panel.append = function(self, text, ...)
        local said = Client.spoken[tostring(self.uid)]
        if said ~= nil and text == said.en then text = said.text end
        return append(self, text, ...)
    end
    return true
end

Net.onClient("say", function(args)
    if type(args.k) ~= "string" then return end
    local lang = ZS.clientLanguage()
    local text = ZS.Lines.pick(lang, args.k, args.v, args.seed)
    if text == nil then return end
    local uid = tostring(args.uid or "")
    Client.spoken[uid] = { en = ZS.Lines.pick("EN", args.k, args.v, args.seed), text = text }
    pcall(Client.patchTalk)
    local speech = ProjectALife and ProjectALife.Speech
    if speech ~= nil and type(speech.onServerCommand) == "function" then
        pcall(speech.onServerCommand, "ProjectALife", "speech", { uid = uid, text = text, x = args.x, y = args.y })
    end
    Client.lastSpoken = text
end)

-- where the settlers are (asked for by the map and "Find on the map")
Net.onClient("locations", function(args)
    Client.locations = { sid = args.sid, at = args.at, m = type(args.m) == "table" and args.m or {}, focus = args.focus }
    changed("locations")
end)

Net.onClient("probe", function(args)
    Client.probe = args.lines
    for _, line in ipairs(args.lines or {}) do print("[ZS] probe " .. tostring(line)) end
    if type(args.lines) == "table" and args.lines[2] ~= nil then Client.notify(tostring(args.lines[2])) end
    changed("probe")
end)

-- hello -------------------------------------------------------------------------------

function Client.hello()
    Client.helloAtMs = ZS.nowMs()
    Net.toServer("hello", { lang = ZS.clientLanguage() })
end

local function onTick()
    if not ZS.isMPClient() then return end
    if Client.synced then return end
    local now = ZS.nowMs()
    if Client.helloAtMs == nil or now - Client.helloAtMs > 10000 then Client.hello() end
end

if type(Events) == "table" then
    if Events.OnGameStart ~= nil then Events.OnGameStart.Add(Client.hello) end
    if Events.OnTick ~= nil then Events.OnTick.Add(onTick) end
end

return Client
