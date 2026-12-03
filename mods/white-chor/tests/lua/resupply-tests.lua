local C,T=GloomBoxWhiteChor,TEST
local R,F,W,E=C.resupply,C.cityBackground,C.world,C.society
local world=W.store();local oldCity,oldGroups,oldShelters=world.city,world.groups,world.shelters
local cell,meta,houses=getCell,getWorld,SafeHouse.getSafehouseList
local oldPeople=C.recruitment.store().people
local enabled=C.caravans.settings.enabled;local oldScan=R.scan
getCell=function() return {getGridSquare=function() return nil end} end
SafeHouse.getSafehouseList=function() return T.list({}) end
C.recruitment.store().people={}
local function group(id,x,pop,supplies)
 local g={id=id,x=x,y=1000,z=0,morale=1,supplies=supplies,members={}}
 for i=1,pop do g.members[i]={id=id..':'..i,profile=i==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
 return g
end
local function shelter(id,g) return {id=id,groupId=g.id,x=g.x,y=g.y,z=0,status='open',settled=true} end
local hungry=group('resupply-hungry',1000,40,0);local rich=group('resupply-rich',2000,40,250)
local home,donor=shelter('resupply-home',hungry),shelter('resupply-donor',rich)
hungry.homeSite=home.id;rich.homeSite=donor.id
world.groups={hungry,rich};world.shelters={home,donor};world.city={nodes={home.id},links={}}
local population=W.demography.population();local at=1000
assert(R.request(home,{}, {},at))
local d=R.store();assert(#d.missions==1)
local aid=d.missions[1]
assert(aid.kind=='aid' and aid.amount==130 and #aid.people==8 and rich.supplies==120 and hungry.supplies==0)
assert(#hungry.members==40 and #rich.members==40 and W.demography.population()==population)
assert(#rich.members-#aid.people>=R.settings.reserveResidents and aid.people[1]~=rich.members[1].id)
assert(#world.city.links==0,'Relief does not fabricate a city road')
assert(not R.request(home,{}, {},at+1) and #d.missions==1)
local total=rich.supplies+hungry.supplies+aid.amount
d.missions=C.copy(d.missions);aid=d.missions[1] -- save/load preserves exactly the same cargo
R.step({}, {},aid.arrives-1);assert(hungry.supplies==0)
R.step({}, {},aid.arrives);assert(#d.missions==0 and hungry.supplies==130 and rich.supplies+hungry.supplies==total)
assert(not R.finish(aid,'replay',true,aid.arrives+1) and rich.supplies+hungry.supplies==total)
-- Loaded/private/hostile destinations refund once instead of fabricating delivery.
hungry.supplies=0;rich.supplies=250;home.nextResupply=0;d.nextStep=0
assert(R.request(home,{}, {},at+50));aid=d.missions[1]
local before=rich.supplies;C.recruitment.store().people={test={home={x=home.x,y=home.y}}}
R.step({}, {},at+51)
assert(#d.missions==0 and hungry.supplies==0 and rich.supplies==250)
assert(not R.finish(aid,'repeat',false,at+52))
C.recruitment.store().people={}
-- Dying participants cannot be replaced; refund supplies and release surviving identities.
home.nextResupply=0;d.nextStep=0
assert(R.request(home,{}, {},at+70));aid=d.missions[1]
for i,m in ipairs(rich.members) do if m.id==aid.people[1] then table.remove(rich.members,i);break end end
R.step({}, {},at+71);assert(#d.missions==0 and hungry.supplies==0 and rich.supplies==250)
home.nextResupply=0;d.nextStep=0
assert(R.request(home,{}, {},at+80));aid=d.missions[1]
C.caravans.settings.enabled=false;getWorld=nil
R.step({}, {},at+81);assert(#d.missions==0 and rich.supplies==250 and hungry.supplies==0)
C.caravans.settings.enabled=enabled
-- Losing the remaining guard also recalls the mission, even if all couriers survived.
home.nextResupply=0;d.nextStep=0
assert(R.request(home,{}, {},at+90));aid=d.missions[1]
local roster=rich.members;local keep={}
for i=1,13 do keep[i]=roster[i] end;rich.members=keep
R.step({}, {},at+91);assert(#d.missions==0 and rich.supplies==250 and hungry.supplies==0)
rich.members=roster
-- Foraging debits a finite saved regional stock, creates no items, and has return time.
world.groups={hungry};world.shelters={home};world.city={nodes={home.id},links={}}
hungry.supplies=0;home.nextResupply=0;d=R.store()
local room={getName=function() return 'grocery' end,getZ=function() return 0 end,
 getX=function() return 1298 end,getY=function() return 998 end,getW=function() return 4 end,getH=function() return 4 end}
local building={getX=function() return 1298 end,getY=function() return 998 end,getX2=function() return 1302 end,
 getY2=function() return 1002 end,getRooms=function() return T.list({room}) end}
getWorld=function() return {getMetaGrid=function() return {getBuildings=function() return T.list({building}) end} end} end
local factory=instanceItem;instanceItem=function() error('No world item creation by strategic supply') end
assert(R.request(home,{}, {},at));local forage=d.missions[1]
assert(forage.kind=='forage' and forage.amount==160 and d.regionCount==1)
assert(d.regions[forage.region].remaining==20 and hungry.supplies==0)
R.step({}, {},forage.arrives);assert(hungry.supplies==160 and #d.missions==0)
assert(not R.finish(forage,'replay',true,forage.arrives+1))
-- An exhausted pool survives reload and cannot refill by eviction or a new mission.
hungry.supplies=0;home.nextResupply=0;d.nextStep=0
assert(R.request(home,{}, {},at+50));local last=d.missions[1];assert(last.amount==20)
R.step({}, {},last.arrives);assert(hungry.supplies==20 and d.regions[last.region].remaining==0)
hungry.supplies=0;home.nextResupply=0;d.nextStep=0
world.city.strategic.resupply=C.copy(d);d=R.store()
assert(not R.request(home,{}, {},at+100) and d.regions[last.region].remaining==0)
-- Aborted foraging returns escrow to the regional pool, not to the community.
d.regions[last.region].remaining=180;home.nextResupply=0
assert(R.request(home,{}, {},at+110));forage=d.missions[1]
getCell=function() return {getGridSquare=function() return T.square end} end
R.step({T.player},{},at+111)
assert(#d.missions==0 and hungry.supplies==0 and d.regions[forage.region].remaining==180)
getCell=function() return {getGridSquare=function() return nil end} end
-- Threats/private houses/residential metadata are never eligible targets.
home.nextResupply=0
assert(not R.request(home,{},{{x=1300,y=1000,z=0}},at+120))
home.nextResupply=0;room.getName=function() return 'bedroom' end
assert(not R.request(home,{}, {},at+121))
room.getName=function() return 'grocery' end;home.nextResupply=0
C.recruitment.store().people={test={home={x=1300,y=1000}}}
assert(not R.request(home,{}, {},at+122))
C.recruitment.store().people={}
local saved=R.settings.maxRegions;R.settings.maxRegions=0
d.regions={};d.regionCount=0;home.nextResupply=0
assert(not R.request(home,{}, {},at+130));R.settings.maxRegions=saved
-- Map lookup and saved depletion ledger have hard bounds.
local reads=0;room.getName=function() return 'bedroom' end
getWorld=function() return {getMetaGrid=function() return {getBuildings=function() return {
 size=function() return 10000 end,get=function() reads=reads+1;return building end} end} end} end
assert(not R.target(home,hungry,{}, {}) and reads==R.settings.scanBudget)
-- Keep six residents and preachers home, forbid duplicate reservations.
local small=group('small',1000,7,0);assert(not R.people(small))
small=group('small',1000,8,0);assert(#R.people(small)==2)
local people=R.people(hungry)
assert(not R.launch('forage',home,home,{people[1],people[1]},10,{x=1300,y=1000},'duplicate',at+140))
assert(R.settled(hungry),'Settled communities use finite supply instead of native free rest refill')
instanceItem=factory
world.city,world.groups,world.shelters=oldCity,oldGroups,oldShelters
getCell,getWorld,SafeHouse.getSafehouseList=cell,meta,houses
C.recruitment.store().people=oldPeople;C.caravans.settings.enabled=enabled;R.scan=oldScan
