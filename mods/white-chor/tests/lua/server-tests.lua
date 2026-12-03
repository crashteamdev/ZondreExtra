local C,S,T=GloomBoxWhiteChor,GloomBoxWhiteChor.server,TEST
local f,profiles=S.makeProfiles()
assert(f.id==C.faction and f.spawn.natural==false and f.spawn.enabled==false)
assert(#profiles==6)
for _,p in ipairs(profiles) do
    local guard=p.general.role=='guard'
    assert(p.clothing.Top==(guard and 'Base.Shirt_Workman' or 'Base.Shirt_FormalWhite') and p.clothing.Pants=="Base.Trousers_WhiteTINT")
    assert(p.outfitTints.A.Shoes=="1,1,1" and p.weapons.melee==(guard and 'Base.Nightstick' or 'none'))
    if guard then assert(p.general.damageOutput==100 and p.general.ammoMode=='rounds') end
    assert(ProjectALife.CustomProfiles.validate(ProjectALife.CustomProfiles.serializeProfile(p),p.id))
    assert(p.general.damageReduction==0 and p.moduleOverrides.flee=="off")
end
assert(S.initialize() and S.ready)
assert(T.data.GloomBoxWhiteChor_v1.profileVersion==C.version)
local p={x=1000,y=1000,z=0}
assert(S.safe(p,true))
T.inside=true; assert(not S.safe(p,true)); T.inside=false
T.unloaded=true; assert(not S.safe(p,true)); T.unloaded=false
T.floor={hasModData=function() return false end,getSpriteName=function() return 'carpentry_02_56' end}
assert(not S.safe(p,true)); T.floor=nil
assert(T.square:getPlayerBuiltFloor()~=nil and S.safe(p,true)) -- native outdoor semantics
T.floor={hasModData=function() return false end,getSpriteName=function() return 'blends_street_01_0' end}
assert(S.safe(p,true))
T.floor={hasModData=function() return false end,getSpriteName=function() return 'unknown_mod_floor_0' end}
assert(not S.safe(p,true))
T.floor={hasModData=function() return true end,getModData=function() return {pouredFloor='sand'} end,
    getSpriteName=function() return 'blends_natural_01_0' end}
assert(not S.safe(p,true)); T.floor=nil
T.objects={{class="IsoThumpable"}}; assert(not S.safe(p,true)); T.objects={}
T.vehicles={T.body(1005,1000)}; assert(not S.safe(p,true)); T.vehicles={}
T.houses={{getX=function() return 1010 end,getX2=function() return 1020 end,
    getY=function() return 1010 end,getY2=function() return 1020 end}}
assert(not S.safe(p,true)); T.houses={}
local a={uid="cult-1",generation=2,profileId="gloombox_chor_cleanser",factionId=C.faction,lifecycle="active",revision=1}
T.records[a.uid]=a; local shell=T.body(1000,1000)
ProjectALife.Watchdog.bindings[a.uid]={generation=2,shell=shell}
S.directive(a,"gather",p)
assert(C.validDirective(S.directives[a.uid]))
-- Unchanged leases are refreshed every few seconds instead of every tick.
local sent=#T.messages; local first=S.directives[a.uid].sequence
S.directive(a,"gather",p); assert(#T.messages==sent and S.directives[a.uid].sequence==first)
S.directive(a,"hold",p); assert(#T.messages==sent+1)
T.time=T.time+S.settings.directiveRepeatMs; S.directive(a,"hold",p); assert(#T.messages==sent+2)
S.directive(a,"hold",p,T.player); assert(#T.messages==sent+3,'An explicit recipient always receives the lease')
assert(not S.clientsReady({T.player}))
S.onCommand(C.module,"spawn",T.player,{protocol=1}); assert(not S.clientsReady({T.player}))
S.onCommand(C.module,"hello",T.player,{protocol=1}); assert(S.clientsReady({T.player}))
-- Regular hellos refresh readiness; only a new or returning client gets the full lease set again.
local before=#T.messages; T.time=T.time+10000
S.onCommand(C.module,"hello",T.player,{protocol=1}); assert(#T.messages==before and S.clientsReady({T.player}))
T.time=T.time+S.settings.helloResendMs+1
S.onCommand(C.module,"hello",T.player,{protocol=1}); assert(#T.messages==before+1)
local scene={id="test",uids={a.uid},members={},phase="gather",at=T.time,created=T.time,
    route={p,p,p},step=2}
S.scene=scene
for i=1,5 do T.zombies[i]=T.body(1000+i,1000) end
S.sceneTick(); assert(scene.members[a.uid].fuse==T.time+6000); assert(not T.blasts)
T.time=T.time+5999; S.sceneTick(); assert(not T.blasts)
T.time=T.time+1; S.sceneTick(); assert(T.blasts==1 and T.killed==a.uid)
assert(T.weapon.FireRange==0 and T.weapon.FireStartingChance==0 and T.weapon.ExplosionRange==4)
S.sceneTick(); assert(T.blasts==1) -- fuse cannot fire twice
S.finish("test_complete")
-- A newly unsafe area cancels an armed rite; it never explodes in a base.
scene={id="protected",uids={a.uid},members={[a.uid]={fuse=T.time-1}},phase="gather",at=T.time,
    created=T.time,route={p,p},step=2}; S.scene=scene
T.floor={hasModData=function() return false end,getSpriteName=function() return 'carpentry_02_56' end}
S.sceneTick(); assert(S.scene==nil and T.blasts==1); T.floor=nil
-- A downed/dead/unbound cleanser is not detonated after death.
ProjectALife.Watchdog.bindings[a.uid]=nil; S.scene=scene; S.sceneTick(); assert(T.blasts==1 and S.scene==nil)
-- No clients, no scene; an unrecognised command cannot launch events.
assert(S.begin({})==false)
-- Actual spawn requests cycle through three scenes and always include all roles.
local listener,cast
ProjectALife.DebugService.spawnEncounter=function(_,args)
    cast=args.profileIds; assert(args.playerKeepOut==30 and args.atomicGroup)
    return true
end
ProjectALife.DebugService.watchGroup=function(_,fn) listener=fn; return true end
T.data.GloomBoxWhiteChor_v1.sequence=0
T.nativeChoosePlace=S.choosePlace
S.choosePlace=function() return T.player,{p,p,p} end
S.hello.tester=T.time
assert(S.begin({T.player}) and S.scene.variant=="procession" and #cast==6)
assert(cast[1]=="gloombox_chor_preacher" and cast[4]=="gloombox_chor_cleanser")
S.finish("cancel_before_spawn")
local previous=#T.retired
listener({ok=true,actorUids={"late-cult"}})
assert(#T.retired==previous+1 and T.retired[#T.retired]=="late-cult")
assert(S.begin({T.player}) and S.scene.variant=="vigil" and #cast==4)
listener({ok=false,actorUids={a.uid}}); assert(S.scene==nil)
assert(S.begin({T.player}) and S.scene.variant=="call")
S.finish("test_done")
T.time=T.time+40001; assert(not S.clientsReady({T.player}))
-- Isolated errors over a long uptime never disable the mod; a burst does.
S.errorTimes={}
S.fail('one'); T.time=T.time+S.settings.errorWindowMs; S.fail('two'); T.time=T.time+S.settings.errorWindowMs; S.fail('three')
assert(S.settings.enabled and #S.errorTimes==1)
S.fail('four'); S.fail('five'); assert(not S.settings.enabled)
S.settings.enabled=true; S.errorTimes={}
-- Short replies stay above the head, long ones go to chat.
local halo; local listener={transmitHaloNote=function(_,text) halo=text end}
local count=#T.messages; S.notify(listener,'Коротко.'); assert(halo=='Коротко.' and #T.messages==count)
S.notify(listener,string.rep('Длинный ответ общины. ',10))
assert(halo=='Белый хор: ответ в чате' and T.messages[#T.messages][3]=='notice' and T.messages[#T.messages][4].protocol==C.protocol)
-- Sandbox options override defaults; disabled purification never arms a fuse.
local gaps={S.settings.minGapHours,S.settings.maxGapHours}
assert(not S.applySandbox())
SandboxVars={GloomBoxWhiteChor={PurificationBlasts=false,SceneGapMinHours=30,SceneGapMaxHours=10}}
assert(S.applySandbox() and not S.settings.blasts and S.settings.minGapHours==10 and S.settings.maxGapHours==30)
ProjectALife.Watchdog.bindings[a.uid]={generation=2,shell=shell}; S.hello.tester=T.time
S.scene={id="no-blast",uids={a.uid},members={},phase="gather",at=T.time,created=T.time,route={p,p,p},step=2}
for i=1,5 do T.zombies[i]=T.body(1000+i,1000) end
S.sceneTick(); assert(S.scene and S.scene.members[a.uid] and not S.scene.members[a.uid].fuse)
S.finish("test_no_blast"); SandboxVars=nil
S.settings.blasts=true; S.settings.minGapHours,S.settings.maxGapHours=gaps[1],gaps[2]
-- A frame shares one zombie snapshot and is always released, even after an error.
assert(S.withFrame(function() return S.liveZombies()==S.liveZombies() end) and S.frame==nil)
assert(not pcall(S.withFrame,function() error('boom') end) and S.frame==nil)
T.client=true -- switch the harness to the real client module in the next file
