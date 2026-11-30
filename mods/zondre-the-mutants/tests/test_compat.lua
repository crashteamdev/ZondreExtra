-- Same integration regressions in stock Lua and unmodified game Kahlua.
local H
if loadTestFile then H=loadTestFile('mods/zondre-blackout-predators/tests/harness.lua','')
else H=dofile('mods/zondre-blackout-predators/tests/harness.lua') end
local function isolated(fn)
    local saved={}
    for k,v in pairs(_G) do saved[k]=v end
    next=nil
    local ok,err=pcall(fn)
    local introduced={}
    for k in pairs(_G) do if saved[k]==nil then introduced[#introduced+1]=k end end
    for _,k in ipairs(introduced) do _G[k]=nil end
    for k,v in pairs(saved) do _G[k]=v end
    if not ok then error(err) end
end
local function boot(branch)
    H.reset(true)
    PZTheMutants=nil
    local base='mods/zondre-the-mutants/Contents/mods/ZondreTheMutants/'..branch..'/media/lua/'
    local function load(path,exports) return H.loadFile(base..path..'.lua',exports) end
    load('shared/PZTheMutants/PZM_Core')
    load('shared/PZTheMutants/PZM_Definitions')
    load('shared/PZTheMutants/ZTM_ForeignActors')
    load('shared/PZTheMutants/PZM_Identity')
    load('shared/PZTheMutants/PZM_PublicAPI')
    load('shared/PZTheMutants/PZM_Logger')
    load('server/PZTheMutants/PZM_OutfitPriority')
    load('server/PZTheMutants/PZM_ForeignOwnership')
    load('server/PZTheMutants/PZM_Registry')
    load('shared/PZTheMutants/PZM_NetworkProtocol')
    load('client/PZTheMutants/PZM_ClientNetwork')
    ProbeWorld.modOrder={'ZondreTheMutants','blackoutpredators'}
    PZTheMutants.OutfitPriority.start()
    load('client/PZTheMutants/ZTM_ALifeBridge')
    return PZTheMutants,load
end
local function mutant(m,kind)
    local z=ProbeZombie({},m.Identity.getOutfitIndexForMutantType(kind or 'Puker')*65536+1)
    z.isSitAgainstWall=function(self) return self.sitting==true end
    return z
end
for _,b in ipairs({'42.20','42.21'}) do
    local branch=b
    describe('The Mutants '..branch,function()
        it('uses the fork Mod ID for the outfit source order',function() isolated(function()
            local m=boot(branch)
            assert_true(m.OutfitPriority.isReady())
            assert_false(m.Identity.isOutfitIndexLookupReady())
            m.ZondreForeign.isClaimed(ProbeZombie({},65537))
            assert_false(m.Identity.isOutfitIndexLookupReady())
            assert_false(m.OutfitPriority.shouldAllowClassification('BP_Volatile',false))
        end) end)
        it('preserves all six persistent mutant identities',function() isolated(function()
            local m=boot(branch)
            for _,kind in pairs(m.MutantTypes) do
                local z=mutant(m,kind)
                assert_eq(m.API.getMutantType(z),kind)
                assert_true(m.Identity.matchesMutantType(z,kind))
                assert_true(m.Registry.isWorldValid(z))
            end
        end) end)
        it('recognises every A-Life stamp before stale mutant identity',function() isolated(function()
            local m=boot(branch)
            for _,key in ipairs({'ProjectALifeOwned','ProjectALifeActor','ProjectALifeUID'}) do
                local z=mutant(m);z.data[key]=key=='ProjectALifeUID' and 'npc-1' or true
                assert_true(m.ZondreForeign.isClaimed(z));assert_false(m.API.isMutant(z))
                assert_false(m.Registry.isWorldValid(z));assert_false(m.Identity.matchesMutantType(z,'Puker'))
            end
        end) end)
        it('uses native ownership even if ModData is unavailable',function() isolated(function()
            local m=boot(branch);local z=mutant(m)
            z.vars.ALifeUID='npc-native';z.getModData=function() error('not ready') end
            z.GetVariable=function() error('no uppercase accessor') end
            assert_true(m.ZondreForeign.isClaimed(z));assert_false(m.API.isMutant(z))
        end) end)
        it('does not recurse between Blackout and Mutants public APIs',function() isolated(function()
            local m=boot(branch);local z=mutant(m)
            assert_true(BlackoutPredators.IsForeignActor(z))
            local bp=ProbeZombie({BP_IsVolatile=true},1)
            assert_true(m.ZondreForeign.isClaimed(bp));assert_false(m.API.isMutant(bp))
            assert_true(BlackoutPredators.IsVolatile(bp))
            -- BP outfit can arrive before its marker on a joining client.
            local pendingBP=ProbeZombie({},1)
            assert_true(m.ZondreForeign.isClaimed(pendingBP))
            assert_false(m.API.isMutant(pendingBP))
            local npc=mutant(m);npc.data.ProjectALifeActor=true;npc.data.BP_IsVolatile=true
            assert_false(m.API.isMutant(npc));assert_false(BlackoutPredators.IsVolatile(npc))
        end) end)
        it('blocks client assignment before dressing an NPC or a Volatile',function() isolated(function()
            local m=boot(branch)
            for _,data in ipairs({{ProjectALifeOwned=true},{BP_IsVolatile=true}}) do
                local z=ProbeZombie(data,65536+1)
                z.dressInPersistentOutfitID=function() error('must not dress foreign actor') end
                assert_false(m.ClientNetwork.applyAssignment(z,{onlineId=42,persistentOutfitID=131073,mutantType='Husk'}))
                assert_eq(z.touchCount,0)
            end
        end) end)
        it('discards a late-owned runtime without changing the NPC',function() isolated(function()
            local m=boot(branch);local z=mutant(m)
            assert_true(m.Registry.register(z,'Puker')~=nil)
            local reason
            m.Registry.addUnregisterListener('probe',function(_,why) reason=why end)
            z.data.ProjectALifeOwned=true
            assert_nil(m.Registry.get(z)) -- no packet-handler access before update.
            assert_eq(m.Registry.update(),1);assert_eq(reason,'foreign-owner')
            assert_nil(m.Registry.get(z));assert_eq(z.touchCount,0)
        end) end)
        it('never runs a stale controller on a newly owned NPC',function() isolated(function()
            local m,load=boot(branch)
            m.Targeting={};m.ActionStateAdapter={};m.AnimationStatePolicy={}
            load('server/PZTheMutants/PZM_MutantAction','ZTMUpdate=PZM_updateRuntimeUnsafe')
            local z=mutant(m);local runtime=m.Registry.register(z,'Puker')
            z.data.ProjectALifeOwned=true
            ZTMUpdate(runtime,1,{updateIdle=function() error('must not run foreign controller') end})
            assert_false(m.MutantAction.updateRuntime(runtime,1))
            assert_false(m.MutantAction.startAction(runtime,'puke'))
            assert_eq(z.touchCount,0)
        end) end)
        it('rejects hit-claim runtime lookup immediately after an NPC stamp',function() isolated(function()
            local m,load=boot(branch);m.Targeting={}
            load('server/PZTheMutants/PZM_HitClaims','ZTMFind=PZM_findRuntime')
            local z=mutant(m);local runtime=m.Registry.register(z,'Puker')
            assert_eq(ZTMFind({runtimeId=runtime.runtimeId,onlineId=42}),runtime)
            z.data.ProjectALifeOwned=true
            assert_nil(ZTMFind({runtimeId=runtime.runtimeId,onlineId=42}))
        end) end)
        it('never begins classification for an NPC with a nonzero outfit',function() isolated(function()
            local m,load=boot(branch)
            m.Network={};m.Classification={};m.MutantProperties={};m.MutantVisuals={}
            load('server/PZTheMutants/PZM_Lifecycle','ZTMInit=PZM_initializeZombie')
            local z=ProbeZombie({ProjectALifeOwned=true},65536+2)
            load('shared/PZTheMutants/PZM_MutantVisuals')
            assert_false(m.MutantVisuals.clearVanillaBodyVisuals(z))
            ZTMInit(z);assert_eq(z.dressCalls,0);assert_eq(z.touchCount,0)
            z.pid=131073 -- stale existing-mutant restoration is also fenced.
            ZTMInit(z);assert_eq(z.dressCalls,0)
        end) end)
        it('blocks delayed presentation callbacks after an NPC stamp',function() isolated(function()
            local m,load=boot(branch)
            load('client/PZTheMutants/PZM_ActionPresentation','ZTMReady=PZM_getPresentationReadiness;ZTMCall=PZM_callController')
            local z=mutant(m);z.data.ProjectALifeOwned=true
            assert_false(ZTMReady(z,{onlineId=42}))
            assert_true(ZTMCall({zombie=z,controller={onStop=function() error('must not mutate NPC') end}},'onStop'))
        end) end)
        it('protects sleep and special actions from real A-Life helpers',function() isolated(function()
            local m=boot(branch)
            H.loadFile('alife/ProjectALifeNPCs/42.20/media/lua/client/ProjectALife/Combat/ALifeHordeRelations.lua')
            local h=ProjectALife.HordeRelations;m.ZondreBridge.install()
            for _,mode in ipairs({'dormant','action','remote'}) do
                local z=mutant(m,'Weeper');z.target={kind='IsoPlayer'}
                z.sitting=mode=='dormant'
                if mode=='action' then m.ClientActionStates[42]={actionId='weep'} end
                if mode=='remote' then z.isRemoteZombie=function() return true end end
                assert_false(h.steersHere(z));h.wake(z);h.applyHold(z,100000)
                assert_eq(z.touchCount,0);assert_true(z.target~=nil)
                m.ClientActionStates[42]=nil
            end
        end) end)
        it('lets awake mutants hunt NPCs through real A-Life helpers',function() isolated(function()
            local m=boot(branch)
            H.loadFile('alife/ProjectALifeNPCs/42.20/media/lua/client/ProjectALife/Combat/ALifeHordeRelations.lua')
            local h=ProjectALife.HordeRelations;m.ZondreBridge.install()
            local z=mutant(m,'Husk')
            assert_true(h.steersHere(z));h.applyHold(z,100000)
            assert_true(z.aggroCleared)
            local wrapped=h.wake;m.ZondreBridge.install();assert_eq(h.wake,wrapped)
        end) end)
        it('removes A-Life bite bookkeeping when a special action takes over',function() isolated(function()
            local m=boot(branch);local h=H.horde();m.ZondreBridge.install()
            local z=mutant(m);z.data.ALifeHold={};h.bites[z]={};h.biteCount=1
            h.sprinting[z]=true;h.sprintCount=1;h.playerClaims[z]={}
            m.ClientActionStates[42]={actionId='puke'}
            assert_false(h.landBite(z));assert_nil(h.bites[z]);assert_eq(h.biteCount,0)
            assert_nil(h.sprinting[z]);assert_eq(h.sprintCount,0);assert_nil(z.data.ALifeHold)
            assert_eq(h.calls.landBite,nil)
        end) end)
        it('excludes mutants from Wandering even without Blackout bridge',function() isolated(function()
            local m=boot(branch);BlackoutPredators=nil;ZWZForeign=nil
            H.loadFile('mods/zondre-wandering-zombies/Contents/mods/ZondreWanderingZombies/42/media/lua/shared/ZWZ_ForeignActors.lua')
            local z=ProbeZombie({},65536+1)
            assert_false(wzIsForeignActor(z))
            z.pid=m.Identity.getOutfitIndexForMutantType('Skitter')*65536+1
            assert_true(wzIsForeignActor(z))
            z.data.ProjectALifeActor=true;assert_true(wzIsForeignActor(z))
        end) end)
        for _,order in ipairs({'blackout-first','mutants-first'}) do
            local loadOrder=order
            it('keeps combined adapters bounded for '..loadOrder,function() isolated(function()
                local m=boot(branch);local BP=BlackoutPredators
                local keys={'steersHere','think','wake','applyHold','yieldToPlayer',
                    'pursueStep','startBite','landBite','clearChase','settleStep','markSprint'}
                local calls={bp=0,mutant=0,native=0}
                BP.IsVolatile=function() calls.bp=calls.bp+1;return false end
                m.API.isMutant=function() calls.mutant=calls.mutant+1;return false end
                local function fresh()
                    local h={}
                    for _,key in ipairs(keys) do
                        h[key]=function(z,a,b)
                            calls.native=calls.native+1
                            return a,b,nil,'native'
                        end
                    end
                    return h
                end
                local function install()
                    if loadOrder=='blackout-first' then BP.ZondreBridge.install();m.ZondreBridge.install()
                    else m.ZondreBridge.install();BP.ZondreBridge.install() end
                end
                local function verify(h)
                    calls.bp,calls.mutant,calls.native=0,0,0
                    for _,key in ipairs(keys) do
                        local a,b,c,d=h[key]({},'arg',17)
                        assert_eq(a,'arg');assert_eq(b,17);assert_nil(c);assert_eq(d,'native')
                    end
                    assert_eq(calls.bp,#keys);assert_eq(calls.mutant,#keys);assert_eq(calls.native,#keys)
                end
                local h=fresh();ProjectALife={HordeRelations=h};install()
                local originals={};for _,key in ipairs(keys) do originals[key]=h[key] end
                for i=1,1000 do install() end
                for _,key in ipairs(keys) do assert_eq(h[key],originals[key]) end
                verify(h)
                -- Native/A-Life replacement must be wrapped once, not ignored.
                h.think=fresh().think;install();originals.think=h.think
                for i=1,1000 do install() end
                assert_eq(h.think,originals.think);verify(h)
                -- A newly created A-Life table has its own cleanup context.
                h=fresh();ProjectALife.HordeRelations=h;install()
                local before=h.think
                for i=1,1000 do install() end
                assert_eq(h.think,before);verify(h)
            end) end)
        end
        it('keeps external wrappers intact without repeated adapter growth',function() isolated(function()
            local m=boot(branch);local BP=BlackoutPredators;local h=H.horde()
            m.ZondreBridge.install()
            local original=h.think;local externalCalls=0
            h.think=function(z,...)
                externalCalls=externalCalls+1;return original(z,...)
            end
            BP.ZondreBridge.install();m.ZondreBridge.install()
            local wrapped=h.think
            for i=1,1000 do BP.ZondreBridge.install();m.ZondreBridge.install() end
            assert_eq(h.think,wrapped)
            assert_true(h.think(ProbeZombie({},65536+1)))
            assert_eq(externalCalls,1);assert_eq(h.calls.think,1)
        end) end)
    end)
end
