local C,T,A=GloomBoxWhiteChor,TEST,ProjectALife
local V,U,D,W,E,S=C.caravans,C.city,C.defense,C.world,C.society,C.server
assert(V.installed and U.supply==V.start); local recover=W.recover; C.installCaravans(); assert(recover==W.recover)
local world=W.store(); local oldCity,oldGroups,oldShelters=world.city,world.groups,E.store().shelters
local factory,cell,online,update=instanceItem,getCell,getOnlinePlayers,A.ActorRegistry.update
local accessible,bag,public,pass,path,visible=E.accessible,E.bag,E.publicSquare,U.passable,C.experience.pathClear,C.experience.visible
instanceItem=T.societyItemFactory; E.accessible=function() return true end; E.publicSquare=function() return true end
U.passable=function() return true end; C.experience.pathClear=function() return true end; C.experience.visible=function() return true end
local caches={}; local q={AddWorldInventoryItem=function(_,item) caches[#caches+1]=item; return item end}
getCell=function() return {getGridSquare=function() return q end,getZombieList=function() return T.list(T.zombies) end} end
getOnlinePlayers=function() return T.list({T.player}) end
A.ActorRegistry.update=function(uid,revision,fn)
    local a=T.records[uid]; if not a or a.revision~=revision then return end
    fn(a); a.revision=a.revision+1; return a
end
local source,destination,base,from,to,sourceBag,targetBag,link
local function any(t) for _ in pairs(t) do return true end return false end
local function fixture()
    assert(not any(V.active)); V.byUid={}; caches={}; T.zombies={}
    source={id='caravan-source',groupId='caravan-parent',x=1000,y=1000,z=0,status='open',city=true,cityState='controlled',settled=true}
    destination={id='caravan-destination',groupId='caravan-child',x=1180,y=1000,z=0,status='open',city=true,cityState='outpost',settled=true}
    from={id=source.groupId,members={},supplies=200,x=1000,y=1000,z=0,homeSite=source.id}
    to={id=destination.groupId,members={},supplies=20,x=1180,y=1000,z=0,homeSite=destination.id}
    for i=1,40 do from.members[i]={id='caravan-person-'..i,profile='gloombox_chor_novice'} end
    for i=1,10 do to.members[i]={id='caravan-child-person-'..i,profile='gloombox_chor_novice'} end
    world.groups={from,to}; E.store().shelters={source,destination}
    local route={}; for x=1000,1180 do route[#route+1]={x=x,y=1000,z=0} end
    link={from=source.id,to=destination.id,path=route,untilHour=T.hour+12,nextSupply=0}
    world.city={root=source.id,center=source,nodes={source.id,destination.id},links={link},nextGrowth=T.hour+100}
    sourceBag=instanceItem('Base.Bag_DuffelBag'); targetBag=instanceItem('Base.Bag_DuffelBag')
    for i=1,8 do sourceBag:getInventory():AddItem(instanceItem('Base.TinnedBeans')) end
    E.bag=function(s) if s==source then return sourceBag elseif s==destination then return targetBag end end
    base={site=source,group=from,bindings={},attackers={},ready=true}; D.active[source.id]=base
    from.rendered={kind='garrison',scene='caravan-test-base',bindings=base.bindings}
    for i=1,4 do
        local uid='caravan-guard-'..i; local profile=i<=2 and 'gloombox_chor_guard' or i==3 and 'gloombox_chor_guard_shotgun' or 'gloombox_chor_guard_rifle'
        T.records[uid]={uid=uid,generation=1,revision=1,factionId=C.faction,profileId=profile,lifecycle='active',memory={}}
        local shell=T.body(1000,1000); shell.x=1000; shell.y=1000; shell.inv=T.societyInventory()
        shell.getX=function(self) return self.x end; shell.getY=function(self) return self.y end
        shell.getInventory=function(self) return self.inv end
        shell.md.ProjectALifeUID=uid; shell.md.ProjectALifeGeneration=1; shell.md.ProjectALifeAdminManaged=true
        A.Watchdog.bindings[uid]={generation=1,shell=shell}; base.bindings[uid]=from.members[i].id
    end
end
local function mission() for _,m in pairs(V.active) do return m end end
local function position(m)
    local p=m.path[m.index]
    for _,member in ipairs(m.members) do local b=A.Watchdog.bindings[member.uid]; if b then b.shell.x=p.x; b.shell.y=p.y end end
end
local function drive(m)
    for i=1,100 do
        if not V.active[m.id] then return end
        position(m); T.time=T.time+1000; V.tickMission(m)
    end
    assert(false,'Journey must terminate')
end
fixture(); local population=W.demography.population()
assert(V.stockTarget(source)==12 and V.stockTarget(destination)==4)
assert(U.supply(link)); local m=mission()
assert(#m.members==2 and #m.cargo==4 and from.supplies==180 and to.supplies==20)
assert(sourceBag:getInventory():getItems():size()==4 and targetBag:getInventory():getItems():size()==0)
assert(not U.supply(link) and W.demography.population()==population,'No parallel duplication or instant arrival')
assert(m.members[1].uid=='caravan-guard-1' and m.members[2].uid=='caravan-guard-4')
local carrier=A.Watchdog.bindings[m.members[1].uid].shell
assert(carrier:getInventory():getItems():size()==4 and D.owns(m.members[1].uid))
V.tickMission(m); assert(m.index==7)
local actor=T.records[m.members[1].uid]
assert(actor.memory.admin.leash.x==1006 and carrier.md.ProjectALifeLeashX==1006)
assert(V.control(base,actor,carrier)); local directive=S.directives[actor.uid]
assert(C.validDirective(directive) and directive.defense.anchor.x==1006)
C.client.receive(C.module,'directive',directive); C.client.control(actor,carrier,T.time)
assert(carrier.md.ProjectALifeLeashX==1006 and T.goal.x==1006,'Native shell leash follows the server route grant')
-- Rehydrated inventory objects retain native recovered-item markers; do not recreate them.
local entry=m.cargo[1]; carrier.inv:Remove(entry.item)
local restored=instanceItem('Base.TinnedBeans'); restored.md.ProjectALifeRecoveredFrom=m.id; restored.md.ProjectALifeRecoveredItemID=entry.slot
carrier.inv:AddItem(restored)
drive(m)
assert(to.supplies==40 and from.supplies==180 and targetBag:getInventory():getItems():size()==4)
assert(carrier.inv:getItems():size()==0 and m.log.delivered==20 and m.log.lost==0 and not V.keeps(base))
assert(W.demography.population()==population and actor.memory.admin.leash.x==1000)
local received=to.supplies
assert(V.unload(m,destination,false)==0 and to.supplies==received)
-- Blocked forward leg returns along the actually visited path and refunds physical food only.
fixture(); assert(V.start(link)); m=mission(); V.tickMission(m); position(m)
if C.rhythm then assert(m.log.context=='emergency' and link.nextSupply==T.hour+6) end
C.experience.pathClear=function(a,b) return b.x<1007 end
V.tickMission(m)
if C.rhythm then
    assert(m.phase=='outbound' and m.log.circumstance=='waiting_for_passage' and to.supplies==20)
    T.time=T.time+C.rhythm.settings.blockedMs; V.tickMission(m)
end
assert(m.phase=='returning' and m.index==7)
C.experience.pathClear=function() return true end; drive(m)
assert(from.supplies==200 and to.supplies==20 and sourceBag:getInventory():getItems():size()==8 and m.log.refunded==20)
-- Theft from cargo is not recreated or credited at destination.
fixture(); assert(V.start(link)); m=mission(); carrier=A.Watchdog.bindings[m.members[1].uid].shell
local stolen=m.cargo[1].item; carrier.inv:Remove(stolen); drive(m)
assert(to.supplies==35 and m.log.delivered==15 and m.log.lost==5 and targetBag:getInventory():getItems():size()==3)
-- A carrier's real death is a population loss. Its inventory is not confiscated from the corpse.
fixture(); assert(V.start(link)); m=mission(); carrier=A.Watchdog.bindings[m.members[1].uid].shell
T.records[m.members[1].uid].lifecycle='dead'; V.tickMission(m)
assert(not V.active[m.id] and #from.members==39 and to.supplies==20 and m.log.lost==20)
assert(carrier.inv:getItems():size()==4 and #caches==0)
-- Unknown binding waits briefly; it is not a death and never grants an unconfirmed delivery.
fixture(); assert(V.start(link)); m=mission(); A.Watchdog.bindings[m.members[1].uid]=nil
V.tickMission(m); assert(V.active[m.id] and #from.members==40)
T.time=T.time+V.settings.missingMs+1; V.tickMission(m)
assert(not V.active[m.id] and #from.members==40 and to.supplies==20 and m.log.lost==20)
-- A reused UID cannot inherit a previous caravan assignment or cargo credit.
fixture(); assert(V.start(link)); m=mission()
local changed=T.records[m.members[1].uid]; changed.generation=2
assert(not V.control(base,changed,A.Watchdog.bindings[changed.uid].shell) and not V.anchor(changed.uid))
V.tickMission(m); assert(not V.active[m.id] and #from.members==40 and to.supplies==20)
-- A stopped remote caravan caches the same food objects on a loaded square, never refunds remotely.
fixture(); assert(V.start(link)); m=mission(); V.tickMission(m); position(m)
V.finish(m,'disabled'); assert(#caches==1 and caches[1]:getInventory():getItems():size()==4)
assert(from.supplies==180 and to.supplies==20 and m.log.cached==4 and m.log.refunded==0)
-- Losing the escort at the outbound waypoint must not count as arriving back home.
fixture(); assert(V.start(link)); m=mission(); V.tickMission(m); position(m)
assert(m.reachedIndex==1 and m.index==7)
T.records[m.members[2].uid].lifecycle='dead'; V.tickMission(m)
assert(V.active[m.id]==m and m.phase=='returning' and m.index==1, 'Carrier must walk back to the source')
V.tickMission(m) -- the carrier is still at waypoint seven
assert(V.active[m.id]==m and m.log.refunded==0 and #caches==0)
drive(m)
assert(#from.members==39 and from.supplies==200 and to.supplies==20 and m.log.refunded==20)
-- A large crowd turns the mission back, rather than sending it to a suicidal rite.
fixture(); assert(V.start(link)); m=mission(); for i=1,8 do T.zombies[i]=T.body(1000,1000) end
V.tickMission(m); assert(m.phase=='returning'); T.zombies={}; drive(m)
assert(from.supplies==200 and to.supplies==20)
-- Following a convoy away from home must not retire its garrison reservation.
fixture(); assert(V.start(link)); m=mission(); V.advance(m,121); position(m)
local playerX=T.player.getX; T.player.getX=function() return 1100 end
getCell=function() return {getGridSquare=function(_,x,y) if x==1000 and y==1000 then return nil end return q end,getZombieList=function() return T.list({}) end} end
E.publicSquare=function(square) return square~=nil end
S.hello[T.player:getUsername()]=T.time; D.nextTick=0; D.step()
assert(D.active[source.id]==base and V.active[m.id] and from.rendered)
T.player.getX=playerX; getCell=function() return {getGridSquare=function() return q end,getZombieList=function() return T.list(T.zombies) end} end
E.publicSquare=function() return true end; V.finish(m,'test_cleanup')
-- Failure to add an item leaves it in the source, with no reservation deducted.
fixture(); local item=sourceBag:getInventory():getItems():get(0)
assert(not V.transfer(item,sourceBag:getInventory(),{AddItem=function() return nil end}))
assert(sourceBag:getInventory():getItems():size()==8)
-- Bounded journal, and no-player shutdown cannot turn a departure into a delivery.
for i=1,40 do V.store().journal[i]={state='failed'} end
assert(V.start(link)); m=mission(); assert(#V.store().journal==32)
getOnlinePlayers=function() return T.list({}) end; V.nextTick=0; V.step()
assert(not V.active[m.id] and to.supplies==20 and from.supplies==200)
getOnlinePlayers=function() return T.list({T.player}) end
-- Restart journal records uncertainty, not a completed delivery; no inventory is reconstructed.
local log={state='outbound',loaded=20,delivered=0,refunded=0}
V.store().journal={log}; V.recover(); assert(log.state=='interrupted' and log.lost==20 and not any(V.active))
D.active[source.id]=nil
instanceItem,getCell,getOnlinePlayers,A.ActorRegistry.update=factory,cell,online,update
E.accessible,E.bag,E.publicSquare,U.passable,C.experience.pathClear,C.experience.visible=accessible,bag,public,pass,path,visible
world.city,world.groups=oldCity,oldGroups; E.store().shelters=oldShelters; T.zombies={}
