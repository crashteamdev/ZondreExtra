local C,T,A=GloomBoxWhiteChor,TEST,ProjectALife
local U,W,E,D=C.city,C.world,C.society,C.defense
assert(U.installed); local step=W.step; C.installCity(); assert(step==W.step)
local world=W.store(); local oldCity,oldGroups,oldSites=world.city,world.groups,E.store().shelters
local pass,path,accessible,found,bag,public=U.passable,C.experience.pathClear,E.accessible,E.found,E.bag,E.publicSquare
local grid=getCell().getGridSquare; local cell=getCell(); local cellGetter=getCell
-- Native policy permits a public interior, but not a claimed/safehouse building.
local houses=SafeHouse.getSafeHouse; local people=C.recruitment.store().people
C.recruitment.store().people={}; SafeHouse.getSafeHouse=function() return nil end
local q={getBuildingDef=function() return {} end}
getCell=function() return {getGridSquare=function() return q end} end
local walk=C.experience.walkable; C.experience.walkable=function() return true end
E.publicSquare=function() return true end
assert(U.passable({x=0,y=0,z=0}),'Public interiors must not use outdoor-only blast policy')
SafeHouse.getSafeHouse=function() return {} end; assert(not U.passable({x=0,y=0,z=0}))
SafeHouse.getSafeHouse=function() return nil end; E.publicSquare=function() return false end
assert(not U.passable({x=0,y=0,z=0}))
C.experience.walkable=walk; E.publicSquare=public; SafeHouse.getSafeHouse=houses
C.recruitment.store().people=people; getCell=cellGetter
-- Bounded route planner: detour around a real edge, no implicit teleport through a wall.
U.passable=function(p) return math.abs(p.y)<=3 end
C.experience.pathClear=function(a,b)
    return not ((a.x==4 and b.x==5 or a.x==5 and b.x==4) and a.y==0 and b.y==0)
end
local route
assert(U.route({x=0,y=0,z=0},{x=10,y=0,z=0},function(p) route=p end))
assert(not U.route({x=0,y=0,z=0},{x=1,y=0,z=0},function() end),'One bounded job at a time')
for i=1,100 do if not U.job then break end; local before=U.job.count; U.routeStep(); if U.job then assert(U.job.count-before<=U.settings.routeBudget*4) end end
assert(route and #route>11 and not U.job)
for i=2,#route do assert(C.distance(route[i-1],route[i])==1 and C.experience.pathClear(route[i-1],route[i])) end
-- Never establish an unloaded route; bounded unsuccessful search returns no route.
U.passable=function(p) return p.x~=5 end; route='pending'
assert(U.route({x=0,y=0,z=0},{x=10,y=0,z=0},function(p) route=p end))
for i=1,200 do if not U.job then break end; U.routeStep() end
assert(route==nil and not U.job)
U.passable=function() return true end; C.experience.pathClear=function() return true end
route=nil; assert(U.route({x=0,y=0,z=0},{x=180,y=0,z=0},function(p) route=p end))
for i=1,100 do if not U.job then break end; U.routeStep() end
assert(route and #route==181,'Long links do not use the 64-cell straight path API')
-- Changes during the route search are checked again before granting connectivity.
route='pending'; U.route({x=0,y=0,z=0},{x=10,y=0,z=0},function(p) route=p end)
U.routeStep(); assert(U.job.path); U.passable=function(p) return p.x~=5 end
U.routeStep(); assert(route==nil)
U.passable=function() return true end
local parent={id='city-parent',town='town-test',x=0,y=0,z=0,members={},supplies=200,morale=0.8,doctrine='purity'}
for i=1,40 do parent.members[i]={id='city-member-'..i,profile=i%12==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
parent.rendered={bindings={['resident']='city-member-1',['guard']='city-member-2'}}
local root={id='city-root',groupId=parent.id,x=0,y=0,z=0,status='open',city=true,cityState='controlled',control=1}
world.groups={parent}; E.store().shelters={root}
world.city={version=1,root=root.id,center={x=0,y=0,z=0},nodes={root.id},links={},nextGrowth=0}
E.accessible=function() return true end
local before=world.sequence; local population=W.demography.population()
local selected=U.chooseMembers(parent); assert(#selected==10)
for _,m in ipairs(selected) do assert(m.id~='city-member-1' and m.id~='city-member-2') end
E.found=function() return false end
assert(not U.expand(parent,root,{x=180,y=0,z=0},{{x=0,y=0,z=0}},{T.player}))
assert(world.sequence==before and #world.groups==1 and #parent.members==40 and parent.supplies==200)
E.found=function(child,p,players,city)
    assert(city and child.doctrine=='purity')
    local s={id='city-child',groupId=child.id,x=p.x,y=p.y,z=0,status='open'}
    E.store().shelters[#E.store().shelters+1]=s; D.settle(child,s); child.supplies=child.supplies-10
    return true
end
assert(U.expand(parent,root,{x=180,y=0,z=0},{{x=0,y=0,z=0},{x=180,y=0,z=0}},{T.player}))
local child=world.groups[2]; local childSite=E.store().shelters[2]
assert(W.demography.population()==population and #parent.members==30 and #child.members==10)
assert(parent.supplies==160 and child.supplies==30 and world.sequence==before+1)
local ids={}; for _,g in ipairs(world.groups) do for _,m in ipairs(g.members) do assert(not ids[m.id]); ids[m.id]=true end end
assert(parent.rendered.bindings.resident=='city-member-1')
assert(U.connected()[childSite.id] and U.protected({x=180,y=0,z=0}))
local link=U.store().links[1]; local reserve=parent.supplies+child.supplies
childSite.cityState='outpost'; link.nextSupply=0; U.supply(link)
assert(parent.supplies+child.supplies==reserve and child.supplies==40,'Strategic logistics conserve reserves')
local supplied=child.supplies; U.supply(link); assert(child.supplies==supplied,'Supply cooldown prevents duplication')
link.untilHour=T.hour-1; assert(not U.connected()[childSite.id] and not U.protected({x=180,y=0,z=0}))
link.nextSupply=0; U.supply(link); assert(child.supplies==supplied)
-- Observe actual guard bindings. Unknown/unloaded areas do not gain control.
E.bag=function() return {getInventory=function() return {getItems=function() return T.list({{getFullType=function() return 'Base.TinnedBeans' end}}) end} end} end
E.publicSquare=function() return true end
getCell=function() return {getGridSquare=function() return T.square end,getZombieList=function() return T.list(T.zombies) end} end
local base={site=root,group=parent,ready=true,bindings={},attackers={}}; D.active[root.id]=base
for i=1,2 do
    local uid='city-guard-'..i; T.records[uid]={uid=uid,factionId=C.faction,profileId='gloombox_chor_guard',generation=1,lifecycle='active'}
    A.Watchdog.bindings[uid]={generation=1,shell=T.body(0,0)}; base.bindings[uid]='city-member-'..i
end
root.control=0; root.observedHour=T.hour-1; T.zombies={}; U.observe(root)
assert(root.cityState=='outpost' and root.control==0.08)
for i=1,8 do T.hour=T.hour+1; U.observe(root) end
assert(root.cityState=='controlled' and root.control>=0.6)
-- Patrol targets remain local and collision-checked; combat does not become a city-wide hunt.
local actor=T.records['city-guard-1']; local shell=A.Watchdog.bindings[actor.uid].shell
assert(C.distance(U.patrol(base,actor,shell),root)==8)
local K=C.client
local directive={protocol=C.protocol,uid=actor.uid,generation=actor.generation,phase='guard',sequence=5000,leaseMs=15000,
    target={x=8,y=0,z=0},defense={kind='none',anchor={x=0,y=0,z=0}}}
assert(C.validDirective(directive)); K.receive(C.module,'directive',directive); K.control(actor,shell,T.time)
assert(T.goal.x==8 and T.goal.y==0,'Client actually follows the rotated post')
directive.sequence=5001; directive.target={x=80,y=0,z=0}
K.receive(C.module,'directive',directive); K.control(actor,shell,T.time)
assert(not K.walks[actor.uid],'A remote patrol target cannot bypass the local leash')
C.experience.pathClear=function() return false end
assert(U.patrol(base,actor,shell)==root); C.experience.pathClear=function() return true end
local z=T.body(0,0); T.zombies={z,z,z}; T.hour=T.hour+1; U.observe(root)
assert(root.cityState=='contested' and root.control<0.72)
T.zombies={}; getCell=function() return {getGridSquare=function() return nil end,getZombieList=function() return T.list({}) end} end
local control=root.control; T.hour=T.hour+24; U.observe(root)
assert(root.cityState=='unknown' and root.control==control and not root.unsupportedSince)
-- A long sampling gap is not evidence of 48 continuously observed unsafe hours.
getCell=function() return {getGridSquare=function() return T.square end,getZombieList=function() return T.list({}) end} end
local stocked=E.bag; E.bag=function() return nil end
root.unsupportedHours=47; T.hour=T.hour+100; U.observe(root)
assert(root.status=='open' and root.unsupportedHours==0)
for i=1,48 do T.hour=T.hour+1; U.observe(root) end
assert(root.status=='abandoned' and root.cityState=='lost')
root.status='open'; E.bag=stocked
getCell=cellGetter; E.publicSquare=function() return false end; U.observe(root)
assert(root.status=='abandoned' and root.cityState=='lost' and not U.connected()[childSite.id])
-- A surviving colony becomes the new center. Restart recovery never duplicates a roster.
E.publicSquare=function() return true end; U.nextTick=0; U.nextObservation=T.hour+100
U.step({T.player}); assert(U.store().root==childSite.id and U.connected()[childSite.id])
assert(W.demography.population()==population)
-- No-player calls discard temporary route jobs and leave persistent city state unchanged.
U.job={}; U.step({}); assert(not U.job)
-- Real founding path: purity branches can colonize, abandoned records do not fill the cap.
local itemFactory=instanceItem; instanceItem=T.societyItemFactory
getCell=function() return {getGridSquare=function() return {AddWorldInventoryItem=function(_,item) return item end} end} end
E.store().shelters={}; for i=1,12 do E.store().shelters[i]={id='chor-shelter:'..i,status='abandoned',x=-10000-i*200,y=0,z=0} end
local prepared=W.demography.community({id='town-test',x=1000,y=0},'city-native-found',true)
prepared.members=selected; prepared.supplies=40; prepared.doctrine='purity'
local serial=world.sequence; local groups=#world.groups
assert(not found(prepared,{x=1000,y=0,z=0},{T.player}))
assert(found(prepared,{x=1000,y=0,z=0},{T.player},true))
assert(prepared.homeSite and prepared.supplies==30 and #E.store().shelters==13)
assert(world.sequence==serial and #world.groups==groups,'Prepared community is committed only by caller')
instanceItem=itemFactory; getCell=cellGetter
U.passable,C.experience.pathClear,E.accessible,E.found,E.bag,E.publicSquare=pass,path,accessible,found,bag,public
world.city,world.groups=oldCity,oldGroups; E.store().shelters=oldSites
D.active[root.id]=nil; T.zombies={}
