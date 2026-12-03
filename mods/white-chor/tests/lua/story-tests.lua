local C,H,W,S,T=GloomBoxWhiteChor,GloomBoxWhiteChor.stories,GloomBoxWhiteChor.world,GloomBoxWhiteChor.server,TEST
T.client=false
local g=W.store().groups[1]
g.members={}; g.visits=1; g.nextSchism=0; g.pendingSplit=nil
for _,p in ipairs({"gloombox_chor_preacher","gloombox_chor_novice","gloombox_chor_novice","gloombox_chor_novice","gloombox_chor_cleanser"}) do W.addMember(g,p) end
local story=H.prepare(g); assert(story.splitIds and story.doubtId)
local sc={id="stories",groupId=g.id,story=story,uids={},members={},phase="gather",created=T.time,at=T.time,
    route={{x=1000,y=1000,z=0},{x=1000,y=1000,z=0}},step=2}
local entries={}
for i,m in ipairs(g.members) do
    local uid="story-actor:"..i; local a={uid=uid,generation=1,profileId=m.profile,factionId=C.faction,lifecycle="active"}
    local b=T.body(1000,1000); b.md.ProjectALifeUID=uid
    T.records[uid]=a; ProjectALife.Watchdog.bindings[uid]={generation=1,shell=b}
    sc.uids[#sc.uids+1]=uid; entries[#entries+1]={actor=a,shell=b}
end
W.bind(g,sc); H.bind(sc); S.scene=sc
assert(story.leader and story.doubtUid)
assert(H.tick(sc,entries)); assert(not story.splitReady)
for uid in pairs(story.splitUids) do ProjectALife.Watchdog.bindings[uid].shell.getX=function() return 1018 end end
T.time=T.time+45001; assert(not H.tick(sc,entries) and story.splitReady)
local d=entries[1]; assert(H.control(sc,entries[2])) -- breakaway preacher
-- Reject forged rescue requests, stale generation, dead players, excessive distance.
local args={protocol=C.protocol,uid=story.doubtUid,generation=1}
assert(not H.rescue(T.player,{protocol=1,uid=story.leader,generation=1}))
assert(not H.rescue(T.player,{protocol=1,uid=story.doubtUid,generation=99}))
T.time=T.time+1501
T.player.getX=function() return 5000 end; assert(not H.rescue(T.player,args))
T.player.getX=function() return 1000 end; T.time=T.time+1501
assert(H.rescue(T.player,args)); assert(not H.rescue(T.player,args))
local novice
for _,e in ipairs(entries) do if e.actor.uid==story.doubtUid then novice=e end end
assert(novice and H.control(sc,novice) and not story.rescued)
T.time=T.time+30001
T.player.getX=function() return 1040 end; novice.shell.getX=function() return 1040 end
T.zombies={}
assert(H.control(sc,novice) and story.rescued and H.memory("tester").saved==1)
local saved=H.memory("tester").saved; H.control(sc,novice); assert(H.memory("tester").saved==saved)
for _,m in ipairs(g.members) do assert(m.id~=story.doubtId) end
-- Damage/death observer preserves original API results, scope and deduplication.
assert(H.install())
assert(ProjectALife.Health.onDamage(T.player,entries[1].shell,"torso",5,50,T.time,false)=="hit-result")
assert(H.memory("tester").attacks==1 and T.originalHit)
ProjectALife.Health.onDamage(T.player,entries[1].shell,"torso",5,50,T.time,false)
assert(H.memory("tester").attacks==1)
local kind,k,x,y,killer=ProjectALife.KillAttribution.resolve(entries[1].shell)
assert(kind=="player" and k=="tester" and x==10 and y==20 and killer==T.player)
assert(H.memory("tester").leaders==1)
-- Actual persistent split transfers IDs, never clones members.
local before=#W.store().groups; local total=0
for _,q in ipairs(W.store().groups) do total=total+#q.members end
H.finish(sc,"rite_complete"); assert(#W.store().groups==before+1)
local after,seen=0,{}
for _,q in ipairs(W.store().groups) do for _,m in ipairs(q.members) do assert(not seen[m.id]); seen[m.id]=true; after=after+1 end end
assert(after==total and #W.store().groups<=4)
-- Leader death only triggers panic once; missing/unowned body is not a death.
story.splitIds=nil; story.splitReady=nil; story.broken=nil; story.leaderKilled=nil; story.escape={}; story.people={}
T.records[story.leader].lifecycle="active"; H.tick(sc,entries); assert(not story.broken)
sc.members[entries[#entries].actor.uid]={fuse=T.time+1000}
T.records[story.leader].lifecycle="dead"; H.tick(sc,entries); assert(story.broken)
local fuseOwner=entries[#entries].actor.uid; assert(story.escape[fuseOwner])
assert(not sc.members[fuseOwner].fuse)
-- Bounded player memory and delayed aftermath, with no background damage.
for i=1,200 do H.memory("test-player:"..i,"saved") end
assert(#W.store().peopleOrder==128)
local blasts=T.blasts; T.hour=T.hour+7; H.rumor(); assert(T.blasts==blasts)
S.scene=nil; g.rendered=nil; T.player.getX=function() return 1000 end
T.client=true
