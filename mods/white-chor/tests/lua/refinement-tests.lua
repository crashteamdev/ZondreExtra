local C,T=GloomBoxWhiteChor,TEST
local R,E,W,S=C.recruitment,C.society,C.world,C.server
local g=W.store().groups[1]; local p=T.player
local factory=instanceItem; instanceItem=T.societyItemFactory
-- Context history survives a fresh recipient table, and theme exhaustion is bounded.
local recipient={letters={},joined=false}; local seen={}
local first,last=R.letterRange(g,recipient,'home')
for i=first,last do
    local n=R.letter(g,recipient,'home'); local id=n:getModData().WhiteChorText
    assert(id>=first and id<=last and not seen[id]); seen[id]=true
end
local loaded=C.copy(recipient); R.letter(g,loaded,'home'); assert(#loaded.letters==1)
local a,b={letters={}},{letters={}}
assert(R.letter(g,a,'home'):getModData().WhiteChorText==R.letter(g,b,'home'):getModData().WhiteChorText)
-- Failed placement rolls back recipient selection; no imaginary encounter.
local add=T.square.AddWorldInventoryItem
T.square.AddWorldInventoryItem=function() return nil end
local count=#loaded.letters
assert(not R.deposit(loaded,{groupId=g.id},{x=1000,y=1000,z=0},false) and #loaded.letters==count)
T.square.AddWorldInventoryItem=add
-- Minor grievances forgive; casualties keep a durable floor and evidence persists.
local mild={score=-1,hour=T.hour}; local serious={score=-12,hour=T.hour,serious=true,hasEvidence=true}
T.hour=T.hour+720; E.decay(mild); E.decay(serious)
assert(mild.score==0 and serious.score==-8 and serious.hasEvidence)
local person=R.person(p); person.pendingVisit={groupId=g.id}; person.visitFailures=0
person.nextSocietyCommand=T.time+100000
g.pendingDeparture={memberId=g.members[1].id,player='tester',hour=T.hour}
local population=W.demography.population(); local news=#E.store().news
local history=C.copy(person.letters or {}); W.recover()
assert(not person.pendingVisit and not person.nextSocietyCommand and person.visitFailures==1)
assert(person.nextVisit==T.hour+R.settings.visitGap*2 and not g.pendingDeparture and W.demography.population()==population)
assert(#E.store().news==news and #(person.letters or {})==#history)
-- Existing shelter restocks only near a living community, spending finite supplies.
local bag=instanceItem('Base.Bag_DuffelBag'); bag:getModData().WhiteChorShelter='refinement-site'
local objects=T.square.getWorldObjects; T.square.getWorldObjects=function() return T.list({{getItem=function() return bag end}}) end
local accessible=E.accessible; E.accessible=function() return true end
g.x,g.y,g.supplies=1000,1000,#g.members+20
local site={id='refinement-site',groupId=g.id,x=1040,y=1000,status='open'}
local reserves=g.supplies
assert(E.restock(g,site) and g.supplies==reserves-4 and bag:getInventory():getItems():size()==4)
local inventory=p.getInventory; p.getInventory=function() return {AddItem=function() return nil end} end
person.nextAid=0; local original=bag:getInventory():getItems():get(0)
assert(not E.aid(site,bag,g,p,false) and bag:getInventory():getItems():size()==4 and person.nextAid==0)
local retained=false; for _,item in ipairs(bag:getInventory().items) do if item==original then retained=true end end
assert(retained and not original:getModData().WhiteChorAid); p.getInventory=inventory
assert(not E.restock(g,site)); site.nextRestock=0
bag:getInventory().items={}; g.x=2000; assert(not E.restock(g,site)); g.x=1000
g.supplies=0; assert(not E.restock(g,site)); g.supplies=reserves
E.accessible=accessible; T.square.getWorldObjects=objects
-- Native collision gate rejects a sealed room; no guessed approach through walls.
local outside,blocked=T.square.isOutside,T.square.isBlockedTo
T.square.isOutside=function() return false end; T.square.isBlockedTo=function() return true end
assert(not E.accessible({x=1040,y=1000,z=0}))
T.square.isOutside=outside; T.square.isBlockedTo=blocked
-- A timer alone must not convert a stranded procession into an explosive ritual.
local uid='refinement-preacher'
T.records[uid]={uid=uid,generation=1,lifecycle='active',profileId='gloombox_chor_preacher',factionId=C.faction}
ProjectALife.Watchdog.bindings[uid]={generation=1,shell=T.body(1000,1000)}
g.doctrine='purity'
S.scene={id='blocked-route',variant='procession',phase='walk',uids={uid},route={{x=1100,y=1000,z=0}},step=1,created=T.time,at=T.time-50000,groupId=g.id,members={}}
S.sceneTick(); assert(S.scene and S.scene.phase=='walk' and S.scene.step==1)
S.scene.at=T.time-180001; local blasts=T.blasts or 0; S.sceneTick()
assert(not S.scene and (T.blasts or 0)==blasts)
instanceItem=factory
