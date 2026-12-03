local C,T,A=GloomBoxWhiteChor,TEST,ProjectALife
local R,W,S,E,V,D=C.rhythm,C.world,C.server,C.society,C.caravans,C.defense
assert(R.installed and C.city.supply==V.start)
local begin,step=S.begin,W.step; C.installRhythm(); assert(begin==S.begin and step==W.step)
local world=W.store(); local oldGroups,oldSites=world.groups,E.store().shelters
local oldBases,oldActive=D.active,V.active
local oldCell,oldFactory,oldBag,oldVisible,oldWalkable,oldSafe=getCell,instanceItem,E.bag,C.experience.visible,C.experience.walkable,S.safe
local oldOrder,oldAllowed=C.experience.order,C.experience.allowed
local oldObserver,oldClients,oldScene,oldTime,oldHour=C.observers.begin,S.clientsReady,S.scene,T.time,T.hour
local oldPatrol=C.city.patrol; local oldStock,oldGreetings=R.stock,R.greetings
local g={id='rhythm-community:1',name='Test Choir',x=1000,y=1000,z=0,members={},supplies=300,morale=0.8,
    nextScene=0,visits=0,losses=0,character='watchers',doctrine='purity',nextObservers=0}
for i=1,50 do g.members[i]={id='rhythm-person:'..i,profile=i%12==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
world.groups={g}; E.store().shelters={}; D.active={}; V.active={}; S.scene=nil
local population=W.demography.population(); local sequence=world.memberSequence
-- Stable characters differ in encounter mix, scouting cadence and practical aid.
local other={id='rhythm-character:2',members={}}
local character=R.character(other); local savedCharacter=other.character
assert(R.character(other)==character and other.character==savedCharacter)
other.character='helpers'; assert(R.character(other).observerGap==36)
other.character='watchers'; assert(R.character(other).observerGap==12)
other.character='zealots'; assert(R.character(other).observerGap==24)
world.nextProcession=T.hour+100
g.character='helpers'; assert(R.variant(g)=='call')
g.character='watchers'; assert(R.variant(g)=='vigil')
world.nextProcession=0; assert(R.variant(g)=='procession')
g.supplies=90; assert(not R.ready(g) and R.variant(g)~='procession'); g.supplies=300
g.morale=0.2; assert(not R.ready(g)); g.morale=0.8
-- Actual concurrent supplies/threats postpone rites rather than emptying a base.
local m={source={groupId=g.id},destination={groupId='other'}}
V.active.test=m; assert(not R.ready(g)); V.active={}
local site={id='rhythm-site',groupId=g.id,x=1000,y=1000,z=0,status='open'}
local base={site=site,group=g,bindings={},attackers={test={untilMs=T.time+1000}},ready=true}
D.active[site.id]=base; assert(not R.ready(g)); base.attackers={}
-- Preparation never spawns a procession or creates residents/resources.
C.experience.order=function(players) return players end
C.experience.allowed=function() return true end
S.clientsReady=function() return true end
assert(not S.begin({T.player},g))
local intent=assert(g.processionIntent); local id=intent.id
assert(intent.state=='assembling' and not S.scene and not g.rendered)
assert(#g.members==50 and g.supplies==300 and world.memberSequence==sequence)
assert(not S.begin({T.player},g) and g.processionIntent.id==id)
assert(not S.beginPatrol({T.player},g),'Reserved gathering cannot be stolen by a routine patrol')
-- A successful scout is a real two-person scene tied to this exact gathering.
local observerCalls=0
C.observers.begin=function(p,group)
    observerCalls=observerCalls+1
    S.scene={id='rhythm-scout',groupId=group.id,variant='observers',uids={},phase='walk'}
    group.rendered={scene=S.scene.id,bindings={},kind='observers'}
    return true
end
R.advance(g,{T.player})
assert(observerCalls==1 and intent.state=='scouting' and S.scene.processionPrelude==id)
-- A physical clue requires a surviving, generation-matched scout that actually watched.
local uid='rhythm-scout-body'; local shell=T.body(1020,1000)
shell.md.ProjectALifeUID=uid; shell.md.ProjectALifeGeneration=1
T.records[uid]={uid=uid,generation=1,lifecycle='active',factionId=C.faction,profileId='gloombox_chor_novice'}
A.Watchdog.bindings[uid]={generation=1,shell=shell}
local placed={}; local q={isOutside=function() return true end,AddWorldInventoryItem=function(_,item) placed[#placed+1]=item; return item end}
getCell=function() return {getGridSquare=function() return q end} end
instanceItem=T.societyItemFactory; C.experience.walkable=function() return true end; S.safe=function() return true end
local scene=S.scene; scene.uids={uid}; scene.observation={reason='complete'}
assert(not R.leaveSign(scene,g) and #placed==0)
scene.observation.watchedAt=T.time
assert(R.leaveSign(scene,g) and #placed==1 and placed[1].md.WhiteChorGathering==id)
assert(not R.leaveSign(scene,g) and #placed==1,'Prelude letter is not duplicated')
W.finish(scene,'observers_complete'); S.scene=nil
assert(intent.state=='ready' and not g.rendered)
assert(#g.members==50 and W.demography.population()==population)
-- Paused/empty world cannot start a prelude or create a clue.
R.nextTick=0; intent.state='assembling'; local calls=observerCalls
R.step({}); assert(observerCalls==calls and #placed==1)
-- Persisted scouting transitions recover to ready without cloning a scene.
intent.state='scouting'; R.recover()
assert(intent.state=='ready' and intent.id==id and not S.scene and not g.rendered)
T.hour=intent.expires; assert(not R.intent(g) and not g.processionIntent)
-- No phantom settlement/plan survives a moved community.
T.hour=oldHour; R.prepare(g,T.player); g.x=1200; R.advance(g,{T.player}); assert(not g.processionIntent); g.x=1000
-- Partial stock losses tighten existing posts without inventing a thief.
local bag=instanceItem('Base.Bag_DuffelBag'); local stock=bag:getInventory()
local food1=instanceItem('Base.TinnedBeans'); local food2=instanceItem('Base.CannedCorn')
stock:AddItem(food1); stock:AddItem(food2); E.bag=function() return bag end
R.stock={}; R.inspectStock(base); stock:Remove(food1); R.inspectStock(base)
assert(g.stockAlertUntil==T.hour+24 and not g.knowledge,'Missing stock is not a player accusation')
assert(C.city.patrol(base,{uid='test'},shell)==site)
assert(not R.ready(g)); g.stockAlertUntil=0
-- Legal withdrawal snapshots prevent the following scan from being mistaken for theft.
stock:Remove(food2); R.snapshot(site); R.inspectStock(base); assert(g.stockAlertUntil==0)
-- Local recognition requires an actual witness and known reputation, never proximity alone.
base.bindings[uid]='rhythm-person:1'
g.knowledge={tester={score=3}}
assert(not R.fears(g,T.player))
g.knowledge.tester.serious=true; assert(R.fears(g,T.player)); g.knowledge.tester.serious=nil
C.experience.visible=function() return nil end
assert(not R.witness(base,T.player))
local oldShellX=shell.getX; shell.getX=function() return 1005 end
C.experience.visible=function() return true end
assert(R.witness(base,T.player)==shell)
T.line=nil; R.greet(base,T.player); assert(T.line and T.line:find('помощь'))
local line=T.line; R.greet(base,T.player); assert(T.line==line)
-- Helpful communities change the cooldown, not the amount of finite food.
g.character='helpers'; local person=C.recruitment.person(T.player)
local oldAid=person.nextAid; person.nextAid=0
stock:AddItem(food1); assert(E.aid(site,bag,g,T.player,false))
assert(stock:getItems():size()==0 and person.nextAid==T.hour+12)
R.inspectStock(base); assert(g.stockAlertUntil==0,'Authorized aid is not a shortage alarm')
person.nextAid=oldAid; g.character='watchers'
-- Native verified guard attacks update local knowledge once per damage burst.
shell.md.ProjectALifeGeneration=2
local score=g.knowledge.tester.score
D.attack(shell,T.player); assert(g.knowledge.tester.score==score)
shell.md.ProjectALifeGeneration=1
D.attack(shell,T.player); assert(g.knowledge.tester.score<score)
score=g.knowledge.tester.score; D.attack(shell,T.player); assert(g.knowledge.tester.score==score)
-- Kill attribution must refer to this binding, this generation and a real death.
local before=g.knowledge.tester.score
A.KillAttribution.resolve(shell); assert(g.knowledge.tester.score==before)
T.records[uid].lifecycle='dead'
A.KillAttribution.resolve(shell); assert(g.knowledge.tester.serious and g.knowledge.tester.score<before)
before=g.knowledge.tester.score; A.KillAttribution.resolve(shell); assert(g.knowledge.tester.score==before)
-- Different delivery contexts use actual recipient supplies/food, not a lottery.
assert(R.caravanContext({members=g.members,supplies=300},0)=='emergency')
assert(R.caravanContext({members=g.members,supplies=20},8)=='emergency')
assert(R.caravanContext({members=g.members,supplies=300},8)=='routine')
local blocked={phase='outbound',index=1,log={}}
assert(R.waitBlocked(blocked) and blocked.log.circumstance=='waiting_for_passage')
T.time=T.time+15000; assert(not R.waitBlocked(blocked),'A blocked route cannot wait indefinitely')
blocked.phase='returning'; blocked.index=2; assert(not R.waitBlocked(blocked))
assert(W.presenceSettings.processionMin==24 and W.presenceSettings.processionMax==36)
assert(S.settings.minGapHours==8 and S.settings.maxGapHours==16)
assert(world.memberSequence==sequence and #g.members==50)
local oldRhythmVersion=world.rhythmVersion
world.rhythmVersion=nil; world.nextProcession=T.hour+72; S.store().nextHour=T.hour+36; g.nextScene=T.hour+80
R.migrate()
assert(world.nextProcession==T.hour+36 and S.store().nextHour==T.hour+16 and g.nextScene==T.hour+16)
world.rhythmVersion=oldRhythmVersion
-- Complete planner-to-spawn integration: an explicit procession reaches the
-- original Presence wrapper unchanged and materializes all fifty identities.
g.knowledge=nil; g.stockAlertUntil=0; g.nextScene=0; g.nextObservers=T.hour+100
D.active={}; assert(R.ready(g))
g.nextEnvoy=T.hour+100; g.pendingSplit=nil; g.visits=0
g.processionIntent=nil; local gathering=R.prepare(g,T.player); gathering.state='ready'; gathering.notBefore=T.hour
world.nextProcession=0
local oldSearch,oldPositions,oldSpawn,oldWatch=S.placeSearch,S.spawnPositions,A.DebugService.spawnEncounter,A.DebugService.watchGroup
local oldPrepare=C.stories.prepare
local oldPlannerEnabled=C.planner.settings.enabled; C.planner.settings.enabled=true
S.placeSearch=function()
    return true,T.player,{{x=1040,y=1000,z=0},{x=1046,y=1000,z=0},{x=1052,y=1000,z=0}},{score=10}
end
S.spawnPositions=function(_,count)
    assert(count==50)
    local points={}; for i=1,7 do points[i]={x=1040+i,y=1000,z=0} end
    return points
end
C.stories.prepare=function() return {envoy=true,reunion={id='not-a-community-member',profile='gloombox_chor_preacher'}} end
local cast,nextUids={},{}
A.DebugService.spawnEncounter=function(_,args)
    nextUids={}
    for _,profile in ipairs(args.profileIds) do
        cast[#cast+1]=profile
        local id='rhythm-large:'..#cast; nextUids[#nextUids+1]=id
        T.records[id]={uid=id,generation=1,lifecycle='active',profileId=profile,factionId=C.faction}
        A.Watchdog.bindings[id]={generation=1,shell=T.body(1040,1000)}
    end
    return true
end
A.DebugService.watchGroup=function(_,callback) callback({ok=true,actorUids=nextUids}); return true end
assert(S.begin({T.player},g) and C.planner.job)
assert(S.scene.phase=='planning' and C.planner.job.options.variant=='procession')
C.planner.step()
assert(S.scene and S.scene.phase=='walk' and S.scene.variant=='procession' and #S.scene.uids==50 and #cast==50)
assert(S.scene.story and not S.scene.story.envoy and not S.scene.story.reunion)
local bound={}; for _,memberId in pairs(g.rendered.bindings) do assert(not bound[memberId]); bound[memberId]=true end
assert(world.nextProcession>=T.hour+24 and world.nextProcession<=T.hour+36)
S.finish('test_complete')
assert(not S.scene and not g.rendered and not g.processionIntent and #g.members==50 and g.nextScene<=T.hour+8)
-- Fresh supply/threat revalidation cancels a pending asynchronous mass spawn.
world.nextProcession=0; gathering=R.prepare(g,T.player); gathering.state='ready'; gathering.notBefore=T.hour
assert(S.begin({T.player},g) and C.planner.job); g.supplies=0
C.planner.step(); assert(not C.planner.job and not S.scene and not g.rendered and #cast==50)
g.supplies=300; g.processionIntent=nil
S.placeSearch=oldSearch; S.spawnPositions=oldPositions; A.DebugService.spawnEncounter=oldSpawn; A.DebugService.watchGroup=oldWatch
C.stories.prepare=oldPrepare
C.planner.settings.enabled=oldPlannerEnabled
world.groups=oldGroups; E.store().shelters=oldSites; D.active=oldBases; V.active=oldActive
getCell=oldCell; instanceItem=oldFactory; E.bag=oldBag; C.experience.visible=oldVisible; C.experience.walkable=oldWalkable; S.safe=oldSafe
C.experience.order=oldOrder; C.experience.allowed=oldAllowed; C.observers.begin=oldObserver; S.clientsReady=oldClients
S.scene=oldScene; T.time=oldTime; T.hour=oldHour; R.stock=oldStock; R.greetings=oldGreetings; shell.getX=oldShellX
