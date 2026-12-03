local C,W,S,T=GloomBoxWhiteChor,GloomBoxWhiteChor.world,GloomBoxWhiteChor.server,TEST
T.client=false
ProjectALife.RoadGraph={towns={"a","b","c"},nodes={a={x=1000,y=1000},b={x=4000,y=1000},c={x=8000,y=1000}},
    nearest=function(x,y,kind) return x<2500 and "a" or x<6000 and "b" or "c" end,
    route=function(a,b) return {a,b} end,displayName=function(id) return id end}
W.seed({T.player})
local d=W.store(); assert(#d.groups==3 and #d.groups[1].members==50)
local g=d.groups[1]; local count=d.memberSequence
W.seed({T.player}); assert(#d.groups==3 and count==d.memberSequence)
assert(W.select({T.player})==nil)
T.hour=T.hour+2; assert(W.select({T.player})==g)
-- No loaded chunks, spawning, item factory, or damage are needed for travel.
local before=T.blasts
assert(W.plan(g,{})); local start=g.x
W.travel(g,150); assert(g.x>start and T.blasts==before)
local midpoint=g.x; W.travel(g,150); assert(g.x>midpoint and g.state=="travel")
-- Bound identities are matched by profile, not asynchronous callback order.
g.x,g.y=1000,1000
local uid="persistent-cleanser"
T.records[uid]={uid=uid,generation=1,profileId="gloombox_chor_cleanser",factionId=C.faction,lifecycle="active"}
local scene={id="persistent",uids={uid},route={{x=1040,y=1000,z=0}}}
W.bind(g,scene); local person=g.rendered.bindings[uid]; assert(person)
local size=#g.members
T.records[uid].lifecycle="dead"; W.capture(g); assert(#g.members==size-1)
W.capture(g); assert(#g.members==size-1) -- losses idempotent
W.finish(scene,"rite_complete"); assert(not g.rendered and g.x==1040 and g.visits==1)
for _,m in ipairs(g.members) do assert(m.id~=person) end
-- Missing registry entries/ownership are not evidence of death on restart.
T.records[uid]=nil; g.rendered={bindings={["missing-body"]=g.members[1].id}}
size=#g.members; W.recover(); assert(#g.members==size and not g.rendered)
-- Recruitment is bounded and never revives the lost identity.
T.hour=T.hour+49; g.nextRecruit=T.hour-1
g.untilHour=T.hour+10; g.nextConflict=T.hour+10
W.step({T.player}); assert(#g.members==size+1)
for _,m in ipairs(g.members) do assert(m.id~=person) end
local members=d.memberSequence
W.step({T.player}); assert(d.memberSequence==members) -- not on every tick
-- Live/reserved scenes do not move or recruit in parallel.
g.rendered={bindings={}}; g.nextRecruit=T.hour-1; g.lastHour=T.hour-2; local x=g.x
size=#g.members; W.step({T.player}); assert(g.x==x and #g.members==size)
g.rendered=nil
-- Real server scene integration reserves the roster and binds unordered outcomes.
S.hello.tester=T.time; g.nextScene=T.hour-1; g.x,g.y=1000,1000
local callback,cast
ProjectALife.DebugService.spawnEncounter=function(_,args)
    cast=args.profileIds; return true
end
ProjectALife.DebugService.watchGroup=function(_,fn) callback=fn; return true end
assert(S.begin({T.player},g) and g.rendered and #cast<=8)
local ids={}
local total=0
while S.scene and S.scene.phase=="spawning" do
    local batchIds={}
    for i,p in ipairs(cast) do
        total=total+1; local id="world-scene:"..total
        T.records[id]={uid=id,generation=1,profileId=p,factionId=C.faction,lifecycle="active"}
        table.insert(ids,1,id); table.insert(batchIds,1,id)
    end
    callback({ok=true,actorUids=batchIds})
end
assert(S.scene.groupId==g.id)
local identities={}
for uid,id in pairs(g.rendered.bindings) do assert(not identities[id]); identities[id]=true end
assert(#S.scene.uids==#g.members)
size=#g.members
T.records[ids[1]].lifecycle="dead"
S.finish("test_world_departure"); assert(not g.rendered and #g.members==size-1)
g.nextScene=T.hour-1
assert(S.begin({T.player},g))
size=#g.members
callback({ok=false,actorUids={}})
assert(not S.scene and not g.rendered and #g.members==size)
-- Hostile ledger is read-only, losses only away from every player.
local enemy={id="foreign",factionId="hostile",state="offline",x=g.x,y=g.y,members={{id="enemy-member"}}}
ProjectALife.SquadLedger={ids=function() return {"foreign"} end,peek=function() return enemy end}
ProjectALife.Relations={hostile=function(a,b) return a.factionId~=b.factionId end}
g.nextConflict=T.hour-1; g.nextRecruit=T.hour+48
size=#g.members; W.step({T.player}); assert(#g.members==size)
local far=T.body(30000,30000); g.nextConflict=T.hour-1
W.step({far}); assert(#g.members==size-1 and #enemy.members==1)
local after=#g.members; W.step({far}); assert(#g.members==after)
assert(T.blasts==before)
-- Bounded history and permanent empty groups (no instant refill).
for i=1,100 do W.note(g,"test","bounded") end
assert(#d.history==40)
g.members={}; g.nextRecruit=T.hour+48; W.step({far}); assert(#g.members==0)
g.nextRecruit=T.hour-1; W.step({far}); assert(#g.members==3 and g.members[1].profile=="gloombox_chor_preacher")
-- Existing tiny groups are not refilled by target migration or by every tick.
g.populationPolicy=nil; g.targetSize=nil; g.nextRecruit=T.hour+48
g.nextConflict=T.hour+1000; g.untilHour=T.hour+1000; g.state="rest"
local oldIds={}; for _,m in ipairs(g.members) do oldIds[m.id]=true end
W.step({far}); assert(#g.members==3 and g.targetSize==50 and g.nextRecruit==T.hour+24)
for _,m in ipairs(g.members) do assert(oldIds[m.id]) end
T.hour=T.hour+24; W.step({far}); assert(#g.members==6)
W.step({far}); assert(#g.members==6)
T.client=true
