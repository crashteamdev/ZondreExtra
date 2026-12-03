local C,R,S,W,T=GloomBoxWhiteChor,GloomBoxWhiteChor.recruitment,GloomBoxWhiteChor.server,GloomBoxWhiteChor.world,TEST
assert(R and S.recruitmentInstalled and #C.letters==100)
local unique={}
for i,text in ipairs(C.letters) do
    assert(type(text)=='string' and #text>=250 and not unique[text],'Letter too short or duplicated: '..i)
    unique[text]=true
end
local nativeFactory=instanceItem
local function inventory()
    local inv={items={}}
    inv.AddItem=function(self,item) self.items[#self.items+1]=item; return item end
    inv.Remove=function(self,item) for i,v in ipairs(self.items) do if v==item then table.remove(self.items,i); return end end end
    inv.getItems=function(self) return T.list(self.items) end
    return inv
end
function instanceItem(kind)
    local item={md={},kind=kind,inv=inventory()}
    item.getModData=function(self) return self.md end
    item.setName=function(self,n) self.name=n end
    item.addPage=function(self,_,text) self.page=text end
    item.getInventory=function(self) return self.inv end
    item.getFullType=function(self) return self.kind end
    item.getVisual=function() return nil end
    item.setAge=function(self,n) self.age=n end
    return item
end
function sendAddItemToContainer() T.syncAdd=(T.syncAdd or 0)+1 end
function sendRemoveItemFromContainer() T.syncRemove=(T.syncRemove or 0)+1 end
local p=T.player; p.getInventory=function() return T.playerInventory end
T.playerInventory=inventory(); T.worn={}
p.getWornItems=function() return {size=function() return #T.worn end,getItemByIndex=function(_,i) return T.worn[i+1] end} end
p.transmitHaloNote=function() end
SafeHouse.getSafeHouse=function() return nil end
T.square.getBuilding=function() return {} end
local person=R.person(p)
assert(R.markHome(p) and person.home.x==1000 and not R.markHome(p))
SafeHouse.getSafeHouse=function() return {getOwner=function() return 'other' end,getPlayers=function() return T.list({}) end} end
assert(not R.markHome(p)); SafeHouse.getSafeHouse=function() return nil end
local g=W.store().groups[1]; local letter=R.letter(g)
assert(letter.page:find('Община:') and letter.md.WhiteChorLetter)
-- Validate proximity, live identity, scene membership and generations on the server.
local uid='recruitment-preacher'
T.records[uid]={uid=uid,generation=1,lifecycle='active',profileId='gloombox_chor_preacher',factionId=C.faction}
ProjectALife.Watchdog.bindings[uid]={generation=1,shell=T.body(1000,1000)}
S.scene={id='recruit-test',variant='patrol',phase='walk',uids={uid},route={{x=1040,y=1000,z=0}},groupId=g.id}
assert(not R.join(p,{protocol=C.protocol,uid=uid,generation=2}))
assert(not R.join(p,{protocol=C.protocol,uid='spoof',generation=1}))
local count=W.demography.population()
assert(R.join(p,{protocol=C.protocol,uid=uid,generation=1}))
assert(#T.playerInventory.items==2 and person.joined and W.demography.population()==count)
assert(not R.join(p,{protocol=C.protocol,uid=uid,generation=1}))
T.worn=T.playerInventory.items; assert(R.friendly(p))
T.worn={T.playerInventory.items[1]}; assert(not R.friendly(p))
-- Actual stolen items remain in a physical, recoverable cache; no weapons are taken.
local source=inventory(); local beans=instanceItem('Base.TinnedBeans'); source:AddItem(beans)
source:AddItem(instanceItem('Base.AssaultRifle'))
T.square.getObjects=function() return T.list({{getContainer=function() return source end}}) end
local world={}
T.square.AddWorldInventoryItem=function(_,item) world[#world+1]=item; return item end
T.square.getWorldObjects=function() local result={}; for _,item in ipairs(world) do local v=item; result[#result+1]={getItem=function() return v end} end; return T.list(result) end
person.lastWhite=T.hour-100; person.stash=nil
R.mischief(person,S.scene,T.square)
assert(#source.items==1 and source.items[1].kind=='Base.AssaultRifle')
local cache=R.stash(person,S.scene); assert(cache:getItems():get(0)==beans)
-- Already worn members get a grace period; missing caches are never recreated.
source:AddItem(instanceItem('Base.Soap2')); person.lastWhite=T.hour
R.mischief(person,S.scene,T.square); assert(#source.items==2)
world={}; assert(not R.stash(person,S.scene) and #world==0)
-- Home deliveries only happen after a real bound actor reaches the marked room.
person.lastWhite=T.hour-100; person.joined=false; person.encounters=3
S.scene.visitor={key=p:getUsername(),home={x=1000,y=1000,z=0},started=T.time}
-- Returning owner cancels without delivery; an absent owner allows physical delivery.
S.sceneTick(); assert(not S.scene and #world==0)
S.scene={id='visit-test',variant='patrol',phase='walk',uids={uid},route={{x=1040,y=1000,z=0}},groupId=g.id,
    visitor={key=p:getUsername(),home={x=1000,y=1000,z=0},started=T.time}}
local oldX=p.getX; p.getX=function() return 1080 end
T.zombies={}; S.sceneTick(); p.getX=oldX
assert(not S.scene and #world>=1 and world[1].md.WhiteChorLetter)
-- Public notes have a permanent bounded site budget and do not mutate roster IDs.
local d=R.store(); d.sites={}; d.nextWorld=0
g.x,g.y=1000,1000; R.worldLetter({p}); assert(#d.sites==1)
local n=#world; R.worldLetter({p}); assert(#world==n)
for i=1,R.settings.maxSites do d.sites[i]={x=i*100,y=1000,z=0} end
d.nextWorld=0; R.worldLetter({p}); assert(#world==n)
-- Legacy sites expire after two game weeks; a picked-up letter frees its site at once.
assert(d.sites[1].hour==T.hour)
local savedHour=T.hour; T.hour=T.hour+R.settings.siteHours
d.nextWorld=0; R.worldLetter({p}); assert(#world==n+1 and #d.sites==1 and d.sites[1].letter==world[#world].md.WhiteChorLetter)
local placed=table.remove(world); d.nextWorld=0; local before=#d.sites
R.pruneSites(d); assert(#d.sites==before-1,'A picked-up letter frees its site')
world[#world+1]=placed; d.sites={}; T.hour=savedHour
R.settings.worldLetters=false; d.nextWorld=0; R.worldLetter({p}); assert(#world==n+1); R.settings.worldLetters=true
world[#world]=nil
-- Every authored letter is reachable and a full cycle repeats only after 100.
local oldSequence=d.sequence; d.sequence=0
local pages={}
for i=1,100 do
    local item=R.letter(g)
    assert(item.md.WhiteChorLetter==i and not pages[item.page])
    pages[item.page]=true
end
local repeated=R.letter(g)
assert(repeated.md.WhiteChorLetter==101 and pages[repeated.page])
d.sequence=oldSequence
T.societyInventory=inventory; T.societyItemFactory=instanceItem
instanceItem=nativeFactory
-- Client affordances are gated by an authoritative, fresh recruiter directive.
local K=C.client; local options={}
local context={addOption=function(_,label,...) options[label]={...}; return {} end,addSubMenu=function() end}
local directive={protocol=1,uid=uid,generation=1,phase='walk',target={x=1000,y=1000,z=0},sequence=999,leaseMs=15000,recruitable=true}
K.receive(C.module,'directive',directive); K.menu(0,context,{},false)
assert(options['Это моё жилище'] and options['Попросить принять в хор'])
K.recruitmentCommand(0,'chorJoin',uid,1)
assert(T.hello[3]=='chorJoin' and T.hello[4].uid==uid and T.hello[4].generation==1)
