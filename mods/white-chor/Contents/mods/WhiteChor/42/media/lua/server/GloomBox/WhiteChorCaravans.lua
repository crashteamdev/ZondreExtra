if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local V={active={},byUid={},nextTick=0,settings={enabled=true,maxActive=2,maxFood=4,foodReserve=4,supplyPerFood=5,gapHours=12,stallMs=90000,missingMs=30000,maxMs=1200000}}
C.caravans=V
local function now() return getTimestampMs() end
local function hour() return getGameTime():getWorldAgeHours() end
local function site(id)
    for _,s in ipairs(C.society.store().shelters) do if s.id==id then return s end end
end
local function body(member)
    local a=ProjectALife.ActorRegistry.peek(member.uid); local b=ProjectALife.Watchdog.bindings[member.uid]
    if a and a.generation==member.generation and a.lifecycle=='active' and b and b.generation==a.generation
        and b.shell and not b.shell:isDead() then
        local md=b.shell:getModData()
        if md.ProjectALifeUID==member.uid and md.ProjectALifeGeneration==member.generation then return a,b.shell end
    end
end
local function contains(inventory,item)
    local items=inventory:getItems()
    for i=0,items:size()-1 do if items:get(i)==item then return true end end
    return false
end
function V.store()
    local d=C.city.store(); d.caravans=d.caravans or {sequence=0,journal={}}
    return d.caravans
end
function V.stockTarget(s)
    if not s.city then return 4 end
    for _,link in ipairs(C.city.store().links) do if link.from==s.id then return 12 end end
    return 4
end
local function remember(m,state,reason)
    m.log.state=state; m.log.reason=reason; m.log.updatedHour=hour()
end
local function say(m,text)
    local _,shell=body(m.members[1])
    if shell and ProjectALife.Speech and ProjectALife.Speech.say then pcall(ProjectALife.Speech.say,shell,text,{earshot=35}) end
end
function V.transfer(item,from,to)
    if not contains(from,item) then return false end
    from:Remove(item)
    local ok,result=pcall(function() return to:AddItem(item) end)
    if not ok or not result then from:AddItem(item); return false end
    pcall(sendRemoveItemFromContainer,from,item); pcall(sendAddItemToContainer,to,item)
    return true
end
-- Update both native policy representations: Movement can prefer shell modData
-- over ActorRegistry.memory.admin. Client owner applies the same granted anchor.
function V.leash(member,anchor)
    local a,shell=body(member); if not a or not ProjectALife.ActorRegistry.update then return false end
    local updated=ProjectALife.ActorRegistry.update(a.uid,a.revision,function(current)
        current.memory=current.memory or {}; local memory=current.memory
        memory.stance='defend'; memory.stanceAnchor=C.copy(anchor); memory.garrisonPost=C.copy(anchor); memory.holdPost=false
        memory.admin=memory.admin or {}; memory.admin.leash={x=anchor.x,y=anchor.y,z=0,radius=14}
    end)
    if not updated then return false end
    local md=shell:getModData()
    md.ProjectALifeLeashX=anchor.x; md.ProjectALifeLeashY=anchor.y; md.ProjectALifeLeashZ=0
    md.ProjectALifeLeashRadius=14; md.ProjectALifeAdminStationary=false
    return true
end
function V.anchor(uid)
    local m=V.byUid[uid]; if not m then return end
    for _,member in ipairs(m.members) do if member.uid==uid and body(member) then return m.path[m.index] end end
end
function V.keeps(base)
    for _,m in pairs(V.active) do if m.base==base then return true end end
    return false
end
function V.control(base,a,shell)
    local m=V.byUid[a.uid]; if not m or m.base~=base then return false end
    local matched=false
    for _,member in ipairs(m.members) do if member.uid==a.uid and member.generation==a.generation then matched=true end end
    if not matched then return false end
    local anchor=m.path[m.index]
    local _,stamp=C.defense.threat(base,shell,anchor)
    C.server.directive(a,'guard',anchor,nil,'walk',stamp or {kind='none',anchor=C.copy(anchor)})
    return true
end
function V.cargoInventory(m)
    local _,shell=body(m.members[1]); return shell and shell.getInventory and shell:getInventory(),shell
end
function V.resolve(entry,inventory,m)
    if contains(inventory,entry.item) then return entry.item end
    local items=inventory:getItems()
    for i=0,items:size()-1 do
        local item=items:get(i); local md=item:getModData()
        if md.ProjectALifeRecoveredFrom==m.id and md.ProjectALifeRecoveredItemID==entry.slot then entry.item=item; return item end
    end
end
local function clearTag(entry)
    local md=entry.item:getModData()
    md.ProjectALifeScavenged=entry.previous.scavenged
    md.ProjectALifeRecoveredFrom=entry.previous.from
    md.ProjectALifeRecoveredItemID=entry.previous.id
end
function V.unload(m,destination,refund)
    local from,carrier=V.cargoInventory(m)
    local bag=destination and destination.status=='open' and C.society.bag(destination)
    local q=destination and getCell():getGridSquare(destination.x,destination.y,0)
    if not from or not bag or not C.society.publicSquare(q) or C.distance(C.position(carrier),destination)>3 then return 0 end
    local stock=bag:getInventory(); local g=C.world.group(destination.groupId); if not g then return 0 end
    local count=0
    for _,entry in ipairs(m.cargo) do
        if not entry.done and V.resolve(entry,from,m) and stock:getItems():size()<36 and V.transfer(entry.item,from,stock) then
            entry.done=true; count=count+1
            clearTag(entry)
            g.supplies=(g.supplies or 0)+V.settings.supplyPerFood
            if refund then m.log.refunded=m.log.refunded+V.settings.supplyPerFood
            else m.log.delivered=m.log.delivered+V.settings.supplyPerFood end
        end
    end
    return count
end
function V.drop(m)
    local inv,carrier=V.cargoInventory(m); if not inv then return end -- never take cargo from a corpse
    local remaining=0; for _,e in ipairs(m.cargo) do if not e.done and V.resolve(e,inv,m) then remaining=remaining+1 end end
    if remaining==0 then return end
    local p=C.position(carrier); local q=getCell():getGridSquare(p.x,p.y,0)
    if not q or not C.city.passable(p) then return end
    local bag=instanceItem('Base.Bag_DuffelBag'); if not bag then return end
    bag:setName('Белый хор — оставленный груз'); bag:getModData().WhiteChorCaravan=m.id
    if not q:AddWorldInventoryItem(bag,0.5,0.5,0) then return end
    for _,e in ipairs(m.cargo) do
        if not e.done and V.resolve(e,inv,m) and V.transfer(e.item,inv,bag:getInventory()) then e.done=true; clearTag(e); m.log.cached=m.log.cached+1 end
    end
    m.log.cache={x=p.x,y=p.y,z=p.z}
end
function V.finish(m,reason)
    if V.active[m.id]~=m then return end
    C.world.capture(m.base.group)
    V.unload(m,m.source,true)
    V.drop(m)
    for _,member in ipairs(m.members) do
        V.byUid[member.uid]=nil
        V.leash(member,m.source)
    end
    V.active[m.id]=nil
    remember(m,m.log.delivered>0 and 'delivered' or 'failed',reason)
    m.log.lost=math.max(0,m.log.loaded-m.log.delivered-m.log.refunded)
    C.world.note(m.base.group,'caravan_finished',m.id..':'..reason..':delivered='..m.log.delivered)
end
function V.detach(base,reason)
    local missions={}; for _,m in pairs(V.active) do if m.base==base then missions[#missions+1]=m end end
    for _,m in ipairs(missions) do V.finish(m,reason) end
end
function V.start(link)
    if C.cityBackground and C.cityBackground.hasCargo(link) then return false end
    if not V.settings.enabled or not C.server.ready or not C.server.settings.enabled then return false end
    if (link.untilHour or 0)<hour() or hour()<(link.nextSupply or 0) then return false end
    local source,destination=site(link.from),site(link.to)
    local base=source and C.defense.active[source.id]
    local from=source and C.world.group(source.groupId); local to=destination and C.world.group(destination.groupId)
    if not source or not destination or source.status~='open' or destination.status~='open' or source.cityState~='controlled'
        or not C.city.connected()[destination.id] or not base or not base.ready or not from or not to or V.keeps(base)
        or not ProjectALife.ActorRegistry.update or not C.society.accessible(source) or not C.society.accessible(destination) then return false end
    local count=0; for _ in pairs(V.active) do count=count+1 end
    if count>=V.settings.maxActive or type(link.path)~='table' or #link.path<2 or #link.path>481
        or C.distance(link.path[1],source)>1.5 or C.distance(link.path[#link.path],destination)>1.5 then return false end
    local guards={}
    for uid in pairs(base.bindings) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        local member=a and {uid=uid,generation=a.generation}
        local _,shell=body(member or {uid='',generation=-1})
        if a and C.role(a)=='guard' and shell and C.distance(C.position(shell),source)<=10 and shell.getInventory then guards[#guards+1]=member end
    end
    if #guards<4 then return false end -- two keepers remain at the source
    table.sort(guards,function(a,b)
        local ap=ProjectALife.ActorRegistry.peek(a.uid).profileId=='gloombox_chor_guard'
        local bp=ProjectALife.ActorRegistry.peek(b.uid).profileId=='gloombox_chor_guard'
        if ap~=bp then return ap end; return a.uid<b.uid
    end)
    local escort=#guards
    local selected={guards[1],guards[escort]}
    local bag=C.society.bag(source); local targetBag=C.society.bag(destination)
    if not bag or not targetBag or targetBag:getInventory():getItems():size()>32 then return false end
    local stock=bag:getInventory(); local items=stock:getItems(); local food={}
    for i=0,items:size()-1 do
        local item=items:get(i); local kind=item:getFullType()
        if kind=='Base.TinnedBeans' or kind=='Base.CannedCorn' then food[#food+1]=item end
    end
    local targetFood=0; local targetItems=targetBag:getInventory():getItems()
    for i=0,targetItems:size()-1 do
        local kind=targetItems:get(i):getFullType()
        if kind=='Base.TinnedBeans' or kind=='Base.CannedCorn' then targetFood=targetFood+1 end
    end
    local need=math.max((#to.members*4-(to.supplies or 0))/V.settings.supplyPerFood,8-targetFood)
    local amount=math.floor(math.max(0,math.min(V.settings.maxFood,#food-V.settings.foodReserve,
        ((from.supplies or 0)-#from.members*2)/V.settings.supplyPerFood,
        need)))
    if amount<1 then return false end
    local route={}; for _,p in ipairs(link.path) do route[#route+1]={x=p.x,y=p.y,z=0} end
    local d=V.store(); d.sequence=d.sequence+1
    local id='chor-caravan:'..d.sequence
    local log={id=id,from=source.id,to=destination.id,state='loading',loaded=0,delivered=0,refunded=0,cached=0,hour=hour()}
    log.context=C.rhythm and C.rhythm.caravanContext(to,targetFood) or 'routine'
    d.journal[#d.journal+1]=log
    while #d.journal>32 do table.remove(d.journal,1) end
    local m={id=id,base=base,source=source,destination=destination,members=selected,path=route,index=1,direction=1,
        phase='outbound',cargo={},log=log,started=now(),progress=now(),best=math.huge}
    V.active[id]=m; for _,member in ipairs(selected) do V.byUid[member.uid]=m end
    for _,member in ipairs(selected) do if not V.leash(member,route[1]) then V.finish(m,'leash_failed'); return false end end
    local inv=V.cargoInventory(m)
    for i=1,amount do
        if V.transfer(food[i],stock,inv) then
            local md=food[i]:getModData()
            local entry={item=food[i],slot=i,previous={scavenged=md.ProjectALifeScavenged,from=md.ProjectALifeRecoveredFrom,id=md.ProjectALifeRecoveredItemID}}
            md.ProjectALifeScavenged=true; md.ProjectALifeRecoveredFrom=id; md.ProjectALifeRecoveredItemID=i
            m.cargo[#m.cargo+1]=entry; from.supplies=from.supplies-V.settings.supplyPerFood
            log.loaded=log.loaded+V.settings.supplyPerFood
        end
    end
    if #m.cargo==0 then V.finish(m,'empty_load'); return false end
    link.nextSupply=hour()+(log.context=='emergency' and 6 or V.settings.gapHours)
    remember(m,'outbound','departed'); C.world.note(from,'caravan_departed',id..':food='..#m.cargo)
    say(m,log.context=='emergency' and 'В другом доме закончилась пища. Несём последнее, что можем выделить; не задерживайте белую дорогу.' or
        'Несём припасы братьям. Белая дорога должна оставаться открытой.')
    return true
end
function V.turn(m,reason)
    if m.phase=='returning' then V.finish(m,reason); return end
    if reason~='unloaded' then
        m.log.circumstance=(m.log.delivered or 0)<(m.log.loaded or 0) and 'incomplete_return' or 'returning'
        say(m,'Дорога не приняла нас. Возвращаем то, что осталось; у дома будут ждать объяснения.')
    end
    m.phase='returning'; m.direction=-1; m.progress=now(); m.best=math.huge
    remember(m,'returning',reason)
    V.advance(m,m.reachedIndex or 1)
end
function V.advance(m,index)
    m.index=index; m.best=math.huge; m.progress=now()
    for _,member in ipairs(m.members) do
        if not member.dead and not V.leash(member,m.path[index]) then V.finish(m,'leash_failed'); return end
    end
end
function V.tickMission(m)
    if C.defense.active[m.source.id]~=m.base or m.source.status~='open' then V.finish(m,'source_lost'); return end
    if now()-m.started>V.settings.maxMs then V.finish(m,'journey_timeout'); return end
    if m.phase=='outbound' and m.destination.status~='open' then V.turn(m,'destination_lost'); return end
    local maximum,arrived=0,true
    for i,member in ipairs(m.members) do
        local a,shell=body(member)
        if not a then
            local record=ProjectALife.ActorRegistry.peek(member.uid)
            if record and record.generation~=member.generation then V.finish(m,'identity_changed'); return end
            if record and record.generation==member.generation and record.lifecycle=='dead' then
                member.dead=true; C.world.capture(m.base.group)
                if i==1 then V.finish(m,'carrier_dead'); return end
                if m.phase~='returning' then
                    V.turn(m,'escort_dead')
                    return -- recheck the carrier's position against the new waypoint next tick
                end
            elseif not member.dead then
                member.missingSince=member.missingSince or now()
                if now()-member.missingSince>V.settings.missingMs then V.finish(m,'unknown_binding'); return end
                return -- wait for rehydration; missing is not death
            end
        else
            member.missingSince=nil
            local distance=C.distance(C.position(shell),m.path[m.index]); maximum=math.max(maximum,distance)
            if distance>2 then arrived=false end
            if not C.city.passable(C.position(shell)) then V.finish(m,'private_or_unloaded'); return end
            if i==1 and m.phase=='outbound' then
                local crowd=0; local here=C.position(shell)
                for _,e in ipairs(C.server.liveZombies()) do
                    if not e.owned and not e.uid and C.distance(e.p,here)<12 then crowd=crowd+1 end
                end
                if crowd>=8 then V.turn(m,'crowd'); return end
            end
        end
    end
    if maximum<m.best-0.5 then m.best=maximum; m.progress=now() end
    if now()-m.progress>V.settings.stallMs then V.turn(m,'stalled'); return end
    if not arrived then return end
    m.reachedIndex=m.index
    if m.direction==1 and m.index==#m.path then
        if m.destination.status~='open' then V.turn(m,'destination_lost'); return end
        m.unloadAt=m.unloadAt or now()+5000
        if now()<m.unloadAt then return end
        if V.unload(m,m.destination,false)>0 then say(m,'Мы принесли пищу. Хор не оставляет своих.') end
        V.turn(m,'unloaded'); return
    end
    if m.direction==-1 and m.index==1 then V.finish(m,'returned'); return end
    local nextIndex=math.max(1,math.min(#m.path,m.index+m.direction*6))
    local previous=m.path[m.index]
    for index=m.index+m.direction,nextIndex,m.direction do
        local p=m.path[index]
        if not C.city.passable(p) or not C.experience.pathClear(previous,p,C.city.passable) then
            if C.rhythm and C.rhythm.waitBlocked(m) then
                if not m.waitSpoken then say(m,'Проход закрыт. Подождём немного, но не оставим припасы на дороге.'); m.waitSpoken=true end
                return
            end
            V.turn(m,'blocked'); return
        end
        previous=p
    end
    m.blockedIndex=nil; m.blockedUntil=nil; m.waitSpoken=nil
    V.advance(m,nextIndex)
end
function V.recover()
    -- No recreation of uncertain inventories or crediting a delivery after restart.
    for _,log in ipairs(V.store().journal) do
        if log.state=='loading' or log.state=='outbound' or log.state=='returning' then
            log.state='interrupted'; log.reason='restart'; log.lost=math.max(0,log.loaded-log.delivered-log.refunded)
        end
    end
    V.active={}; V.byUid={}
end
function V.step()
    if now()<V.nextTick then return end; V.nextTick=now()+500
    local players=getOnlinePlayers()
    local allowed=C.server.ready and C.server.settings.enabled and players:size()>0
    local missions={}; for _,m in pairs(V.active) do missions[#missions+1]=m end
    for _,m in ipairs(missions) do
        local ok,err=pcall(function()
            if not allowed then V.finish(m,'inactive') else V.tickMission(m) end
        end)
        if not ok then
            print('[WHITE-CHOR-CARAVAN] '..tostring(err))
            local cleaned=pcall(V.finish,m,'error')
            if not cleaned then
                for _,member in ipairs(m.members) do V.byUid[member.uid]=nil; pcall(V.leash,member,m.source) end
                V.active[m.id]=nil; remember(m,'failed','cleanup_error')
            end
        end
    end
end
function C.installCaravans()
    if V.installed or not C.city or not C.city.installed then return end
    V.installed=true
    C.city.supply=V.start -- replaces instant strategic transfer; no double credit
    local recover=C.world.recover
    function C.world.recover(...) V.recover(); return recover(...) end
    Events.OnTick.Add(function() C.server.withFrame(V.step) end)
end
if C.server then C.installCaravans() end
return V
