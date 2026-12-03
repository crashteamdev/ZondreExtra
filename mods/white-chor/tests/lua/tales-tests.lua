local C,F,W,H,S,T=GloomBoxWhiteChor,GloomBoxWhiteChor.tales,GloomBoxWhiteChor.world,GloomBoxWhiteChor.stories,GloomBoxWhiteChor.server,TEST
T.client=false
-- Stable traditions and night-only meetings; no day-only manipulation of the clock.
local oldClock=getGameTime
getGameTime=function() return {getWorldAgeHours=function() return T.hour end,getHour=function() return 12 end} end
local g=W.store().groups[1]; g.tradition="night"
assert(not F.canMeet(g)); g.tradition="silent"; assert(F.canMeet(g))
getGameTime=oldClock
-- A saved ID is retained exactly once, and its thanks wait for game time and rescuer.
g.members={}; W.addMember(g,"gloombox_chor_preacher"); W.addMember(g,"gloombox_chor_cleanser")
local uid="tale-leader"; local a={uid=uid,generation=1,lifecycle="active",profileId="gloombox_chor_preacher",factionId=C.faction}
local shell=T.body(1000,1000); shell.md.ProjectALifeUID=uid
T.records[uid]=a; ProjectALife.Watchdog.bindings[uid]={generation=1,shell=shell}
local sc={id="tales",groupId=g.id,uids={uid},members={},story={leader=uid,started=T.time,
    people={},escape={},seenHits={}},route={{x=1000,y=1000,z=0},{x=1000,y=1000,z=0}},step=2,phase="gather"}
g.rendered={scene=sc.id,bindings={[uid]=g.members[1].id}}; S.scene=sc
F.saved(sc,"previously-saved",T.player,"gloombox_chor_novice")
local v=F.voices()[#F.voices()]; local n=#F.voices()
F.saved(sc,"previously-saved",T.player,"gloombox_chor_novice"); assert(#F.voices()==n)
assert(not v.thanked)
T.hour=T.hour+13; T.time=T.time+10001; F.step(); assert(v.thanked)
local sent=v.thanked; F.step(); assert(v.thanked==sent)
-- Solo envoy: no background followers secretly materialised.
g.visits=3; g.pendingSplit=nil; g.nextEnvoy=0
local h={splitIds=nil}; F.prepare(g,h); assert(h.envoy)
assert(#F.cast(g,h)==1)
sc.story=h; h.leader=uid; h.started=T.time; g.rendered.bindings={[uid]=g.members[1].id}
local entries={{actor=a,shell=shell}}
F.bind(sc); assert(F.tick(sc,entries) and h.envoySaid)
-- Client cannot dictate a coordinate or impersonate another actor/generation.
H.memory("tester").attacks=0; H.memory("tester").kills=0; H.cooldowns.tester=nil
assert(not F.request(T.player,{protocol=1,uid="fake",generation=1,choice="relocate"}))
assert(not F.request(T.player,{protocol=1,uid=uid,generation=99,choice="relocate"}))
T.floor={hasModData=function() return false end,getSpriteName=function() return 'carpentry_02_56' end}
assert(not F.request(T.player,{protocol=1,uid=uid,generation=1,choice="relocate"})); T.floor=nil
T.time=T.time+1501
assert(F.request(T.player,{protocol=1,uid=uid,generation=1,choice="relocate",x=99999,y=99999}))
assert(h.relocation.x~=99999 and C.distance(h.relocation,sc.route[1])<=80)
local previousFinish=S.finish; local finished
S.finish=function(reason) finished=reason end
shell.getX=function() return h.relocation.x end; shell.getY=function() return h.relocation.y end
F.tick(sc,entries); assert(h.relocated and finished=="envoy_complete")
-- Refusal cancels the real fuse irreversibly for this scene; no fake blast is spawned.
local cleanser={uid="tale-cleanser",generation=1,lifecycle="active",profileId="gloombox_chor_cleanser",factionId=C.faction}
local body=T.body(1000,1000); local member={fuse=T.time-1}
sc.story={leader=uid,started=T.time,escape={},people={},seenHits={}}; sc.uids={uid,cleanser.uid}
local blasts=T.blasts
assert(F.refuse(sc,cleanser,body,member)); assert(member.fuse==nil and member.refused)
sc.members[cleanser.uid]=member
assert(not F.refuse(sc,cleanser,body,member) and T.blasts==blasts)
assert(F.control(sc,{actor=cleanser,shell=body}) and S.directives[cleanser.uid].phase=="hold")
-- Overwhelming crowd: only one convinced cleanser stays; escape fuses are cleared.
sc.story={leader=uid,started=T.time,escape={},people={},seenHits={}}
sc.route={{x=1000,y=1000,z=0},{x=1000,y=1000,z=0}}
sc.members[cleanser.uid]={fuse=T.time+6000}; sc.members[uid]={fuse=T.time+6000}
entries={{actor=a,shell=T.body(1000,1000)},{actor=cleanser,shell=body}}
T.zombies={}; for i=1,18 do T.zombies[i]=T.body(1000,1000) end
assert(not F.tick(sc,entries) and sc.story.overwhelmed)
assert(sc.story.escape[uid] and not sc.story.escape[cleanser.uid] and not sc.members[uid].fuse)
T.zombies={}
-- Reunion materialises the saved ID separately from the current roster.
v.returnHour=T.hour-1; v.status="free"; g.x,g.y=1000,1000; g.nextEnvoy=T.hour+100
h={}; F.prepare(g,h); assert(h.reunion==v and #F.cast(g,h)==2)
local voiceUid="returning-voice"; local va={uid=voiceUid,generation=1,lifecycle="active",profileId=v.profile,factionId=C.faction}
local vb=T.body(1000,1000); T.records[voiceUid]=va; ProjectALife.Watchdog.bindings[voiceUid]={generation=1,shell=vb}
sc.story=h; sc.uids={voiceUid,uid}; W.bind(g,sc); H.bind(sc)
assert(g.rendered.bindings[voiceUid]==v.id and v.status=="meeting" and v.attempts==1)
h.reunionChoice="letDecide"; h.started=T.time-76000
entries={{actor=a,shell=T.body(1000,1000)},{actor=va,shell=vb}}
ProjectALife.Watchdog.bindings[uid].shell=entries[1].shell
local oldSize=#g.members
assert(F.tick(sc,entries) and v.status=="returned" and #g.members==oldSize+1)
local found=0; for _,m in ipairs(g.members) do if m.id==v.id then found=found+1 end end; assert(found==1)
-- Protection/refusal keeps the person free; unbound is never declared dead.
v.status="meeting"; v.attempts=1; h.reunionChoice="protect"; h.returning=nil; h.started=T.time-76000
F.tick(sc,entries); assert(v.status=="free" and v.returnHour==T.hour+96)
v.status="meeting"; h.started=T.time; F.tick(sc,{entries[1]}); assert(v.status=="meeting")
va.lifecycle="dead"; F.tick(sc,{entries[1]}); assert(v.status=="dead")
-- Crossroads pause is bounded and does not cancel a saved escort.
sc.story={tradition="crossroads",leader=uid,escape={}}; sc.phase="walk"
entries={{actor=a,shell=T.body(1000,1000)}}
assert(F.pause(sc,entries)); T.time=T.time+8001; assert(not F.pause(sc,entries))
S.finish=previousFinish; S.scene=nil; g.rendered=nil; T.client=true
