local C,T,A=GloomBoxWhiteChor,TEST,ProjectALife
local B,W,U,E,V,S=C.background,C.world,C.city,C.society,C.caravans,C.server
local strategicEnabled=C.cityBackground.settings.enabled
C.cityBackground.settings.enabled=false -- covers intent-only planning independently
assert(B.installed and U.supply==V.start)
local step=W.step; C.installBackground(); assert(step==W.step)
local world=W.store(); local oldBg,oldCity,oldGroups,oldShelters=world.background,world.city,world.groups,E.store().shelters
local cell,ready,factory,accessible,bag,random,route,update,public=getCell,S.clientsReady,instanceItem,E.accessible,E.bag,ZombRand,U.route,A.ActorRegistry.update,E.publicSquare
local function group(id,x,count,supplies)
    local g={id=id,name=id,x=x,y=1000,z=0,members={},supplies=supplies,morale=0.8,doctrine='purity'}
    for i=1,count do g.members[i]={id=id..':person:'..i,profile=i%12==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
    return g
end
local root={id='bg-root',groupId='bg-parent',x=1400,y=1000,z=0,status='open',city=true,cityState='unknown',settled=true}
local destination={id='bg-child',groupId='bg-child-community',x=1580,y=1000,z=0,status='open',city=true,cityState='unknown',settled=true}
local parent=group(root.groupId,1400,40,200); parent.homeSite=root.id
local child=group(destination.groupId,1580,10,20); child.homeSite=destination.id
local mobile=group('bg-mobile',1000,10,60)
world.groups={parent,child,mobile}; E.store().shelters={root,destination}
local link={from=root.id,to=destination.id,path={{x=1400,y=1000,z=0},{x=1580,y=1000,z=0}},untilHour=T.hour+12,nextSupply=0}
world.city={root=root.id,center=root,nodes={root.id,destination.id},links={link},nextGrowth=0}
world.background=nil; B.nextTick=0
local gameHour=T.hour; local population=W.demography.population(); local sequence=world.sequence; local memberSequence=world.memberSequence
getCell=function() error('Background planning must not inspect or load a map') end
S.clientsReady=function() return false end
B.step({}); local d=B.store()
assert(#d.plans==3 and d.hours==0)
local function plan(kind)
    for _,p in ipairs(d.plans) do if p.kind==kind then return p end end
end
assert(plan('settle') and plan('expand') and plan('supply'),'Logical preparation does not require observed control')
T.time=T.time+3600000; B.step({}); assert(math.abs(d.hours-12)<0.001 and #d.plans==3)
assert(T.hour==gameHour and parent.supplies==200 and child.supplies==20 and mobile.supplies==60)
assert(W.demography.population()==population and world.sequence==sequence and world.memberSequence==memberSequence)
assert(#E.store().shelters==2,'No off-screen buildings, items or real-world outcomes')
T.time=T.time+50*3600000; B.step({T.player}); assert(math.abs(d.hours-36)<0.001,'Downtime catch-up is capped at 24 planning hours')
local planningHours=d.hours; T.time=T.time+60000; B.step({T.player}); assert(d.hours==planningHours,'Online game time is not counted twice')
local savedTime=T.time; T.time=T.time-1000; B.clock({}); assert(d.hours==planningHours); T.time=savedTime
local p=plan('supply'); p.state='working'; p.workMs=T.time
local savedId=p.id; local count=#d.plans; B.recover()
assert(#d.plans==count and plan('supply').id==savedId and p.state=='queued' and d.hours==planningHours)
assert(parent.supplies==200 and child.supplies==20,'Recovery only restores intent, never cargo')
-- Native founding resumes only in a loaded district and creates a real public cache.
local placed={}; local q={AddWorldInventoryItem=function(_,item) placed[#placed+1]=item; return item end}
getCell=function() return {getGridSquare=function() return q end,getZombieList=function() return T.list({}) end} end
instanceItem=T.societyItemFactory; E.accessible=function() return true end; S.clientsReady=function() return true end
E.publicSquare=function(square) return square~=nil end
local settle=plan('settle'); B.try(settle,{T.player})
assert(mobile.homeSite and #E.store().shelters==3 and #placed==1 and mobile.supplies==50)
assert(not B.pending(settle) and W.demography.population()==population and world.memberSequence==memberSequence)
-- A prepared supply goal cannot bypass unknown territorial control or fabricate delivery.
local playerX=T.player.getX; T.player.getX=function() return 1400 end
B.try(p,{T.player}); assert(B.pending(p) and child.supplies==20)
root.cityState='controlled'
local sourceBag=instanceItem('Base.Bag_DuffelBag'); local targetBag=instanceItem('Base.Bag_DuffelBag')
for i=1,8 do sourceBag:getInventory():AddItem(instanceItem('Base.TinnedBeans')) end
E.bag=function(s) if s.id==root.id then return sourceBag elseif s.id==destination.id then return targetBag end end
local base={site=root,group=parent,bindings={},attackers={},ready=true}; C.defense.active[root.id]=base
parent.rendered={kind='garrison',scene='bg-base',bindings=base.bindings}
for i=1,4 do
    local uid='bg-guard-'..i
    T.records[uid]={uid=uid,generation=1,revision=1,lifecycle='active',factionId=C.faction,
        profileId=i<3 and 'gloombox_chor_guard' or i==3 and 'gloombox_chor_guard_shotgun' or 'gloombox_chor_guard_rifle',memory={}}
    local shell=T.body(1400,1000); local inventory=T.societyInventory(); shell.getInventory=function() return inventory end
    shell.md.ProjectALifeUID=uid; shell.md.ProjectALifeGeneration=1
    A.Watchdog.bindings[uid]={generation=1,shell=shell}; base.bindings[uid]=parent.members[i].id
end
A.ActorRegistry.update=function(uid,revision,fn) local a=T.records[uid]; if a.revision~=revision then return end; fn(a); a.revision=a.revision+1; return a end
B.try(p,{T.player}); assert(not B.pending(p) and child.supplies==20 and parent.supplies==180)
local mission; for _,m in pairs(V.active) do mission=m end
assert(mission and d.history[#d.history].state=='dispatched','A dispatched goal is not a delivered cargo')
V.finish(mission,'test_cleanup'); assert(parent.supplies==200 and child.supplies==20)
-- Expired asynchronous goals cannot commit a colony when a route callback arrives late.
local expand=plan('expand'); local result
local values={0,180}; ZombRand=function() return table.remove(values,1) end
U.route=function(_,_,done) result=done; return true end
B.try(expand,{T.player}); assert(expand.state=='working' and result)
local groupCount=#world.groups; B.finish(expand,'expired','test')
result({{x=1400,y=1000,z=0},{x=1400,y=1180,z=0}})
assert(#world.groups==groupCount and W.demography.population()==population and parent.supplies==200)
-- Bounded deduplicated queue and per-group quota; no resource reservations during planning.
d.plans={}
assert(B.enqueue('expand',parent,root.id)); assert(not B.enqueue('expand',parent,root.id))
assert(B.enqueue('supply',parent,root.id,destination.id)); assert(not B.enqueue('settle',parent))
for i=1,20 do B.enqueue('settle',{id='logical-only-'..i}) end
assert(#d.plans==B.settings.maxPlans)
local stale={}; for _,queued in ipairs(d.plans) do stale[#stale+1]=queued end
for _,queued in ipairs(stale) do B.finish(queued,'expired','test') end
for i=1,40 do B.enqueue('settle',{id='history-'..i}); B.finish(d.plans[1],'cancelled','test') end
assert(#d.history==32 and #d.plans==0)
assert(parent.supplies==200 and child.supplies==20 and W.demography.population()==population)
-- A saved queue with two supply routes must give expansion the next free slot.
-- While expansion is pending, deliveries must still visit both destinations.
local second={id='bg-second',status='open'}
parent=group(root.groupId,1400,40,200); parent.homeSite=root.id
E.store().shelters={root,destination,second}; world.groups={parent}
world.city.links={link,{from=root.id,to=second.id}}
world.background=nil; d=B.store()
assert(B.enqueue('supply',parent,root.id,destination.id))
assert(B.enqueue('supply',parent,root.id,second.id))
B.fulfill('supply',parent.id,root.id,destination.id)
B.generate()
local expansion=plan('expand')
assert(expansion and #d.plans==2, 'Expansion must get a free slot alongside recurring supply')
local visited={}
for i=1,3 do
    local supply=plan('supply')
    assert(supply and #d.plans==2 and B.pending(expansion))
    B.fulfill('supply',parent.id,root.id,supply.to)
    d.planHours=d.nextPlanHour; B.generate()
    visited[plan('supply').to]=true
end
assert(visited[destination.id] and visited[second.id], 'Supply planning must rotate through eligible destinations')
-- An older save has deadlines measured from accumulated offline hours.
world.background={hours=30,sequence=1,cursor=1,nextPlanHour=42,lastGameHour=T.hour,lastMs=T.time,
    plans={{id='old-plan',kind='expand',groupId=parent.id,from=root.id,state='queued',created=10,expires=45}},history={}}
d=world.background
S.clientsReady=function() return false end
local function onlineHours(n)
    T.hour=T.hour+n; T.time=T.time+60000; B.step({T.player})
end
onlineHours(11)
assert(#d.plans==1 and d.nextPlanHour==42, 'Preserve remaining time on saved deadlines')
onlineHours(1)
assert(plan('supply') and plan('supply').created==42, 'Online game time must trigger recurring planning')
onlineHours(3)
assert(#d.history==1 and d.history[1].id=='old-plan' and d.history[1].state=='expired' and d.history[1].hours==45)
assert(d.hours==30, 'Native time must not be added to the city economy supplement')
T.hour=gameHour
C.defense.active[root.id]=nil; T.player.getX=playerX
getCell,S.clientsReady,instanceItem,E.accessible,E.bag,ZombRand,U.route,A.ActorRegistry.update=cell,ready,factory,accessible,bag,random,route,update
E.publicSquare=public
world.background,world.city,world.groups=oldBg,oldCity,oldGroups; E.store().shelters=oldShelters
C.cityBackground.settings.enabled=strategicEnabled
