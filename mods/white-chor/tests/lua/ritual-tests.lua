local C,T=GloomBoxWhiteChor,TEST
local S,R,L,E,W=C.server,C.rituals,C.correspondence,C.experience,C.world
assert(R and L)
local oldCell,oldOnline,oldSafe=getCell,getOnlinePlayers,S.safe
local oldLos,oldFactory=LosUtil,instanceItem
local grid,blocked,unloaded={},{},{}
local function key(x,y) return math.floor(x)..':'..math.floor(y) end
local function square(x,y)
    local k=key(x,y); if unloaded[k] then return end
    if not grid[k] then
        local q={x=math.floor(x),y=math.floor(y)}
        q.getX=function(self) return self.x end; q.getY=function(self) return self.y end
        q.hasFloor=function() return true end; q.haveFire=function() return false end
        q.canStand=function() return not blocked[k] end
        q.isOutside=function() return true end
        q.getFloor=function() return T.naturalFloor end
        q.getObjects=function() return T.list({}) end
        q.isBlockedTo=function(_,other) return blocked[key(other.x,other.y)]==true end
        grid[k]=q
    end
    return grid[k]
end
getCell=function() return {getGridSquare=function(_,x,y) return square(x,y) end,
    getZombieList=function() return T.list(T.zombies) end,getVehicles=function() return {toArray=function() return {} end} end} end
getOnlinePlayers=function() return T.list({T.player}) end
LosUtil={lineClear=function() return 'Clear' end}
T.zombies={}; T.objects={}; T.houses={}; T.vehicles={}; T.floor=nil
local route={{x=1100,y=1000,z=0},{x=1100,y=1008,z=0},{x=1100,y=1016,z=0}}
local plan=R.assess(route,50)
assert(plan and #plan.posts==50 and plan.approaches==8 and plan.escape and plan.preacher)
local unique={}; for _,post in ipairs(plan.posts) do assert(not unique[key(post.x,post.y)]); unique[key(post.x,post.y)]=true end
blocked[key(1086,1016)]=true; assert(not R.assess(route,50),'Blocked preacher post is not a usable rite'); blocked={}
unloaded[key(1100,1016)]=true; assert(not R.assess(route,50),'Unloaded ritual footprint fails closed'); unloaded={}
-- Open center is insufficient if only a single corridor leads in/out.
local originalPath=E.pathClear
E.pathClear=function(a,b,policy)
    if C.distance(a,b)>=11 and a.x==1100 and a.y==1016 then return b.y==1016 and b.x>1100 end
    return originalPath(a,b,policy)
end
assert(not R.assess(route,50),'A one-sided chokepoint is rejected'); E.pathClear=originalPath
local oldAngle,oldRandom=ZombRandFloat,ZombRand
ZombRandFloat=function() return 0 end
ZombRand=function(a,b) return b and a or 0 end
local player,selected,selectedPlan=T.nativeChoosePlace({T.player},nil,{variant='procession'})
assert(player and selected and selectedPlan and #selectedPlan.posts==50)
local _,vigil,vigilPlan=T.nativeChoosePlace({T.player},nil,{variant='vigil'})
assert(vigilPlan and vigil[1].x==vigil[2].x and vigil[1].y==vigil[2].y)
ZombRandFloat,ZombRand=oldAngle,oldRandom
local function actor(uid,role,x,y)
    local shell=T.body(x,y); shell.x,shell.y=x,y
    shell.getX=function(self) return self.x end; shell.getY=function(self) return self.y end
    shell.isDead=function(self) return self.dead==true end
    local a={uid=uid,profileId='gloombox_chor_'..role,factionId=C.faction,generation=1,lifecycle='active'}
    T.records[uid]=a; ProjectALife.Watchdog.bindings[uid]={generation=1,shell=shell}
    return {actor=a,shell=shell}
end
T.records={}; ProjectALife.Watchdog.bindings={}
local actors,uids={},{}
for i=1,10 do local uid='loss-'..i; uids[i]=uid; actors[i]=actor(uid,i==1 and 'preacher' or 'novice',1100,1008+i) end
local scene={id='loss-response',variant='procession',phase='walk',uids=uids,route=C.copy(route),step=3,
    members={},created=T.time,at=T.time}
S.scene=scene
local lost=T.records[uids[10]]; T.records[uids[10]]=nil
assert(R.confirmedLosses(scene)==0 and not R.lossTick(scene,actors),'Missing binding is not a death')
T.records[uids[10]]=lost; lost.lifecycle='dead'; table.remove(actors,10)
local population=W.demography.population(); local before=C.position(actors[1].shell)
assert(R.lossTick(scene,actors) and scene.lossResponse and not scene.lossResponse.retreat)
assert(C.distance(before,C.position(actors[1].shell))==0 and W.demography.population()==population)
T.records[uids[10]]=nil; assert(R.confirmedLosses(scene)==1,'Confirmed death survives registry cleanup')
T.time=T.time+R.settings.regroupMs; assert(R.lossTick(scene,actors) and not scene.lossResponse and not scene.returning)
-- 40% casualties retreat with surviving identities; no blast or replacements.
for i=7,9 do T.records[uids[i]].lifecycle='dead' end
actors={}; for i=1,6 do local b=ProjectALife.Watchdog.bindings[uids[i]]; actors[#actors+1]={actor=T.records[uids[i]],shell=b.shell} end
assert(R.lossTick(scene,actors) and scene.lossResponse.retreat)
T.time=T.time+R.settings.regroupMs; R.lossTick(scene,actors)
assert(scene.returning and scene.returnLeader==uids[1] and scene.route[#scene.route].y==1000)
local blasts=T.blasts or 0
for step=2,#scene.route do
    S.updateFormation(scene,actors)
    for i,entry in ipairs(actors) do local p=S.formationTarget(scene,i,entry.actor.uid); entry.shell.x,entry.shell.y=p.x,p.y end
    S.sceneTick(); if S.scene then T.time=T.time+2001; S.sceneTick() end
end
assert(not S.scene and T.blasts==blasts and S.store().history[#S.store().history].reason=='procession_returned')
-- Loss of the preacher retreats even when almost everybody survived.
T.records={}; ProjectALife.Watchdog.bindings={}; actors={}; uids={}
for i=1,10 do local uid='leader-loss-'..i; uids[i]=uid; actors[i]=actor(uid,i==1 and 'preacher' or 'novice',1100,1008) end
scene={id='leader-loss',variant='procession',phase='walk',uids=uids,route=C.copy(route),step=2,members={},created=T.time,at=T.time}
T.records[uids[1]].lifecycle='dead'; table.remove(actors,1); S.scene=scene
assert(R.lossTick(scene,actors) and scene.lossResponse.retreat)
T.time=T.time+R.settings.regroupMs; R.lossTick(scene,actors)
assert(scene.returning and scene.returnLeader==uids[2]); S.finish('test')
-- Persistent correspondence never progresses on draft/failed delivery.
instanceItem=T.societyItemFactory
local g=W.store().groups[1]; local oldDoctrine,oldKnowledge=g.doctrine,g.knowledge
g.doctrine='mercy'; g.knowledge={}
local person={letters={},encounters=0,reputationKey='letter-test'}
local letter=C.recruitment.letter(g,person,'home')
assert(letter:getModData().WhiteChorLetterStage=='invitation' and not person.correspondence)
L.commit(person,letter); L.commit(person,letter); assert(person.correspondence.delivered==1)
for i=2,12 do L.commit(person,C.recruitment.letter(g,person,'home')) end
assert(L.context(g,person).stage=='insistence')
local restored=C.copy(person); assert(L.context(g,restored).stage=='insistence')
local late=C.recruitment.letter(g,person,'home'); assert(late.page:find('снова') or late.page:find('новые'))
g.doctrine='purity'; assert(L.context(g,person).branch=='purity' and L.context(g,person).stage=='insistence')
g.knowledge['letter-test']={lastKind='kills',hour=T.hour}
assert(L.context(g,person).stage=='reckoning')
T.hour=T.hour+169; assert(L.context(g,person).stage=='insistence')
person.joined=true; person.lastWhite=T.hour; assert(L.context(g,person).stage=='devotion')
T.hour=T.hour+73; assert(L.context(g,person).stage=='return_to_faith')
local migrated={encounters=9,letters={}}; assert(L.context(g,migrated).stage=='insistence')
L.commit(migrated,C.recruitment.letter(g,migrated,'home')); assert(migrated.correspondence.delivered==10)
local delivered={encounters=0,letters={}}
local target=square(1100,1000); target.AddWorldInventoryItem=function() return nil end
assert(not C.recruitment.deposit(delivered,{id='failed-note',groupId=g.id},{x=1100,y=1000,z=0},false))
assert(not delivered.correspondence and #delivered.letters==0)
target.AddWorldInventoryItem=function(_,item) return item end
assert(C.recruitment.deposit(delivered,{id='real-note',groupId=g.id},{x=1100,y=1000,z=0},false))
assert(delivered.correspondence.delivered==1 and #delivered.letters==1)
g.doctrine,g.knowledge=oldDoctrine,oldKnowledge
getCell,getOnlinePlayers,S.safe,LosUtil,instanceItem=oldCell,oldOnline,oldSafe,oldLos,oldFactory
