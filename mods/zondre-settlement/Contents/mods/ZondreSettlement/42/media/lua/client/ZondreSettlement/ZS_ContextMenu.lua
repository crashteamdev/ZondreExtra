-- Right-click menus: "Settlement >" on the world (claims, points of interest,
-- panel) and on A-Life NPCs (invite, orders, gifts, confront, dismiss).

require "ISUI/ISWorldObjectContextMenu"
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_Net"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_Protocol"
require "ZondreSettlement/ZS_Roles"
require "ZondreSettlement/ZS_EquipmentState"
require "ZondreSettlement/ZS_ClientCache"
require "ZondreSettlement/ZS_ClaimTool"
require "TimedActions/ISUnequipAction"
require "TimedActions/ISInventoryTransferUtil"

local ZS = ZondreSettlement
local Net = ZS.Net
local State = ZS.State
local Menu = ZS.ContextMenu or {}
ZS.ContextMenu = Menu

local function t(key, fallback, vars) return ZS.text("UI_ZS_" .. key, fallback, vars) end
Menu.t = t

local function clickedSquare(worldobjects)
    for _, object in ipairs(type(worldobjects) == "table" and worldobjects or {}) do
        local ok, square = pcall(function() return object:getSquare() end)
        if ok and square ~= nil then return square end
    end
    return nil
end

-- the A-Life NPC under the click (on the square or the ones next to it)
function Menu.shellAt(worldobjects, square)
    for _, object in ipairs(type(worldobjects) == "table" and worldobjects or {}) do
        if ZS.uidOfShell(object) ~= nil then return object end
    end
    if square == nil then return nil end
    local best, bestD
    pcall(function()
        local list = getCell():getZombieList()
        local x, y = square:getX() + 0.5, square:getY() + 0.5
        for i = 0, list:size() - 1 do
            local zombie = list:get(i)
            if zombie ~= nil and not zombie:isDead() and ZS.uidOfShell(zombie) ~= nil
                    and math.floor(zombie:getZ()) == square:getZ() then
                local d = ZS.dist2(zombie:getX(), zombie:getY(), x, y)
                if d <= 2.25 and (bestD == nil or d < bestD) then best, bestD = zombie, d end
            end
        end
    end)
    return best
end

local function containerOn(square)
    local found = false
    pcall(function()
        local objects = square:getObjects()
        for i = 0, objects:size() - 1 do
            if objects:get(i):getContainer() ~= nil then found = true; return end
        end
    end)
    return found
end

local function point(square)
    return { x = square:getX(), y = square:getY(), z = square:getZ() }
end

local function send(command, args)
    return function() Net.toServer(command, args) end
end

local function facing(player)
    local dir = 0
    pcall(function() dir = player:getDirectionAngle() end)
    return dir
end

-- world menu ---------------------------------------------------------------------------

function Menu.fillWorld(player, context, square)
    local sid = State.settlementOf(player)
    local territory = sid and State.territory(sid)
    local root = context:addOption(t("Menu", "Settlement"), nil, nil)
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(root, sub)

    local building
    pcall(function() building = square:getBuilding() end)
    if building ~= nil then
        local def
        pcall(function()
            local d = building:getDef()
            def = { x = d:getX(), y = d:getY(), w = d:getW(), h = d:getH() }
        end)
        local args = point(square)
        args.def = def
        sub:addOption(sid == nil and t("ClaimBuildingFound", "Found a settlement in this building")
            or t("ClaimBuilding", "Add this building to the settlement"), nil, send("claimBuilding", args))
    end
    sub:addOption(sid == nil and t("ToolMenuFound", "Found a settlement: mark an area with the mouse...")
        or t("ToolMenuArea", "Mark an area with the mouse..."), nil, function() ZS.ClaimTool.start("area") end)

    if territory ~= nil then
        local x, y = square:getX(), square:getY()
        local inside = ZS.Territory.contains(territory.rects, x, y, 0)
        if inside then
            local index
            for i, rect in ipairs(territory.rects) do
                if ZS.Territory.rectContains(rect, x, y, 0) then index = i end
            end
            if index ~= nil then sub:addOption(t("Unclaim", "Remove this area"), nil, send("unclaim", { idx = index })) end
            if containerOn(square) then
                local marked = false
                for _, box in ipairs(territory.storage or {}) do
                    if box.x == x and box.y == y and box.z == square:getZ() then marked = true end
                end
                if marked then
                    sub:addOption(t("Unstorage", "Remove container from the storage"), nil,
                        send("setPoint", { kind = "unstorage", x = x, y = y, z = square:getZ() }))
                else
                    sub:addOption(t("Storage", "Use this container as settlement storage"), nil,
                        send("setPoint", { kind = "storage", x = x, y = y, z = square:getZ() }))
                end
            end
            sub:addOption(t("Depot", "Supply runs bring loot here"), nil,
                send("setPoint", { kind = "depot", x = x, y = y, z = square:getZ() }))
            sub:addOption(t("Hearth", "Home spot (rest, meals)"), nil,
                send("setPoint", { kind = "hearth", x = x, y = y, z = square:getZ() }))
            sub:addOption(t("Quarantine", "Quarantine spot here (away from everyone)"), nil,
                send("setPoint", { kind = "quarantine", x = x, y = y, z = square:getZ() }))
            sub:addOption(t("Post", "Guard post here (facing my way)"), nil,
                send("setPoint", { kind = "post", x = x, y = y, z = square:getZ(), heading = facing(player) }))
            for _, post in ipairs(territory.posts or {}) do
                if ZS.dist2(post.x, post.y, x + 0.5, y + 0.5) <= 9 then
                    sub:addOption(t("Unpost", "Remove the guard post"), nil,
                        send("setPoint", { kind = "unpost", x = x, y = y, z = square:getZ() }))
                    break
                end
            end
            sub:addOption(t("ToolMenuFarm", "Mark a farm plot with the mouse..."), nil,
                function() ZS.ClaimTool.start("farm") end)
        end
        -- the dump for bodies lies outside, not too far away
        if inside or (ZS.Territory.distance(territory.rects, x, y) or 1e9) <= (tonumber(territory.dumpMax) or 40) then
            sub:addOption(t("ToolMenuDump", "Mark the dump for bodies with the mouse..."), nil,
                function() ZS.ClaimTool.start("dump") end)
        end
        if territory.dump ~= nil then
            sub:addOption(t("ClearDump", "Remove the dump"), nil, send("clearDump", {}))
        end
        sub:addOption(t("ToolMenuEdit", "Change the areas with the mouse..."), nil,
            function() ZS.ClaimTool.start("edit") end)
        Menu.addRuns(sub, sid, territory)
        sub:addOption(t("ShowBorders", "Show the borders"), nil, function() ZS.ClaimTool.showMine() end)
        sub:addOption(t("OpenPanel", "Open the settlement panel"), nil, function()
            if ZS.Panel ~= nil then ZS.Panel.toggle() end
        end)
    end
    if ZS.isAdmin(player) then sub:addOption(t("Diagnostics", "Diagnostics (admin)"), nil, send("probe", {})) end
end

-- supply runs: forks waiting for an answer, people trapped out there, rumors -----------

local function line(key, vars)
    return ZS.Lines.pick(ZS.clientLanguage(), key, vars, 0) or key
end
Menu.line = line

local function hoursLeft(untilHours)
    return math.max(0, math.floor((tonumber(untilHours) or 0) - ZS.hours()))
end

function Menu.forkText(view)
    local fork = view.run and view.run.fork
    if fork == nil then return nil end
    return tostring(view.name) .. ": " .. line("q_" .. tostring(fork.kind), fork.vars)
end

function Menu.trappedText(view)
    local run = view.run
    return line("u_trapped", { name = view.name, dist = run.dist, dir = run.dir, n = hoursLeft(run.untilHours) })
end

function Menu.rumorText(rumor)
    return line("u_" .. tostring(rumor.kind), { cat = rumor.cat, dist = rumor.dist, dir = rumor.dir,
        town = rumor.town or "?" })
end

-- who could be sent out right now (the server checks again)
function Menu.free(view)
    if view.status ~= "active" or view.role == "quarantine" or view.bitten then return false end
    local run = view.run
    return run == nil or run.state == "idle" or run.state == "cooldown"
end

local function settlersOf(sid)
    local result = {}
    for _, uid in ipairs(ZS.keys(State.members)) do
        local view = State.members[uid]
        if view.sid == sid then result[#result + 1] = view end
    end
    table.sort(result, function(a, b) return tostring(a.name) < tostring(b.name) end)
    return result
end
Menu.settlersOf = settlersOf

local function senders(menu, settlers, except, command, args)
    local any = false
    for _, other in ipairs(settlers) do
        if other.uid ~= except and Menu.free(other) then
            local payload = ZS.copy(args)
            payload.uid = other.uid
            menu:addOption(t("SendSettler", "Send {name}", { name = other.name or "?" }), nil, send(command, payload))
            any = true
        end
    end
    if not any then
        local none = menu:addOption(t("NobodyFree", "Nobody is free to go"), nil, nil)
        none.notAvailable = true
    end
end

function Menu.addRuns(sub, sid, territory)
    local settlers = settlersOf(sid)
    local forks, trapped = {}, {}
    for _, view in ipairs(settlers) do
        if view.run ~= nil and view.run.fork ~= nil then forks[#forks + 1] = view end
        if view.run ~= nil and view.run.state == "trapped" then trapped[#trapped + 1] = view end
    end
    local rumors = territory.rumors or {}
    if #forks == 0 and #trapped == 0 and #rumors == 0 then return end
    local root = sub:addOption(t("RunsMenu", "Supply runs"), nil, nil)
    local runs = ISContextMenu:getNew(sub)
    sub:addSubMenu(root, runs)
    for _, view in ipairs(forks) do
        local fork = view.run.fork
        local option = runs:addOption(Menu.forkText(view) .. " (" .. t("HoursLeft", "{n} h left",
            { n = hoursLeft(fork.untilHours) }) .. ")", nil, nil)
        local answers = ISContextMenu:getNew(runs)
        runs:addSubMenu(option, answers)
        for _, choice in ipairs({ "a", "b" }) do
            answers:addOption(line("a_" .. fork.kind .. "_" .. choice, fork.vars), nil,
                send("forkChoice", { uid = view.uid, choice = choice }))
        end
    end
    for _, view in ipairs(trapped) do
        local option = runs:addOption(Menu.trappedText(view), nil, nil)
        local help = ISContextMenu:getNew(runs)
        runs:addSubMenu(option, help)
        local info = help:addOption(t("GoYourself", "Go yourself: they are waiting there"), nil, nil)
        info.notAvailable = true
        senders(help, settlers, view.uid, "sendRescue", { other = view.uid })
    end
    for _, rumor in ipairs(rumors) do
        local option = runs:addOption(t("Rumor", "Rumor") .. ": " .. Menu.rumorText(rumor), nil, nil)
        local go = ISContextMenu:getNew(runs)
        runs:addSubMenu(option, go)
        local info = go:addOption(t("GoYourselfRumor", "Go and see for yourself"), nil, nil)
        info.notAvailable = true
        senders(go, settlers, nil, "sendRumor", { rumor = rumor.id })
    end
end

-- NPC menu ------------------------------------------------------------------------------

local ROLES = ZS.Roles.LIST
local SUPPLIES = { "any", "food", "water", "medical", "ammo", "weapons", "tools", "materials" }

function Menu.roleLabel(role)
    local fallback = { follow = "Follow me", idle = "Free time at home", rest = "Rest and heal",
        guard = "Guard a post", patrol = "Patrol the perimeter", farmer = "Tend the farm",
        scavenger = "Supply runs", quarantine = "Keep in quarantine", watch = "Night watch",
        medic = "Treat the wounded", cook = "Cook meals", builder = "Board up the windows",
        cleaner = "Keep the base clean", radio = "Listen to the radio" }
    return t("Role_" .. role, fallback[role] or role)
end

function Menu.supplyLabel(supply)
    local lang = ZS.clientLanguage()
    return ZS.Lines.category(lang, supply)
end

local function giftCandidates(player)
    local result = {}
    pcall(function()
        local items = player:getInventory():getItems()
        for i = 0, items:size() - 1 do
            local item = items:get(i)
            local category = tostring(item:getDisplayCategory() or item:getCategory() or "")
            local rank = 3
            if category == "Food" then rank = 1 elseif category == "FirstAid" or category == "Water" then rank = 2 end
            local equipment = ZS.EquipmentState.kind(item)
            if not item:isEquipped() and equipment ~= 'weapon' and equipment ~= 'ammo' then result[#result + 1] = { item = item, rank = rank } end
        end
    end)
    table.sort(result, function(a, b) return a.rank < b.rank end)
    local trimmed = {}
    for i = 1, math.min(15, #result) do trimmed[i] = result[i].item end
    return trimmed
end

-- what a settler asked for, in a few words
function Menu.requestText(request)
    if request == nil then return nil end
    local key = "r_" .. tostring(request.kind)
    if request.kind == "fetch" and request.found then key = "r_fetch_found" end
    if request.kind == "kin" and request.kin ~= nil then key = "r_kin_waiting" end
    local vars = { cat = request.cat, thing = request.thing, rel = request.who, dir = request.dir,
        dist = request.dist, kin = request.kin }
    local text = ZS.Lines.pick(ZS.clientLanguage(), key, vars, 0) or key
    local left = math.max(0, math.floor((tonumber(request.untilHours) or 0) - ZS.hours()))
    return text .. " (" .. t("HoursLeft", "{n} h left", { n = left }) .. ")"
end

-- inner life: bites, feuds, requests, someone who wants to lead
function Menu.addLife(sub, uid, view, territory)
    sub:addOption(t("Examine", "Examine them (look for bites)"), nil, send("examine", { uid = uid }))
    for _, other in ipairs(view.rivals or {}) do
        local rival = State.member(other)
        if rival ~= nil then
            sub:addOption(t("Mediate", "Make peace with {name}", { name = rival.name or "?" }), nil,
                send("mediate", { uid = uid, other = other }))
        end
    end
    if view.request ~= nil then
        local info = sub:addOption(t("Request", "Request") .. ": " .. Menu.requestText(view.request), nil, nil)
        info.notAvailable = true
        sub:addOption(t("DeclineRequest", "Turn down the request"), nil, send("declineRequest", { uid = uid }))
    end
    local challenge = territory and territory.challenge
    if challenge ~= nil and challenge.uid == uid then
        sub:addOption(t("ChallengeTalk", "Talk it out (who leads here)"), nil, send("challengeTalk", { uid = uid }))
        sub:addOption(t("ChallengeDeputy", "Give them a say (deputy)"), nil, send("challengeDeputy", { uid = uid }))
    end
end

function Menu.addGift(sub, player, uid)
    local items = giftCandidates(player)
    if #items == 0 then return end
    local option = sub:addOption(t("Give", "Give..."), nil, nil)
    local gifts = ISContextMenu:getNew(sub)
    sub:addSubMenu(option, gifts)
    for _, item in ipairs(items) do
        local name = tostring(item:getDisplayName() or item:getName() or "?")
        gifts:addOption(name, nil, send("gift", { uid = uid, itemId = item:getID() }))
    end
end

-- Equipment handover ---------------------------------------------------------------------
-- Weapons and ammunition anywhere on the player: main inventory, hands, belt/back, carried
-- bags. The server only takes items lying loose in the main inventory, so the rest is first
-- unequipped / taken out of the bag with vanilla timed actions, then sent in one command.

Menu.AMMO_PORTIONS = { 100, 50, 30, 20, 10, 5, 1 }
Menu.HANDOVER_TIMEOUT_MS = 20000

local function ask(object, method)
    local ok, value = pcall(function() return object[method](object) end)
    if ok then return value end
    return nil
end

local function attached(item) return (tonumber(ask(item, "getAttachedSlot")) or -1) > -1 end

-- where an item sits: "main", "hands", "belt" or "bag"
function Menu.whereIs(player, item)
    if item:getContainer() ~= player:getInventory() then return "bag" end
    if item:isEquipped() then return "hands" end
    if attached(item) then return "belt" end
    return "main"
end

local WHERE_ORDER = { hands = 1, belt = 2, main = 3, bag = 4 }

-- every weapon and round the player carries, bags included (three levels deep)
function Menu.carriedEquipment(player)
    local found = {}
    local function walk(container, depth)
        local items = container and ask(container, "getItems")
        if items == nil then return end
        for i = 0, math.min(items:size(), 512) - 1 do
            local item = items:get(i)
            local kind = ZS.EquipmentState.kind(item)
            if kind == "weapon" or kind == "ammo" then
                found[#found + 1] = item
            elseif depth < 3 and ask(item, "IsInventoryContainer") == true then
                walk(ask(item, "getInventory"), depth + 1)
            end
        end
    end
    walk(player:getInventory(), 0)
    return found
end

-- weapons one by one (broken ones left out), rounds and magazines grouped by type
function Menu.equipmentGroups(player)
    local weapons, ammo, byType = {}, {}, {}
    for _, item in ipairs(Menu.carriedEquipment(player)) do
        if ZS.EquipmentState.kind(item) == "weapon" then
            if (tonumber(ask(item, "getCondition")) or 0) > 0 then
                weapons[#weapons + 1] = { item = item, where = Menu.whereIs(player, item) }
            end
        else
            local key = tostring(item:getFullType() or "?")
            local group = byType[key]
            if group == nil then
                group = { name = tostring(item:getDisplayName() or item:getName() or "?"), items = {} }
                byType[key] = group
                ammo[#ammo + 1] = group
            end
            group.items[#group.items + 1] = item
        end
    end
    -- stable: hands, belt, main inventory, bags; inventory order inside each
    local function byWhere(list, whereOf)
        local keyed = {}
        for i, value in ipairs(list) do keyed[i] = { value = value, rank = WHERE_ORDER[whereOf(value)], i = i } end
        table.sort(keyed, function(a, b)
            if a.rank ~= b.rank then return a.rank < b.rank end
            return a.i < b.i
        end)
        for i, entry in ipairs(keyed) do list[i] = entry.value end
    end
    byWhere(weapons, function(entry) return entry.where end)
    -- loose rounds in the main inventory go first: nothing to take out of a bag
    for _, group in ipairs(ammo) do byWhere(group.items, function(item) return Menu.whereIs(player, item) end) end
    table.sort(ammo, function(a, b) return a.name < b.name end)
    return weapons, ammo
end

-- portions offered for a stack of n: everything, then the round numbers below it
function Menu.portions(n)
    local limit = ZS.EquipmentState.batchLimit or 200
    local all = math.min(n, limit)
    local result = { all }
    for _, p in ipairs(Menu.AMMO_PORTIONS) do
        if p < all then result[#result + 1] = p end
    end
    return result
end

local pending = nil -- the one handover waiting for timed actions

local function ready(player, item)
    return item:getContainer() == player:getInventory() and not item:isEquipped() and not attached(item)
end

local function sendHandover(handover, items)
    local ids = {}
    for _, item in ipairs(items) do ids[#ids + 1] = item:getID() end
    if #ids == 0 then return false end
    Net.toServer("giveEquipment", { uid = handover.uid, generation = handover.generation, itemIds = ids })
    return true
end

function Menu.handoverTick()
    local handover = pending
    if handover == nil then return end
    local done, left = {}, 0
    for _, item in ipairs(handover.items) do
        if ready(handover.player, item) then done[#done + 1] = item else left = left + 1 end
    end
    local queue = ISTimedActionQueue and ISTimedActionQueue.getTimedActionQueue
        and ISTimedActionQueue.getTimedActionQueue(handover.player)
    local idle = queue == nil or queue.queue == nil or #queue.queue == 0
    if left == 0 or ZS.nowMs() >= handover.deadline or (idle and ZS.nowMs() >= handover.settle) then
        pending = nil
        -- what made it to the main inventory goes; the rest stays with the player
        sendHandover(handover, done)
    end
end

-- hand items over, preparing the ones in hands, on the belt or in a bag first
function Menu.handOver(player, uid, generation, items)
    local inv = player:getInventory()
    local queued = false
    for _, item in ipairs(items) do
        local where = Menu.whereIs(player, item)
        if where == "hands" or where == "belt" then
            ISTimedActionQueue.add(ISUnequipAction:new(player, item, 50))
            queued = true
        elseif where == "bag" then
            ISTimedActionQueue.add(ISInventoryTransferUtil.newInventoryTransferAction(player, item, item:getContainer(), inv))
            queued = true
        end
    end
    if not queued then return sendHandover({ uid = uid, generation = generation }, items) end
    pending = { player = player, uid = uid, generation = generation, items = items,
        deadline = ZS.nowMs() + Menu.HANDOVER_TIMEOUT_MS, settle = ZS.nowMs() + 1000 }
    return true
end

local function handOverOption(player, uid, generation, items)
    return function() Menu.handOver(player, uid, generation, items) end
end

local WHERE_TEXT = { hands = { "EquipInHands", "in hands" }, belt = { "EquipOnBelt", "on belt" },
    bag = { "EquipInBag", "in bag" } }

function Menu.addEquipment(sub, player, uid, view)
    if not view or not view.generation then return end
    local weapons, ammo = Menu.equipmentGroups(player)
    local option = sub:addOption(t('Equipment', 'Hand over weapon / ammunition...'), nil, nil)
    local menu = ISContextMenu:getNew(sub); sub:addSubMenu(option, menu)
    for i = 1, math.min(#weapons, 30) do
        local entry = weapons[i]
        local label = tostring(entry.item:getDisplayName() or entry.item:getName() or '?')
        local where = WHERE_TEXT[entry.where]
        if where ~= nil then label = label .. " (" .. t(where[1], where[2]) .. ")" end
        menu:addOption(label, nil, handOverOption(player, uid, view.generation, { entry.item }))
    end
    for i = 1, math.min(#ammo, 20) do
        local group = ammo[i]
        local n = #group.items
        if n == 1 then
            menu:addOption(group.name, nil, handOverOption(player, uid, view.generation, group.items))
        else
            local stack = menu:addOption(group.name .. " x" .. n, nil, nil)
            local portions = ISContextMenu:getNew(menu); menu:addSubMenu(stack, portions)
            for k, amount in ipairs(Menu.portions(n)) do
                local chosen = {}
                for j = 1, amount do chosen[j] = group.items[j] end
                local text = k == 1 and t("EquipAll", "All ({n})", { n = amount }) or tostring(amount)
                portions:addOption(text, nil, handOverOption(player, uid, view.generation, chosen))
            end
        end
    end
    if #weapons == 0 and #ammo == 0 then
        local empty = menu:addOption(t('NoEquipment', 'No weapons or ammunition on you'), nil, nil)
        empty.notAvailable = true
    end
end

-- Why an order would not work right now: (reason, hard). Hard: the server refuses
-- it (greyed out); soft: it is taken but there is nothing to work with yet.
function Menu.roleBlock(role, territory)
    if territory == nil then return nil end
    local b = territory.buildings
    local function none(key) return b ~= nil and b[key] ~= nil and (tonumber(b[key]) or 0) == 0 end
    if role == "guard" and #(territory.posts or {}) == 0 then return "no_posts", true end
    if role == "scavenger" and territory.depot == nil and #(territory.storage or {}) == 0 then return "no_depot", true end
    if role == "cook" and none("stoves") then return "no_stove" end
    if role == "radio" and none("radios") then return "no_radio" end
    if role == "farmer" and #(territory.farmPlots or {}) == 0 then return "no_plots" end
    if role == "cleaner" and territory.dump == nil then return "no_dump" end
    if role == "builder" and b ~= nil then
        if b.planks ~= nil and (tonumber(b.planks) or 0) < 2 then return "no_planks" end
        if b.windows ~= nil and (tonumber(b.windows) or 0) <= (tonumber(b.boarded) or 0) then return "no_windows" end
    end
    return nil
end

Menu.BLOCKS = {
    no_posts = "Mark a guard post first: right-click the ground inside the territory.",
    no_depot = "Mark a storage container or a depot first: runners bring the loot there.",
    no_stove = "Needs a stove on the territory.",
    no_radio = "Needs a radio on the territory or in the storage.",
    no_plots = "Mark a farm plot first (Settlement > Mark a farm plot with the mouse).",
    no_planks = "Put planks in the storage (two per window).",
    no_windows = "Every window is boarded up already.",
    no_dump = "Mark a dump for bodies outside the territory (Settlement > Mark the dump). Cleaners still wash and sweep without it.",
}

function Menu.blockText(reason)
    return t("Block_" .. tostring(reason), Menu.BLOCKS[reason] or tostring(reason))
end

local function explain(option, reason)
    if option == nil or reason == nil or ISToolTip == nil then return end
    pcall(function()
        option.toolTip = ISToolTip:new()
        option.toolTip:initialise()
        option.toolTip:setVisible(false)
        option.toolTip.description = Menu.blockText(reason)
    end)
end

-- every order a settler can get (the NPC menu and the panel's Orders button)
function Menu.fillRoles(sub, uid, view, territory)
    for _, role in ipairs(ROLES) do
        local reason, hard = Menu.roleBlock(role, territory)
        local label = Menu.roleLabel(role)
        if reason ~= nil and not hard then label = label .. " (!)" end
        if hard then
            local option = sub:addOption(label, nil, nil)
            option.notAvailable = true
            explain(option, reason)
        elseif role == "scavenger" then
            local option = sub:addOption(label, nil, nil)
            local supplies = ISContextMenu:getNew(sub)
            sub:addSubMenu(option, supplies)
            for _, supply in ipairs(SUPPLIES) do
                supplies:addOption(Menu.supplyLabel(supply), nil,
                    send("setRole", { uid = uid, role = "scavenger", params = { supply = supply } }))
            end
        elseif role == "guard" and #(territory.posts or {}) > 1 then
            local option = sub:addOption(label, nil, nil)
            local posts = ISContextMenu:getNew(sub)
            sub:addSubMenu(option, posts)
            for index in ipairs(territory.posts) do
                posts:addOption(t("PostN", "Post {n}", { n = index }), nil,
                    send("setRole", { uid = uid, role = "guard", params = { post = index } }))
            end
        else
            local option = sub:addOption(label, nil, send("setRole", { uid = uid, role = role }))
            if view.role == role then option.notAvailable = true end
            explain(option, reason)
        end
    end
end

function Menu.fillNPC(player, context, shell)
    local uid = ZS.uidOfShell(shell)
    if uid == nil then return end
    local view = State.member(uid)
    local sid = State.settlementOf(player)
    if view ~= nil and view.sid == sid then
        local root = context:addOption(t("MemberMenu", "{name} (settler)", { name = view.name or "?" }), nil, nil)
        local sub = ISContextMenu:getNew(context)
        context:addSubMenu(root, sub)
        local territory = State.territory(sid)
        local orders = sub:addOption(t("Orders", "Orders"), nil, nil)
        local roles = ISContextMenu:getNew(sub)
        sub:addSubMenu(orders, roles)
        Menu.fillRoles(roles, uid, view, territory)
        Menu.addEquipment(sub, player, uid, view)
        sub:addOption(t("AskMood", "How are you holding up?"), nil, send("askMood", { uid = uid }))
        Menu.addGift(sub, player, uid)
        Menu.addLife(sub, uid, view, territory)
        Menu.addSuspicion(sub, uid, view)
        sub:addOption(t("Dismiss", "Send them away"), nil, send("dismiss", { uid = uid }))
        return
    end
    if view ~= nil then return end -- someone else's settler
    local guest = State.visitor(uid)
    if guest ~= nil and guest.sid == sid then return Menu.fillVisitor(player, context, uid, guest) end
    local root = context:addOption(t("NpcMenu", "Survivor"), nil, nil)
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(root, sub)
    sub:addOption(t("Invite", "Invite to the settlement"), nil, send("recruitAsk", { uid = uid }))
    if ZS.get("GroupRecruitment") ~= false and ZS.get("AllowRecruitFromGroups") ~= false then
        sub:addOption(t("InviteGroup", "Invite their whole group"), nil, send("recruitGroup", { uid = uid }))
    end
    Menu.addGift(sub, player, uid)
end

-- a cornered traitor's deal, or an accusation once the journal has enough on them
function Menu.addSuspicion(sub, uid, view)
    if view.deal ~= nil then
        sub:addOption(t("DealAccept", "Take the deal: let them go for their crew's hideout"), nil,
            send("dealAnswer", { uid = uid, accept = true }))
        sub:addOption(t("DealRefuse", "No deal"), nil, send("dealAnswer", { uid = uid, accept = false }))
        return
    end
    local need = tonumber(ZS.get("ConfrontEvidence")) or 0
    local evidence = tonumber(view.evidence) or 0
    if need <= 0 or evidence >= need then
        sub:addOption(t("Confront", "Confront them with the evidence"), nil, send("confront", { uid = uid }))
    elseif evidence > 0 then
        local option = sub:addOption(t("ConfrontWeak", "Confront them (not enough evidence: {n}/{need})",
            { n = evidence, need = need }), nil, nil)
        option.notAvailable = true
    end
end

-- a guest at our gate (ZS_Visitors): invite, trade, send away
function Menu.offerLabel(offer)
    local function names(list)
        local counts, order = {}, {}
        for _, fullType in ipairs(list or {}) do
            if counts[fullType] == nil then order[#order + 1] = fullType end
            counts[fullType] = (counts[fullType] or 0) + 1
        end
        local parts = {}
        for _, fullType in ipairs(order) do
            local name = fullType
            pcall(function()
                local script = getScriptManager():FindItem(fullType)
                if script ~= nil then name = script:getDisplayName() end
            end)
            parts[#parts + 1] = (counts[fullType] > 1 and (counts[fullType] .. "x ") or "") .. tostring(name)
        end
        return table.concat(parts, ", ")
    end
    return t("TradeOffer", "{give} for {m} x {want}", { give = names(offer.items),
        m = offer.m, want = Menu.supplyLabel(offer.want) })
end

function Menu.fillVisitor(player, context, uid, guest)
    local title = t("Visitor_" .. tostring(guest.kind), "Stranger")
    if guest.kind == "kin" and guest.of ~= nil then title = title .. " (" .. tostring(guest.of) .. ")" end
    local root = context:addOption(title .. ": " .. tostring(guest.name or "?"), nil, nil)
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(root, sub)
    if guest.kind == "trader" then
        for index, offer in ipairs(guest.offers or {}) do
            local option = sub:addOption(Menu.offerLabel(offer), nil, send("trade", { uid = uid, idx = index }))
            if offer.done then option.notAvailable = true end
        end
    else
        sub:addOption(t("Invite", "Invite to the settlement"), nil, send("recruitAsk", { uid = uid }))
        Menu.addGift(sub, player, uid)
    end
    sub:addOption(t("SendAway", "Send them away"), nil, send("sendAway", { uid = uid }))
end

function Menu.fill(playerNum, context, worldobjects, test)
    if test == true or not ZS.enabled() then return end
    local player = getSpecificPlayer(playerNum)
    if player == nil or player:isDead() then return end
    local square = clickedSquare(worldobjects)
    local ok, err = pcall(function()
        local shell = Menu.shellAt(worldobjects, square)
        if shell ~= nil then
            local px, py = player:getX(), player:getY()
            if ZS.dist2(px, py, shell:getX(), shell:getY()) <= ZS.tuning.interactReach ^ 2 then
                Menu.fillNPC(player, context, shell)
            end
        end
        if square ~= nil then Menu.fillWorld(player, context, square) end
    end)
    if not ok then print("[ZS] context menu failed: " .. tostring(err)) end
end

if type(Events) == "table" and Events.OnTick ~= nil then
    Events.OnTick.Add(Menu.handoverTick)
end
if type(Events) == "table" and Events.OnFillWorldObjectContextMenu ~= nil then
    Events.OnFillWorldObjectContextMenu.Add(Menu.fill)
end

return Menu
