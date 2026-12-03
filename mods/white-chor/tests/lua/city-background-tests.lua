local C,T=GloomBoxWhiteChor,TEST
local F,W,U,E,B=C.cityBackground,C.world,C.city,C.society,C.background
local oldResupplyEnabled=C.resupply.settings.enabled
C.resupply.settings.enabled=false -- isolate legacy city/cargo conservation from autonomous dispatch
local world=W.store(); local oldCity,oldGroups,oldSites,oldBg=world.city,world.groups,E.store().shelters,world.background
local oldHour,cell,ready,accessible,bag,factory,meta,houses=T.hour,getCell,C.server.clientsReady,E.accessible,E.bag,instanceItem,getWorld,SafeHouse.getSafehouseList
local oldScan=F.scan
local people,hostiles=C.recruitment.store().people,W.hostiles
C.recruitment.store().people={}; W.hostiles=function() return {} end
local function group(id,x,n,supplies)
    local g={id=id,name=id,town='test-town',x=x,y=1000,z=0,members={},supplies=supplies,morale=0.8,doctrine='purity'}
    for i=1,n do g.members[i]={id=id..':'..i,profile=i%12==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
    return g
end
local root={id='sim-root',groupId='sim-parent',x=1000,y=1000,z=0,status='open',city=true,settled=true,control=0,cityState='unknown'}
local parent=group(root.groupId,1000,40,200); parent.homeSite=root.id
local childSite={id='sim-other',groupId='sim-other-group',x=1180,y=1000,z=0,status='open',settled=true}
local other=group(childSite.groupId,1180,10,20); other.homeSite=childSite.id
world.groups={parent,other}; E.store().shelters={root,childSite}
world.city={root=root.id,center=root,nodes={root.id},links={},nextGrowth=0}
world.background={hours=0,plans={},history={}}
getCell=function() return {getGridSquare=function() return nil end} end
SafeHouse.getSafehouseList=function() return T.list({}) end
getWorld=nil -- no metadata needed to join an existing authorized site
C.server.clientsReady=function() return true end
local population=W.demography.population()
F.step({}); local d=F.store(); local baseline=d.at
T.hour=T.hour+15; F.step({})
assert(root.virtualState=='controlled' and root.virtualControl>=0.599999,
    tostring(root.virtualState)..':'..tostring(root.virtualControl)..':protected='..tostring(F.protected(root))..':enemies='..#W.hostiles())
assert(root.cityState=='unknown' and root.control==0,'Strategic control is not native observation')
T.hour=T.hour+9; F.step({})
assert(#U.store().nodes==2 and #U.store().links==1 and childSite.city)
local link=U.store().links[1]
assert(link.untilHour==0 and not link.path and not U.connected()[childSite.id])
assert(F.connected(d.at)[childSite.id],'Strategic connection must not grant collision-free physical routes')
-- Virtual cargo has a travel time, no items, and exactly conserves the reserved supplies.
local reserve=parent.supplies+other.supplies
F.logistics({},d.at); assert(#d.journeys==1)
local cargo=d.journeys[1]; local held=cargo.amount
assert(parent.supplies+other.supplies+held==reserve and other.supplies==20)
assert(F.hasCargo(link) and not C.caravans.start(link),'Physical caravan must not duplicate a reserved logical journey')
d.journeys=C.copy(d.journeys); cargo=d.journeys[1]
assert(cargo.amount==held and cargo.state=='travelling','Saved journey resumes with the same escrow, no second debit')
F.logistics({},cargo.arrives); assert(#d.journeys==0 and other.supplies==20+held)
assert(parent.supplies+other.supplies==reserve)
F.finishCargo(cargo,'replay',false,cargo.arrives); assert(parent.supplies+other.supplies==reserve)
F.logistics({},cargo.arrives); assert(parent.supplies+other.supplies==reserve,'No replay delivery')
other.supplies=other.supplies-10; reserve=reserve-10
link.nextStrategicSupply=0; F.logistics({},cargo.arrives)
assert(#d.journeys==1); local reserved=d.journeys[1].amount
link.strategicBlocked=true; F.logistics({},cargo.arrives+1)
assert(#d.journeys==0 and parent.supplies+other.supplies==reserve,'Failed route refunds reserved cargo once')
F.logistics({},cargo.arrives+2); assert(parent.supplies+other.supplies==reserve)
assert(not F.connected(d.at)[childSite.id])
link.strategicBlocked=false
other.supplies=other.supplies-10; reserve=reserve-10; link.nextStrategicSupply=0
F.logistics({},cargo.arrives+3); assert(#d.journeys==1)
local caravanEnabled=C.caravans.settings.enabled; C.caravans.settings.enabled=false
F.logistics({},cargo.arrives+4); assert(#d.journeys==0 and parent.supplies+other.supplies==reserve)
C.caravans.settings.enabled=caravanEnabled
-- Live presence has priority: no off-screen control or supply commits to a loaded base.
getCell=function() return {getGridSquare=function() return T.square end} end
root.control=0.1; root.cityState='contested'
F.observe(root,{T.player},{},d.at); assert(root.virtualControl==0.1 and root.virtualState=='contested')
assert(not F.offscreen(root,{T.player}))
getCell=function() return {getGridSquare=function() return nil end} end
F.observe(root,{},{{x=root.x,y=root.y,z=0}},d.at+1)
assert(root.virtualState=='contested' and root.virtualControl<0.1)
-- No reset/refill on restore; large jumps are capped and backwards clocks do not replay.
root.virtualControl=0; root.virtualUnsupported=0; parent.supplies=200
d.nextGrowth=math.huge
T.hour=T.hour+1000; F.step({})
assert(root.virtualControl<=0.961 and d.at==T.hour)
local before=root.virtualControl; T.hour=T.hour-100; F.step({}); assert(root.virtualControl==before)
-- Paused-clock subsistence is bounded and never double-counts native game time.
local supply=parent.supplies; local bgHours=B.store().hours
F.economy({},0,{}); assert(parent.supplies==supply)
root.virtualForagePool=0
B.store().hours=bgHours+2; F.step({})
assert(math.abs(parent.supplies-(supply-#parent.members*0.3))<0.001)
supply=parent.supplies; F.step({}); assert(parent.supplies==supply)
root.virtualForagePool=10
F.economy({},2,{}); assert(root.virtualForagePool==0)
supply=parent.supplies; F.economy({},2,{}); assert(parent.supplies<supply,'Exhausted regional pool does not refill')
-- Reserve a public metadata site: move identities, don't create people or native caches.
T.hour=T.hour+100; root.virtualState='controlled'; parent.supplies=200
E.store().shelters={root}; world.groups={parent}; U.store().nodes={root.id}; U.store().links={}
local n=#parent.members; local supplies=parent.supplies; local seq=world.sequence
local limit=E.settings.maxShelters; E.settings.maxShelters=0
assert(not F.reserve(parent,root,{x=1180,y=1000,z=0,room='office'},{},d.at))
E.settings.maxShelters=limit
assert(not F.reserve(parent,root,{x=1180,y=1000,z=0,room='bedroom'},{},d.at))
for i=1,limit-1 do
    E.store().shelters[#E.store().shelters+1]={id='capacity-shelter:'..i,groupId='not-a-city-'..i,
        x=10000+i*200,y=1000,z=0,status='open'}
end
assert(F.reserve(parent,root,{x=1180,y=1000,z=0,room='office'},{},d.at))
assert(#E.store().shelters==limit+1,'Existing ordinary refuges must leave room for city colonies')
local new=E.store().shelters[#E.store().shelters]; local child=world.groups[2]
E.store().shelters={root,new}
assert(#parent.members==n-10 and #child.members==10 and W.demography.population()==n)
assert(parent.supplies+child.supplies+new.reservedStock==supplies)
assert(world.sequence==seq+1 and new.pendingCityStock and new.control==0)
assert(not F.reserve(parent,root,{x=1180,y=1000,z=0,room='office'},{},d.at))
-- Loaded invalid/private places cancel once; reserved stock is returned, roster stays finite.
getCell=function() return {getGridSquare=function() return T.square end} end
E.accessible=function() return false end
local beforeStock=child.supplies; F.materialize({T.player})
assert(new.status=='abandoned' and not new.pendingCityStock and child.supplies==beforeStock+10)
F.materialize({T.player}); assert(child.supplies==beforeStock+10)
assert(W.demography.population()==n)
-- Successful materialization reserves two cans only, and cannot reconstruct stolen items.
new.status='open'; new.pendingCityStock=true; new.reservedStock=10
E.accessible=function() return true end; E.bag=function() return nil end
instanceItem=T.societyItemFactory
local placements=0; local placed
getCell=function() return {getGridSquare=function() return {AddWorldInventoryItem=function(_,item) placements=placements+1; placed=item; return item end} end} end
F.materialize({T.player}); assert(placements==1 and not new.pendingCityStock and new.reservedStock==0)
assert(placed:getInventory():getItems():size()==2)
F.materialize({T.player}); assert(placements==1)
-- Offline root loss switches to an existing surviving colony, never creates a new roster.
root.status='abandoned'; getCell=function() return {getGridSquare=function() return nil end} end
F.step({}); assert(U.store().root==new.id and U.store().center.x==new.x)
-- Claimed homes block reservation even while unloaded.
local protectedHouse={getX=function() return 1100 end,getY=function() return 900 end,getX2=function() return 1200 end,getY2=function() return 1100 end}
SafeHouse.getSafehouseList=function() return T.list({protectedHouse}) end
assert(F.protected({x=1180,y=1000,z=0}))
local oldZS=ZondreSettlement
ZondreSettlement={State={territories={test={rects={{x1=1170,y1=990,x2=1190,y2=1010}}}}}}
SafeHouse.getSafehouseList=function() return T.list({}) end
assert(F.protected({x=1180,y=1000,z=0}),'ZondreSettlement land is private even without a Safehouse')
ZondreSettlement=oldZS
-- Metadata scans are bounded; residential buildings are never candidates.
SafeHouse.getSafehouseList=function() return T.list({}) end
E.store().shelters={}
local reads=0
local room={getName=function() return 'bedroom' end,getZ=function() return 0 end,getX=function() return 1180 end,getY=function() return 1000 end,getW=function() return 4 end,getH=function() return 4 end}
local building={getX=function() return 1180 end,getY=function() return 1000 end,getX2=function() return 1184 end,getY2=function() return 1004 end,getRooms=function() return T.list({room}) end}
getWorld=function() return {getMetaGrid=function() return {getBuildings=function() return {size=function() return 10000 end,get=function() reads=reads+1; return building end} end} end} end
assert(not F.candidate(root) and reads==F.settings.buildingBudget)
room.getName=function() return 'office' end
local candidate=F.candidate(root); assert(candidate and candidate.room=='office')
T.hour=oldHour; getCell,C.server.clientsReady,E.accessible,E.bag,instanceItem,getWorld,SafeHouse.getSafehouseList=cell,ready,accessible,bag,factory,meta,houses
F.scan=oldScan
C.recruitment.store().people=people; W.hostiles=hostiles
world.city,world.groups,world.background=oldCity,oldGroups,oldBg; E.store().shelters=oldSites
C.resupply.settings.enabled=oldResupplyEnabled
print('City background regression checks passed')
