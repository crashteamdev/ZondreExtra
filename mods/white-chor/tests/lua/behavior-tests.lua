local C,T=GloomBoxWhiteChor,TEST
local H,E,R,S,W=C.stories,C.society,C.recruitment,C.server,C.world
local p=T.player; local g=W.store().groups[1]
local factory=instanceItem; instanceItem=T.societyItemFactory
local memory=H.memory(p); memory.attacks=0; memory.kills=0; memory.leaders=0; memory.lastAttack=nil; memory.attackRun=nil
S.scene=nil
-- A single hit times out; donations do not rewrite the attack timestamp.
H.memory(p,'attacks'); assert(H.distrust(p))
local hitHour=memory.lastAttack; T.hour=T.hour+49; H.memory(p,'supported')
assert(memory.lastAttack==hitHour and not H.distrust(p))
H.memory(p,'attacks'); H.memory(p,'attacks'); T.hour=T.hour+49; assert(H.distrust(p))
T.hour=T.hour+120; assert(not H.distrust(p))
H.memory(p,'kills'); T.hour=T.hour+1000; assert(H.distrust(p))
memory.kills=0; memory.attacks=0; memory.leaders=0
-- Old memories migrate without erasing factual totals or resetting on unrelated facts.
memory.attacks=1; memory.lastAttack=nil; memory.hour=T.hour-50
H.memory(p,'supported'); assert(not H.distrust(p) and memory.attacks==1)
memory.attacks=0
-- Native callbacks for one hit deduplicate, later hits on the same NPC still count.
S.scene={groupId=g.id,uids={'observed-actor'},story={seenHits={}}}
H.observe('attacks',p,'observed-actor'); local hits=memory.attacks
H.observe('attacks',p,'observed-actor'); assert(memory.attacks==hits)
T.time=T.time+3001; H.observe('attacks',p,'observed-actor'); assert(memory.attacks==hits+1)
S.scene=nil; memory.attacks=0
-- Context letters reflect local (not omniscient global) event memory and membership.
g.doctrine='mercy'; g.knowledge=nil; g.knowledgeOrder=nil
local person=R.person(p); person.joined=false
E.record(g,p,'supported'); local n=R.letter(g,person,'home'); assert(n.page:find('Твой припас дошёл',1,true))
E.record(g,p,'exposed'); n=R.letter(g,person,'home'); assert(n.page:find('Мы признаём',1,true))
g.doctrine='purity'; n=R.letter(g,person,'home'); assert(n.page:find('молчат от стыда',1,true))
person.joined=true; n=R.letter(g,person,'world')
assert((n.md.WhiteChorLetterStage=='devotion' or n.md.WhiteChorLetterStage=='return_to_faith') and n.md.WhiteChorWrittenHour==T.hour)
local written=n.page; g.x=g.x+500; assert(n.page==written and n.page:find('не обещание сегодняшней встречи',1,true))
person.joined=false
-- Visit results persist with a bounded history and change approach/time, not positions.
local visitor={encounters=0,visitFailures=0}
R.completeVisit(visitor,'owner_returned',false); assert(visitor.visitPhase and visitor.ownerReturns==1)
R.completeVisit(visitor,'visit_unreachable',false); R.completeVisit(visitor,'visit_unreachable',false)
local target,outside=R.visitTarget(visitor,{x=1000,y=1000,z=0},p)
assert(outside and C.distance(target,{x=1000,y=1000,z=0})>=6)
R.completeVisit(visitor,'visit_left_outside',true)
assert(visitor.encounters==1 and visitor.nextVisit==T.hour+72)
for i=1,8 do R.completeVisit(visitor,'visit_unreachable',false) end
assert(#visitor.visitHistory==4 and visitor.visitFailures==4)
-- Reports distinguish depleted stock, unobserved stock, and abandoned sites.
local shelters=E.store().shelters; local bag=instanceItem('Base.Bag_DuffelBag')
local site={id='behavior-site',groupId=g.id,status='open',x=g.x,y=g.y,z=0}
bag.md.WhiteChorShelter=site.id; E.store().shelters={site}
local objects=T.square.getWorldObjects
T.square.getWorldObjects=function() return T.list({{getItem=function() return bag end}}) end
assert(E.shelterReport(g):find('остался без еды',1,true))
bag:getInventory():AddItem(instanceItem('Base.TinnedBeans')); assert(E.shelterReport(g):find('Еда пока осталась',1,true))
T.square.getWorldObjects=function() return T.list({}) end
assert(E.shelterReport(g):find('не проверены',1,true))
site.status='abandoned'; assert(E.shelterReport(g):find('больше не обслуживается',1,true))
local text=E.newsText(g,p); assert(not text:find('%%') and not text:find('Отношение к тебе:',1,true))
assert(type(E.diagnostics(g,p).score)=='number')
E.store().shelters=shelters; T.square.getWorldObjects=objects
-- Whole-group narrowing, stable widening, gradual compaction after losses.
local safe=S.safe; S.safe=function(point) return math.abs(point.y-1100)<=2 end
local scene={uids={},route={{x=1090,y=1100,z=0},{x=1100,y=1100,z=0}},step=2}
local actors={}
for i=1,8 do
    local uid='behavior-actor:'..i; scene.uids[i]=uid
    actors[i]={actor={uid=uid,factionId=C.faction,profileId=i==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'},shell=T.body(1100,1100)}
end
S.updateFormation(scene,actors); assert(scene.formation.width==3 and not scene.formation.blocked)
local uid=actors[4].actor.uid; local previous=C.copy(scene.formation.smooth[uid])
table.remove(actors,3); T.time=T.time+1000; S.updateFormation(scene,actors)
assert(scene.formation.index[uid]==3 and #scene.formation.order==7)
assert(C.distance(previous,scene.formation.smooth[uid])<=2.001)
local positions={}; for _,point in pairs(scene.formation.goals) do
    local id=point.x..':'..point.y; assert(not positions[id]); positions[id]=true
end
S.safe=function() return true end
S.updateFormation(scene,actors); assert(scene.formation.width==3)
T.time=T.time+7000; S.updateFormation(scene,actors); assert(scene.formation.width==7)
actors[2].shell=T.body(5000,5000)
S.updateFormation(scene,actors); T.time=T.time+11000; S.updateFormation(scene,actors)
assert(scene.formation.order[#scene.formation.order]==actors[2].actor.uid)
S.safe=function() return false end; S.updateFormation(scene,actors); assert(scene.formation.blocked)
S.safe=safe; instanceItem=factory
