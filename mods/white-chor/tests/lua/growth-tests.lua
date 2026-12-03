local C,T=GloomBoxWhiteChor,TEST
local F,W,B,E,U=C.cityBackground,C.world,C.background,C.society,C.city
local world=W.store();local oldGroups,oldSites,oldCity,oldBg=world.groups,world.shelters,world.city,world.background
local cell,meta,houses,factory=getCell,getWorld,SafeHouse.getSafehouseList,instanceItem
local oldPeople=C.recruitment.store().people
local oldHour,oldTime,oldScan=T.hour,T.time,F.scan
local oldReady,oldTick=C.server.clientsReady,B.nextTick
C.recruitment.store().people={}
getCell=function() return {getGridSquare=function() return nil end} end
SafeHouse.getSafehouseList=function() return T.list({}) end
instanceItem=function() error('Unloaded founding must not create physical items') end
local function group(id,x,members)
 local g={id=id,x=x,y=1000,z=0,town='growth-test',supplies=200,morale=0.8,members={}}
 for i=1,members do g.members[i]={id=id..':'..i,profile=i==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
 return g
end
local mobile=group('growth-mobile',1000,40)
world.groups={mobile};world.shelters={};world.city={nodes={},links={},nextGrowth=0};world.background={hours=0,plans={},history={}}
local room={getName=function() return 'office' end,getZ=function() return 0 end,getX=function() return 1178 end,
 getY=function() return 998 end,getW=function() return 4 end,getH=function() return 4 end}
local building={getX=function() return 1178 end,getY=function() return 998 end,getX2=function() return 1182 end,
 getY2=function() return 1002 end,getRooms=function() return T.list({room}) end}
getWorld=function() return {getMetaGrid=function() return {getBuildings=function() return T.list({building}) end} end} end
local population=W.demography.population()
assert(F.found(mobile,{}) and #world.shelters==1 and mobile.supplies==190)
local refuge=world.shelters[1]
assert(mobile.homeSite==refuge.id and refuge.pendingCityStock and refuge.reservedStock==10)
assert(W.demography.population()==population and mobile.supplies+refuge.reservedStock==200)
assert(not F.found(mobile,{}) and mobile.supplies==190,'Repeated reservations do not spend/create again')
local hostiles=W.hostiles;W.hostiles=function() return {} end
F.step({});T.hour=T.hour+1;F.step({})
assert(U.store().root==refuge.id and refuge.city and refuge.cityState=='unknown',
 'A strategic center forms without players, but never claims physically observed control')
W.hostiles=hostiles
-- Private/residential and nearby loaded areas never receive strategic reservations.
local second=group('growth-second',1000,10);world.groups[#world.groups+1]=second;world.shelters={}
room.getName=function() return 'bedroom' end
assert(not F.found(second,{}) and second.supplies==200)
room.getName=function() return 'office' end
C.recruitment.store().people={test={home={x=1180,y=1000}}}
assert(not F.found(second,{}))
C.recruitment.store().people={}
assert(not F.found(second,{T.player}))
second.supplies=0;assert(not F.found(second,{}));second.supplies=200
-- Occupied metadata candidates are skipped, not selected indefinitely.
world.shelters={refuge};assert(not F.candidate(second,200))
world.shelters={};world.groups={mobile};mobile.homeSite=nil;mobile.x=1000;mobile.nextShelter=0
local plan={id='growth-plan',kind='settle',groupId=mobile.id,state='queued'}
world.background.plans={plan}
B.try(plan,{})
assert(#world.shelters==1 and #world.background.plans==0 and world.background.history[1].reason=='strategic_site_reserved')
-- Full ordinary diaspora still leaves colony capacity; no population is injected.
world.groups={mobile};mobile.supplies=200;mobile.members=group('growth-mobile',1000,40).members
for i=2,40 do world.groups[i]=group('ordinary-'..i,10000+i*300,0) end
assert(not W.demography.canCreate(false) and W.demography.canCreate(true))
local root={id='growth-root',groupId=mobile.id,x=1000,y=1000,z=0,status='open',settled=true,city=true,virtualState='controlled'}
world.shelters={root};world.city={root=root.id,center=root,nodes={root.id},links={},nextGrowth=0}
population=W.demography.population()
assert(F.reserve(mobile,root,{x=1180,y=1000,z=0,room='office'},{},T.hour))
assert(#world.groups==41 and W.demography.population()==population and #world.groups[41].members==10)
for i=42,52 do world.groups[i]=group('colony-'..i,10000+i*300,0);world.groups[i].cityColony=true end
assert(not W.demography.canCreate(true) and not W.demography.canCreate(false))
-- Unknown physical observations do not erase strategic progress; actual danger does.
root.virtualControl=0.5;root.cityState='unknown';root.control=0
getCell=function() return {getGridSquare=function() return T.square end} end
F.observe(root,{T.player},{},T.hour);assert(root.virtualControl==0.5 and root.virtualState=='unknown')
root.cityState='contested';root.control=0.1
F.observe(root,{T.player},{},T.hour);assert(root.virtualControl==0.1 and root.virtualState=='contested')
-- Unpaused native time pays once, partial native time receives only the missing supplement.
world.background={hours=0,plans={},history={}}
B.clock({});T.time=T.time+3600000;T.hour=T.hour+12;B.clock({})
assert(B.store().hours==0 and B.store().planHours==12)
T.time=T.time+3600000;T.hour=T.hour+4;B.clock({});assert(B.store().hours==8 and B.store().planHours==24)
local hours=B.store().hours;B.clock({});assert(B.store().hours==hours)
-- Fair retries: an impossible head plan cannot consume every subsequent eligible retry.
local try,generate,strategic=B.try,B.generate,F.step
local enabled=F.settings.enabled
F.step=function() end;B.generate=function() end;C.server.clientsReady=function() return true end
local attempted={};B.try=function(p) attempted[#attempted+1]=p.id end
world.background={hours=0,plans={{id='first',kind='settle',state='queued',expires=999},
 {id='second',kind='settle',state='queued',expires=999}},history={}}
B.nextTick=0;B.step({T.player});T.time=T.time+11000;B.step({T.player})
assert(attempted[1]=='first' and attempted[2]=='second')
B.try,B.generate,F.step=try,generate,strategic;F.settings.enabled=enabled
world.groups,world.shelters,world.city,world.background=oldGroups,oldSites,oldCity,oldBg
getCell,getWorld,SafeHouse.getSafehouseList,instanceItem=cell,meta,houses,factory
C.recruitment.store().people=oldPeople;C.server.clientsReady=oldReady;B.nextTick=oldTick
T.hour,T.time,F.scan=oldHour,oldTime,oldScan
