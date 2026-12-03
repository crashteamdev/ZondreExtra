local C,W,S,T=GloomBoxWhiteChor,GloomBoxWhiteChor.world,GloomBoxWhiteChor.server,TEST
assert(W.presenceInstalled and S.settings.minGapHours==8)
local step,begin=W.step,S.begin
C.installPresence(); assert(step==W.step and begin==S.begin)
local d=W.store(); local g=d.groups[1]
g.x,g.y=1000,1000; g.nextPatrol=0; g.nextScene=T.hour+20
S.scene=nil; S.hello.tester=T.time
local callback,cast
ProjectALife.DebugService.spawnEncounter=function(_,args) cast=args.profileIds; return true end
ProjectALife.DebugService.watchGroup=function(_,fn) callback=fn; return true end
local population=W.demography.population(); local sequence=d.memberSequence
local majorHour=S.store().nextHour; local nextScene=g.nextScene
T.radio=false; local noise=T.noise or 0; local blasts=T.blasts or 0
assert(S.beginPatrol({T.player},g))
assert(#cast>=3 and #cast<=5 and S.scene.variant=='patrol' and not S.scene.story)
local roster=S.scene.roster; local ids={}
for i,p in ipairs(cast) do
    assert(p~='gloombox_chor_cleanser')
    local uid='patrol-test:'..i; ids[#ids+1]=uid
    T.records[uid]={uid=uid,generation=1,profileId=p,factionId=C.faction,lifecycle='active'}
    ProjectALife.Watchdog.bindings[uid]={generation=1,shell=T.body(1050,1050)}
end
callback({ok=true,actorUids=ids})
assert(not T.radio and S.store().nextHour==majorHour)
local rosterIDs={}; for _,m in ipairs(roster) do rosterIDs[m.id]=true end
for _,id in pairs(g.rendered.bindings) do assert(rosterIDs[id]) end
local lost=g.rendered.bindings[ids[1]]; T.records[ids[1]].lifecycle='dead'
S.sceneTick(); W.capture(g)
assert(W.demography.population()==population-1 and d.memberSequence==sequence)
for _,m in ipairs(g.members) do assert(m.id~=lost) end
-- A patrol can only walk, never gather, arm or explode.
assert(S.scene.phase=='walk' and (T.noise or 0)==noise and (T.blasts or 0)==blasts)
S.finish('patrol_complete')
assert(not g.rendered and g.x==1000 and g.y==1000 and g.nextScene==nextScene)
assert(S.store().nextHour==majorHour and g.nextPatrol>T.hour)
-- Reservation prevents another encounter, and partial failures do not fabricate deaths.
g.nextPatrol=0; assert(S.beginPatrol({T.player},g)); assert(not S.beginPatrol({T.player},g))
population=W.demography.population(); callback({ok=false,actorUids={}})
assert(not S.scene and not g.rendered and W.demography.population()==population)
assert(W.plan(g,{})); assert(g.destination=='b' and g.route[#g.route].x==4000)
-- Hostile town destinations remain excluded.
assert(W.plan(g,{{x=4000,y=1000}})); assert(g.destination~='b')
-- Ritual cadence is independent of patrol sequence increments.
g.nextPatrol=0; S.store().sequence=0; d.nextProcession=T.hour+60
assert(S.begin({T.player},g)); assert(S.scene.variant=='vigil')
callback({ok=false,actorUids={}})
S.store().sequence=0; d.nextProcession=T.hour-1
assert(S.begin({T.player},g)); assert(S.scene.variant=='procession' and d.nextProcession>=T.hour+24)
callback({ok=false,actorUids={}})
-- No players: no bodies or hidden patrol identity creation.
sequence=d.memberSequence; local savedBegin=S.beginPatrol
S.beginPatrol=function() error('Patrol without players') end
W.step({}); assert(sequence==d.memberSequence)
S.beginPatrol=savedBegin
