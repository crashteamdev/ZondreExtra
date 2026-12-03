local C,T,A=GloomBoxWhiteChor,TEST,ProjectALife
local P,M,K,W,E,V,D=C.pacts,C.market,C.council,C.world,C.society,C.caravans,C.defense
assert(P.installed and M.installed and K.installed and C.city.supply==V.start)
local step,record=W.step,E.record; C.installPacts(); C.installMarket(); C.installCouncil()
assert(step==W.step and record==E.record)
local world=W.store(); local oldPacts,oldGroups,oldCity,oldSites=world.pacts,world.groups,world.city,E.store().shelters
local oldBases,oldActive=D.active,V.active
local oldCell,oldFactory,oldBag,oldAccessible,oldPass,oldPath,oldVisible=getCell,instanceItem,E.bag,E.accessible,C.city.passable,C.experience.pathClear,C.experience.visible
local oldThreat,oldUpdate=D.threat,A.ActorRegistry.update
local p=T.player; local oldX,oldY,oldInv=p.getX,p.getY,p.getInventory
local oldScene=C.server.scene; local oldTime,oldHour=T.time,T.hour
local oldPlayerData=C.copy(C.recruitment.person(p))
local factory=T.societyItemFactory; local itemSequence=100000
instanceItem=function(kind)
    local item=factory(kind); itemSequence=itemSequence+1; local id=itemSequence
    item.getID=function() return id end
    return item
end
local x,y=1000,1000; p.getX=function() return x end; p.getY=function() return y end
local playerInv=T.societyInventory(); p.getInventory=function() return playerInv end
local g={id='pact-group:1',name='First Choir',x=1000,y=1000,z=0,members={},supplies=300,morale=0.8,character='helpers'}
local h={id='pact-group:2',name='Second Choir',x=1180,y=1000,z=0,members={},supplies=100,morale=0.8,character='watchers'}
local third={id='pact-group:3',name='Third Choir',x=1000,y=1180,z=0,members={},supplies=100,morale=0.8,character='zealots'}
for _,group in ipairs({g,h,third}) do
    for i=1,20 do group.members[i]={id=group.id..':person:'..i,profile=i==1 and 'gloombox_chor_preacher' or 'gloombox_chor_novice'} end
end
local source={id='pact-source',groupId=g.id,x=1000,y=1000,z=0,status='open',city=true,cityState='controlled'}
local destination={id='pact-destination',groupId=h.id,x=1180,y=1000,z=0,status='open',city=true}
local otherSite={id='pact-third',groupId=third.id,x=1000,y=1180,z=0,status='open',city=true}
g.homeSite=source.id; h.homeSite=destination.id; third.homeSite=otherSite.id
local bags={}
for _,site in ipairs({source,destination,otherSite}) do
    local bag=instanceItem('Base.Bag_DuffelBag'); bags[site.id]=bag
    for i=1,8 do bag:getInventory():AddItem(instanceItem('Base.TinnedBeans')) end
    bag:getInventory():AddItem(instanceItem('Base.Shirt_FormalWhite'))
    bag:getInventory():AddItem(instanceItem('Base.Trousers_WhiteTINT'))
    bag:getInventory():AddItem(instanceItem('Base.Notebook'))
end
local caches={}
local q={AddWorldInventoryItem=function(_,item) caches[#caches+1]=item; return item end}
getCell=function() return {getGridSquare=function() return q end,getZombieList=function() return T.list({}) end} end
E.bag=function(site) return bags[site.id] end; E.accessible=function() return true end
C.city.passable=function() return true end; C.experience.pathClear=function() return true end
C.experience.visible=function() return true end; D.threat=function() return nil end
world.pacts=nil; world.groups={g,h,third}; E.store().shelters={source,destination,otherSite}
world.city={root=source.id,center=source,nodes={source.id,destination.id,otherSite.id},links={},nextGrowth=T.hour+100}
D.active={}; V.active={}; C.server.scene=nil
local population=W.demography.population(); local memberSequence=world.memberSequence
local person=C.recruitment.person(p); person.nextCourier=0
-- Real courier item, bounded active assignment and an exact server-side identity.
assert(P.offer(g,source,bags[source.id],p))
local task=assert(P.active(p)); assert(task.itemId and task.destination==destination.id and #playerInv.items==1)
assert(not P.offer(g,source,bags[source.id],p) and #P.store().tasks==1)
local taskItem=playerInv.items[1]; assert(P.itemId(taskItem)==task.itemId)
local forged=instanceItem('Base.Notebook'); forged.md.WhiteChorCourier=task.id
playerInv:Remove(taskItem); playerInv:AddItem(forged); x=1180
assert(not P.deliver(h,destination,bags[destination.id],p),'Copying a token does not reproduce the physical item')
playerInv:Remove(forged); playerInv:AddItem(taskItem)
local backpack=instanceItem('Base.Bag_DuffelBag'); playerInv:Remove(taskItem)
for i=1,513 do backpack:getInventory():AddItem(instanceItem('Base.Nails')) end
backpack:getInventory():AddItem(taskItem); playerInv:AddItem(backpack)
local foodBefore=bags[destination.id]:getInventory():getItems():size()
assert(P.deliver(h,destination,bags[destination.id],p))
assert(task.state=='delivered' and task.reward=='food' and P.contains(bags[destination.id]:getInventory(),taskItem))
assert(bags[destination.id]:getInventory():getItems():size()==foodBefore,'Receipt replaces one actual food item')
assert(not P.deliver(h,destination,bags[destination.id],p))
assert(#playerInv.items==2 and playerInv.items[2].md.WhiteChorAid and backpack:getInventory():getItems():size()==513)
-- Finite debt is not consumed by an unavailable reward and cannot be replayed.
P.credit(h,p,2); local debt=P.debt(h,p); local owed=debt.credit
local stock=bags[destination.id]:getInventory(); local removed={}
for _,item in ipairs(P.items(stock)) do if P.food(item) then removed[#removed+1]=item; stock:Remove(item) end end
assert(not P.redeem(h,destination,bags[destination.id],p) and debt.credit==owed)
for _,item in ipairs(removed) do stock:AddItem(item) end
assert(P.redeem(h,destination,bags[destination.id],p) and debt.credit==owed-1)
for _=1,20 do P.credit(h,p,1) end; assert(debt.credit==P.settings.maxCredit)
-- Three actual contributions add one bounded promise; no generic reputation creates debt.
local before=debt.credit; P.contribute(h,p,'attacks'); assert(debt.credit==before)
P.contribute(h,P.key(p),'saved'); assert(P.debt(h,P.key(p))==debt)
P.contribute(nil,p,'supported')
-- Remote, dead and ghost interactions cannot deliver or acquire anything.
x=1000; person.nextPactCommand=0
local count=#P.store().tasks
P.command(C.module,'pactAction',p,{protocol=C.protocol,action='courier',siteId=destination.id})
assert(#P.store().tasks==count)
person.nextCourier=0; assert(P.offer(g,source,bags[source.id],p)); local expiring=P.active(p)
T.hour=expiring.expires; assert(not P.active(p) and expiring.state=='expired'); T.hour=oldHour
person.nextCourier=0; assert(P.offer(g,source,bags[source.id],p))
local abandoned=P.active(p); destination.status='abandoned'; P.nextTick=0; P.step({p})
assert(abandoned.state=='destination_lost'); destination.status='open'
person.nextCourier=0; assert(P.offer(g,source,bags[source.id],p))
local cancelled=P.active(p); local letter=P.seek(playerInv,cancelled.itemId)
assert(P.cancel(p) and cancelled.state=='cancelled' and P.seek(playerInv,cancelled.itemId)==letter)
assert(not P.active(p),'Cancellation retains the physical letter without keeping a reward claim')
-- A shrine uses an existing notebook; it is never recreated after loss.
local sourceInv=bags[source.id]:getInventory(); local sourceCount=sourceInv:getItems():size()
P.seedRelic(source,g,bags[source.id]); local relic=assert(P.store().relics[g.id])
local relicItem=assert(P.find(sourceInv,relic.itemId)); assert(sourceInv:getItems():size()==sourceCount)
local preacher='pact-preacher-1'; local escort='pact-escort'
local shells={}
local function actor(uid,group,site,role)
    local shell=T.body(site.x,site.y); shell.x=site.x; shell.y=site.y
    shell.getX=function(self) return self.x end; shell.getY=function(self) return self.y end
    local inv=T.societyInventory(); shell.getInventory=function() return inv end
    shell.md.ProjectALifeUID=uid; shell.md.ProjectALifeGeneration=1
    T.records[uid]={uid=uid,generation=1,revision=1,lifecycle='active',profileId=role,factionId=C.faction,memory={}}
    A.Watchdog.bindings[uid]={generation=1,shell=shell}; shells[uid]=shell
    return shell
end
local escortShell=actor(escort,g,source,'gloombox_chor_guard_rifle')
A.ActorRegistry.update=function(uid,revision,fn)
    local a=T.records[uid]; if not a or a.revision~=revision then return end
    fn(a); a.revision=a.revision+1; return a
end
local base={site=source,group=g,bindings={[escort]=g.members[2].id},attackers={},ready=true}
D.active[source.id]=base
local mission={id='pact-market-trip',source=source,destination=destination,members={{uid='unused',generation=1},{uid=escort,generation=1}}}
assert(M.load(mission)); local trader=assert(M.traders[escort])
assert(#trader.goods==2 and relic.state=='travelling' and not P.contains(sourceInv,relicItem))
assert(not M.load(mission),'A mission cannot load a second trader payload')
C.server.directive(T.records[escort],'hold',source)
local lease=C.server.directives[escort]
assert(C.validDirective(lease) and lease.canPact and #lease.tradeOffers==2)
C.client.receive(C.module,'directive',lease)
assert(C.client.directives[escort].tradeOffers[1].id==trader.goods[1])
-- Trader takes real goods and two real payment items; aid is not payment.
playerInv:AddItem(instanceItem('Base.Plank')); playerInv:AddItem(instanceItem('Base.Twine'))
local goodsBefore=#trader.goods; local invBefore=#playerInv.items
assert(M.trade(T.records[escort],p,nil,'materials'))
assert(#trader.goods==goodsBefore-1 and #playerInv.items==invBefore-1 and #trader.payments==2)
assert(not M.trade(T.records[escort],p),'Existing relief portions cannot be recycled as payment')
local pay1=instanceItem('Base.Plank'); local pay2=instanceItem('Base.Twine')
playerInv:AddItem(pay1); playerInv:AddItem(pay2)
local merchantInv=escortShell:getInventory(); local add=merchantInv.AddItem; local adds=0
merchantInv.AddItem=function(self,item) adds=adds+1; if adds==2 then return nil end; return add(self,item) end
local beforeGoods=#trader.goods
assert(not M.trade(T.records[escort],p,nil,'materials'))
assert(P.contains(playerInv,pay1) and P.contains(playerInv,pay2) and #trader.goods==beforeGoods,'Failed second payment rolls back the first')
merchantInv.AddItem=add
local records=T.records[escort]; records.generation=2
assert(not M.trade(records,p)); records.generation=1
-- A failure away from the source moves those same objects to an actual ground cache.
escortShell.x=1060; M.finish(mission,'blocked')
assert(not M.traders[escort] and #caches==1 and relic.state=='lost' and relic.x==1060)
local cache=caches[1]:getInventory(); assert(P.contains(cache,relicItem) and not P.contains(escortShell:getInventory(),relicItem))
P.transfer(relicItem,cache,playerInv); x=1000
local oldCredit=P.debt(g,p); oldCredit=oldCredit and oldCredit.credit or 0
assert(P.relic(g,source,bags[source.id],p,false) and relic.rewarded)
assert(P.contains(sourceInv,relicItem) and P.debt(g,p).credit>=oldCredit)
assert(not P.relic(g,source,bags[source.id],p,false),'A recovered shrine cannot award another debt')
local missingCount=sourceInv:getItems():size(); P.seedRelic(source,g,bags[source.id]); assert(sourceInv:getItems():size()==missingCount)
-- Unknown inventory on restart is not restored or rewarded.
relic.state='travelling'; M.recover(); assert(relic.state=='unknown' and not M.traders[escort])
relic.state='kept'
-- Councils move existing preachers, with no NPC spawn or new resident IDs.
local hostPreacher=actor(preacher,g,source,'gloombox_chor_preacher'); base.bindings[preacher]=g.members[1].id
local guestUid='pact-preacher-2'; actor(guestUid,h,destination,'gloombox_chor_preacher')
local thirdUid='pact-preacher-3'; actor(thirdUid,third,otherSite,'gloombox_chor_preacher')
local guest={site=destination,group=h,bindings={[guestUid]=h.members[1].id},attackers={},ready=true}
local thirdBase={site=otherSite,group=third,bindings={[thirdUid]=third.members[1].id},attackers={},ready=true}
for _,b in ipairs({base,guest,thirdBase}) do b.group.rendered={kind='garrison',bindings=b.bindings,scene=b.site.id} end
D.active[destination.id]=guest; D.active[otherSite.id]=thirdBase
local route1,route2={},{}
for i=0,180 do route1[#route1+1]={x=1000+i,y=1000,z=0}; route2[#route2+1]={x=1000,y=1000+i,z=0} end
world.city.links={{from=source.id,to=destination.id,path=route1,untilHour=T.hour+24},
    {from=source.id,to=otherSite.id,path=route2,untilHour=T.hour+24}}
local spawn=A.DebugService.spawnEncounter
A.DebugService.spawnEncounter=function() error('Council must use existing residents') end
assert(K.start(base) and #K.active.entries==3)
assert(C.rhythm.busy(g)=='council' and not K.start(base))
local sawDebate=false; local councilLog=K.active.log
for i=1,400 do
    local c=K.active; if not c then break end
    for _,entry in ipairs(c.entries) do if not entry.done then
        local point=entry.path[entry.index]; shells[entry.uid].x=point.x; shells[entry.uid].y=point.y
        local a=T.records[entry.uid]; C.server.directive(a,'hold',entry.base.site)
        assert(C.server.directives[entry.uid].target.x==point.x and C.server.directives[entry.uid].target.y==point.y)
    end end
    T.time=T.time+1000; K.tick()
    if K.active and K.active.state=='debating' then
        sawDebate=true
        if K.active.aid==0 then
            person.nextDonation=0; playerInv:AddItem(instanceItem('Base.TinnedBeans'))
            assert(E.donate(source,bags[source.id],g,p))
        end
    end
end
assert(sawDebate and not K.active and councilLog.state=='finished' and councilLog.outcome=='supply')
assert(g.councilQuietUntil==T.hour+12 and #C.background.store().plans>0)
assert(base.bindings[escort] and base.bindings[preacher] and guest.bindings[guestUid] and thirdBase.bindings[thirdUid])
assert(W.demography.population()==population and world.memberSequence==memberSequence)
-- A confirmed death interrupts the meeting and never restores that person's body.
g.councilQuietUntil=0; h.councilQuietUntil=0; third.councilQuietUntil=0
assert(K.start(base)); T.records[guestUid].lifecycle='dead'; K.tick()
assert(K.active and K.active.state=='returning' and not guest.bindings[guestUid])
assert(W.demography.population()==population-1,'A real dead delegate is counted once, never resurrected')
K.step({}); assert(not K.active)
K.store().journal={{state='debating'}}; K.recover(); assert(K.store().journal[1].state=='interrupted')
A.DebugService.spawnEncounter=spawn
-- Client interactions stay in the normal context menu, with an authoritative lease.
local menu={}; local context={addOption=function(_,label,...) menu[label]={...}; return {} end,addSubMenu=function() end}
local uid=escort; local body=escortShell; body.x=1000; body.y=1000
C.client.directives[uid]={uid=uid,generation=1,expiresAt=T.time+10000,canPact=true,tradeOffers={{id='test-item',name='Рубашка'}}}
C.client.menu(0,context,{},false)
assert(menu['Обменять на Рубашка'] and menu['Отдать 2 консервы'] and menu['Отдать 2 материала'])
C.client.pactCommand(0,'trade',uid,1)
assert(T.hello[3]=='pactAction' and T.hello[4].action=='trade')
world.pacts=oldPacts; world.groups=oldGroups; world.city=oldCity; E.store().shelters=oldSites
D.active=oldBases; V.active=oldActive; M.traders={}; K.active=nil; K.delegates={}
getCell=oldCell; instanceItem=oldFactory; E.bag=oldBag; E.accessible=oldAccessible; C.city.passable=oldPass
C.experience.pathClear=oldPath; C.experience.visible=oldVisible; D.threat=oldThreat; A.ActorRegistry.update=oldUpdate
p.getX=oldX; p.getY=oldY; p.getInventory=oldInv; C.server.scene=oldScene; T.time=oldTime; T.hour=oldHour
local oldPerson=C.recruitment.person(p); for key in pairs(oldPerson) do oldPerson[key]=nil end; for key,value in pairs(oldPlayerData) do oldPerson[key]=value end
