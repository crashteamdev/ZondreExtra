-- Zombie Dismemberment (Zondre fork): cuts, gear, corpses, NPC fence, the
-- multiplayer protocol and remembering zombies across unloads.
--
-- Fake engine objects follow 42.21 (decompiled): WornItems.setItem drops items
-- of the same non-multi location and of exclusive locations; a dying zombie
-- runs DoZombieInventory (a server first dresses the zombie from its outfit,
-- then worn items = item visuals) before OnZombieDead; the server only relays
-- hits and decides cuts, clients render.

local PZ = dofile("tools/testlib/pz_env.lua")

local MOD = "mods/zondre-zombie-dismemberment/Contents/mods/ZondreZombieDismemberment/42/"
local LUA = MOD .. "media/lua/"
local UPSTREAM = "upstream/zombie-dismemberment-3811483602/mods/ZombieDismembermentB42/42/"

--------------------------------------------------------------------------------
-- body locations and items
--------------------------------------------------------------------------------

-- Body location of every item of a scripts file ("base:zeddmg" -> "ZedDmg").
local LOCATION_NAMES = { zeddmg = "ZedDmg", torsoextra = "TorsoExtra" }
local function scriptLocations(path)
    local out, current = {}, nil
    for line in io.lines(path) do
        local name = line:match("^%s*item%s+([%w_]+)")
        if name then current = "ZombieDismemberment." .. name end
        local loc = line:match("BodyLocation%s*=%s*([%w_:]+)")
        if loc and current then
            loc = loc:gsub("^base:", "")
            out[current] = LOCATION_NAMES[string.lower(loc)] or loc
        end
    end
    return out
end

local CATALOG = {
    ["Base.Gloves_LeatherGloves"] = "Hands",
    ["Base.WristWatch_Left_DigitalBlack"] = "LeftWrist",
    ["Base.WristWatch_Right_DigitalBlack"] = "RightWrist",
    ["Base.Hat_BaseballCap"] = "Hat",
    ["Base.Glasses_Normal"] = "Eyes",
    ["Base.Shoes_Black"] = "Shoes",
    ["Base.Socks_Ankle"] = "Socks",
    ["Base.Trousers_Denim"] = "Pants",
    ["Base.Shirt_FormalWhite"] = "Shirt",
    ["Base.Jacket_Padded"] = "Jacket_Bulky",
    ["Base.Vest_BulletPolice"] = "TorsoExtraVestBullet",
    ["Base.Boilersuit"] = "Boilersuit",
    ["Base.HoodieUP_WhiteTINT"] = "SweaterHat",
    ["Base.Bandage_LeftHand"] = "Bandage",
}
for itemType, loc in pairs(scriptLocations(MOD .. "media/scripts/ZD_items.txt")) do CATALOG[itemType] = loc end

-- a few real 42.21 rules (media/lua/shared/NPCs/BodyLocations.lua)
local MULTI = { Bandage = true, Wound = true, ZedDmg = true }
local EXCLUSIVE = {}
local function exclusive(a, b)
    EXCLUSIVE[a .. "|" .. b] = true
    EXCLUSIVE[b .. "|" .. a] = true
end
exclusive("TorsoExtra", "TorsoExtraVestBullet")
exclusive("TorsoExtra", "Boilersuit")
exclusive("TorsoExtra", "Jacket_Bulky")
exclusive("TorsoExtra", "FullSuit")

local function location(name)
    return { name = name, getTranslationName = function(self) return self.name end }
end

local function scriptItem(itemType, catalog)
    local name = (catalog or CATALOG)[itemType]
    return { getBodyLocation = function() return name and location(name) end }
end

local function itemVisual(itemType, catalog)
    local iv = { type = itemType, tex = nil, catalog = catalog }
    function iv:getItemType() return self.type end
    function iv:setItemType(t) self.type = t end
    function iv:setTextureChoice(t) self.tex = t end
    function iv:getScriptItem() return self.type and scriptItem(self.type, self.catalog) end
    return iv
end

local function list(items)
    local l = { items = items or {} }
    function l:size() return #self.items end
    function l:get(i) return self.items[i + 1] end
    function l:add(v) table.insert(self.items, v) end
    function l:remove(v)
        for i, x in ipairs(self.items) do
            if x == v then table.remove(self.items, i); return true end
        end
        return false
    end
    function l:clear() self.items = {} end
    return l
end

local function newItem(itemType, catalog)
    local item = { type = itemType, modData = {}, visual = itemVisual(itemType, catalog), catalog = catalog }
    function item:getFullType() return self.type end
    function item:getBodyLocation()
        local name = (self.catalog or CATALOG)[self.type]
        return name and location(name)
    end
    function item:getVisual() return self.visual end
    function item:synchWithVisual() end
    function item:getModData() return self.modData end
    return item
end

local function inventory(catalog)
    local inv = { items = {} }
    function inv:AddItem(x)
        local item = type(x) == "string" and newItem(x, catalog) or x
        table.insert(self.items, item)
        return item
    end
    function inv:Remove(item)
        for i, x in ipairs(self.items) do
            if x == item then table.remove(self.items, i); return end
        end
    end
    function inv:contains(x)
        for _, item in ipairs(self.items) do
            if item == x or item.type == x then return true end
        end
        return false
    end
    function inv:getItems() return list(self.items) end
    function inv:types()
        local out = {}
        for _, item in ipairs(self.items) do out[item.type] = (out[item.type] or 0) + 1 end
        return out
    end
    return inv
end

local function wornItems()
    local w = { entries = {} }
    function w:size() return #self.entries end
    function w:get(i)
        local e = self.entries[i + 1]
        return { getItem = function() return e.item end, getLocation = function() return location(e.loc) end }
    end
    -- WornItems.setItem of 42.21
    function w:setItem(loc, item)
        local name = loc and loc:getTranslationName()
        for i = #self.entries, 1, -1 do
            local other = self.entries[i].loc
            if (other == name and not MULTI[name]) or EXCLUSIVE[name .. "|" .. other] then
                table.remove(self.entries, i)
            end
        end
        self:remove(item)
        table.insert(self.entries, { loc = name, item = item })
    end
    function w:remove(item)
        for i, e in ipairs(self.entries) do
            if e.item == item then table.remove(self.entries, i); return end
        end
    end
    function w:clear() self.entries = {} end
    function w:types()
        local out = {}
        for _, e in ipairs(self.entries) do out[e.item.type] = true end
        return out
    end
    return w
end

--------------------------------------------------------------------------------
-- zombies, players, weapons
--------------------------------------------------------------------------------

local OUTFIT = 5 * 65536 + 123 -- outfit index 5, variant 123

local function newZombie(world, opts)
    opts = opts or {}
    local z = PZ.permissive({
        __class = "IsoZombie", _world = world,
        x = opts.x or 100, y = opts.y or 100, z = opts.z or 0,
        onlineId = opts.onlineId or -1, outfit = opts.outfit or OUTFIT,
        modData = opts.modData or {}, vars = opts.vars or {},
        visuals = list({}), body = list({}), worn = wornItems(), inv = inventory(opts.catalog),
        attached = list({}), catalog = opts.catalog,
        dead = false, exists = true, health = 1,
        onFloor = opts.onFloor == true, crawling = opts.crawling == true,
        canWalk = true, becomeCrawler = false, knockedDown = false, reanimateTimer = 0,
        remote = opts.remote == true, usingWorn = false, resets = 0,
        outfitItems = opts.outfitItems or {}, dressed = opts.dressed ~= false,
    })
    if z.dressed then
        for _, t in ipairs(z.outfitItems) do z.visuals:add(itemVisual(t, opts.catalog)) end
    end
    z.getX = function(s) return s.x end
    z.getY = function(s) return s.y end
    z.getZ = function(s) return s.z end
    z.getModData = function(s) return s.modData end
    z.hasModData = function(s)
        for _ in pairs(s.modData) do return true end
        return false
    end
    z.getOnlineID = function(s) return s.onlineId end
    z.getPersistentOutfitID = function(s) return s.outfit end
    z.isDead = function(s) return s.dead end
    z.isFakeDead = function() return false end
    z.isOnFloor = function(s) return s.onFloor end
    z.isCrawling = function(s) return s.crawling end
    z.setCanWalk = function(s, v) s.canWalk = v end
    z.setBecomeCrawler = function(s, v) s.becomeCrawler = v end
    z.isBecomeCrawler = function(s) return s.becomeCrawler end
    z.setCrawler = function(s, v) s.crawling = v end
    z.setKnockedDown = function(s, v) s.knockedDown = v end
    z.setReanimateTimer = function(s, v) s.reanimateTimer = v end
    z.getReanimateTimer = function(s) return s.reanimateTimer end
    z.isCurrentState = function() return false end
    z.isReanimatedForGrappleOnly = function() return false end
    z.isUsingWornItems = function(s) return s.usingWorn end
    z.getItemVisuals = function(s) return s.visuals end
    z.getHumanVisual = function(s)
        return { getSkinTexture = function() return "ZedBody02_3" end, getBodyVisuals = function() return s.body end }
    end
    z.resetModelNextFrame = function(s) s.resets = s.resets + 1 end
    z.getWornItems = function(s) return s.worn end
    z.getInventory = function(s) return s.inv end
    z.getAttachedItems = function(s) return s.attached end
    z.setHealth = function(s, v) s.health = v end
    z.isRemoteZombie = function(s) return s.remote end
    z.getVariableString = function(s, k) return s.vars[k] end
    z.GetVariable = function(s, k) return s.vars[k] end
    z.getVariableBoolean = function(s, k) return s.vars[k] == true end
    z.getCurrentSquare = function(s) return s.exists and {} or nil end
    table.insert(world.zombies, z)
    return z
end

local function visualTypes(z)
    local out = {}
    for _, iv in ipairs(z.visuals.items) do out[iv.type] = (out[iv.type] or 0) + 1 end
    return out
end

-- 42.21 IsoZombie.onKilled: DoZombieInventory (server: dress first when the
-- outfit was never applied), then OnZombieDead.
local function kill(env, z)
    z.dead = true
    if env.mode ~= "client" then
        if not z.dressed then
            z.visuals:clear()
            for _, t in ipairs(z.outfitItems) do z.visuals:add(itemVisual(t, rawget(z, "catalog"))) end
            z.dressed = true
        end
        z.inv.items = {}
        z.worn:clear()
        for _, iv in ipairs(z.visuals.items) do
            local item = newItem(iv.type, rawget(z, "catalog"))
            z.worn:setItem(item:getBodyLocation(), item)
        end
        for _, e in ipairs(z.worn.entries) do z.inv:AddItem(e.item) end
    end
    z.usingWorn = true
    env.fire("OnZombieDead", z)
    z.exists = false
end

local function player(world, x, y, name)
    local p = world:addPlayer(x or 100, y or 100)
    p.getUsername = function() return name or "p" end
    p.crit, p.shove = false, false
    p.isCriticalHit = function(s) return s.crit end
    p.isDoShove = function(s) return s.shove end
    p.getPerkLevel = function() return 5 end
    return p
end

local WeaponCategory = { LONG_BLADE = "longblade", AXE = "axe" }

local function weapon(category, fullType)
    local w = PZ.permissive({ __class = "HandWeapon" })
    w.isRanged = function() return false end
    w.getFullType = function() return fullType or "Base.Machete" end
    w.getScriptItem = function()
        return { containsWeaponCategory = function(_, c) return c == category end }
    end
    return w
end

--------------------------------------------------------------------------------
-- VMs
--------------------------------------------------------------------------------

local function sandbox(over)
    local sb = PZ.readSandboxDefaults(MOD .. "media/sandbox-options.txt")
    for k, v in pairs(over or {}) do sb.ZombieDismemberment[k] = v end
    return sb
end

local function newVM(mode, opts)
    opts = opts or {}
    local world = opts.world or PZ.newWorld()
    local env = PZ.newEnv(world, {
        mode = mode, name = opts.name, localPlayer = opts.localPlayer,
        sandbox = sandbox(opts.sandbox), modDataStore = opts.store,
        searchDirs = { LUA .. "shared", LUA .. "client", LUA .. "server" },
    })
    env.WeaponCategory = WeaponCategory
    env.Perks = { Strength = "Strength" }
    env.BloodBodyPartType = setmetatable({}, { __index = function(_, k) return k end })
    env.ZombieOnGroundState = { instance = function() return "onground" end }
    env.ZombieGetUpState = { instance = function() return "getup" end }
    env.ItemVisual = { new = function() return itemVisual(nil) end }
    env.instanceItem = function(t) return newItem(t) end
    env.splats = 0
    env.addBloodSplat = function() env.splats = env.splats + 1 end
    env.PZTheMutants = opts.mutants
    env.getOnlinePlayers = function() return PZ.javaList(world.players) end
    env.loadFile(LUA .. "shared/ZD_Shared.lua")
    env.loadFile(LUA .. "shared/ZD_Impact.lua")
    env.loadFile(LUA .. "shared/ZD_Network.lua")
    env.loadFile(LUA .. "shared/ZD_Runtime.lua")
    if mode ~= "server" then env.loadFile(LUA .. "client/ZD_Client.lua"); env.loadFile(LUA .. "client/ZD_MPClient.lua") end
    if mode ~= "client" then env.loadFile(LUA .. "server/ZD_Server.lua") end
    env.ZD = env.ZombieDismemberment
    env.world = world
    return env
end

local function hit(env, p, z, w, damage)
    env.fire("OnWeaponHitCharacter", p, z, w, damage or 3)
end

-- authority tick: scan (and roster on a server)
local function scanNow(env)
    env.world.realMs = env.world.realMs + 5000
    env.fire("OnTick")
end

local function deliver(server, client, filter)
    local sent = server.sentServerCommands
    server.sentServerCommands = {}
    local n = 0
    for _, c in ipairs(sent) do
        if (filter == nil or c.player == filter) and c.module == "ZombieDismembermentB42" then
            client.fire("OnServerCommand", c.module, c.command, PZ.deepCopy(c.args))
            n = n + 1
        end
    end
    return n
end

local function commandsTo(env, p, command)
    local out = {}
    for _, c in ipairs(env.sentServerCommands) do
        if c.player == p and (command == nil or c.command == command) then table.insert(out, c) end
    end
    return out
end

local function update(env, z, times)
    for _ = 1, times or 1 do env.fire("OnZombieUpdate", z) end
end

--------------------------------------------------------------------------------
-- tests
--------------------------------------------------------------------------------

describe("state codec", function()
    it("encodes every state into a code and back", function()
        local env = newVM("sp")
        local ZD = env.ZD
        local seenCodes = {}
        for code = 0, ZD.MAX_CODE do
            local state = ZD.decode(code)
            assert_true(state ~= nil, "decodes " .. code)
            local back = ZD.encode(state)
            assert_eq(back, code, "round trip")
            seenCodes[back] = true
        end
        assert_nil(ZD.decode(72))
        assert_nil(ZD.decode(-1))
        assert_nil(ZD.decode(1.5))
    end)

    it("outfit key ignores the fallen-hat bit, also for female (negative) ids", function()
        local env = newVM("sp")
        local ZD = env.ZD
        local w = env.world
        local male = newZombie(w, { outfit = OUTFIT })
        local maleHat = newZombie(w, { outfit = OUTFIT + 32768 })
        assert_eq(ZD.outfitKey(maleHat), ZD.outfitKey(male))
        local femaleId = -2147483648 + OUTFIT
        local female = newZombie(w, { outfit = femaleId })
        local femaleHat = newZombie(w, { outfit = femaleId + 32768 })
        assert_eq(ZD.outfitKey(femaleHat), femaleId)
        assert_eq(ZD.outfitKey(female), femaleId)
        assert_nil(ZD.outfitKey(newZombie(w, { outfit = 0 })))
    end)
end)

describe("items", function()
    it("every stump item (alive and legacy corpse) sits on the multi-item ZedDmg location", function()
        local locs = scriptLocations(MOD .. "media/scripts/ZD_items.txt")
        local n = 0
        for itemType, loc in pairs(locs) do
            assert_eq(loc, "ZedDmg", itemType)
            n = n + 1
        end
        assert_eq(n, 14)
    end)

    it("all Lua files are ASCII (the game's Lua compiler mangles other bytes)", function()
        for _, f in ipairs({ "shared/ZD_Shared.lua", "shared/ZD_Impact.lua", "shared/ZD_Network.lua",
            "shared/ZD_Runtime.lua", "client/ZD_MPClient.lua", "server/ZD_MPServer.lua" }) do
            local data = assert(io.open(LUA .. f, "rb")):read("*a")
            assert_nil(data:find("[\128-\255]"), f .. " is ASCII")
        end
    end)
end)

describe("singleplayer", function()
    it("a critical long-blade hit cuts an arm: stump on the model, gloves and watch off, gear remembered", function()
        local env = newVM("sp", { sandbox = { EnableLegs = false } })
        local p = player(env.world)
        p.crit = true
        local z = newZombie(env.world, { outfitItems = {
            "Base.Shirt_FormalWhite", "Base.Gloves_LeatherGloves",
            "Base.WristWatch_Left_DigitalBlack", "Base.WristWatch_Right_DigitalBlack", "Base.Trousers_Denim" } })
        z.body:add(itemVisual("Base.Bandage_LeftHand"))
        hit(env, p, z, weapon("longblade"))
        local state = env.ZD.readState(z)
        local side = state.L and "L" or "R"
        assert_eq(state[side], "UpperArm", "critical cuts at the shoulder")
        local vt = visualTypes(z)
        assert_eq(vt["ZombieDismemberment.ZD_UpperArm_" .. side], 1)
        assert_nil(vt["Base.Gloves_LeatherGloves"], "gloves off")
        local lostWatch = side == "L" and "Base.WristWatch_Left_DigitalBlack" or "Base.WristWatch_Right_DigitalBlack"
        local keptWatch = side == "L" and "Base.WristWatch_Right_DigitalBlack" or "Base.WristWatch_Left_DigitalBlack"
        assert_nil(vt[lostWatch], "watch of the lost arm off")
        assert_eq(vt[keptWatch], 1, "the other watch stays")
        assert_eq(vt["Base.Shirt_FormalWhite"], 1, "the shirt stays")
        assert_gt(z.resets, 0)
        assert_gt(env.splats, 0, "blood")
        local gear = z.modData.ZD_gear
        assert_true(type(gear) == "table" and #gear == 2, "gloves and watch remembered for the corpse")
    end)

    it("a shove never cuts", function()
        local env = newVM("sp", { sandbox = { LongBladeChance = 100 } })
        local p = player(env.world)
        p.shove, p.crit = true, true
        local z = newZombie(env.world)
        hit(env, p, z, weapon("longblade"), 5)
        assert_false(env.ZD.hasState(env.ZD.readState(z)))
    end)

    it("blunt weapons, weak hits and the Enabled switch do nothing", function()
        local env = newVM("sp", { sandbox = { LongBladeChance = 100, AxeChance = 100 } })
        local p = player(env.world)
        local z = newZombie(env.world)
        hit(env, p, z, weapon("blunt"), 5)
        hit(env, p, z, weapon("axe"), 0.2)
        assert_false(env.ZD.hasState(env.ZD.readState(z)))
        env.SandboxVars.ZombieDismemberment.Enabled = false
        hit(env, p, z, weapon("axe"), 5)
        assert_false(env.ZD.hasState(env.ZD.readState(z)))
    end)

    it("death keeps the outfit: vest, coveralls, bulky jacket and long sleeves stay, all stumps reach the corpse", function()
        local env = newVM("sp")
        local outfit = { "Base.Shirt_FormalWhite", "Base.Jacket_Padded", "Base.Vest_BulletPolice",
            "Base.Boilersuit", "Base.Gloves_LeatherGloves", "Base.Shoes_Black" }
        local z = newZombie(env.world, { outfitItems = outfit })
        env.ZD.View.set(z, { L = "ForeArm", R = "UpperArm", LegL = "WholeLeg" })
        env.ZD.Auth.cut(z, { L = "ForeArm", R = "UpperArm", LegL = "WholeLeg" })
        kill(env, z)
        local worn = z.worn:types()
        for _, t in ipairs({ "Base.Shirt_FormalWhite", "Base.Jacket_Padded", "Base.Vest_BulletPolice", "Base.Boilersuit" }) do
            assert_true(worn[t], t .. " still worn by the corpse")
        end
        assert_true(worn["ZombieDismemberment.ZD_ForeArm_L"], "left stump")
        assert_true(worn["ZombieDismemberment.ZD_UpperArm_R"], "right stump")
        assert_true(worn["ZombieDismemberment.ZD_Leg_L"], "leg stump")
        assert_nil(worn["Base.Gloves_LeatherGloves"])
        assert_nil(worn["Base.Shoes_Black"])
        local inv = z.inv:types()
        assert_eq(inv["Base.Gloves_LeatherGloves"], 1, "gloves can be looted from the corpse")
        assert_eq(inv["Base.Shoes_Black"], 1, "shoes can be looted from the corpse")
        assert_eq(inv["Base.Jacket_Padded"], 1)
    end)

    it("(original layout) TorsoExtra stumps push the vest, coveralls and bulky jacket off the corpse", function()
        -- the same death with the original's item script: why outfits changed
        local catalog = {}
        for k, v in pairs(CATALOG) do catalog[k] = v end
        for k, v in pairs(scriptLocations(UPSTREAM .. "media/scripts/ZD_items.txt")) do catalog[k] = v end
        local env = newVM("sp")
        local z = newZombie(env.world, { catalog = catalog, outfitItems = {
            "Base.Jacket_Padded", "Base.Vest_BulletPolice", "Base.Boilersuit" } })
        z.visuals:add(itemVisual("ZombieDismemberment.ZD_ForeArm_L", catalog))
        z.visuals:add(itemVisual("ZombieDismemberment.ZD_UpperArm_R", catalog))
        kill(env, z)
        local worn = z.worn:types()
        assert_nil(worn["Base.Vest_BulletPolice"])
        assert_nil(worn["Base.Boilersuit"])
        assert_nil(worn["Base.Jacket_Padded"])
        assert_nil(worn["ZombieDismemberment.ZD_ForeArm_L"], "only the last TorsoExtra stump survives")
        assert_true(worn["ZombieDismemberment.ZD_UpperArm_R"])
    end)

    it("decapitation kills, keeps the hood, puts the hat in the corpse and never destroys a knife in the jaw", function()
        local env = newVM("sp", { sandbox = { DecapitationChance = 100 } })
        local p = player(env.world)
        p.crit = true
        local z = newZombie(env.world, { outfitItems = { "Base.Hat_BaseballCap", "Base.Glasses_Normal",
            "Base.HoodieUP_WhiteTINT" } })
        local knife = newItem("Base.HuntingKnife")
        z.attached:add({ getLocation = function() return "JawStab" end, getItem = function() return knife end })
        z.attached.remove = function(self, item)
            for i, a in ipairs(self.items) do
                if a:getItem() == item then table.remove(self.items, i); return end
            end
        end
        hit(env, p, z, weapon("longblade"))
        assert_eq(z.health, 0, "dies in this hit")
        assert_eq(env.ZD.readState(z).Head, "Decapitated")
        local vt = visualTypes(z)
        assert_nil(vt["Base.Hat_BaseballCap"])
        assert_eq(vt["Base.HoodieUP_WhiteTINT"], 1, "a hoodie is clothing, not a head accessory")
        kill(env, z)
        local worn = z.worn:types()
        assert_true(worn["ZombieDismemberment.ZD_Head"])
        assert_true(worn["Base.HoodieUP_WhiteTINT"])
        local inv = z.inv:types()
        assert_eq(inv["Base.Hat_BaseballCap"], 1, "hat looted from the corpse")
        assert_eq(inv["Base.HuntingKnife"], 1, "the player's knife is in the corpse")
        assert_eq(z.attached:size(), 0)
    end)

    it("RemovedGear = Destroyed: gone; = Stays on the body: nothing taken off", function()
        local env = newVM("sp", { sandbox = { RemovedGear = 2 } })
        local z = newZombie(env.world, { outfitItems = { "Base.Gloves_LeatherGloves" } })
        env.ZD.Auth.cut(z, { R = "ForeArm" })
        env.ZD.View.set(z, { R = "ForeArm" })
        kill(env, z)
        assert_nil(z.inv:types()["Base.Gloves_LeatherGloves"])
        assert_nil(z.worn:types()["Base.Gloves_LeatherGloves"])

        local keep = newVM("sp", { sandbox = { RemovedGear = 3 } })
        local z2 = newZombie(keep.world, { outfitItems = { "Base.Gloves_LeatherGloves" } })
        z2.body:add(itemVisual("Base.Bandage_LeftHand"))
        keep.ZD.Auth.cut(z2, { L = "ForeArm" })
        keep.ZD.View.set(z2, { L = "ForeArm" })
        assert_eq(visualTypes(z2)["Base.Gloves_LeatherGloves"], 1)
        assert_eq(z2.body:size(), 0, "a bandage on a missing hand still goes")
        kill(keep, z2)
        assert_true(z2.worn:types()["Base.Gloves_LeatherGloves"])
    end)

    it("legless zombies crawl, armless ones stay down", function()
        local env = newVM("sp")
        local z = newZombie(env.world)
        env.ZD.View.set(z, { LegR = "WholeLeg" })
        assert_false(z.canWalk)
        assert_true(z.becomeCrawler)
        assert_true(z.knockedDown)
        local z2 = newZombie(env.world, { onFloor = true })
        env.ZD.View.set(z2, { L = "ForeArm", R = "ForeArm" })
        update(env, z2, 3)
        assert_eq(z2.reanimateTimer, 36000.0)
        assert_true(z2.modData.ZD_noArmsGroundLocked)
        local env2 = newVM("sp", { sandbox = { NoArmsStayDown = false } })
        local z3 = newZombie(env2.world, { onFloor = true })
        env2.ZD.View.set(z3, { L = "ForeArm", R = "ForeArm" })
        update(env2, z3, 3)
        assert_eq(z3.reanimateTimer, 0)
    end)

    it("stumps come back if something re-dresses the zombie; a reused object is let go", function()
        local env = newVM("sp")
        local z = newZombie(env.world)
        env.ZD.View.set(z, { L = "ForeArm" })
        z.visuals:clear()
        update(env, z, 31)
        assert_eq(visualTypes(z)["ZombieDismemberment.ZD_ForeArm_L"], 1)
        z.modData = {} -- 42.21 wipes modData when the object is reused
        update(env, z)
        assert_nil(env.ZD.View.shown[z])
    end)

    it("zombies that render worn items (reanimated players, played dead) get the stump as a worn item", function()
        local env = newVM("sp")
        local z = newZombie(env.world, { dressed = false })
        z.usingWorn = true
        for _, t in ipairs({ "Base.Shirt_FormalWhite", "Base.Gloves_LeatherGloves" }) do
            local item = newItem(t)
            z.worn:setItem(item:getBodyLocation(), item)
            z.inv:AddItem(item)
        end
        env.ZD.Auth.cut(z, { L = "ForeArm" })
        env.ZD.View.set(z, { L = "ForeArm" })
        local worn = z.worn:types()
        assert_true(worn["ZombieDismemberment.ZD_ForeArm_L"])
        assert_nil(worn["Base.Gloves_LeatherGloves"])
        assert_true(worn["Base.Shirt_FormalWhite"])
        assert_eq(z.inv:types()["Base.Gloves_LeatherGloves"], 1, "gloves stay in its inventory")
        assert_eq(z.inv:types()["ZombieDismemberment.ZD_ForeArm_L"], 1)
        -- the other arm later: a second stump, the first one stays once
        env.ZD.View.set(z, { L = "ForeArm", R = "UpperArm" })
        worn = z.worn:types()
        assert_true(worn["ZombieDismemberment.ZD_UpperArm_R"])
        assert_eq(z.inv:types()["ZombieDismemberment.ZD_ForeArm_L"], 1)
        kill(env, z)
        assert_eq(z.inv:types()["ZombieDismemberment.ZD_ForeArm_L"], 1, "no duplicate stumps in the corpse")
    end)

    it("NPCs are never cut; special zombies only with SpecialZombies on", function()
        local mutants = { API = { isMutant = function(z) return z.mutant == true end } }
        local env = newVM("sp", { mutants = mutants, sandbox = { LongBladeChance = 100 } })
        local p = player(env.world)
        local w = weapon("longblade")
        local alife = newZombie(env.world, { modData = { ProjectALifeOwned = true } })
        local alifeVar = newZombie(env.world, { vars = { ALifeUID = "npc-7" } })
        local bandit = newZombie(env.world, { vars = { Bandit = true } })
        local volatile = newZombie(env.world, { modData = { BP_IsVolatile = true } })
        local mutant = newZombie(env.world)
        mutant.mutant = true
        for _, z in ipairs({ alife, alifeVar, bandit, volatile, mutant }) do hit(env, p, z, w) end
        for _, z in ipairs({ alife, alifeVar, bandit, volatile, mutant }) do
            assert_false(env.ZD.hasState(env.ZD.readState(z)))
        end
        env.SandboxVars.ZombieDismemberment.SpecialZombies = true
        hit(env, p, mutant, w)
        hit(env, p, volatile, w)
        hit(env, p, alife, w)
        assert_true(env.ZD.hasState(env.ZD.readState(mutant)))
        assert_true(env.ZD.hasState(env.ZD.readState(volatile)))
        assert_false(env.ZD.hasState(env.ZD.readState(alife)), "NPCs stay out even then")
    end)
end)

describe("memory across unloads", function()
    local function setup(sb)
        local store = {}
        local env = newVM("sp", { store = store, sandbox = sb })
        local z = newZombie(env.world, { x = 200, y = 200 })
        env.ZD.Auth.cut(z, { L = "UpperArm", LegR = "WholeLeg" })
        scanNow(env)
        -- unloaded: the object leaves the zombie list, its modData is lost
        z.exists = false
        scanNow(env)
        return env, store
    end

    it("a zombie with the same outfit loaded nearby gets its cuts back", function()
        local env = setup()
        assert_eq(env.ZD.Auth.recordCount(), 1)
        local back = newZombie(env.world, { x = 230, y = 210 })
        scanNow(env)
        local state = env.ZD.readState(back)
        assert_eq(state.L, "UpperArm")
        assert_eq(state.LegR, "WholeLeg")
        assert_eq(visualTypes(back)["ZombieDismemberment.ZD_UpperArm_L"], 1, "the view shows it in singleplayer")
        assert_eq(env.ZD.Auth.stats.restored, 1)
        -- the record is claimed: a second look-alike does not get it
        local twin = newZombie(env.world, { x = 231, y = 211 })
        scanNow(env)
        assert_false(env.ZD.hasState(env.ZD.readState(twin)))
    end)

    it("other outfits, far away zombies and NPCs do not get them", function()
        local env = setup()
        local other = newZombie(env.world, { x = 200, y = 200, outfit = OUTFIT + 1 })
        local far = newZombie(env.world, { x = 400, y = 400 })
        local npc = newZombie(env.world, { x = 201, y = 201, modData = { ProjectALifeActor = true } })
        scanNow(env)
        for _, z in ipairs({ other, far, npc }) do
            assert_false(env.ZD.hasState(env.ZD.readState(z)))
        end
    end)

    it("death forgets; RememberDays 0 forgets on unload; old records expire", function()
        local env = setup()
        local back = newZombie(env.world, { x = 200, y = 200 })
        scanNow(env)
        kill(env, back)
        assert_eq(env.ZD.Auth.recordCount(), 0, "dead zombies are not remembered")

        local env0 = setup({ RememberDays = 0 })
        assert_eq(env0.ZD.Auth.recordCount(), 0)

        local env2 = setup({ RememberDays = 2 })
        env2.world.gameMs = env2.world.gameMs + 3 * 24 * 3600000
        env2.ZD.Auth.stats.scans = 300 -- next scan prunes
        scanNow(env2)
        assert_eq(env2.ZD.Auth.recordCount(), 0)
    end)

    it("zombies never cut get no modData from the scans", function()
        local env = newVM("sp")
        local zs = {}
        for i = 1, 20 do zs[i] = newZombie(env.world, { x = i, y = i }) end
        for _ = 1, 5 do scanNow(env) end
        for _, z in ipairs(zs) do assert_false(z:hasModData()) end
    end)
end)

describe("multiplayer", function()
    local function mp(opts)
        opts = opts or {}
        opts.sandbox = opts.sandbox or { EnableLegs = false }
        local sw = PZ.newWorld()
        local cw = PZ.newWorld()
        local server = newVM("server", { world = sw, sandbox = opts.sandbox })
        local near = player(sw, 100, 100, "near")
        local far = player(sw, 400, 400, "far")
        near.crit = true
        local me = player(cw, 100, 100, "near")
        local client = newVM("client", { world = cw, localPlayer = me, sandbox = opts.sandbox })
        local sz = newZombie(sw, { onlineId = 42, x = 102, y = 101, dressed = false,
            outfitItems = { "Base.Shirt_FormalWhite", "Base.Gloves_LeatherGloves", "Base.Vest_BulletPolice" } })
        local cz = newZombie(cw, { onlineId = 42, x = 102.5, y = 101, remote = opts.remote ~= false,
            outfitItems = { "Base.Shirt_FormalWhite", "Base.Gloves_LeatherGloves", "Base.Vest_BulletPolice" } })
        return { server = server, client = client, near = near, far = far, sz = sz, cz = cz, me = me }
    end

    it("clients never decide: their own hit event does nothing", function()
        local t = mp()
        hit(t.client, t.me, t.cz, weapon("longblade"))
        assert_false(t.client.ZD.hasState(t.client.ZD.readState(t.cz)))
        assert_eq(#t.client.sentClientCommands, 0, "and they send nothing")
    end)

    it("the server cuts, leaves its own copy's look alone and tells only the players nearby", function()
        local t = mp()
        hit(t.server, t.near, t.sz, weapon("longblade"))
        local state = t.server.ZD.readState(t.sz)
        assert_true(t.server.ZD.hasState(state))
        assert_eq(t.sz.visuals:size(), 0, "the server never dresses or re-dresses a live zombie")
        assert_eq(#commandsTo(t.server, t.near, "State"), 1)
        assert_eq(#commandsTo(t.server, t.far, "State"), 0)
        local args = commandsTo(t.server, t.near, "State")[1].args
        assert_eq(args.i, 42)
        assert_eq(args.o, OUTFIT)
        assert_true(args.f ~= nil, "impact for the blood burst")
        update(t.client, t.cz)
        deliver(t.server, t.client, t.near)
        local side = state.L and "L" or "R"
        assert_eq(visualTypes(t.cz)["ZombieDismemberment.ZD_UpperArm_" .. side], 1)
        assert_nil(visualTypes(t.cz)["Base.Gloves_LeatherGloves"])
        assert_gt(t.client.splats, 0)
    end)

    it("death on the server: dressed from the outfit, stumps and gear in the corpse, vest kept", function()
        local t = mp()
        hit(t.server, t.near, t.sz, weapon("longblade"))
        kill(t.server, t.sz)
        local worn = t.sz.worn:types()
        assert_true(worn["Base.Vest_BulletPolice"])
        assert_true(worn["Base.Shirt_FormalWhite"])
        local state = t.server.ZD.readState(t.sz)
        local side = state.L and "L" or "R"
        assert_true(worn["ZombieDismemberment.ZD_UpperArm_" .. side])
        assert_nil(worn["Base.Gloves_LeatherGloves"])
        assert_eq(t.sz.inv:types()["Base.Gloves_LeatherGloves"], 1)
        assert_eq(t.server.ZD.Auth.liveCount(), 0)
    end)

    it("only the owning client makes a legless zombie crawl", function()
        local t = mp()
        t.server.ZD.Auth.cut(t.sz, { LegL = "WholeLeg" })
        t.server.ZD.Auth.notify(t.sz, t.server.ZD.readState(t.sz), 4)
        update(t.client, t.cz)
        deliver(t.server, t.client)
        assert_eq(visualTypes(t.cz)["ZombieDismemberment.ZD_Leg_L"], 1)
        assert_true(t.cz.canWalk, "remote zombie: the owner's movement is synced")
        t.cz.remote = false
        update(t.client, t.cz)
        assert_false(t.cz.canWalk)
        assert_true(t.cz.becomeCrawler)
    end)

    it("a client shows the stump on a worn-items zombie without touching its inventory", function()
        local t = mp()
        t.cz.usingWorn = true
        local gloves = newItem("Base.Gloves_LeatherGloves")
        t.cz.worn:setItem(gloves:getBodyLocation(), gloves)
        update(t.client, t.cz)
        t.server.ZD.Auth.cut(t.sz, { R = "ForeArm" })
        t.server.ZD.Auth.notify(t.sz, t.server.ZD.readState(t.sz), 3)
        deliver(t.server, t.client)
        assert_true(t.cz.worn:types()["ZombieDismemberment.ZD_ForeArm_R"])
        assert_nil(t.cz.worn:types()["Base.Gloves_LeatherGloves"])
        assert_eq(#t.cz.inv.items, 0)
    end)

    it("players coming into range and re-created zombies catch up from the roster", function()
        local t = mp()
        hit(t.server, t.near, t.sz, weapon("longblade"))
        t.server.sentServerCommands = {}
        -- the client has not created the zombie yet when the roster arrives
        scanNow(t.server)
        assert_eq(#commandsTo(t.server, t.near, "Roster"), 1)
        assert_eq(#commandsTo(t.server, t.far, "Roster"), 0, "nothing for players far away")
        deliver(t.server, t.client, t.near)
        assert_false(t.client.ZD.hasState(t.client.ZD.readState(t.cz)), "unknown id: kept pending")
        update(t.client, t.cz)
        assert_true(t.client.ZD.hasState(t.client.ZD.readState(t.cz)), "applied when the zombie shows up")
        -- the client re-creates the zombie (new object, wiped modData)
        t.cz.exists = false
        local again = newZombie(t.client.world, { onlineId = 42, x = 102, y = 101, remote = true })
        update(t.client, again)
        scanNow(t.server)
        deliver(t.server, t.client, t.near)
        assert_true(t.client.ZD.hasState(t.client.ZD.readState(again)))
    end)

    it("an entry is not applied to a zombie with another outfit or far from the reported spot", function()
        local t = mp()
        hit(t.server, t.near, t.sz, weapon("longblade"))
        t.cz.outfit = OUTFIT + 7
        update(t.client, t.cz)
        deliver(t.server, t.client)
        assert_false(t.client.ZD.hasState(t.client.ZD.readState(t.cz)))
        t.cz.outfit = OUTFIT + 32768 -- the hat fell off meanwhile: same zombie
        t.cz.x = 140
        scanNow(t.server)
        deliver(t.server, t.client)
        assert_false(t.client.ZD.hasState(t.client.ZD.readState(t.cz)), "too far from the server's position")
        t.cz.x = 103
        scanNow(t.server)
        deliver(t.server, t.client)
        assert_true(t.client.ZD.hasState(t.client.ZD.readState(t.cz)))
    end)

    it("a look-alike the rosters stop listing is cleared (online id reused)", function()
        local t = mp()
        update(t.client, t.cz)
        t.client.ZD.View.set(t.cz, { R = "ForeArm" })
        -- another dismembered zombie keeps rosters coming
        local other = newZombie(t.server.world, { onlineId = 7, x = 110, y = 110, outfit = OUTFIT + 2 })
        t.server.ZD.Auth.cut(other, { L = "ForeArm" })
        for _ = 1, 3 do
            scanNow(t.server)
            deliver(t.server, t.client)
        end
        assert_false(t.client.ZD.hasState(t.client.ZD.readState(t.cz)))
        assert_nil(visualTypes(t.cz)["ZombieDismemberment.ZD_ForeArm_R"])
    end)

    it("after a restart the server gives a remembered zombie its cuts back and tells the client", function()
        local store = {}
        local sw = PZ.newWorld()
        local server = newVM("server", { world = sw, store = store })
        local p = player(sw, 100, 100, "near")
        local sz = newZombie(sw, { onlineId = 42, x = 102, y = 101, dressed = false })
        server.ZD.Auth.cut(sz, { LegL = "WholeLeg", R = "ForeArm" })
        scanNow(server)
        -- restart: new VM, same saved global modData, new zombie object and id
        local sw2 = PZ.newWorld()
        local server2 = newVM("server", { world = sw2, store = store })
        local p2 = player(sw2, 100, 100, "near")
        local sz2 = newZombie(sw2, { onlineId = 9, x = 120, y = 105, dressed = false })
        scanNow(server2)
        local state = server2.ZD.readState(sz2)
        assert_eq(state.LegL, "WholeLeg")
        assert_eq(state.R, "ForeArm")
        local states = commandsTo(server2, p2, "State")
        assert_eq(#states, 1)
        assert_eq(states[1].args.i, 9)
        assert_nil(states[1].args.f, "no blood for a restored zombie")
    end)

    it("server keeps quiet and light: no commands without dismembered zombies, a summary line every 10 minutes", function()
        local t = mp()
        for _ = 1, 3 do scanNow(t.server) end
        assert_eq(#t.server.sentServerCommands, 0)
        t.server.world.realMs = t.server.world.realMs + 700000
        scanNow(t.server)
        local found = false
        for _, line in ipairs(t.server.logs) do
            if line:find("[ZondreDismemberment] live=", 1, true) then found = true end
        end
        assert_true(found)
    end)
end)
