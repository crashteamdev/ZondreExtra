local C,T=GloomBoxWhiteChor,TEST
local E,R,S,W,O=C.experience,C.recruitment,C.server,C.world,C.observers
E.settings.enabled=true; T.data.GloomBoxWhiteChorExperience_v1=nil
local p=T.player
local function body(name,x,y)
    local b=T.body(x,y); b.x,b.y,b.z=x,y,0
    b.getX=function(self) return self.x end; b.getY=function(self) return self.y end; b.getZ=function(self) return self.z end
    b.getUsername=function() return name end
    b.getWornItems=function() return {size=function() return 0 end,getItemByIndex=function() end} end
    return b
end
local old=body('old-contact',1000,1000); local fresh=body('fresh-contact',1010,1000)
E.person(old).firstHour=T.hour-60; E.person(fresh).firstHour=T.hour-4
assert(E.order({fresh,old},'patrol')[1]==old,'Longest quiet interval gets priority')
local attempt={id='failed-attempt',variant='observers'}
E.record('observers','selected',nil,attempt); E.finish(attempt,'spawn_refused')
assert(E.allowed(old),'Failed spawn must not spend contact budget')
E.touch(old,'procession',{id='visible-procession'})
assert(not E.allowed(old) and E.order({old,fresh},'observers')[1]==fresh)
local remember=C.copy(E.store().people); E.store().people=remember
assert(not E.allowed(old),'Shared quiet interval survives serialization')
T.hour=T.hour+13; assert(E.allowed(old))
local trace={id='one-stage',variant='observers'}
E.record('observers','arrived',nil,trace); E.record('observers','arrived',nil,trace)
assert(E.store().stats.observers.arrived==1)
for i=1,200 do E.record('visit','cancelled','reason-'..i) end
assert(#E.store().recent==E.settings.maxRecent)
local reasons=0; for _ in pairs(E.store().stats.visit.reasons) do reasons=reasons+1 end
assert(reasons<=E.settings.maxReasons+1)
local peopleLimit=E.settings.maxPeople; E.settings.maxPeople=4
E.store().people={}; for i=1,10 do E.person('bounded-player-'..i); T.hour=T.hour+1 end
local people=0; for _ in pairs(E.store().people) do people=people+1 end
assert(people==4); E.settings.maxPeople=peopleLimit; E.store().people={}
-- Coordinate-aware native collision/LOS fixture (unlike the earlier flat world).
local originalCell,originalOnline=getCell,getOnlinePlayers
local originalSafehouse=SafeHouse.getSafeHouse
local grid,blocked,unloaded,objects,drops={},{},{},{},{}
local inside=false; local residents={p}; local failDrop=false
local function key(x,y,z) return math.floor(x)..':'..math.floor(y)..':'..math.floor(z or 0) end
local building={getDef=function() return {getX=function() return 1000 end,getY=function() return 1000 end} end}
local function square(x,y,z)
    local k=key(x,y,z); if unloaded[k] then return end
    if not grid[k] then
        local q={x=math.floor(x),y=math.floor(y),z=math.floor(z or 0)}
        q.getX=function(self) return self.x end; q.getY=function(self) return self.y end
        q.hasFloor=function() return true end; q.haveFire=function() return false end
        q.canStand=function() return not blocked[k] end
        q.isOutside=function(self) return not (inside and self.x>=1000 and self.x<=1008 and self.y>=1000 and self.y<=1008) end
        q.getBuilding=function(self) return not self:isOutside() and building or nil end
        q.isDoorSquare=function(self) return self.x==1000 and self.y==1004 end
        q.getFloor=function() return T.naturalFloor end
        q.getObjects=function() return T.list(objects[k] or {}) end
        q.getWorldObjects=function() return T.list({}) end
        q.isBlockedTo=function(_,other) return blocked[key(other.x,other.y,other.z)]==true end
        q.AddWorldInventoryItem=function(_,item,_,_,height)
            if failDrop then return end
            drops[#drops+1]={item=item,height=height,x=x,y=y}; return item
        end
        grid[k]=q
    end
    return grid[k]
end
getCell=function() return {getGridSquare=function(_,x,y,z) return square(x,y,z) end,
    getZombieList=function() return T.list(T.zombies) end,
    getVehicles=function() return {toArray=function() return {} end} end} end
getOnlinePlayers=function() return T.list(residents) end
SafeHouse.getSafeHouse=function() return nil end
LosUtil={lineClear=function() return T.los or 'Clear' end}
local a,b={x=1100,y=1000,z=0},{x=1108,y=1000,z=0}
assert(E.pathClear(a,b))
blocked[key(1104,1000)]=true; assert(not E.pathClear(a,b)); blocked={}
blocked[key(1101,1000)]=true
assert(not E.pathClear(a,{x=1102,y=1002,z=0}),'No diagonal corner-cutting'); blocked={}
unloaded[key(1104,1000)]=true
assert(E.visible(a,b)==nil and not E.pathClear(a,b),'Unknown cells are not visibility or a route'); unloaded={}
T.los='Blocked'; assert(E.visible(a,b)==false); T.los='ClearThroughWindow'; assert(E.visible(a,b)==true); T.los=nil
local savedLos=LosUtil; LosUtil=nil; assert(E.visible(a,b)==nil); LosUtil=savedLos
-- Scene sampling records server LOS, not an imaginary spawn-only encounter.
T.records={}; ProjectALife.Watchdog.bindings={}; T.zombies={}
local function actor(uid,profile,x,y)
    local a={uid=uid,profileId=profile,factionId=C.faction,generation=1,lifecycle='active'}
    local shell=body(uid,x,y); T.records[uid]=a; ProjectALife.Watchdog.bindings[uid]={generation=1,shell=shell}
    return {actor=a,shell=shell}
end
local viewed=actor('visible-actor','gloombox_chor_novice',1020,1000)
local scene={id='sample',variant='patrol',phase='spawning',uids={viewed.actor.uid}}
E.sample(scene); assert(not E.store().stats.patrol)
scene.phase='walk'; T.los='Blocked'; E.sample(scene); assert(not E.store().stats.patrol)
T.los=nil; E.sample(scene); E.sample(scene)
assert(E.store().stats.patrol.visible==1 and not E.allowed(p))
local last=E.person(p).nextHour; T.hour=T.hour+1; E.finish(scene,'patrol_complete')
assert(E.person(p).nextHour>last and E.store().stats.patrol.finished==1)
-- A pair shares a corridor, waits for its partner, and retires only when ALL
-- nearby players have lost LOS. Unknown LOS never enables normal retirement.
local g=W.store().groups[1]; local savedGroup=C.copy(g); g.rendered=nil
-- Full begin -> asynchronous spawn -> LOS -> finish path with the rhythm on.
local spawn,watchGroup,choose=ProjectALife.DebugService.spawnEncounter,ProjectALife.DebugService.watchGroup,S.choosePlace
S.hello[p:getUsername()]=T.time
E.touch(p,'procession')
S.choosePlace=function() error('Quiet player must be filtered before choosing a route') end
assert(not S.begin({p},g,{variant='observers',patrol=true}))
T.hour=T.hour+13; g.x,g.y=1000,1000; g.rendered=nil
local roster={}; for _,member in ipairs(g.members) do if member.profile=='gloombox_chor_novice' and #roster<2 then roster[#roster+1]=member end end
assert(#roster==2)
local callback,request
ProjectALife.DebugService.spawnEncounter=function(_,args) request=args; return true end
ProjectALife.DebugService.watchGroup=function(_,fn) callback=fn; return true end
S.choosePlace=function() return p,{{x=1045,y=1000,z=0},{x=1045,y=1010,z=0},{x=1045,y=1020,z=0}} end
local population=W.demography.population()
assert(S.begin({p},g,{variant='observers',patrol=true,roster=roster}) and S.scene.phase=='spawning')
local born={}
for i,profile in ipairs(request.profileIds) do local entry=actor('experience-spawn-'..i,profile,1045,1000+i); born[i]=entry.actor.uid end
callback({ok=true,actorUids=born})
assert(S.scene.phase=='walk' and E.store().stats.observers.spawned==1)
E.sample(S.scene); assert(not E.allowed(p))
S.finish('test_cancel'); assert(W.demography.population()==population and not g.rendered)
ProjectALife.DebugService.spawnEncounter=spawn; ProjectALife.DebugService.watchGroup=watchGroup; S.choosePlace=choose
local one=actor('escape-one','gloombox_chor_novice',1020,1000)
local two=actor('escape-two','gloombox_chor_novice',1020,1003)
scene={id='escape',variant='observers',uids={one.actor.uid,two.actor.uid},groupId=g.id,phase='walk',
    route={{x=1020,y=1000,z=0}},members={},created=T.time,at=T.time,
    observation={state='watch',origin={x=1000,y=1000,z=0},player=p:getUsername(),health={}}}
S.scene=scene; O.leave(scene,'complete')
local watch=scene.observation
assert(watch.escapeRoutes[one.actor.uid] and watch.escapeRoutes[two.actor.uid] and not watch.urgent)
assert(C.distance(watch.exits[one.actor.uid],watch.exits[two.actor.uid])>=3)
one.shell.x,one.shell.y=1030,1000
O.depart(scene,{one,two}); assert(S.directives[one.actor.uid].phase=='hold','Leader waits for lagging partner')
T.time=T.time+3000; residents={p,fresh}
LosUtil.lineClear=function(_,_,_,_,targetX) return targetX==fresh:getX() and 'Clear' or 'Blocked' end
O.depart(scene,{one,two}); assert(S.scene,'Second player can still see the departing pair')
LosUtil.lineClear=function() return 'Blocked' end
O.depart(scene,{one,two}); assert(not S.scene and E.store().stats.observers.finished==1)
scene={id='escape-timeout',variant='observers',uids={one.actor.uid,two.actor.uid},phase='walk',
    groupId=g.id,members={},route={{x=1020,y=1000,z=0}},created=T.time,at=T.time,
    observation={state='leave',reason='complete',leftAt=T.time-120001,urgent=false,exits={},escapeRoutes={},replans=2}}
S.scene=scene; LosUtil=nil; O.depart(scene,{one,two})
assert(not S.scene and E.store().stats.observers.reasons.observers_escape_timeout==1)
LosUtil={lineClear=function() return T.los or 'Clear' end}; T.los=nil; residents={p}
-- Formation rerouting changes walking goals, never NPC coordinates. Every
-- actor's two segments must pass native collision, including diagonal gates.
blocked[key(1108,999)]=true; blocked[key(1108,1000)]=true; blocked[key(1108,1001)]=true
local walkers={actor('detour-leader','gloombox_chor_preacher',1100,1000),
    actor('detour-a','gloombox_chor_novice',1100,1002),actor('detour-b','gloombox_chor_novice',1100,998)}
scene={id='detour',variant='procession',uids={'detour-leader','detour-a','detour-b'},step=2,at=T.time,
    route={{x=1100,y=1000,z=0},{x=1116,y=1000,z=0},{x=1116,y=1016,z=0}}}
S.updateFormation(scene,walkers)
local position=C.position(walkers[1].shell)
assert(S.tryDetour(scene,walkers) and #scene.route==4 and scene.detours==1 and scene.detourUntil==3)
assert(C.distance(position,C.position(walkers[1].shell))==0)
scene.detours=2; assert(not S.tryDetour(scene,walkers)); blocked={}
assert(S.sharpTurn({step=2,route={{x=1100,y=1000},{x=1110,y=1000},{x=1110,y=1010}}}))
assert(not S.sharpTurn({step=2,route={{x=1100,y=1000},{x=1110,y=1000},{x=1120,y=1000}}}))
-- The controller really waits for 95% and continuous readiness at a turn.
local savedUpdate,savedAssist,savedTarget=S.updateFormation,S.assistProcession,S.formationTarget
S.updateFormation=function(s) s.formation={blocked=false} end
S.assistProcession=function() return false end
S.formationTarget=function() return {x=1110,y=1000,z=0} end
T.records={}; ProjectALife.Watchdog.bindings={}
local turning={}; local turnUids={}
for i=1,20 do
    local uid='turn-'..i; turnUids[i]=uid
    turning[i]=actor(uid,i==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice',i<=18 and 1110 or 1120,1000)
end
scene={id='tail-at-turn',variant='procession',phase='walk',uids=turnUids,members={},step=2,
    route={{x=1100,y=1000,z=0},{x=1110,y=1000,z=0},{x=1110,y=1010,z=0}},created=T.time,at=T.time}
S.scene=scene; S.sceneTick(); assert(scene.step==2 and not scene.turnReadyAt)
turning[19].shell.x=1110; S.sceneTick(); assert(scene.step==2 and scene.turnReadyAt)
T.time=T.time+1000; turning[19].shell.x=1120; S.sceneTick(); assert(not scene.turnReadyAt)
turning[19].shell.x=1110; S.sceneTick(); T.time=T.time+1999; S.sceneTick(); assert(scene.step==2)
T.time=T.time+1; S.sceneTick(); assert(scene.step==3 and not scene.turnReadyAt)
S.finish('test'); S.updateFormation,S.assistProcession,S.formationTarget=savedUpdate,savedAssist,savedTarget
-- Armed cleansers cannot chain an old crowd assessment after the first blast.
T.records={}; ProjectALife.Watchdog.bindings={}
local first=actor('blast-a','gloombox_chor_cleanser',1100,1000)
local second=actor('blast-b','gloombox_chor_cleanser',1101,1000)
scene={id='fresh-crowd',variant='vigil',phase='gather',uids={'blast-a','blast-b'},members={},
    route={{x=1100,y=1000,z=0}},step=1,created=T.time,at=T.time}
S.scene=scene; T.zombies={}
for i=1,5 do T.zombies[i]=body('zombie',1100+i,1000) end
local before=T.blasts or 0
S.sceneTick(); assert(scene.members['blast-a'].fuse and scene.members['blast-b'].fuse)
T.time=T.time+6000; S.sceneTick()
assert(T.blasts==before+1 and not scene.members['blast-b'].fuse and not scene.members['blast-b'].done)
T.zombies={}; T.time=T.time+10000; S.sceneTick(); assert(T.blasts==before+1)
for i=1,5 do T.zombies[i]=body('new-zombie',1100+i,1000) end
S.sceneTick(); local deadline=scene.members['blast-b'].fuse
assert(deadline==T.time+6000,'A fresh six-second warning is mandatory')
T.time=deadline; T.zombies={}; S.sceneTick()
assert(T.blasts==before+1 and not scene.members['blast-b'].fuse,'An emptied crowd cancels a charge')
T.time=T.time+4000; for i=1,5 do T.zombies[i]=body('new-zombie',1100+i,1000) end
S.sceneTick(); T.time=T.time+6000; S.sceneTick(); assert(T.blasts==before+2)
S.finish('test'); T.zombies={}
-- Shared homes migrate once, preserve personal reputation, and use a single
-- cooldown. A resident returning aborts the visit intended for another one.
local nativeFactory=instanceItem; instanceItem=T.societyItemFactory
R.store().people={}; R.store().homes={}; inside=true
local homeOwner=body('home-owner',1002,1002); local mate=body('house-mate',1007,1007)
local outsider=body('next-door',1102,1002); residents={homeOwner,mate,outsider}
local person=R.person(homeOwner); person.nextVisit=T.hour+50; person.home={x=1002,y=1002,z=0}
local other=R.person(mate); other.nextVisit=T.hour+10; other.home={x=1007,y=1007,z=0}
local third=R.person(outsider); third.nextVisit=0; third.home={x=1102,y=1002,z=0}
local house=R.household(person)
assert(house==R.household(other) and house~=R.household(third) and house.nextVisit==T.hour+50)
assert(#R.residents(person.home)==2 and person~=other,'Reputation records stay personal')
house.pending={player='home-owner'}; person.pendingVisit={homeKey=person.home.key}
R.completeVisit(person,'visit_delivered',true)
assert(not house.pending and house.nextVisit==T.hour+72 and house.encounters==1)
local persisted=C.copy(R.store().homes); R.store().homes=persisted
assert(R.household(other).nextVisit==T.hour+72)
R.household(person).lastWhite=T.hour
g.doctrine='purity'
local cache=R.stash; R.stash=function() error('Shared household protection must prevent theft') end
person.lastWhite=T.hour-100; R.mischief(person,{groupId=g.id},square(1002,1002,0)); R.stash=cache
g.doctrine='purity'
local visitorActor=actor('home-visitor','gloombox_chor_novice',1003,1003)
homeOwner.x=1080; mate.x=1007
scene={id='shared-visit',variant='patrol',phase='walk',uids={'home-visitor'},groupId=g.id,members={},
    route={{x=1003,y=1003,z=0}},created=T.time,at=T.time,
    visitor={key='home-owner',home=C.copy(person.home),target={x=1003,y=1003,z=0},started=T.time}}
person.pendingVisit={homeKey=person.home.key}; S.scene=scene; local countDrops=#drops
S.sceneTick(); assert(not S.scene and #drops==countDrops and person.lastVisitReason=='resident_returned')
assert(other.encounters==0,'Another resident does not get someone else\'s personal encounter count')
-- Rotating delivery preference: table, entrance, floor. Actual table height is
-- used, moved tables / closed LOS / failed placement cannot create floating or
-- phantom notes, nor consume recipient history.
person.home.key=R.homeKey(person.home); person.visitAttempts=0; person.blockedVisits=0
objects[key(1004,1004)]={{isTableSurface=function() return true end,getSurfaceOffset=function() return 48 end}}
blocked[key(1004,1004)]=true
local target,drop=R.deliveryPlace(person,person.home)
assert(target and drop and drop.kind=='table' and drop.height==0.5 and C.distance(target,drop)<=1)
person.visitAttempts=1; local _,entrance=R.deliveryPlace(person,person.home); assert(entrance.kind=='entrance')
person.visitAttempts=2; local _,floor=R.deliveryPlace(person,person.home); assert(floor.kind=='floor')
person.visitAttempts=0; person.letters={}; person.encounters=0
local firstLetter,lastLetter=R.letterRange(g,person,'home'); assert(lastLetter-firstLetter+1==50)
g.doctrine='mercy'; firstLetter,lastLetter=R.letterRange(g,person,'home'); assert(lastLetter-firstLetter+1==60)
g.doctrine='purity'
scene={id='table-drop',variant='patrol',groupId=g.id,visitor={key='home-owner',home=C.copy(person.home)}}
countDrops=#drops
assert(R.deposit(person,scene,target,true,drop) and drops[countDrops+1].height==0.5)
local history=#person.letters
objects[key(1004,1004)]={}; assert(not R.deposit(person,scene,target,true,drop) and #person.letters==history)
objects[key(1004,1004)]={{isTableSurface=function() return true end,getSurfaceOffset=function() return 48 end}}
T.los='Blocked'; assert(not R.deposit(person,scene,target,true,drop)); T.los=nil
failDrop=true; assert(not R.deposit(person,scene,target,true,drop) and #person.letters==history); failDrop=false
person.blockedVisits=2
local external,outside=R.visitTarget(person,person.home,homeOwner)
assert(external and outside and square(external.x,external.y,0):isOutside())
-- Caps, no duplicate letters within the enlarged theme, diagnostics return copies.
local recipient={letters={}}
local low,high=R.letterRange(g,recipient,'home'); local texts={}
for i=low,high do local n=R.letter(g,recipient,'home'); local id=n:getModData().WhiteChorText
    assert(not texts[id]); texts[id]=true
end
R.letter(g,recipient,'home'); assert(#recipient.letters==1)
local diagnostic=E.diagnostics(); diagnostic.stats={}; assert(E.store().stats.observers~=nil)
-- Conversion from a visible patrol to a home visit upgrades, not loses, rest.
local converted={id='converted',variant='patrol'}
E.person(homeOwner).nextHour=0
E.touch(homeOwner,'patrol',converted); local beforeVisit=E.person(homeOwner).nextHour
E.touch(homeOwner,'visit',converted); assert(E.person(homeOwner).nextHour>beforeVisit)
-- Household cooldown gates the actual wrapped scheduler, not just helper calls.
local societyTick=C.society.nextTick
C.society.nextTick=T.hour+1 -- Shelter placement is covered by the society fixtures.
homeOwner.x,homeOwner.y=1080,1002; mate.x,mate.y=1080,1007
residents={homeOwner,mate}; g.x,g.y=1002,1002; g.rendered={bindings={}}
person.nextVisit=0; other.nextVisit=0
E.person(homeOwner).nextHour=0; E.person(mate).nextHour=0
local shared=R.household(person); shared.pending=nil; shared.nextVisit=T.hour+72
scene={id='scheduled-home',variant='patrol',phase='walk',uids={'home-visitor'},groupId=g.id,
    route={{x=1040,y=1002,z=0}},members={},created=T.time,at=T.time}
S.scene=scene; R.nextTick=0; W.step({homeOwner,mate})
assert(not scene.visitor,'A different resident cannot bypass the shared delivery cooldown')
shared.nextVisit=0; R.nextTick=0; W.step({homeOwner,mate})
assert(scene.visitor and shared.pending and shared.pending.scene==scene.id)
local visiting=R.store().people[scene.visitor.key]
assert(visiting.pendingVisit and not R.markHome(scene.visitor.key=='home-owner' and homeOwner or mate))
local cooldown=shared.nextVisit; S.finish('restart_interrupted'); W.recover()
assert(not shared.pending and shared.nextVisit>=cooldown and not visiting.pendingVisit)
shared.pending={scene='orphaned-reservation'}; W.recover(); assert(not shared.pending)
C.society.nextTick=societyTick
instanceItem=nativeFactory; getCell=originalCell; getOnlinePlayers=originalOnline
SafeHouse.getSafeHouse=originalSafehouse; T.los=nil; S.scene=nil
for k in pairs(g) do g[k]=nil end; for k,v in pairs(savedGroup) do g[k]=v end
