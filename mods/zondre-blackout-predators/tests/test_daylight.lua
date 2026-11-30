local H
if loadTestFile then H=loadTestFile("mods/zondre-blackout-predators/tests/harness.lua", "")
else H=dofile("mods/zondre-blackout-predators/tests/harness.lua") end

local function creature(data, sheltered)
    local z=ProbeZombie(data or {BP_IsVolatile=true,BP_Ambient=true,BP_Generation=1})
    z.health=12 z.dead=false z.killCount=0
    z.getHealth=function(self) return self.health end
    z.setHealth=function(self,h) self.health=h end
    z.Kill=function(self,killer) self.dead=true self.killCount=self.killCount+1 self.killer=killer end
    z.isDead=function(self) return self.dead end
    z.getTarget=function(self) return self.target end
    z.getInventory=function() return nil end
    z.indoor=sheltered==true
    z.getCurrentSquare=function(self) return {
        getRoom=function() return self.indoor and {} or nil end,
        isOutside=function() return not self.indoor end
    } end
    z.getSquare=z.getCurrentSquare
    return z
end

-- MP owner client with no local player in sync range: probes are not sent.
local function ownerClient()
    getNumActivePlayers=function() return 0 end
    sendClientCommand=function() end
end

local function worldWithShelter()
    getCell=function() return {
        getZombieList=function() return List({}) end,
        getGridSquare=function(_,x,y,z)
            return {getRoom=function() return x==104 and y==100 and {} or nil end,
                isOutside=function() return not (x==104 and y==100) end,
                isFree=function() return true end}
        end
    } end
end

describe("Blackout dawn retreat and sunlight", function()
    it("starts retreat exactly one game hour before dawn and stops hunting", function()
        local BP=H.reset(false)
        ProbeWorld.hours=100.99 assert_false(BP.IsDawnRetreat()) assert_true(BP.IsHuntingTime())
        ProbeWorld.hours=101 assert_true(BP.IsDawnRetreat()) assert_false(BP.IsHuntingTime())
        ProbeWorld.hours=101.99 assert_true(BP.IsDawnRetreat())
        ProbeWorld.hours=102 assert_false(BP.IsDawnRetreat()) assert_false(BP.IsHuntingTime())
    end)
    it("handles a retreat interval crossing midnight", function()
        local BP=H.reset(false) BP.Config.NightStartHour=21 BP.Config.DayStartHour=0
        ProbeWorld.hours=119.5 assert_true(BP.IsDawnRetreat())
        ProbeWorld.hours=120 assert_false(BP.IsDawnRetreat())
    end)
    it("retreats before an earlier seasonal sunrise and stays withdrawn until day start", function()
        local BP=H.reset(false)
        getClimateManager=function() return {getSeason=function() return {
            getDawn=function() return 5 end,getDusk=function() return 20 end
        } end} end
        ProbeWorld.hours=100 assert_true(BP.IsDawnRetreat())
        ProbeWorld.hours=101.5 assert_true(BP.IsDawnRetreat()) assert_false(BP.IsHuntingTime())
    end)
    it("sunset stops damage even when the mod's night has not begun", function()
        local BP=H.reset(false) ProbeWorld.hours=117 local z=creature()
        assert_false(BP.IsNight()) assert_false(BP.IsSunUp())
        BP.TickSunDamage(z) ProbeWorld.hours=117.01 BP.TickSunDamage(z)
        assert_eq(z.health,12)
    end)
    it("blocks A-Life pursuit before dawn even with an old night state", function()
        local BP=H.reset(false) ProbeWorld.hours=101.5
        local z=creature({BP_IsVolatile=true,BP_State="night"})
        assert_false(BP.CanALifeHunt(z))
    end)
    it("ambient creatures seek an indoor square rather than vanish", function()
        H.reset(false) ProbeWorld.hours=101.5 worldWithShelter()
        local z=creature({BP_IsVolatile=true,BP_Ambient=true,BP_State="ambient-night"})
        BPProbe.dayEscape(z,101.5)
        assert_eq(z.data.BP_State,"ambient-escaping")
        assert_eq(z.data.BP_MoveTargetX,104) assert_eq(z.data.BP_MoveTargetY,100)
        assert_nil(z.data.BP_Removing) assert_true(z.parked)
    end)
    it("ambient creatures sleep when they physically reach shelter", function()
        H.reset(false) ProbeWorld.hours=102
        local z=creature(nil,true)
        assert_eq(BPProbe.dayEscape(z,102),"sleeping")
        assert_eq(z.data.BP_State,"sleeping") assert_nil(z.data.BP_Removing)
    end)
    it("missing shelter is retried without removal or teleportation", function()
        H.reset(false) ProbeWorld.hours=108
        getCell=function() return {getGridSquare=function() return nil end} end
        local z=creature()
        assert_eq(BPProbe.dayEscape(z,108),"searching")
        assert_nil(z.data.BP_Removing) assert_nil(z.data.BP_MoveTargetX)
    end)
    it("an outdoor nest creature gets a physical return path, not recovery", function()
        H.reset(false) ProbeWorld.hours=101.5
        local state={slots={}} ModData.getOrCreate=function() return {nests={test=state}} end
        local z=creature({BP_IsVolatile=true,BP_NestId="test",BP_Slot=1,BP_State="night"})
        BPProbe.nestReturn(z,{id="test"},1,{x=110,y=111,z=0})
        assert_eq(z.data.BP_State,"returning") assert_eq(z.data.BP_MoveTargetX,110)
        assert_nil(z.data.BP_Removing) assert_nil(state.slots["1"])
    end)
    it("does not damage night creatures or indoor creatures", function()
        local BP=H.reset(false) local z=creature()
        BP.TickSunDamage(z) ProbeWorld.hours=96.01 BP.TickSunDamage(z)
        assert_eq(z.health,12)
        z.indoor=true ProbeWorld.hours=108 BP.TickSunDamage(z)
        ProbeWorld.hours=108.01 BP.TickSunDamage(z) assert_eq(z.health,12)
    end)
    it("outdoor exposure causes gradual damage and genuine death exactly once", function()
        local BP=H.reset(false) ProbeWorld.hours=108 local z=creature()
        BP.TickSunDamage(z)
        for i=1,11 do ProbeWorld.hours=108+i/60 BP.TickSunDamage(z) end
        assert_true(z.dead) assert_eq(z.killCount,1) assert_nil(z.killer)
        assert_nil(z.data.BP_Removing) assert_true(z.data.BP_SpawnWasHit)
        BP.TickSunDamage(z) assert_eq(z.killCount,1)
    end)
    it("damage stops indoors without restoring lost health", function()
        local BP=H.reset(false) ProbeWorld.hours=108 local z=creature()
        BP.TickSunDamage(z) ProbeWorld.hours=108.01 BP.TickSunDamage(z)
        local health=z.health assert_true(health<12)
        z.indoor=true ProbeWorld.hours=108.02 BP.TickSunDamage(z)
        ProbeWorld.hours=109 BP.TickSunDamage(z) assert_eq(z.health,health)
    end)
    it("a sun-killed nest slot uses ordinary death cooldown, not instant recovery", function()
        local BP=H.reset(false) ProbeWorld.hours=108
        BP.Config.Nests={{id="test",sleepSpots={{x=100,y=100,z=0}}}}
        local state={slots={}} ModData.getOrCreate=function() return {nests={test=state}} end
        local z=creature({BP_IsVolatile=true,BP_NestId="test",BP_Slot=1}) z.health=0.5
        BP.TickSunDamage(z) ProbeWorld.hours=108.02 BP.TickSunDamage(z)
        assert_true(z.dead) BPProbe.dead(z)
        local slot=state.slots["1"]
        assert_false(slot.spawned) assert_nil(slot.recoveryPending)
        assert_true(slot.respawnAt>ProbeWorld.hours+24)
    end)
    it("bounds long update gaps and resets the clock for a reused generation", function()
        local BP=H.reset(false) ProbeWorld.hours=108 local z=creature()
        BP.TickSunDamage(z) ProbeWorld.hours=109 BP.TickSunDamage(z)
        assert_true(z.health>10)
        z.data.BP_Generation=2 local health=z.health
        ProbeWorld.hours=110 BP.TickSunDamage(z) assert_eq(z.health,health)
    end)
    it("remote clients and server mirrors never duplicate owner damage", function()
        local BP=H.reset(true) ProbeWorld.hours=108 local z=creature()
        z.isRemoteZombie=function() return true end
        BP.TickSunDamage(z) ProbeWorld.hours=108.01 BP.TickSunDamage(z)
        assert_eq(z.health,12)
        BP=H.reset(false) ProbeWorld.hours=108 z=creature()
        z.getOwnerPlayer=function() return {} end
        BP.TickSunDamage(z) ProbeWorld.hours=108.01 BP.TickSunDamage(z)
        assert_eq(z.health,12)
    end)
    it("a locally owning client applies solar damage", function()
        local BP=H.reset(true) ProbeWorld.hours=108 local z=creature()
        BP.TickSunDamage(z) ProbeWorld.hours=108.01 BP.TickSunDamage(z)
        assert_true(z.health<12)
    end)
    it("ownership handoff does not bill a newly reacquired creature for remote time", function()
        local BP=H.reset(true) ProbeWorld.hours=108 local z=creature()
        BP.TickSunDamage(z) ProbeWorld.hours=108.01 BP.TickSunDamage(z)
        local health=z.health
        z.isRemoteZombie=function() return true end
        BP.TickSunDamage(z) ProbeWorld.hours=109
        z.isRemoteZombie=function() return false end
        BP.TickSunDamage(z) assert_eq(z.health,health)
    end)
    it("an old night-roam record cannot keep the owner pursuing at dawn", function()
        H.reset(false) ProbeWorld.hours=101.5
        local z=creature({BP_IsVolatile=true,BP_State="night"}) z.target={}
        local effective=BPClientProbe.apply(z,{id=42,generation=1,stateVersion=1,
            state="night",moveX=140,moveY=140,moveZ=0})
        assert_eq(effective.state,"returning") assert_nil(effective.moveX)
        assert_nil(z.target) assert_true(z.parked)
    end)
    it("an owned Volatile lookalike without a record is passive and burns by day", function()
        local BP=H.reset(true) ProbeWorld.hours=108
        ownerClient()
        local z=creature({}) z.outfit="BP_Volatile" z.target={}
        BPClientProbe.mark(z)
        assert_true(z.parked) assert_nil(z.target)
        for i=1,30 do ProbeWorld.hours=108+i/60 BPClientProbe.mark(z) end
        assert_true(z.dead) assert_eq(z.killCount,1)
    end)
    it("the lookalike failsafe leaves indoor lookalikes alive but passive", function()
        local BP=H.reset(true) ProbeWorld.hours=108
        ownerClient()
        local z=creature({},true) z.outfit="BP_Volatile"
        for i=0,30 do ProbeWorld.hours=108+i/60 BPClientProbe.mark(z) end
        assert_false(z.dead) assert_eq(z.health,12) assert_true(z.parked)
    end)
    it("the lookalike failsafe returns vanilla AI during Volatile hours", function()
        local BP=H.reset(true) ProbeWorld.hours=99.5
        ownerClient()
        local z=creature({}) z.outfit="BP_Volatile"
        BPClientProbe.mark(z) assert_eq(z.health,12) assert_nil(z.parked)
        BP=H.reset(true) ProbeWorld.hours=108
        ownerClient()
        z=creature({}) z.outfit="BP_Volatile"
        BPClientProbe.mark(z) assert_true(z.parked)
        ProbeWorld.hours=120.5 getTimestampMs=function() return 200000 end
        BPClientProbe.mark(z) assert_false(z.parked)
        getTimestampMs=function() return 100000 end
    end)
    it("the lookalike failsafe ignores ordinary, remote and A-Life zombies", function()
        local BP=H.reset(true) ProbeWorld.hours=108
        ownerClient()
        local plain=creature({}) plain.target={}
        local remote=creature({}) remote.outfit="BP_Volatile"
        remote.isRemoteZombie=function() return true end
        local npc=creature({ProjectALifeOwned=true}) npc.outfit="BP_Volatile"
        for i=0,20 do
            ProbeWorld.hours=108+i/60
            BPClientProbe.mark(plain) BPClientProbe.mark(remote) BPClientProbe.mark(npc)
        end
        assert_eq(plain.health,12) assert_nil(plain.parked) assert_true(plain.target~=nil)
        assert_eq(remote.health,12) assert_nil(remote.parked)
        assert_eq(npc.health,12) assert_eq(npc.touchCount,0)
    end)
    it("never damages or repaths an A-Life shell with stale BP flags", function()
        local BP=H.reset(false) ProbeWorld.hours=108
        local z=creature({ProjectALifeOwned=true,BP_IsVolatile=true,BP_Ambient=true})
        BP.TickSunDamage(z) BPProbe.dayEscape(z,108) BPProbe.update(z)
        ProbeWorld.hours=108.01 BP.TickSunDamage(z)
        assert_eq(z.health,12) assert_nil(z.data.BP_Removing) assert_eq(z.touchCount,0)
    end)
end)
