local C,W,T=GloomBoxWhiteChor,GloomBoxWhiteChor.world,TEST
local D=W.demography
assert(D and W.settings.groupCap==52)
local key='GloomBoxWhiteChorWorld_v1'
T.data[key]={groups={},sequence=0,memberSequence=0,history={}}
local d=W.store()
-- Existing 18 identities, losses and history survive the one-off expansion.
local old={}
for i=1,3 do
    local g=D.community({id='a',x=1000+i*20,y=1000})
    g.losses=7
    for j=1,6 do W.addMember(g,W.recruitProfile(g)); old[g.members[j].id]=true end
end
assert(D.bootstrap({}) and D.population()==1000 and #d.groups==20)
local seen,retained={},0
for _,g in ipairs(d.groups) do
    assert(#g.members==50)
    for _,m in ipairs(g.members) do assert(not seen[m.id]); seen[m.id]=true; if old[m.id] then retained=retained+1 end end
end
assert(retained==18 and d.groups[1].losses==7)
local g=d.groups[1]; local lost=g.members[1].id
W.loss(g,lost,'test'); assert(D.population()==999)
D.bootstrap({}); assert(D.population()==999) -- never refill to initial 1000
for _,m in ipairs(g.members) do assert(m.id~=lost) end
-- Viable recruitment creates new identities; depleted pools/resources block it.
g.supplies=200; g.morale=0.8; g.influence=1
D.recruit(g,T.hour,{},{}); assert(#g.members==50 and D.population()==1000)
W.loss(g,g.members[1].id,'test'); g.supplies=0
D.recruit(g,T.hour,{},{}); assert(#g.members==49)
g.supplies=200; d.recruitmentPools[tostring(g.town)]={available=0,lastHour=T.hour}
D.recruit(g,T.hour,{},{}); assert(#g.members==49)
-- A daughter transfers identities instead of cloning or teleporting people.
g.influence=1; g.supplies=300
local count=D.population(); local ids={}; for _,m in ipairs(g.members) do ids[m.id]=true end
assert(D.found(g) and D.population()==count and #d.groups==21)
local child=d.groups[#d.groups]
assert(#child.members==10 and child.x==g.x and child.parentId==g.id)
local joined={}; for _,m in ipairs(g.members) do assert(ids[m.id]); joined[m.id]=true end
for _,m in ipairs(child.members) do assert(ids[m.id] and not joined[m.id]); joined[m.id]=true end
-- Far starvation/rites/departures reduce population, while nearby scenes are exempt.
g.nextMortality=T.hour; g.nextFounding=T.hour+1000; g.supplies=0; g.morale=0
D.nextTick=0; count=#g.members; D.step({},{}); assert(#g.members<count)
child.nextMortality=T.hour; child.supplies=0; child.morale=0; child.nextFounding=T.hour+1000
D.nextTick=0; count=#child.members; D.step({T.body(child.x,child.y)},{}); assert(#child.members==count)
-- Empty communities go extinct and cannot spontaneously recruit a new leader.
child.members={}; D.nextTick=0; D.step({},{}); assert(#d.extinctGroups>0)
count=D.population(); D.bootstrap({}); assert(D.population()==count)
-- Fresh worlds also start with exactly 1000, regardless of available town count.
T.data[key]={groups={},sequence=0,memberSequence=0,history={}}
assert(D.bootstrap({}) and D.population()==1000 and #W.store().groups==20)
