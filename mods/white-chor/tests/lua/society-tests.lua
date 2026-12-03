local C,E,W,S,R,T=GloomBoxWhiteChor,GloomBoxWhiteChor.society,GloomBoxWhiteChor.world,GloomBoxWhiteChor.server,GloomBoxWhiteChor.recruitment,TEST
assert(E and S.societyInstalled)
local originalStep=W.step; C.installSociety(); assert(originalStep==W.step)
local factory=instanceItem; instanceItem=T.societyItemFactory
local p=T.player; local g=W.store().groups[1]; local receiver=W.store().groups[2]
T.square.getBuildingDef=function() return nil end
g.x,g.y,g.supplies=1000,1000,200; g.doctrine='mercy'
receiver.x,receiver.y=1100,1000; receiver.doctrine='purity'
g.knowledge=nil; g.knowledgeOrder=nil; receiver.knowledge=nil; receiver.knowledgeOrder=nil
local d=E.store(); d.news={}; S.scene=nil
-- Influence grows through real nearby viable groups; no-player steps cannot advance it.
local district=E.district(g); district.heat=0.1; district.lastHour=T.hour-4
g.nextShelterSearch=T.hour+100
receiver.nextShelterSearch=T.hour+100
E.nextTick=0; E.step({p}); assert(district.heat>0.1)
local heat=district.heat; T.hour=T.hour+2; E.nextTick=0; E.step({}); assert(district.heat==heat)
-- Delayed news needs contact, and cannot propagate through a second hop instantly.
local far=W.store().groups[3]; far.x,far.y=5000,1000; far.knowledge=nil; far.knowledgeOrder=nil
E.record(g,p,'supported'); assert(E.score(g,p)==2 and E.score(receiver,p)==0)
E.nextTick=0; E.step({p}); assert(E.score(receiver,p)==0)
T.hour=T.hour+6; E.nextTick=0; E.step({p}); assert(E.score(receiver,p)==2 and E.score(far,p)==0)
E.nextTick=0; E.step({p}); assert(E.score(receiver,p)==2)
far.x,far.y=1200,1000
T.hour=T.hour+6; E.nextTick=0; E.step({p}); assert(E.score(far,p)==2)
-- Public buildings only; no items created in player homes/safehouses or unloaded areas.
local world={}
local building={getX=function() return 1030 end,getX2=function() return 1060 end,getY=function() return 990 end,getY2=function() return 1020 end}
T.square.getBuildingDef=function() return building end
T.square.AddWorldInventoryItem=function(_,item) world[#world+1]=item; return item end
T.square.getWorldObjects=function() local out={}; for _,item in ipairs(world) do local v=item; out[#out+1]={getItem=function() return v end} end; return T.list(out) end
d.shelters={}; g.nextShelter=0
local oldCount=W.demography.population(); local supplies=g.supplies
local point={x=1040,y=1000,z=0}
assert(not E.found(g,{x=1010,y=1000,z=0},{p}))
assert(E.found(g,point,{p}) and #d.shelters==1 and g.supplies==supplies-10)
assert(W.demography.population()==oldCount and not E.found(g,point,{p}))
local site=d.shelters[1]; local bag=E.bag(site); assert(bag and bag:getInventory():getItems():size()==11)
assert(not E.site(site.id,p)) -- far-away forged UI requests
local nearby=T.body(1040,1000); nearby.getInventory=function() return T.playerInventory end
nearby.transmitHaloNote=function() end
-- Reputation keys are deliberately resolved to the same test player.
local reputation=ProjectALife.Reputation.playerKey
ProjectALife.Reputation.playerKey=function(player) if player==nearby then return 'tester' end; return reputation(player) end
assert(E.site(site.id,nearby))
local person=R.person(nearby); person.nextAid=0
local items=bag:getInventory():getItems():size()
assert(E.aid(site,bag,g,nearby) and bag:getInventory():getItems():size()==items-1)
assert(not E.aid(site,bag,g,nearby))
person.nextDonation=0
T.playerInventory:AddItem(instanceItem('Base.CannedCorn'))
assert(E.donate(site,bag,g,nearby) and bag:getInventory():getItems():size()==items)
assert(not E.donate(site,bag,g,nearby))
person.nextClothing=0
assert(E.aid(site,bag,g,nearby,true) and not E.aid(site,bag,g,nearby,true))
-- No stock replenishment by repeated requests; a looted bag never respawns.
world={}; E.nextTick=0; E.step({p}); assert(site.status=='abandoned' and not E.bag(site))
-- Branches retain actual doctrines; mercy never runs the explosive gather phase.
g.doctrine='mercy'; local uid='society-preacher'
T.records[uid]={uid=uid,generation=1,lifecycle='active',factionId=C.faction,profileId='gloombox_chor_preacher'}
ProjectALife.Watchdog.bindings[uid]={generation=1,shell=T.body(1040,1000)}
S.scene={id='mercy-test',variant='procession',phase='gather',uids={uid},route={point,point},step=1,created=T.time,at=T.time,members={},groupId=g.id}
local blasts=T.blasts or 0; S.sceneTick(); assert(S.scene.phase=='exit' and (T.blasts or 0)==blasts)
S.finish('test')
-- Exposing an actual stash moves the original items, never awards duplicate loot.
local owner=R.person(p); owner.stash={id='proof-cache',groupId=receiver.id,x=1000,y=1000,z=0}
local cache=instanceItem('Base.Bag_DuffelBag'); cache:getModData().WhiteChorCache='proof-cache'
local stolen=instanceItem('Base.TinnedBeans'); cache:getInventory():AddItem(stolen); world={cache}
local previous=E.score(receiver,p)
assert(not E.recover(nearby,'proof-cache',true))
assert(E.recover(p,'proof-cache',true) and E.score(receiver,p)==previous-3)
assert(not E.recover(p,'proof-cache',true))
local found=false; for _,item in ipairs(T.playerInventory.items) do if item==stolen then found=true end end; assert(found)
-- Persuasion uses the bound member ID, waits for physical movement, retains the voice.
g.doctrine='purity'; E.record(g,p,'supported')
local member; for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_novice' then member=m; break end end
local novice='society-novice'
T.records[novice]={uid=novice,generation=1,lifecycle='active',factionId=C.faction,profileId=member.profile}
ProjectALife.Watchdog.bindings[novice]={generation=1,shell=T.body(1000,1000)}
S.scene={id='leave-test',variant='patrol',phase='walk',uids={novice},route={{x=1000,y=1000,z=0}},step=1,created=T.time,at=T.time,members={},groupId=g.id}
g.rendered={scene=S.scene.id,bindings={[novice]=member.id}}; g.nextPersuasion=0
local memory=C.stories.memory(p); memory.attacks=0; memory.kills=0
assert(not E.persuade(p,{uid=novice,generation=99}))
assert(E.persuade(p,{uid=novice,generation=1}))
local population=W.demography.population()
E.departure(S.scene); assert(W.demography.population()==population)
local target=S.scene.departure.target
ProjectALife.Watchdog.bindings[novice].shell=T.body(target.x,target.y)
T.time=T.time+16000; E.departure(S.scene)
assert(W.demography.population()==population-1 and not S.scene.departure)
local retained=false; for _,v in ipairs(C.tales.voices()) do if v.id==member.id then retained=true; assert(v.player=='tester' and v.status=='free') end end; assert(retained)
for _,m in ipairs(g.members) do assert(m.id~=member.id) end
S.finish('test_departure')
-- News budget is bounded, and branch-specific hostility blocks joining, not all gameplay.
for i=1,200 do E.record(receiver,p,'exposed') end
assert(#d.news==E.settings.maxNews and not E.allowedJoin(receiver,p))
-- Recent aid cannot be donated back to farm reputation.
world={bag}; site.status='open'; person.nextDonation=0
local inventory=T.playerInventory; local held=inventory.items; inventory.items={}
local aid=instanceItem('Base.TinnedBeans'); aid:getModData().WhiteChorAid=true; inventory:AddItem(aid)
assert(not E.donate(site,bag,g,nearby) and inventory:getItems():get(0)==aid)
inventory.items=held
-- Depleted supplies cannot open a point; safehouse/home ownership takes precedence.
local reserves=g.supplies; g.supplies=0; g.nextShelter=0
assert(not E.found(g,{x=1500,y=1000,z=0},{p}))
g.supplies=reserves
local home=R.person(p).home; R.person(p).home={x=1040,y=1000,z=0}
assert(not E.publicSquare(T.square)); R.person(p).home=home
SafeHouse.getSafeHouse=function() return {} end; assert(not E.publicSquare(T.square))
SafeHouse.getSafeHouse=function() return nil end
-- The client exposes world actions only through real ground-item metadata.
local K=C.client; local menu={}
local context={addOption=function(_,label,...) menu[label]={...}; return {} end,addSubMenu=function() end}
K.menu(0,context,{{getItem=function() return bag end}},false)
assert(menu['Белый хор'] and menu['Попросить порцию из пункта помощи'])
-- Courier delivery and relic options appear only when the player carries those items.
assert(menu['Взять курьерское письмо'] and not menu['Доставить курьерское письмо'] and not menu['Вернуть тетрадь первого голоса'])
local bagInventory=T.societyInventory()
local originalInventory=p.getInventory
p.getInventory=function() return bagInventory end
for i=1,256 do bagInventory:AddItem(instanceItem('Base.Nails')) end
local letter=bagInventory:AddItem(instanceItem('Base.Notebook'))
letter.md.WhiteChorCourier='late-letter'
local pack=bagInventory:AddItem(instanceItem('Base.Bag_DuffelBag')):getInventory()
for i=1,256 do pack:AddItem(instanceItem('Base.Nails')) end
pack:AddItem(instanceItem('Base.Notebook')).md.WhiteChorRelic='late-relic'
menu={}; K.menu(0,context,{{getItem=function() return bag end}},false)
assert(menu['Доставить курьерское письмо'] and menu['Вернуть тетрадь первого голоса'], 'Quest actions must include late inventory entries')
p.getInventory=originalInventory
K.societyCommand(0,'aid',nil,nil,site.id)
assert(T.hello[3]=='societyAction' and T.hello[4].siteId==site.id)
instanceItem=factory; ProjectALife.Reputation.playerKey=reputation
