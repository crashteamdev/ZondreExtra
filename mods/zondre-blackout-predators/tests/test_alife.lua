local H
if loadTestFile then H=loadTestFile("mods/zondre-blackout-predators/tests/harness.lua", "")
else H=dofile("mods/zondre-blackout-predators/tests/harness.lua") end

describe("Blackout ownership fence", function()
    it("passes no trailing nil to a zero-argument Java getter", function()
        local BP=H.reset(false)
        local z=ProbeZombie({ProjectALifeOwned=true})
        local original=z.getModData
        local args
        z.getModData=function(...)
            args=select('#', ...)
            return original(...)
        end
        assert_true(BP.IsALifeNPC(z))
        assert_eq(args,1)
    end)
    it("recognises each independently replicated NPC marker", function()
        local BP=H.reset(false)
        for _, key in ipairs({"ProjectALifeOwned","ProjectALifeActor","ProjectALifeUID"}) do
            assert_true(BP.IsForeignActor(ProbeZombie({[key]=key=="ProjectALifeUID" and "npc-1" or true})))
        end
        for _, key in ipairs({"ALifeUID","ALifeActor"}) do
            local z=ProbeZombie({}) z.vars[key]=key=="ALifeUID" and "npc-1" or true
            assert_true(BP.IsForeignActor(z))
        end
        assert_false(BP.IsForeignActor(ProbeZombie({})))
    end)
    it("detects native ownership even when ModData lookup throws", function()
        local BP=H.reset(false) local z=ProbeZombie({}) z.vars.ALifeUID="native"
        z.getModData=function() error("not ready") end
        assert_true(BP.IsForeignActor(z))
        z.GetVariable=function() error("uppercase getter unavailable") end
        assert_true(BP.IsForeignActor(z))
    end)
    it("does not remember false ownership on a reused shell", function()
        local BP=H.reset(false) local z=ProbeZombie({})
        assert_false(BP.IsForeignActor(z))
        z.data.ProjectALifeActor=true
        assert_true(BP.IsForeignActor(z))
    end)
    it("never recognises or controls an NPC carrying stale BP appearance", function()
        local BP=H.reset(false)
        local z=ProbeZombie({ProjectALifeOwned=true,BP_IsVolatile=true}) z.outfit="BP_Volatile"
        assert_false(BP.IsVolatile(z)) assert_false(BP.CanControlZombie(z))
        assert_false(BP.HasVolatileAppearance(z)) assert_false(BP.HasStrongVolatileAppearance(z))
        assert_false(BP.HasCompleteVolatileAppearance(z))
        assert_false(BP.IsCorpseDragProxy(z))
    end)
    it("excludes optional claimed mutants without adding a dependency", function()
        local BP=H.reset(false) local z=ProbeZombie({})
        PZTheMutants={API={isMutant=function() return true end}}
        assert_true(BP.IsForeignActor(z))
        PZTheMutants.API.isMutant=function() error("lookup not ready") end
        assert_false(BP.IsForeignActor(z))
    end)
    it("does not convert NPCs but still attempts ambient vanilla conversion", function()
        local BP=H.reset(false) local calls=0
        BP.SpawnVolatileInOutfit=function() calls=calls+1 return nil end
        local owned=ProbeZombie({ProjectALifeOwned=true})
        local native=ProbeZombie({}) native.vars.ALifeUID="npc-2"
        BPProbe.consider(owned) BPProbe.convert(owned) BPProbe.consider(native)
        assert_eq(calls,0) assert_nil(owned.data.BP_AmbientSpawnRollVersion)
        BPProbe.consider(ProbeZombie({}))
        assert_eq(calls,1)
        local proxy=ProbeZombie({}) proxy.grapple=true BPProbe.consider(proxy)
        assert_eq(calls,1)
    end)
    it("server paths, lore, hit, death, repair and removal leave NPCs untouched", function()
        local BP=H.reset(false)
        local z=ProbeZombie({ProjectALifeOwned=true,BP_IsVolatile=true,BP_InitFailureCorpse=true})
        z.outfit="BP_Volatile"
        for _, fn in ipairs({BPProbe.repair,BPProbe.hold,BPProbe.update,BPProbe.hit,
            BPProbe.dead,BPProbe.retire,BP.ApplyVolatileLore,BP.ApplyVolatileAnimationSpeed,
            BP.PathZombieTo,BP.CancelZombieAttack,BP.ClearZombieAttackOverrides,
            BP.HoldUVGuard,BP.DriveUVFlee,BP.CancelUVFleeRoute,BP.ReleaseUVFlee}) do fn(z) end
        assert_eq(z.touchCount,0) assert_eq(z.dressCalls,0)
        assert_true(z.data.BP_IsVolatile) assert_true(z.data.BP_InitFailureCorpse)
    end)
    it("does not initialise a foreign shell returned by a spawn factory", function()
        local BP=H.reset(false) local original=ProbeZombie({})
        local npc=ProbeZombie({ProjectALifeOwned=true})
        BP.SpawnVolatileInOutfit=function() return List({npc}) end
        assert_false(BPProbe.convert(original))
        assert_nil(npc.data.BP_IsVolatile) assert_nil(npc.data.BP_SpawnInitializing)
        assert_eq(npc.touchCount,0) assert_eq(original.touchCount,0)
    end)
    it("does not remove NPC bodies with stale BP corpse-cleanup markers", function()
        H.reset(false) local removed=0
        local body=ProbeZombie({ProjectALifeOwned=true,BP_InitFailureCorpse=true})
        body.kind="IsoDeadBody"
        local square={getStaticMovingObjects=function() return List({body}) end,
            removeCorpse=function() removed=removed+1 end}
        getCell=function() return {getGridSquare=function() return square end} end
        BPProbe.corpses[1]={x=100,y=100,z=0,readyTick=0,expiresAt=200000}
        BPProbe.corpseWork()
        assert_eq(removed,0) assert_eq(body.touchCount,0)
        body.data.ProjectALifeOwned=nil
        body.getSquare=function() return square end
        BPProbe.corpseWork()
        assert_eq(removed,1)
    end)
    it("cancels queued repairs after late ownership without mutating the shell", function()
        H.reset(false) local z=ProbeZombie({ProjectALifeOwned=true,BP_RecoveryNestId="keep"})
        BPProbe.pending[z]={kind="nest-recovery",nestId="keep",slot=1}
        BPProbe.slots["keep:1"]=z
        BPProbe.inactive[z]={nestId="keep",slot=1}
        BPProbe.malformed[z]=true BPProbe.holds[z]={untilAt=0}
        BPProbe.work()
        assert_nil(BPProbe.pending[z]) assert_nil(BPProbe.slots["keep:1"])
        assert_nil(BPProbe.inactive[z]) assert_nil(BPProbe.malformed[z]) assert_nil(BPProbe.holds[z])
        assert_eq(z.touchCount,0) assert_eq(z.data.BP_RecoveryNestId,"keep")
    end)
    it("client callbacks and stale authoritative entries cannot contaminate NPCs", function()
        local BP=H.reset(true)
        local z=ProbeZombie({ProjectALifeOwned=true,BP_IsVolatile=true}) z.outfit="BP_Volatile"
        local entry={id=42,generation=1,stateVersion=1,state="night"}
        BPClientProbe.mark(z) BPClientProbe.apply(z,entry) BPClientProbe.copy(z,entry)
        BPClientProbe.clear(z,42) BPClientProbe.hold(z,true) BPClientProbe.release(z,true)
        BPClientProbe.hit(z) BPClientProbe.weapon(nil,nil,z) BPClientProbe.dead(z)
        assert_eq(z.touchCount,0) assert_nil(z.data.BP_Generation)
        assert_true(z.data.BP_IsVolatile)
        ProbeWorld.zombies={z}
        assert_nil(BP.FindZombieByOnlineID(42))
    end)
end)

describe("A-Life night hunt handoff", function()
    it("allows night NPC hunting and keeps the original return values", function()
        local BP=H.reset(false) local h=H.horde()
        local z=ProbeZombie({BP_IsVolatile=true,BP_State="night"})
        assert_true(BP.CanALifeHunt(z))
        assert_true(h.steersHere(z)) assert_true(h.startBite(z)) assert_true(h.landBite(z))
        assert_eq(h.calls.landBite,1)
    end)
    it("blocks sleep, day escape, UV, initialization and unknown states", function()
        local BP=H.reset(false) local h=H.horde()
        local z=ProbeZombie({BP_IsVolatile=true})
        for _, state in ipairs({"sleeping","returning","day-escaping","ambient-escaping","uv","uv-pending","alert",""}) do
            z.data.BP_State=state
            assert_false(BP.CanALifeHunt(z)) assert_false(h.steersHere(z))
            h.wake(z) h.applyHold(z) h.startBite(z) h.landBite(z)
        end
        z.data.BP_State="night" z.data.BP_SpawnInitializing=true
        assert_false(h.steersHere(z))
        assert_eq(z.touchCount,0) assert_nil(h.calls.landBite)
    end)
    it("dawn and UV revoke an outstanding bite without cancelling the BP path", function()
        local BP=H.reset(false) local h=H.horde()
        local z=ProbeZombie({BP_IsVolatile=true,BP_State="night",ALifeHold={},ALifeChasePathX=123})
        h.bites[z]={actor=ProbeZombie({ProjectALifeOwned=true})} h.biteCount=1
        ProbeWorld.hours=102
        assert_false(h.steersHere(z)) assert_nil(h.bites[z]) assert_eq(h.biteCount,0)
        assert_nil(z.data.ALifeChasePathX) assert_eq(z.touchCount,0)
        ProbeWorld.hours=96 z.data.BP_State="uv"
        assert_false(h.landBite(z)) assert_eq(z.touchCount,0)
    end)
    it("honours immediate client UV prediction before server confirmation", function()
        local BP=H.reset(true) local h=H.horde()
        local z=ProbeZombie({BP_IsVolatile=true,BP_State="ambient-night"})
        assert_true(h.steersHere(z))
        BPClientProbe.predictions[42]={expiresAt=97}
        assert_false(h.steersHere(z)) assert_false(h.landBite(z))
        BPClientProbe.predictions[42]=nil BPClientProbe.guards[42]=97
        assert_false(h.steersHere(z))
        BPClientProbe.guards[42]=95
        assert_true(h.steersHere(z))
    end)
    it("does not modify remote owner objects", function()
        local BP=H.reset(true) local h=H.horde()
        local z=ProbeZombie({BP_IsVolatile=true,BP_State="night",ALifeHold={}})
        z.isRemoteZombie=function() return true end
        h.bites[z]={} h.biteCount=1
        assert_false(h.steersHere(z)) assert_eq(z.touchCount,0)
        assert_true(type(z.data.ALifeHold)=="table") assert_eq(h.biteCount,0)
    end)
    it("leaves ordinary zombies and A-Life NPC decisions unchanged", function()
        H.reset(false) local h=H.horde()
        for _, z in ipairs({ProbeZombie({}),ProbeZombie({ProjectALifeOwned=true,BP_IsVolatile=true})}) do
            assert_true(h.steersHere(z)) assert_true(h.landBite(z))
        end
        assert_eq(h.calls.landBite,2)
    end)
    it("installs after late load and is idempotent / table-replacement safe", function()
        local BP=H.reset(false) local h=H.horde() local wrapper=h.wake
        BP.ZondreBridge.install() BP.ZondreBridge.install()
        assert_eq(h.wake,wrapper)
        local replacement=H.horde() assert_true(replacement.wake~=wrapper)
        local z=ProbeZombie({BP_IsVolatile=true,BP_State="sleeping"})
        assert_false(replacement.wake(z))
    end)
    it("preserves an active NPC chase against an ambient BP roam route", function()
        local BP=H.reset(false)
        local z=ProbeZombie({BP_IsVolatile=true,BP_State="night",
            ALifeHold={renewedAtMs=100000},ALifeChasePathX=200})
        assert_true(BP.PathZombieTo(z,300,300,0)) assert_eq(z.touchCount,0)
        z.data.ALifeHold.renewedAtMs=90000
        assert_false(BP.HasActiveALifeHunt(z))
        BP.PathZombieTo(z,300,300,0) assert_gt(z.touchCount,0)
    end)
    it("does not put Volatiles or recovery candidates into wandering hordes", function()
        local BP=H.reset(false)
        wzIsValidZombie=function() return true end BP.ZondreBridge.install()
        assert_false(wzIsValidZombie(ProbeZombie({BP_IsVolatile=true})))
        local candidate=ProbeZombie({}) candidate.outfit="BP_Volatile"
        assert_false(wzIsValidZombie(candidate))
        assert_false(wzIsValidZombie(ProbeZombie({ProjectALifeOwned=true})))
        assert_true(wzIsValidZombie(ProbeZombie({})))
    end)
    it("fences both the server-side horde brain and final client path writes", function()
        for _, client in ipairs({false,true}) do
            local BP=H.reset(client) local calls=0
            wzIsValidZombie=function() return true end
            wzDoPath=function() calls=calls+1 end
            BP.ZondreWanderingBridge.install()
            local z=ProbeZombie({})
            assert_true(wzIsValidZombie(z)) wzDoPath(z) assert_eq(calls,1)
            z.data.BP_IsVolatile=true
            assert_false(wzIsValidZombie(z)) wzDoPath(z) assert_eq(calls,1)
            local wrapper=wzDoPath BP.ZondreWanderingBridge.install()
            assert_eq(wzDoPath,wrapper)
        end
    end)
    it("preserves scanner membership proof and reports foreign/special rejection reasons", function()
        local BP=H.reset(false)
        local calls=0
        wzIsValidZombie=function(z,listed)
            calls=calls+1
            assert_true(listed)
            return false,"unloaded"
        end
        BP.ZondreWanderingBridge.install()
        local valid,reason=wzIsValidZombie(ProbeZombie({}),true)
        assert_false(valid);assert_eq(reason,"unloaded");assert_eq(calls,1)
        valid,reason=wzIsValidZombie(ProbeZombie({ProjectALifeOwned=true}),true)
        assert_false(valid);assert_eq(reason,"foreign");assert_eq(calls,1)
        valid,reason=wzIsValidZombie(ProbeZombie({BP_IsVolatile=true}),true)
        assert_false(valid);assert_eq(reason,"special");assert_eq(calls,1)
    end)
    it("uses the actual installed A-Life steering/wake/hold helpers", function()
        local BP=H.reset(false)
        H.loadFile("alife/ProjectALifeNPCs/42.20/media/lua/client/ProjectALife/Combat/ALifeHordeRelations.lua")
        local h=ProjectALife.HordeRelations BP.ZondreBridge.install()
        local sleeper=ProbeZombie({BP_IsVolatile=true,BP_State="sleeping"}) sleeper.parked=true
        sleeper.target={kind="IsoPlayer"}
        assert_false(h.steersHere(sleeper))
        h.wake(sleeper) h.applyHold(sleeper,100000)
        assert_true(sleeper.parked) assert_true(sleeper.target~=nil) assert_eq(sleeper.touchCount,0)
        local hunter=ProbeZombie({BP_IsVolatile=true,BP_State="night"})
        assert_true(h.steersHere(hunter))
        h.applyHold(hunter,100000) assert_true(hunter.aggroCleared)
    end)
end)
