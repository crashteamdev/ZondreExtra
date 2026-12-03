local C,T=GloomBoxWhiteChor,TEST
local S,P,E=C.server,C.planner,C.experience
assert(P and S.plannerInstalled)
-- Fixture reloads optional wrappers; actual server installs planner last.
S.plannerInstalled=false; C.installPlanner()
local oldEnabled,oldExperience=P.settings.enabled,E.settings.enabled
P.settings.enabled=true; E.settings.enabled=false
T.floor=nil; T.inside=false; T.unloaded=false; T.houses={}; T.objects={}; T.vehicles={}
local position={x=1000,y=1000,z=0}
local floor=C.safetyFloorProtected; local checks=0; local protected=false
C.safetyFloorProtected=function() checks=checks+1; return protected end
S.planningCache={}; assert(S.safe(position,false)); local once=checks
assert(S.safe(position,false) and checks==once)
S.planningCache=nil; protected=true
local safe,reason=S.safe(position,false); assert(not safe and reason=='protected_floor')
C.safetyFloorProtected=floor
local policy=ProjectALife.SpawnPolicy; local angle,random=ZombRandFloat,ZombRand
local angles=0
ZombRandFloat=function() angles=angles+1; return angles==1 and 0 or math.pi/2 end
ZombRand=function(a,b) return b and a or 0 end
ProjectALife.SpawnPolicy={check=function(point)
    return point.y>1020,point.y>1020 and nil or 'in_player_view'
end}
local selected,route=T.nativeChoosePlace({T.player},nil,{variant='patrol',patrol=true})
assert(selected==T.player and route[1].y>1020 and angles>=2)
local sites,why=S.spawnPositions(position,4); assert(not sites and why=='spawn_policy:in_player_view')
ProjectALife.SpawnPolicy=policy; ZombRandFloat,ZombRand=angle,random
local choose,search,begin,online=S.choosePlace,S.placeSearch,P.originalBegin,getOnlinePlayers
S.scene=nil; S.hello[T.player:getUsername()]=T.time
getOnlinePlayers=function() return T.list({T.player}) end
local g={x=1000,y=1000,members={{id='untouched'}},state='travel',route={{x=2000,y=1000}}}
local started=0
P.originalBegin=function(players,group)
    assert(not group.rendered and not S.planningCache)
    local player,path,plan=S.choosePlace(players,group)
    assert(player==T.player and #path==3 and plan.width==7)
    started=started+1; S.scene={id='started',phase='walk',uids={}}
    return true
end
local function completed(players)
    return true,players[1],{{x=1045,y=1000,z=0},{x=1045,y=1008,z=0},{x=1045,y=1016,z=0}},{width=7}
end
S.placeSearch=function(players,group,options,state)
    state.attempt=state.attempt+1
    assert(S.planningCache and S.safe({x=1045,y=1000,z=0},true))
    if state.attempt<5 then return false end
    return completed(players)
end
assert(S.begin({T.player},g,{variant='call'}))
assert(S.scene.phase=='planning' and g.rendered.kind=='planning')
assert(not S.begin({T.player},g,{variant='call'}))
S.sceneTick(); assert(S.scene.phase=='planning')
P.step(); assert(P.job and P.job.search.attempt==1 and not S.planningCache)
for i=1,4 do P.step() end
assert(not P.job and started==1 and S.scene.phase=='walk' and #g.members==1 and g.state=='travel')
assert(P.stats.yields>=4); S.scene=nil
local x=T.player.getX
assert(S.begin({T.player},g,{variant='call'})); T.player.getX=function() return 1100 end
P.step(); assert(not P.job and not g.rendered and not S.scene and started==1)
T.player.getX=x
assert(S.begin({T.player},g,{variant='call'})); getOnlinePlayers=function() return T.list({}) end
P.step(); assert(not P.job and not g.rendered and started==1)
getOnlinePlayers=function() return T.list({T.player}) end
assert(S.begin({T.player},g)); P.job.started=T.time-P.settings.maxMs-1; P.step()
assert(not P.job and not g.rendered and not S.scene)
assert(S.begin({T.player},g)); S.hello[T.player:getUsername()]=T.time-50000; P.step()
assert(not P.job and not g.rendered); S.hello[T.player:getUsername()]=T.time
assert(S.begin({T.player},g)); S.settings.enabled=false; P.step()
assert(not P.job and not g.rendered); S.settings.enabled=true
S.placeSearch=function() error('deliberate isolated planner error') end
assert(S.begin({T.player},g,{variant='call'})); P.step()
assert(not P.job and not g.rendered and not S.planningCache)
assert(S.begin({T.player},g,{variant='call'})); S.finish('disabled')
assert(not P.job and not g.rendered and not S.scene and g.state=='travel')
S.placeSearch=completed; P.originalBegin=function() error('isolated begin failure') end
assert(S.begin({T.player},g,{variant='call'})); P.step()
assert(S.choosePlace==choose and not P.job and not g.rendered)
-- Actual chooser advances one candidate per call; unloaded terrain is rejected.
S.placeSearch=search; T.unloaded=true
local state={playerIndex=1,attempt=0,checked=0,lastReason='no_route'}
local done=S.placeSearch({T.player},nil,{variant='call'},state)
assert(not done and state.attempt==1)
for i=2,45 do done=S.placeSearch({T.player},nil,{variant='call'},state) end
assert(done and not state.best); T.unloaded=false
-- Production wrapper chain: commit a planned route, asynchronous native spawn
-- callback, and cleanup. No substitute begin function in this integration.
P.originalBegin=begin; S.placeSearch=completed
local spawn,watch=ProjectALife.DebugService.spawnEncounter,ProjectALife.DebugService.watchGroup
local request,spawnCalls=nil,0
ProjectALife.DebugService.spawnEncounter=function(_,args) request=args; spawnCalls=spawnCalls+1; return true end
ProjectALife.DebugService.watchGroup=function(_,callback)
    local uids={}; for i=1,#request.profileIds do uids[i]='planner-native-'..spawnCalls..'-'..i end
    callback({ok=true,actorUids=uids}); return true
end
assert(S.begin({T.player},nil)); P.step()
assert(not P.job and S.scene and S.scene.phase~='planning' and #S.scene.uids>0 and spawnCalls>0)
S.finish('planner_test_cleanup'); assert(not S.scene)
-- Planning never grants immunity to protection changes before spawn.
local before=spawnCalls
assert(S.begin({T.player},nil)); T.unloaded=true; P.step()
assert(not P.job and not S.scene and spawnCalls==before); T.unloaded=false
ProjectALife.DebugService.spawnEncounter,ProjectALife.DebugService.watchGroup=spawn,watch
S.choosePlace,S.placeSearch,P.originalBegin,getOnlinePlayers=choose,search,begin,online
P.settings.enabled=oldEnabled; E.settings.enabled=oldExperience
