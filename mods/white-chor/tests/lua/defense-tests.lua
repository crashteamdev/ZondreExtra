local C,T,A=GloomBoxWhiteChor,TEST,ProjectALife
local D,S,W,K=C.defense,C.server,C.world,C.client
assert(D.installed)
local accessible,public,bag,path,visible=C.society.accessible,C.society.publicSquare,C.society.bag,C.experience.pathClear,C.experience.visible
local spawn,watch,policy=A.DebugService.spawnEncounter,A.DebugService.watchGroup,A.SpawnPolicy
local online=getOnlinePlayers
C.society.accessible=function() return true end; C.society.bag=function() return {} end
C.society.publicSquare=function() return true end
C.experience.pathClear=function() return true end; C.experience.visible=function() return true end
A.SpawnPolicy={check=function() return true end}
getOnlinePlayers=function() return T.list({T.player}) end
S.hello[T.player:getUsername()]=T.time
local site={id='defense-test',groupId='defense-community',x=1000,y=1000,z=0,status='open'}
local g={id='defense-community',x=1000,y=1000,z=0,members={},supplies=50}
for i=1,6 do g.members[i]={id='base-person-'..i,profile=i==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
local request,callback
A.DebugService.spawnEncounter=function(_,args) request=args; return true end
A.DebugService.watchGroup=function(_,fn) callback=fn; return true end
assert(D.spawn(site,g,{T.player}) and g.rendered.kind=='garrison')
assert(not D.spawn(site,g,{T.player}),'No duplicate physical community')
assert(#request.profileIds==6 and request.profileIds[5]=='gloombox_chor_guard_shotgun' and request.profileIds[6]=='gloombox_chor_guard_rifle')
local uids={}
for i,profile in ipairs(request.profileIds) do
    local uid='base-body-'..i; uids[i]=uid
    T.records[uid]={uid=uid,generation=1,lifecycle='active',factionId=C.faction,profileId=profile,revision=1}
    local shell=T.body(1000,1000); shell.md.ProjectALifeUID=uid; shell.md.ProjectALifeGeneration=1
    A.Watchdog.bindings[uid]={generation=1,shell=shell}
end
local reversed={}; for i=#uids,1,-1 do reversed[#reversed+1]=uids[i] end
callback({ok=true,actorUids=reversed})
local base=D.active[site.id]; assert(base.ready and g.supplies==44 and #g.members==6)
assert(base.bindings[uids[1]]==g.members[1].id,'Callback order cannot swap the preacher identity')
-- Finishing an unrelated rite cannot retire residents from a different scene.
local priorRetired=#T.retired
S.scene={id='unrelated-rite',uids={},variant='call',phase='walk',created=T.time,route={{x=1100,y=1000,z=0}}}
S.finish('defense_coexistence')
for i=priorRetired+1,#T.retired do for _,uid in ipairs(uids) do assert(T.retired[i]~=uid) end end
assert(D.active[site.id]==base and g.rendered)
local shelters=C.society.store().shelters
C.society.store().shelters={site}
assert(g.homeSite==site.id and g.state=='rest')
assert(W.plan(g,{}) and g.homeSite==site.id and not g.route,'Established community stays at its refuge')
D.nextTick=0; D.step()
assert(S.directives[uids[3]].phase=='guard' and C.validDirective(S.directives[uids[3]]))
assert(S.directives[uids[1]].phase=='hold','Civilian does not acquire combat AI')
assert(D.protected(site) and not D.protected({x=1100,y=1000,z=0}))
assert(not S.detonate(T.records[uids[3]],A.Watchdog.bindings[uids[3]].shell),'Guard never explodes')
C.society.store().shelters=shelters
local guard=A.Watchdog.bindings[uids[3]].shell
T.zombies={}; local target,stamp=D.threat(base,guard); assert(not target,'Peaceful visitors are not targets')
local victim=A.Watchdog.bindings[uids[2]].shell
local relations=A.Relations; local provoked=0
A.Relations={provoke=function(keeper,enemy) assert(C.role(keeper)=='guard' and enemy.uid=='base-enemy'); provoked=provoked+1 end}
local enemy=T.body(1002,1000); enemy.md.ProjectALifeUID='base-enemy'; enemy.md.ProjectALifeGeneration=3
T.records['base-enemy']={uid='base-enemy',generation=3,profileId='outsider',factionId='outsiders',lifecycle='active'}
A.Watchdog.bindings['base-enemy']={generation=3,shell=enemy}
A.Health.onDamage(enemy,victim,'Body',20,40,T.time,false)
target,stamp=D.threat(base,guard); assert(target==enemy and stamp.kind=='actor' and stamp.generation==3 and provoked==4)
base.attackers={}; A.Relations=relations
A.Health.onDamage(guard,victim,'Body',20,40,T.time,false)
for _ in pairs(base.attackers) do assert(false,'Friendly cult members never become retaliation targets') end
assert(A.Health.onDamage(T.player,victim,'Body',30,40,T.time,true)=='hit-result')
for _ in pairs(base.attackers) do assert(false,'Forgiven hit never accuses a visitor') end
A.Health.onDamage(T.player,victim,'Body',25,40,T.time,false)
target,stamp=D.threat(base,guard); assert(target==T.player and stamp.kind=='player')
local savedTime=T.time; T.time=T.time+D.settings.alertMs+1
assert(not D.threat(base,guard)); T.time=savedTime
local z=T.body(1003,1000); z.getOnlineID=function() return 777 end
T.zombies={z}; target,stamp=D.threat(base,guard); assert(target==z and stamp.kind=='zombie')
assert(C.server.withFrame(function() return D.threat(base,guard) end)==z,'Framed snapshot matches a fresh scan')
C.experience.visible=function() return false end; assert(not D.threat(base,guard))
C.experience.visible=function() return true end
z.md.ProjectALifeOwned=true; assert(not D.threat(base,guard)); z.md.ProjectALifeOwned=nil
z.getX=function() return 1100 end; assert(not D.threat(base,guard)); z.getX=function() return 1003 end
-- Client native combat is allowed only by a fresh, scoped server directive.
local combat,targetPolicy=A.Combat,A.TargetPolicy
local fought=0
A.TargetPolicy={canAttack=function() return true end}
A.Combat={begin=function(actor,shell,enemy,options)
    fought=fought+1; assert(enemy==z and actor.memory.stance=='defend' and actor.memory.admin.leash.radius==14)
    return {status='running'}
end}
local actor=T.records[uids[3]]
local d={protocol=C.protocol,uid=actor.uid,generation=1,phase='guard',target=site,sequence=1000,leaseMs=15000,
    defense={kind='zombie',onlineId=777,anchor=site}}
assert(C.validDirective(d)); K.receive(C.module,'directive',d); K.control(actor,guard,T.time)
assert(fought==1 and K.fights[actor.uid])
z.getX=function() return 1100 end; K.control(actor,guard,T.time)
assert(fought==1 and not K.fights[actor.uid],'Never pursue beyond the base perimeter')
z.getX=function() return 1003 end; A.TargetPolicy.canAttack=function() return false end
K.control(actor,guard,T.time); assert(fought==1,'Native protected targets remain protected')
A.TargetPolicy.canAttack=function() return true end
T.owns=false; K.control(actor,guard,T.time); assert(fought==1); T.owns=true
T.time=T.time+16000; K.control(actor,guard,T.time); assert(fought==1,'Expired grant cannot attack'); T.time=savedTime
d.defense={kind='actor',uid='someone',generation=0/0,anchor=site}; assert(not C.validDirective(d))
A.Combat,A.TargetPolicy=combat,targetPolicy
-- Only actual death counts as a loss; unloaded actors do not disappear from population.
A.Watchdog.bindings[uids[3]]=nil; W.capture(g); assert(#g.members==6)
T.records[uids[4]].lifecycle='dead'; W.capture(g); assert(#g.members==5)
D.release(base,'test_complete'); assert(not g.rendered and not D.active[site.id] and #g.members==5)
-- Spawn timeout/partial callback cleanup and late success cannot orphan NPCs.
site.nextGuard=0; g.members[#g.members+1]={id='replacement-arrival',profile='gloombox_chor_novice'}
assert(D.spawn(site,g,{T.player})); local pending=D.active[site.id]; D.release(pending,'test_timeout')
local retired=#T.retired; callback({ok=true,actorUids={'late-base-actor'}})
assert(#T.retired==retired+1 and not g.rendered)
C.society.accessible,C.society.publicSquare,C.society.bag,C.experience.pathClear,C.experience.visible=accessible,public,bag,path,visible
A.DebugService.spawnEncounter,A.DebugService.watchGroup,A.SpawnPolicy=spawn,watch,policy
getOnlinePlayers=online; T.zombies={}
