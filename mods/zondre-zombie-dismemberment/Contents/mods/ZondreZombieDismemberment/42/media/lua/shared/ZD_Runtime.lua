-- Zondre: rewritten core of Zombie Dismemberment (original: ChokoGrimes).
--
-- Two roles, both in singleplayer, split in multiplayer:
--
-- Authority (singleplayer, server) - ZD.Auth
--   decides cuts in OnWeaponHitCharacter (the server runs it for every player
--   hit), keeps the state in the zombie's modData and in a registry of
--   dismembered zombies, remembers them by outfit key and position when they
--   are unloaded (zombie modData does not survive unloading) and gives the
--   state back to the zombie when it is loaded again, and on death puts the
--   stumps and the gear of lost parts into the corpse's worn items/inventory.
--   The server does not touch a live zombie's look: it does not render it, and
--   it dresses the zombie only when it dies.
--
-- View (singleplayer, client) - ZD.View
--   puts the stump models on the live zombie, takes the gear of lost parts off
--   the model, blood, and keeps a legless zombie crawling / an armless one on
--   the ground. In multiplayer only the client that owns (simulates) the zombie
--   does the latter: the owner's movement is what everyone sees.
--
-- Changes against the original, besides the split: stumps on the ZedDmg body
-- location (see scripts/ZD_items.txt) instead of TorsoExtra + a second set of
-- "death bridge" items, which made corpses lose vests, coveralls, full suits,
-- costumes and bulky jackets and destroyed every long-sleeved garment on death
-- (the outfit seemed to change); no global map keyed by outfit id alone (any
-- zombie wearing the same outfit variant spawned with the stumps); NPCs and
-- special zombies are skipped; no per-tick work on the server for zombies that
-- were never cut.
require "ZD_Shared"
require "ZD_Network"
require "ZD_Impact"
local Impact = ZD_Impact
local N = ZD_Network
local ZD = ZombieDismemberment

local DEBUG = false

local function log(fmt, ...)
    if DEBUG then print("[ZondreDismemberment] " .. string.format(fmt, ...)) end
end

-- Errors are printed, at most 5 times per kind, so a broken engine call shows
-- up in the logs without flooding them.
local warned = {}
local function warn(kind, err)
    warned[kind] = (warned[kind] or 0) + 1
    if warned[kind] <= 5 then
        print("[ZondreDismemberment] " .. kind .. " error: " .. tostring(err))
    end
end

local sandbox = ZD.sandbox

local ourVisuals = {}
for _, itemType in ipairs(ZD.ALL_VISUALS) do ourVisuals[itemType] = true end

local function worldHours()
    local ok, hours = pcall(function() return getGameTime():getWorldAgeHours() end)
    if ok and type(hours) == "number" then return hours end
    return 0
end

local function zombieTextureIndex(character)
    local idx = 0
    pcall(function()
        local skin = character:getHumanVisual():getSkinTexture()
        local family = tonumber(skin:match("ZedBody0(%d)"))
        local level = tonumber(skin:match("(%d)$"))
        if family and level then
            idx = (family - 1) * 3 + (level - 1)
            if idx < 0 or idx > 11 then idx = 0 end
        end
    end)
    return idx
end

-- Stump item types for a state.
function ZD.stumpTypes(state)
    local out = {}
    if ZD.validCut(state.L) then out[#out + 1] = ZD.VISUALS[state.L].L end
    if ZD.validCut(state.R) then out[#out + 1] = ZD.VISUALS[state.R].R end
    if ZD.validLeg(state.LegL) then out[#out + 1] = ZD.VISUALS.WholeLeg.L end
    if ZD.validLeg(state.LegR) then out[#out + 1] = ZD.VISUALS.WholeLeg.R end
    if ZD.validHead(state.Head) then out[#out + 1] = ZD.VISUALS.Head.L end
    return out
end

-- State carried by worn stump items (a corpse that reanimated).
function ZD.carriersState(character)
    local state = {}
    pcall(function()
        local worn = character:getWornItems()
        for i = 0, worn:size() - 1 do
            local item = worn:get(i):getItem()
            local spec = item and ZD.CARRIERS[item:getFullType()]
            if spec then state = ZD.mergeStates(state, { [spec[1]] = spec[2] }) end
        end
    end)
    return state
end

--------------------------------------------------------------------------------
-- body: crawling and staying down (singleplayer / owning client)
--------------------------------------------------------------------------------

local NO_ARMS_GROUND_LOCK_TIMER = 36000.0

local function bothArms(state)
    return ZD.validCut(state.L) and ZD.validCut(state.R)
end

local function anyLeg(state)
    return ZD.validLeg(state.LegL) or ZD.validLeg(state.LegR)
end

local function keepNoArmsDown(zombie, state)
    if not bothArms(state) or not sandbox("NoArmsStayDown", true) then return false end
    if zombie:isDead() or zombie:isFakeDead() then return false end
    local md = zombie:getModData()
    local onFloor = zombie:isOnFloor()
    local crawling = zombie:isCrawling()
    if md.ZD_noArmsGroundLocked ~= true then
        if not anyLeg(state) and not onFloor and not crawling then return false end
        md.ZD_noArmsGroundLocked = true
    end
    zombie:setCanWalk(false)
    zombie:setBecomeCrawler(false)
    if crawling then
        zombie:setCrawler(false)
        pcall(function() zombie:changeState(ZombieOnGroundState.instance()) end)
        zombie:setReanimateTimer(NO_ARMS_GROUND_LOCK_TIMER)
        return true
    end
    if not onFloor then
        zombie:setKnockedDown(true)
        return true
    end
    if zombie:getReanimateTimer() < NO_ARMS_GROUND_LOCK_TIMER * 0.75 then
        zombie:setReanimateTimer(NO_ARMS_GROUND_LOCK_TIMER)
    end
    pcall(function()
        if zombie:isCurrentState(ZombieGetUpState.instance()) then
            zombie:changeState(ZombieOnGroundState.instance())
            zombie:setReanimateTimer(NO_ARMS_GROUND_LOCK_TIMER)
        end
    end)
    return true
end

local function owns(zombie)
    if not isClient() then return not isServer() end
    local ok, remote = pcall(function() return zombie:isRemoteZombie() end)
    return ok and remote == false
end

local function enforceBody(zombie, state)
    if not owns(zombie) then return end
    if zombie:isReanimatedForGrappleOnly() or zombie:isDead() then return end
    if keepNoArmsDown(zombie, state) then return end
    if not anyLeg(state) then return end
    zombie:setCanWalk(false)
    if zombie:isCrawling() then return end
    if not zombie:isBecomeCrawler() then zombie:setBecomeCrawler(true) end
    if not zombie:isOnFloor() then zombie:setKnockedDown(true) end
end

--------------------------------------------------------------------------------
-- View: the live model (singleplayer, client)
--------------------------------------------------------------------------------

local View = {}
ZD.View = View

-- zombie -> { sig, state, n }; dismembered zombies this VM has shown
local shown = {}
View.shown = shown

local function removeOurVisuals(visuals)
    for i = visuals:size() - 1, 0, -1 do
        local iv = visuals:get(i)
        local t = iv and iv:getItemType()
        if ourVisuals[t] then visuals:remove(iv) end
    end
end

local function visualsMatch(zombie, state)
    local visuals = zombie:getItemVisuals()
    if not visuals then return false end
    local expected = {}
    local count = 0
    for _, t in ipairs(ZD.stumpTypes(state)) do expected[t] = true; count = count + 1 end
    local seen = 0
    for i = 0, visuals:size() - 1 do
        local iv = visuals:get(i)
        local t = iv and iv:getItemType()
        if ourVisuals[t] then
            if not expected[t] then return false end
            seen = seen + 1
        end
    end
    return seen == count
end

local function rememberGear(zombie, removed)
    if #removed == 0 or isClient() or ZD.gearPolicy() ~= ZD.GEAR_CORPSE then return end
    local md = zombie:getModData()
    local list = type(md.ZD_gear) == "table" and md.ZD_gear or {}
    local have = {}
    for _, t in ipairs(list) do have[t] = true end
    for _, t in ipairs(removed) do
        if not have[t] and #list < 12 then
            list[#list + 1] = t
            have[t] = true
        end
    end
    md.ZD_gear = list
end

-- Stumps as worn items: corpses, and live zombies that render their worn items
-- instead of item visuals (reanimated players, zombies that played dead; the
-- original showed no stump on them). Adds missing stumps and drops ours the
-- state does not have. With `inventory` the items also go into the inventory
-- (singleplayer, server: the corpse's container); a client only changes its
-- local worn list, the server's corpse replaces it on death.
local function syncWornStumps(character, state, inventory)
    local worn = character:getWornItems()
    if not worn then return false end
    local inv = inventory and character:getInventory() or nil
    local missing = {}
    for _, t in ipairs(ZD.stumpTypes(state)) do missing[t] = true end
    local changed = false
    for i = worn:size() - 1, 0, -1 do
        local item = worn:get(i):getItem()
        local t = item and item:getFullType()
        if t and ZD.CARRIERS[t] then
            if missing[t] then
                missing[t] = nil
            else
                worn:remove(item)
                if inv then inv:Remove(item) end
                changed = true
            end
        end
    end
    local tex = zombieTextureIndex(character)
    for _, t in ipairs(ZD.stumpTypes(state)) do
        if missing[t] then
            local item
            if inv then item = inv:AddItem(t) else item = instanceItem(t) end
            if item then
                pcall(function()
                    item:getVisual():setTextureChoice(tex)
                    item:synchWithVisual()
                end)
                worn:setItem(item:getBodyLocation(), item)
                changed = true
            end
        end
    end
    return changed
end
ZD.syncWornStumps = syncWornStumps

local function wornMatch(zombie, state)
    local worn = zombie:getWornItems()
    if not worn then return true end
    local expected, count = {}, 0
    for _, t in ipairs(ZD.stumpTypes(state)) do expected[t] = true; count = count + 1 end
    local seen = 0
    for i = 0, worn:size() - 1 do
        local item = worn:get(i):getItem()
        local t = item and item:getFullType()
        if t and ZD.CARRIERS[t] then
            if not expected[t] then return false end
            seen = seen + 1
        end
    end
    return seen == count
end

local function applyVisuals(zombie, state)
    local ok, err = pcall(function()
        local policy = ZD.gearPolicy()
        if zombie:isUsingWornItems() then
            if zombie:isDead() then return end
            syncWornStumps(zombie, state, not isClient())
            Impact.stripWorn(zombie, state, policy, isClient())
            zombie:resetModelNextFrame()
            return
        end
        local visuals = zombie:getItemVisuals()
        if not visuals then return end
        local tex = zombieTextureIndex(zombie)
        removeOurVisuals(visuals)
        for _, itemType in ipairs(ZD.stumpTypes(state)) do
            local iv = ItemVisual.new()
            iv:setItemType(itemType)
            iv:setTextureChoice(tex)
            visuals:add(iv)
        end
        rememberGear(zombie, Impact.stripVisuals(zombie, state, policy))
        zombie:resetModelNextFrame()
    end)
    if not ok then warn("visual", err) end
end

function View.blood(zombie, impact)
    local I = N.IMPACT
    local amount = impact == I.Head and 28 or ((impact == I.LegL or impact == I.LegR) and 22 or 15)
    pcall(function()
        local sq = getCell():getGridSquare(zombie:getX(), zombie:getY(), zombie:getZ())
        if sq then addBloodSplat(sq, amount) end
    end)
    pcall(function()
        if impact == I.Head then
            zombie:addBlood(BloodBodyPartType.Neck, true, true, true)
            zombie:addBlood(BloodBodyPartType.Torso_Upper, true, true, true)
        elseif impact == I.LegL then
            zombie:addBlood(BloodBodyPartType.UpperLeg_L, true, false, false)
            zombie:addBlood(BloodBodyPartType.LowerLeg_L, true, false, false)
        elseif impact == I.LegR then
            zombie:addBlood(BloodBodyPartType.UpperLeg_R, true, false, false)
            zombie:addBlood(BloodBodyPartType.LowerLeg_R, true, false, false)
        elseif impact == I.ArmL then
            zombie:addBlood(BloodBodyPartType.UpperArm_L, true, false, false)
            zombie:addBlood(BloodBodyPartType.ForeArm_L, true, false, false)
        elseif impact == I.ArmR then
            zombie:addBlood(BloodBodyPartType.UpperArm_R, true, false, false)
            zombie:addBlood(BloodBodyPartType.ForeArm_R, true, false, false)
        end
    end)
end

function View.set(zombie, state, impact)
    state = ZD.writeState(zombie, state)
    if not ZD.hasState(state) then
        View.clear(zombie)
        return
    end
    local sig = ZD.stateSignature(state)
    zombie:getModData().ZD_sig = sig
    shown[zombie] = { sig = sig, state = state, n = 0 }
    applyVisuals(zombie, state)
    if impact then View.blood(zombie, impact) end
    enforceBody(zombie, state)
end

function View.clear(zombie)
    shown[zombie] = nil
    pcall(function()
        ZD.writeState(zombie, {})
        local md = zombie:getModData()
        md.ZD_sig = nil
        md.ZD_noArmsGroundLocked = nil
        if not zombie:isUsingWornItems() then
            local visuals = zombie:getItemVisuals()
            if visuals then removeOurVisuals(visuals) end
            zombie:resetModelNextFrame()
        end
    end)
end

-- Every tick for zombies in `shown` (a handful).
function View.maintain(zombie, s)
    local md = zombie:getModData()
    if md.ZD_sig ~= s.sig then
        -- the object was reused for another zombie (modData wiped) or cleared
        shown[zombie] = nil
        return
    end
    s.n = s.n + 1
    if s.n % 30 == 1 then
        local stale
        if zombie:isUsingWornItems() then
            stale = not zombie:isDead() and not wornMatch(zombie, s.state)
        else
            stale = not visualsMatch(zombie, s.state)
        end
        if stale then applyVisuals(zombie, s.state) end
    end
    enforceBody(zombie, s.state)
end

--------------------------------------------------------------------------------
-- Authority: decisions, registry, memory, death (singleplayer, server)
--------------------------------------------------------------------------------

local Auth = {}
ZD.Auth = Auth

Auth.STORE_KEY = "ZondreDismemberment_v1"
Auth.RESTORE_TILES = 60
Auth.MAX_RECORDS = 2000
Auth.SCAN_MS = 2000
Auth.stats = { cuts = 0, restored = 0, deaths = 0, scans = 0 }

local live = {}     -- zombie -> rec, every loaded dismembered zombie
local claimed = {}  -- rec -> zombie
local seen = {}     -- zombie -> outfit key when first scanned
local byKey = nil   -- outfit key -> { rec, ... } (remembered, saved records)
Auth.live = live

-- Called with (zombie, state, impact) after the authority changed or restored
-- a state: the View in singleplayer, the network on the server.
Auth.notify = nil

local function remembering()
    return (tonumber(sandbox("RememberDays", 30)) or 30) > 0
end

local function store()
    local d = ModData.getOrCreate(Auth.STORE_KEY)
    if type(d.list) ~= "table" then d.list = {} end
    return d
end

local function validRecord(rec)
    return type(rec) == "table" and type(rec.k) == "number" and ZD.decode(rec.c) ~= nil
        and type(rec.x) == "number" and type(rec.y) == "number" and type(rec.t) == "number"
end

local function index()
    if byKey then return byKey end
    byKey = {}
    local d = store()
    local kept = {}
    for _, rec in ipairs(d.list) do
        if validRecord(rec) then
            rec.saved = true
            kept[#kept + 1] = rec
            byKey[rec.k] = byKey[rec.k] or {}
            table.insert(byKey[rec.k], rec)
        end
    end
    d.list = kept
    return byKey
end

local function addRecord(rec)
    if not rec.k or not remembering() then return end
    index()
    local d = store()
    d.list[#d.list + 1] = rec
    byKey[rec.k] = byKey[rec.k] or {}
    table.insert(byKey[rec.k], rec)
    rec.saved = true
end

local function dropRecord(rec)
    if not rec.saved then return end
    rec.saved = nil
    index()
    local list = store().list
    for i = #list, 1, -1 do
        if list[i] == rec then table.remove(list, i) end
    end
    local same = byKey[rec.k]
    if same then
        for i = #same, 1, -1 do
            if same[i] == rec then table.remove(same, i) end
        end
        if #same == 0 then byKey[rec.k] = nil end
    end
end

function Auth.recordCount()
    return #store().list
end

local function track(zombie, state)
    local rec = live[zombie]
    if not rec then
        rec = { k = ZD.outfitKey(zombie) }
        live[zombie] = rec
        claimed[rec] = zombie
    end
    rec.c = ZD.encode(state)
    rec.x, rec.y, rec.z, rec.t = zombie:getX(), zombie:getY(), zombie:getZ(), worldHours()
    if not rec.saved then addRecord(rec) end
    return rec
end

local function release(zombie, rec)
    live[zombie] = nil
    claimed[rec] = nil
    if not remembering() then dropRecord(rec) end
end

-- Adds cuts to a zombie's state. Returns the new state and the impact flag.
function Auth.cut(zombie, add)
    local old = ZD.readState(zombie)
    local new = ZD.writeState(zombie, ZD.mergeStates(old, add))
    track(zombie, new)
    Auth.stats.cuts = Auth.stats.cuts + 1
    return new, N.impact(old, new)
end

function Auth.forget(zombie)
    local rec = live[zombie]
    if rec then
        live[zombie] = nil
        claimed[rec] = nil
        dropRecord(rec)
    end
end

local function restoreFor(zombie, key)
    local recs = key and index()[key]
    if not recs then return nil end
    local zx, zy, zz = zombie:getX(), zombie:getY(), zombie:getZ()
    local best, bestDist = nil, Auth.RESTORE_TILES * Auth.RESTORE_TILES
    for _, rec in ipairs(recs) do
        if not claimed[rec] and math.abs((rec.z or 0) - zz) <= 2 then
            local dx, dy = rec.x - zx, rec.y - zy
            local dist = dx * dx + dy * dy
            if dist <= bestDist then best, bestDist = rec, dist end
        end
    end
    return best
end

-- A zombie the scan sees for the first time (loaded, re-created, reanimated).
local function firstSight(zombie, key)
    if zombie:isDead() or zombie:isReanimatedForGrappleOnly() then return end
    local state = ZD.readState(zombie)
    if not ZD.hasState(state) and zombie:isUsingWornItems() then state = ZD.carriersState(zombie) end
    local rec = restoreFor(zombie, key)
    if ZD.hasState(state) then
        -- it kept its modData (back in the list, or a reanimated corpse):
        -- take its own record back instead of adding a second one
        if not ZD.canDismember(zombie) then return end
        if rec then
            live[zombie] = rec
            claimed[rec] = zombie
        end
        state = ZD.writeState(zombie, state)
        track(zombie, state)
        if Auth.notify then Auth.notify(zombie, state, nil) end
        return
    end
    if not rec or not ZD.canDismember(zombie) then return end
    live[zombie] = rec
    claimed[rec] = zombie
    state = ZD.writeState(zombie, ZD.decode(rec.c))
    rec.x, rec.y, rec.z, rec.t = zombie:getX(), zombie:getY(), zombie:getZ(), worldHours()
    Auth.stats.restored = Auth.stats.restored + 1
    log("restored %s for outfit %s", ZD.stateSignature(state), tostring(key))
    if Auth.notify then Auth.notify(zombie, state, nil) end
end

local function prune()
    local days = tonumber(sandbox("RememberDays", 30)) or 30
    local d = store()
    index()
    if days <= 0 then
        for i = #d.list, 1, -1 do
            if not claimed[d.list[i]] then dropRecord(d.list[i]) end
        end
        return
    end
    local oldest = worldHours() - days * 24
    for i = #d.list, 1, -1 do
        local rec = d.list[i]
        if rec and not claimed[rec] and rec.t < oldest then dropRecord(rec) end
    end
    while #d.list > Auth.MAX_RECORDS do
        local victim, when = nil, nil
        for _, rec in ipairs(d.list) do
            if not claimed[rec] and (when == nil or rec.t < when) then victim, when = rec, rec.t end
        end
        if not victim then break end
        dropRecord(victim)
    end
end

-- Every SCAN_MS: positions of the dismembered, first sight of new zombies,
-- unloaded zombies released into memory.
function Auth.scan()
    Auth.stats.scans = Auth.stats.scans + 1
    local present = {}
    local now = worldHours()
    local list = getCell():getZombieList()
    for i = 0, list:size() - 1 do
        local zombie = list:get(i)
        present[zombie] = true
        local rec = live[zombie]
        if rec then
            if not ZD.hasState(ZD.readState(zombie)) or ZD.isNpc(zombie) then
                -- reused for another zombie, or it turned out to be an NPC
                release(zombie, rec)
                if ZD.isNpc(zombie) then
                    ZD.writeState(zombie, {})
                else
                    seen[zombie] = nil
                end
                rec = nil
            else
                rec.x, rec.y, rec.z, rec.t = zombie:getX(), zombie:getY(), zombie:getZ(), now
            end
        end
        if not rec and seen[zombie] == nil then
            local key = ZD.outfitKey(zombie)
            seen[zombie] = key or false
            firstSight(zombie, key)
        end
    end
    for zombie, rec in pairs(live) do
        if not present[zombie] then release(zombie, rec) end
    end
    for zombie in pairs(seen) do
        if not present[zombie] then seen[zombie] = nil end
    end
    if Auth.stats.scans % 300 == 1 then prune() end
end

function Auth.liveCount()
    local n = 0
    for _ in pairs(live) do n = n + 1 end
    return n
end

-- Death: stumps and gear go into the corpse (DoZombieInventory has just built
-- the worn items; on a server it has also just dressed the zombie).
function Auth.onDead(zombie)
    local state = ZD.readState(zombie)
    if not ZD.hasState(state) and zombie:isUsingWornItems() then state = ZD.carriersState(zombie) end
    if not ZD.hasState(state) then return end
    Auth.stats.deaths = Auth.stats.deaths + 1
    local ok, err = pcall(function()
        local inv = zombie:getInventory()
        if not inv then return end
        syncWornStumps(zombie, state, true)
        local policy = ZD.gearPolicy()
        Impact.stripWorn(zombie, state, policy)
        -- singleplayer: gear taken off the live model goes to the corpse
        local md = zombie:getModData()
        if policy == ZD.GEAR_CORPSE and type(md.ZD_gear) == "table" then
            for _, itemType in ipairs(md.ZD_gear) do
                if type(itemType) == "string" and not inv:contains(itemType) then
                    pcall(function() inv:AddItem(itemType) end)
                end
            end
        end
        md.ZD_gear = nil
    end)
    if not ok then warn("death", err) end
    Auth.forget(zombie)
end

--------------------------------------------------------------------------------
-- hits (singleplayer, server)
--------------------------------------------------------------------------------

local function weaponKind(weapon)
    local kind = Impact.weaponKind(weapon)
    if kind == "Shotgun" and not sandbox("EnableShotguns", true) then return nil end
    return kind
end

local function chanceFor(kind, weapon)
    local c
    if kind == "LongBlade" then
        c = tonumber(sandbox("LongBladeChance", 45)) or 45
        if weapon:getFullType() == "Base.Katana" then c = math.min(100, c + 20) end
    elseif kind == "Axe" then
        c = tonumber(sandbox("AxeChance", 25)) or 25
    elseif kind == "Shotgun" then
        c = tonumber(sandbox("ShotgunChance", 25)) or 25
    else
        return 0
    end
    return math.max(0, math.min(100, c))
end

local function chooseSide(lDone, rDone)
    if lDone and rDone then return nil end
    if lDone then return "R" end
    if rDone then return "L" end
    return ZombRand(2) == 0 and "L" or "R"
end

local function chooseArmCut(state, side, damage, critical)
    local current = state[side]
    if current == "UpperArm" then return nil end
    if current == "ForeArm" then return "UpperArm" end
    local upperThreshold = tonumber(sandbox("UpperArmDamage", 1.8)) or 1.8
    if critical or damage >= upperThreshold then return "UpperArm" end
    return "ForeArm"
end

local function chooseLimb(state)
    local arms = state.L ~= "UpperArm" or state.R ~= "UpperArm"
    local legs = sandbox("EnableLegs", true) and (not ZD.validLeg(state.LegL) or not ZD.validLeg(state.LegR))
    if not arms and not legs then return nil end
    if not arms then return "Leg" end
    if not legs then return "Arm" end
    local legChance = math.max(0, math.min(100, tonumber(sandbox("LegTargetChance", 30)) or 30))
    return ZombRand(100) < legChance and "Leg" or "Arm"
end

-- Applies a decided cut where this VM is the authority.
local function commit(target, add)
    local state, impact = Auth.cut(target, add)
    if Auth.notify then Auth.notify(target, state, impact) end
    return state
end

function Auth.handleHit(attacker, target, weapon, damage)
    if isClient() then return end
    if not sandbox("Enabled", true) then return end
    if not attacker or not target or not weapon then return end
    if not instanceof(attacker, "IsoPlayer") or not instanceof(target, "IsoZombie") then return end
    if target:isReanimatedForGrappleOnly() then return end
    if not ZD.canDismember(target) then return end

    local kind = weaponKind(weapon)
    if not kind then return end
    local dmg = tonumber(damage) or 0
    local critical = attacker:isCriticalHit()
    local threshold = tonumber(sandbox("DamageThreshold", 0.75)) or 0.75
    if dmg < threshold and not critical then return end

    -- Zondre: a shove/stomp never cuts (the original skipped only shotgun
    -- shoves, so pushing with an axe could take an arm off; the game itself
    -- ignores the damage of a shove).
    if attacker:isDoShove() then return end
    local state = ZD.readState(target)
    if ZD.validHead(state.Head) then return end

    if critical and sandbox("EnableDecapitation", true) then
        local decapChance = Impact.decapitationChance(attacker, kind,
            sandbox("DecapitationChance", 5), sandbox("DecapitationStrength", true))
        if decapChance > 0 and ZombRand(10000) < decapChance * 100 then
            commit(target, { Head = "Decapitated" })
            -- dies in this very hit (hitConsequences sees health 0); the
            -- server's die() reaches every client
            target:setHealth(0)
            log("decapitated (weapon=%s chance=%.2f)", tostring(weapon:getFullType()), decapChance)
            return
        end
    end

    local chance = chanceFor(kind, weapon)
    if kind ~= "Shotgun" and critical and sandbox("CriticalAlwaysCuts", true) then chance = 100 end
    if chance <= 0 or ZombRand(100) >= chance then return end
    local limb = chooseLimb(state)
    if limb == "Arm" then
        local side = chooseSide(state.L == "UpperArm", state.R == "UpperArm")
        local cut = side and chooseArmCut(state, side, dmg, critical)
        if cut then commit(target, { [side] = cut }) end
    elseif limb == "Leg" then
        local side = chooseSide(ZD.validLeg(state.LegL), ZD.validLeg(state.LegR))
        if side then commit(target, { ["Leg" .. side] = "WholeLeg" }) end
    end
end

--------------------------------------------------------------------------------
-- events
--------------------------------------------------------------------------------

local lastScan = 0

local function authorityTick()
    local now = getTimestampMs()
    if now - lastScan < Auth.SCAN_MS then return end
    lastScan = now
    local ok, err = pcall(Auth.scan)
    if not ok then warn("scan", err) end
    if Auth.afterScan then
        local ok2, err2 = pcall(Auth.afterScan, now)
        if not ok2 then warn("after-scan", err2) end
    end
end

local function onZombieUpdate(zombie)
    if N.clientSeen then N.clientSeen(zombie) end
    local s = shown[zombie]
    if s then
        local ok, err = pcall(View.maintain, zombie, s)
        if not ok then
            shown[zombie] = nil
            warn("update", err)
        end
    end
end

local function onZombieDead(zombie)
    if zombie then Auth.onDead(zombie) end
end

local function onWeaponHit(attacker, target, weapon, damage)
    if isClient() then return end
    local ok, err = pcall(Auth.handleHit, attacker, target, weapon, damage)
    if not ok then warn("hit", err) end
end

Events.OnWeaponHitCharacter.Add(onWeaponHit)

if not isClient() then
    Events.OnZombieDead.Add(onZombieDead)
    Events.OnTick.Add(authorityTick)
end

if not isServer() then
    Events.OnZombieUpdate.Add(onZombieUpdate)
end

if not isClient() and not isServer() then
    -- singleplayer: the authority shows its own decisions
    Auth.notify = function(zombie, state, impact) View.set(zombie, state, impact) end
end

ZD_Runtime = {
    View = View, Auth = Auth, enforce = enforceBody, apply = applyVisuals,
    tick = authorityTick, update = onZombieUpdate, dead = onZombieDead,
}

return ZD_Runtime
