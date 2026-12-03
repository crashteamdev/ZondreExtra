local C,T=GloomBoxWhiteChor,TEST
local O,S,W,K=C.observers,C.server,C.world,C.client
assert(O and S.observersInstalled)
local step=W.step; C.installObservers(); assert(W.step==step)
local p=T.player; local g=W.store().groups[1]; g.x,g.y,g.nextObservers=1000,1000,0; g.rendered=nil
while #g.members<5 do W.addMember(g,'gloombox_chor_novice') end
local count=0; for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_novice' then count=count+1 end end
while count<2 do W.addMember(g,'gloombox_chor_novice'); count=count+1 end
LosUtil={lineClear=function() return T.los or 'Clear' end}
local points=O.plan(p); assert(points and #points==2 and C.distance(points[1],points[2])>=3)
T.los='Blocked'; assert(not O.plan(p)); T.los=nil
T.zombies={T.body(1005,1000)}; assert(not O.plan(p)); T.zombies={}
local spawn,watch=ProjectALife.DebugService.spawnEncounter,ProjectALife.DebugService.watchGroup
local choose=S.choosePlace
S.choosePlace=function() return p,{{x=955,y=1000,z=0},{x=955,y=1010,z=0},{x=955,y=1020,z=0}} end
local callback,request
ProjectALife.DebugService.spawnEncounter=function(_,args) request=args; return true end
ProjectALife.DebugService.watchGroup=function(_,fn) callback=fn; return true end
S.scene=nil; S.hello[p:getUsername()]=T.time
local population=W.demography.population(); local x,y,nextScene,nextHour=g.x,g.y,g.nextScene,S.store().nextHour
T.radio=false; T.line=nil
assert(O.begin(p,g) and not T.radio and #request.profileIds==2)
local scene=S.scene; local uids={}
for i=1,2 do
    local uid='observer-test:'..i; uids[i]=uid
    local shell=T.body(request.x+i,request.y); shell.hp=40
    shell.getHealth=function(self) return self.hp end
    T.records[uid]={uid=uid,generation=1,lifecycle='active',profileId=request.profileIds[i],factionId=C.faction,revision=1}
    ProjectALife.Watchdog.bindings[uid]={generation=1,shell=shell}
end
callback({ok=true,actorUids=uids}); assert(#scene.uids==2 and scene.variant=='observers' and not scene.story)
assert(W.demography.population()==population and S.store().nextHour==nextHour)
assert(g.rendered.bindings[uids[1]]~=g.rendered.bindings[uids[2]])
O.tick(scene); assert(scene.observation.state=='approach',scene.observation.state..':'..tostring(scene.observation.reason)..':'..request.x..':'..request.y)
for i,uid in ipairs(uids) do ProjectALife.Watchdog.bindings[uid].shell=T.body(points[i].x,points[i].y) end
O.tick(scene); assert(scene.observation.state=='watch')
O.tick(scene); assert(S.directives[uids[1]].phase=='watch' and not S.directives[uids[1]].recruitable and not T.line)
assert(C.validDirective(S.directives[uids[1]]))
-- Only the authoritative owning client rotates; watch never starts a walk or surrender.
local shell=ProjectALife.Watchdog.bindings[uids[1]].shell
shell.faceLocationF=function(_,a,b) T.facing={x=a,y=b} end
K.receive(C.module,'directive',S.directives[uids[1]])
K.control(T.records[uids[1]],shell,T.time); assert(T.facing.x==p:getX() and not T.pose)
T.facing=nil; T.owns=false; K.control(T.records[uids[1]],shell,T.time); assert(not T.facing); T.owns=true
-- A calm visit ends by actual departure, not by changing the community's position.
T.time=T.time+scene.observation.duration+1; O.tick(scene); assert(scene.observation.state=='leave')
for _,uid in ipairs(uids) do local exit=scene.observation.exits[uid]; assert(exit)
    ProjectALife.Watchdog.bindings[uid].shell=T.body(exit.x,exit.y)
end
T.time=T.time+2001; T.los='Blocked'; O.tick(scene); T.los=nil
assert(not S.scene and not g.rendered and W.demography.population()==population)
assert(g.x==x and g.y==y and g.nextScene==nextScene and S.store().nextHour==nextHour)
-- Loss of sight does not result in a chase through walls.
local function testScene()
    local sc={id='observer-fixture',variant='observers',phase='walk',uids=uids,groupId=g.id,members={},
        route={{x=955,y=1000,z=0}},created=T.time,at=T.time}
    sc.observation={player=p:getUsername(),origin=C.position(p),points=points,state='watch',health={},
        started=T.time,watchedAt=T.time,duration=180000}
    for i,uid in ipairs(uids) do
        ProjectALife.Watchdog.bindings[uid]=ProjectALife.Watchdog.bindings[uid] or {generation=1}
        ProjectALife.Watchdog.bindings[uid].shell=T.body(points[i].x,points[i].y)
        ProjectALife.Watchdog.bindings[uid].shell.hp=40
        ProjectALife.Watchdog.bindings[uid].shell.getHealth=function(self) return self.hp end
    end
    S.scene=sc; return sc
end
scene=testScene(); T.los='Blocked'; O.tick(scene); T.time=T.time+10001; O.tick(scene)
assert(scene.observation.state=='leave' and scene.observation.reason=='lost_sight'); T.los=nil; S.finish('test')
scene=testScene(); T.zombies={T.body(1004,1000)}; O.tick(scene)
assert(scene.observation.state=='leave' and scene.observation.reason=='danger'); T.zombies={}; S.finish('test')
scene=testScene(); O.tick(scene); ProjectALife.Watchdog.bindings[uids[1]].shell.hp=30; O.tick(scene)
assert(scene.observation.state=='leave' and scene.observation.reason=='danger'); S.finish('test')
scene=testScene(); ProjectALife.Watchdog.bindings[uids[2]]=nil; O.tick(scene)
assert(scene.observation.state=='leave' and scene.observation.reason=='pair_interrupted'); S.finish('test')
-- Unreachable approach and blocked escape cannot leave an immortal stuck scene.
scene=testScene(); scene.observation.state='approach'; scene.observation.started=T.time-90001
ProjectALife.Watchdog.bindings[uids[1]].shell=T.body(955,1000); O.tick(scene)
assert(scene.observation.state=='leave' and scene.observation.reason=='unreachable')
T.time=T.time+O.settings.leaveMs+1; O.tick(scene); assert(not S.scene)
-- Restart clears a live observation without shifting the parent's major-scene clock.
g.rendered={kind='observers',scene='restart-observer',bindings={[uids[1]]=g.members[1].id}}
local scheduled=g.nextScene; local remembered=O.store().people[p:getUsername()].nextHour
W.recover(); assert(not g.rendered and g.nextScene==scheduled and O.store().people[p:getUsername()].nextHour==remembered)
local originalBegin=O.begin; O.begin=function() error('Unexpected observer scheduling') end
O.step({}); O.store().nextHour=T.hour-1; local major=S.store().nextHour
S.store().nextHour=T.hour-1; O.step({p}); S.store().nextHour=major; O.begin=originalBegin
ProjectALife.DebugService.spawnEncounter=spawn; ProjectALife.DebugService.watchGroup=watch
S.choosePlace=choose
