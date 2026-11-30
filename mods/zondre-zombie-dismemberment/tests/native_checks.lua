-- Runs inside the game's own Kahlua (NativeDismembermentRunner.java): the parts
-- of the fork whose behaviour depends on Kahlua rather than stock Lua 5.1 -
-- number formatting and %, string patterns, pcall with varargs, no next().
-- Engine objects are plain Lua tables.

SandboxVars = { ZombieDismemberment = { RemovedGear = 1, SpecialZombies = false } }
isServer = function() return false end
isClient = function() return false end

loadTestFile(LUA .. "shared/ZD_Shared.lua")
loadTestFile(LUA .. "shared/ZD_Impact.lua")
loadTestFile(LUA .. "shared/ZD_Network.lua")
local ZD = ZombieDismemberment
local I = ZD_Impact
local N = ZD_Network

local function zombie(fields)
    local z = fields or {}
    z.modData = z.modData or {}
    z.vars = z.vars or {}
    z.getModData = function(self) return self.modData end
    z.getPersistentOutfitID = function(self) return self.outfit end
    z.getVariableString = function(self, k) return self.vars[k] end
    z.GetVariable = function(self, k) return self.vars[k] end
    z.getVariableBoolean = function(self, k) return self.vars[k] == true end
    return z
end

describe("native", function()
    it("state codes round trip", function()
        for code = 0, ZD.MAX_CODE do
            assert_eq(ZD.encode(ZD.decode(code)), code)
        end
        assert_nil(ZD.decode(72))
        assert_nil(ZD.decode(2.5))
    end)

    it("outfit key clears the hat bit of male and female ids", function()
        local id = 5 * 65536 + 123
        assert_eq(ZD.outfitKey(zombie({ outfit = id + 32768 })), id)
        local female = -2147483648 + id
        assert_eq(ZD.outfitKey(zombie({ outfit = female + 32768 })), female)
        assert_eq(ZD.outfitKey(zombie({ outfit = female })), female)
        assert_nil(ZD.outfitKey(zombie({ outfit = 0 })))
    end)

    it("NPC and special checks (pcall with arguments)", function()
        assert_true(ZD.isNpc(zombie({ modData = { ProjectALifeOwned = true } })))
        assert_true(ZD.isNpc(zombie({ vars = { ALifeUID = "npc-1" } })))
        assert_true(ZD.isNpc(zombie({ vars = { Bandit = true } })))
        assert_false(ZD.isNpc(zombie({ vars = { ALifeUID = "0" } })))
        assert_false(ZD.isNpc(zombie()))
        assert_false(ZD.canDismember(zombie({ modData = { BP_IsVolatile = true } })))
        assert_true(ZD.canDismember(zombie()))
    end)

    it("gear predicates (string patterns)", function()
        local arm = { L = "ForeArm" }
        assert_true(I.onLostPart(arm, "Base.Gloves_LeatherGloves", "Hands"))
        assert_true(I.onLostPart(arm, "Base.WristWatch_Left_DigitalBlack", "LeftWrist"))
        assert_false(I.onLostPart(arm, "Base.WristWatch_Right_DigitalBlack", "RightWrist"))
        assert_true(I.onLostPart(arm, "Base.Bandage_LeftHand", "Bandage"))
        assert_false(I.onLostPart(arm, "Base.Shirt_FormalWhite", "Shirt"))
        local head = { Head = "Decapitated" }
        assert_true(I.onLostPart(head, "Base.Hat_BaseballCap", "Hat"))
        assert_true(I.onLostPart(head, "Base.ZedDmg_HeadBullet", "ZedDmg"))
        assert_false(I.onLostPart(head, "Base.HoodieUP_WhiteTINT", "SweaterHat"))
        assert_false(I.onLostPart(head, "ZombieDismemberment.ZD_Head", "ZedDmg"))
        local leg = { LegR = "WholeLeg" }
        assert_true(I.onLostPart(leg, "Base.Shoes_Black", "Shoes"))
        assert_true(I.isFootwear("Base.Boots_Army", nil))
        assert_false(I.onLostPart(leg, "Base.Trousers_Denim", "Pants"))
    end)

    it("network entries validate", function()
        local e = { i = 42, c = 13, x = 10.5, y = 20, z = 0, o = -2147483648 + 123 }
        assert_true(N.validEntry(e))
        e.c = 99
        assert_false(N.validEntry(e))
        assert_eq(N.impact({}, { LegR = "WholeLeg" }), N.IMPACT.LegR)
        assert_eq(N.impact({ L = "ForeArm" }, { L = "UpperArm" }), N.IMPACT.ArmL)
    end)

    it("singleplayer runtime: cut, death, unload and restore of a female zombie", function()
        local handlers = {}
        Events = setmetatable({}, { __index = function(t, name)
            local ev = { Add = function(fn) handlers[name] = handlers[name] or {}; table.insert(handlers[name], fn) end }
            rawset(t, name, ev)
            return ev
        end })
        local function fire(name, a, b, c, d)
            for _, fn in ipairs(handlers[name] or {}) do fn(a, b, c, d) end
        end
        local store, ms, hours = {}, 0, 100
        ModData = { getOrCreate = function(k) store[k] = store[k] or {}; return store[k] end }
        getTimestampMs = function() return ms end
        getGameTime = function() return { getWorldAgeHours = function() return hours end } end
        local rolls = 0
        ZombRand = function(n) rolls = rolls + 1; return 0 end
        instanceof = function(o, c) return type(o) == "table" and o.class == c end
        WeaponCategory = { LONG_BLADE = "longblade", AXE = "axe" }
        ItemVisual = { new = function()
            local iv = {}
            iv.getItemType = function(self) return self.t end
            iv.setItemType = function(self, t) self.t = t end
            iv.setTextureChoice = function(self, x) self.tex = x end
            iv.getScriptItem = function() return nil end
            return iv
        end }
        addBloodSplat = function() end
        BloodBodyPartType = {}
        local function jlist(items)
            local l = { items = items or {} }
            l.size = function(self) return #self.items end
            l.get = function(self, i) return self.items[i + 1] end
            l.add = function(self, v) table.insert(self.items, v) end
            l.remove = function(self, v)
                for i, x in ipairs(self.items) do if x == v then table.remove(self.items, i); return true end end
            end
            return l
        end
        local zombies = jlist({})
        getCell = function() return { getZombieList = function() return zombies end, getGridSquare = function() return nil end } end
        local function newZombie(outfit, x)
            local z = zombie({ outfit = outfit, class = "IsoZombie" })
            z.x, z.y, z.visuals, z.dead = x, 50, jlist({}), false
            z.wornList = {}
            z.inv = { items = {} }
            z.inv.AddItem = function(self, t)
                local item = { t = t }
                item.getFullType = function(s) return s.t end
                item.getBodyLocation = function() return "ZedDmg" end
                item.getVisual = function() return { setTextureChoice = function() end } end
                item.synchWithVisual = function() end
                table.insert(self.items, item)
                return item
            end
            z.inv.contains = function() return false end
            z.inv.Remove = function() end
            local worn = { entries = {} }
            worn.size = function(self) return #self.entries end
            worn.get = function(self, i)
                local e = self.entries[i + 1]
                return { getItem = function() return e.item end, getLocation = function() return nil end }
            end
            worn.setItem = function(self, loc, item) table.insert(self.entries, { item = item }) end
            worn.remove = function() end
            z.worn = worn
            for _, m in ipairs({ "setCanWalk", "setBecomeCrawler", "setCrawler", "setKnockedDown",
                "setReanimateTimer", "resetModelNextFrame", "setHealth", "addBlood", "changeState", "setJawStabAttach" }) do
                z[m] = function() end
            end
            z.getX = function(self) return self.x end
            z.getY = function(self) return self.y end
            z.getZ = function() return 0 end
            z.getOnlineID = function() return -1 end
            z.isDead = function(self) return self.dead end
            z.isFakeDead = function() return false end
            z.isOnFloor = function() return false end
            z.isCrawling = function() return false end
            z.isBecomeCrawler = function() return false end
            z.getReanimateTimer = function() return 0 end
            z.isCurrentState = function() return false end
            z.isReanimatedForGrappleOnly = function() return false end
            z.isUsingWornItems = function(self) return self.dead end
            z.isRemoteZombie = function() return false end
            z.getItemVisuals = function(self) return self.visuals end
            z.getHumanVisual = function(self)
                return { getSkinTexture = function() return "ZedBody03_2" end, getBodyVisuals = function() return jlist({}) end }
            end
            z.getWornItems = function(self) return self.worn end
            z.getInventory = function(self) return self.inv end
            z.getAttachedItems = function() return jlist({}) end
            zombies:add(z)
            return z
        end
        loadTestFile(LUA .. "shared/ZD_Runtime.lua")
        local female = -2147483648 + 7 * 65536 + 300
        local z = newZombie(female + 32768, 100)
        local p = { class = "IsoPlayer", isCriticalHit = function() return true end,
            isDoShove = function() return false end, getPerkLevel = function() return 5 end }
        local w = { class = "HandWeapon", isRanged = function() return false end, getFullType = function() return "Base.Machete" end,
            getScriptItem = function() return { containsWeaponCategory = function(_, c) return c == "longblade" end } end }
        SandboxVars.ZombieDismemberment.EnableLegs = false
        SandboxVars.ZombieDismemberment.EnableDecapitation = false
        fire("OnWeaponHitCharacter", p, z, w, 3)
        assert_eq(z.modData.ZD_L, "UpperArm")
        assert_eq(z.visuals:size(), 1)
        assert_eq(z.visuals:get(0).t, "ZombieDismemberment.ZD_UpperArm_L")
        assert_eq(z.visuals:get(0).tex, 7)
        ms = ms + 5000
        fire("OnTick")
        assert_eq(ZD.Auth.recordCount(), 1)
        -- unloaded, then loaded again as a new object without the hat bit
        zombies:remove(z)
        ms = ms + 5000
        fire("OnTick")
        local back = newZombie(female, 120)
        ms = ms + 5000
        fire("OnTick")
        assert_eq(back.modData.ZD_L, "UpperArm")
        back.dead = true
        fire("OnZombieDead", back)
        assert_eq(back.worn:size(), 1)
        assert_eq(ZD.Auth.recordCount(), 0)
    end)
end)
