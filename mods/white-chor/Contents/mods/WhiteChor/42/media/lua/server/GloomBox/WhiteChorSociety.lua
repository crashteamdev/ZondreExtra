if not isServer() then return end
local C=GloomBoxWhiteChor
local Society={settings={maxShelters=12,maxNews=128,newsDelay=6,contactRange=240},nextTick=0}
C.society=Society
local function hour() return getGameTime():getWorldAgeHours() end
local function now() return getTimestampMs() end
local function clamp(n,a,b) return math.max(a,math.min(b,n)) end
local function sq(p) return getCell():getGridSquare(math.floor(p.x),math.floor(p.y),p.z or 0) end
local function key(p) return ProjectALife.Reputation.playerKey(p) end
local function tell(p,text) C.server.notify(p,text) end
function Society.store()
    local d=C.world.store()
    d.districts=d.districts or {}; d.shelters=d.shelters or {}; d.news=d.news or {}
    d.newsSequence=d.newsSequence or 0
    return d
end
function Society.branch(g)
    g.doctrine=g.doctrine or ((tonumber(string.match(g.id,'(%d+)$')) or 1)%2==0 and 'mercy' or 'purity')
    return g.doctrine
end
function Society.district(point)
    local G=ProjectALife.RoadGraph
    if not G or not G.nearest then return end
    local id=G.nearest(point.x,point.y,'town'); if not id then return end
    local node=G.nodes[id]; if not node or C.distance(point,node)>1800 then return end
    local d=Society.store(); d.districts[id]=d.districts[id] or {id=id,heat=0,lastHour=hour()}
    return d.districts[id]
end
function Society.heat(point) local r=Society.district(point); return r and r.heat or 0 end
function Society.score(g,p)
    local m=g.knowledge and g.knowledge[key(p)]
    if not m then return 0 end
    Society.decay(m)
    return m.score
end
function Society.decay(m)
    local h=hour(); local elapsed=math.max(0,h-(m.decayHour or m.hour or h))
    m.decayHour=h
    -- Forgive minor friction over days, without erasing deaths or evidence.
    local score=m.score or 0; local floor=m.serious and -8 or 0
    if score<floor then m.score=math.min(floor,score+elapsed/72)
    elseif score>0 then m.score=math.max(0,score-elapsed/336) end
end
function Society.apply(g,event)
    g.knowledge=g.knowledge or {}; g.knowledgeOrder=g.knowledgeOrder or {}
    local m=g.knowledge[event.player]
    if not m then
        m={score=0}; g.knowledge[event.player]=m; g.knowledgeOrder[#g.knowledgeOrder+1]=event.player
        while #g.knowledgeOrder>128 do g.knowledge[table.remove(g.knowledgeOrder,1)]=nil end
    end
    Society.decay(m)
    local value=({supported=2,saved=3,recovered=2,attacks=-1,kills=-6,leaders=-8})[event.kind]
    if event.kind=='kills' or event.kind=='leaders' then m.serious=true end
    if event.kind=='attacks' and m.lastKind=='attacks' and hour()-(m.hour or 0)<6 then value=-0.25 end
    if event.kind=='exposed' then value=Society.branch(g)=='mercy' and 3 or -3 end
    if event.kind=='exposed' then m.hasEvidence=true end
    if event.kind=='departures' then value=Society.branch(g)=='mercy' and 2 or -2 end
    m.score=clamp(m.score+(value or 0),-20,20); m.lastKind=event.kind; m.hour=hour()
end
function Society.record(g,p,kind)
    local k=type(p)=='string' and p or key(p); if not k or not g then return end
    local d=Society.store(); d.newsSequence=d.newsSequence+1
    local event={id=d.newsSequence,player=k,kind=kind,carriers={[g.id]=hour()},origin=g.id,hour=hour()}
    Society.apply(g,event); d.news[#d.news+1]=event
    while #d.news>Society.settings.maxNews do table.remove(d.news,1) end
end
function Society.allowedJoin(g,p)
    return not C.stories.distrust(p) and Society.score(g,p)>(Society.branch(g)=='purity' and -3 or -8)
end
function Society.shelterReport(g)
    local latest
    for _,site in ipairs(Society.store().shelters) do if site.groupId==g.id then latest=site end end
    if not latest then return 'Пока у нас нет своего пункта помощи.' end
    local place=latest.x..', '..latest.y
    if latest.status~='open' then return 'Прежний пункт у '..place..' больше не обслуживается. Не рассчитывай на помощь там.' end
    if C.distance(g,latest)>1500 then return 'Мы ушли от пункта у '..place..'. Что там осталось, сейчас не знаем.' end
    local bag=Society.bag(latest)
    if not bag then return 'Последний известный пункт был у '..place..'. Сейчас его запасы не проверены; это след, не обещание.' end
    local items=bag:getInventory():getItems(); local food=0
    for i=0,items:size()-1 do local kind=items:get(i):getFullType()
        if kind=='Base.TinnedBeans' or kind=='Base.CannedCorn' then food=food+1 end
    end
    if food==0 then return 'Пункт у '..place..' остался без еды. Не рассчитывай на порцию, пока не принесут припасы.' end
    return 'У '..place..' есть пункт помощи. Еда пока осталась, но запас не бесконечен.'
end
function Society.newsText(g,p)
    local score=Society.score(g,p); local relation
    if C.stories.distrust(p) or score<=-5 then relation='Твоих поступков здесь пока опасаются.'
    elseif score<0 then relation='Старшие пока сомневаются в тебе.'
    elseif score>=5 then relation='Тебя здесь помнят добрым словом.'
    elseif score>=1 then relation='Твои поступки здесь заметили.'
    else relation='Мы пока мало знаем о тебе.' end
    local heat=Society.heat(g)
    local influence=heat>=0.6 and 'В этом районе нас часто встречают.' or
        (heat>=0.25 and 'Здесь уже знают людей в белом.' or 'В этих местах наш голос пока редок.')
    return (Society.branch(g)=='mercy' and 'Живым нужны руки помощи, а не жертвы. ' or
        'Мы ищем очищение; помощь не отменяет обряда. Держись вдали от заряда. ')..relation..' '..influence..' '..Society.shelterReport(g)..(C.city and C.city.report() or '')
end
function Society.diagnostics(g,p)
    return {score=Society.score(g,p),heat=Society.heat(g),branch=Society.branch(g),distrust=C.stories.distrust(p)}
end
function Society.publicSquare(q)
    if not q or not q:hasFloor() or not q:getBuildingDef() or SafeHouse.getSafeHouse(q)
        or (q.canStand and not q:canStand()) then return false end
    local building=q:getBuildingDef()
    for _,person in pairs(C.recruitment.store().people) do
        local p=person.home
        if p and p.x>=building:getX() and p.x<building:getX2() and p.y>=building:getY() and p.y<building:getY2() then return false end
    end
    local floor=q:getFloor()
    if floor and floor:hasModData() then
        local m=floor:getModData(); if m.playerConstruction or m.movedThumpable then return false end
    end
    return true
end
function Society.accessible(point)
    local inside=sq(point)
    if not Society.publicSquare(inside) then return false end
    -- Bounded native collision search. Closed/blocked entrances fail conservatively.
    local queue={{x=point.x,y=point.y,z=0}}; local seen={}; local cursor=1
    seen[point.x..':'..point.y]=true
    while cursor<=#queue and cursor<=256 do
        local p=queue[cursor]; cursor=cursor+1; local current=sq(p)
        if current and current:isOutside() and C.server.safe(p,false) and not SafeHouse.getSafeHouse(current) then return true end
        for _,offset in ipairs({{1,0},{-1,0},{0,1},{0,-1}}) do
            local nextPoint={x=p.x+offset[1],y=p.y+offset[2],z=0}
            local id=nextPoint.x..':'..nextPoint.y
            if not seen[id] and C.distance(point,nextPoint)<=12 then
                seen[id]=true; local nextSquare=sq(nextPoint)
                if current and nextSquare and nextSquare:hasFloor() and not SafeHouse.getSafeHouse(nextSquare)
                    and (not nextSquare.canStand or nextSquare:canStand())
                    and (not current.isBlockedTo or not current:isBlockedTo(nextSquare)) then queue[#queue+1]=nextPoint end
            end
        end
    end
    return false
end
function Society.bag(site)
    local q=sq(site); if not q then return end
    local objects=q:getWorldObjects()
    for i=0,objects:size()-1 do
        local item=objects:get(i):getItem()
        if item and item:getModData().WhiteChorShelter==site.id then return item end
    end
end
function Society.found(g,point,players,city)
    local d=Society.store()
    local open=0; local sequence=d.shelterSequence or 0
    local limit=Society.settings.maxShelters
    if limit>0 and city and g.cityColony and C.city then limit=limit+C.city.settings.maxNodes end
    for _,s in ipairs(d.shelters) do
        if s.status=='open' then open=open+1 end
        sequence=math.max(sequence,tonumber(string.match(s.id,'(%d+)$')) or 0)
    end
    if (Society.branch(g)~='mercy' and not city) or #g.members<10 or (g.supplies or 0)<#g.members+10
        or hour()<(g.nextShelter or 0) or open>=limit then return false end
    for _,s in ipairs(d.shelters) do if s.groupId==g.id and s.status=='open' then return false end end
    local q=sq(point); if not Society.accessible(point) then return false end
    for _,p in ipairs(players) do if C.distance(point,C.position(p))<30 then return false end end
    for _,s in ipairs(d.shelters) do if C.distance(point,s)<150 then return false end end
    local bag=instanceItem('Base.Bag_DuffelBag'); if not bag then return false end
    local site={id='chor-shelter:'..(sequence+1),groupId=g.id,x=point.x,y=point.y,z=0,status='open',created=hour()}
    bag:setName('Белый хор — пункт помощи'); bag:getModData().WhiteChorShelter=site.id
    local stock=bag:getInventory()
    for i=1,8 do local item=instanceItem('Base.TinnedBeans'); if not item then return false end; stock:AddItem(item) end
    for _,kind in ipairs({'Base.Shirt_FormalWhite','Base.Trousers_WhiteTINT'}) do
        local item=instanceItem(kind); if not item then return false end
        if item:getVisual() then item:getVisual():setTint(ImmutableColor.white) end
        stock:AddItem(item)
    end
    local note=C.recruitment.letter(g)
    note:addPage(2,'Пункт помощи. Запасы конечны. Поддержать общину и попросить помощи можно через меню этой сумки. Здание не защищает от зомби. Ночлег возможен только если здесь действительно безопасно.')
    stock:AddItem(note)
    if not q:AddWorldInventoryItem(bag,0.5,0.5,0) then return false end
    g.supplies=g.supplies-10; g.nextShelter=hour()+168; d.shelters[#d.shelters+1]=site
    d.shelterSequence=sequence+1
    -- Keep a bounded abandoned-site history; open sites are never removed by retention.
    if #d.shelters>96 then
        for i,s in ipairs(d.shelters) do if s.status~='open' then table.remove(d.shelters,i); break end end
    end
    if C.defense then C.defense.settle(g,site) end
    C.world.note(g,'shelter_opened',site.id)
    return true
end
function Society.site(id,p)
    for _,site in ipairs(Society.store().shelters) do
        if site.id==id and C.distance(C.position(p),site)<=4 then
            local bag=Society.bag(site)
            local g=C.world.group(site.groupId)
            if site.status=='open' and bag and g and #g.members>0 then return site,bag,g end
        end
    end
end
function Society.restock(g,site)
    if site.status~='open' or site.groupId~=g.id or C.distance(g,site)>120
        or hour()<(site.nextRestock or 0) or (g.supplies or 0)<#g.members+4 or not Society.accessible(site) then return false end
    local bag=Society.bag(site); if not bag then return false end
    local stock=bag:getInventory(); local count=0
    for i=0,stock:getItems():size()-1 do
        local item=stock:getItems():get(i)
        if item:getFullType()=='Base.TinnedBeans' or item:getFullType()=='Base.CannedCorn' then count=count+1 end
    end
    local wanted=C.caravans and C.caravans.stockTarget(site) or 4
    if count>=wanted or stock:getItems():size()>36 then return false end
    local added=0
    local budget=math.min(wanted-count,math.max(0,36-stock:getItems():size()),math.max(0,(g.supplies or 0)-#g.members))
    for i=1,budget do
        local item=instanceItem('Base.TinnedBeans')
        if item and stock:AddItem(item) then sendAddItemToContainer(stock,item); added=added+1 end
    end
    if added==0 then return false end
    g.supplies=g.supplies-added; site.nextRestock=hour()+72
    C.world.note(g,'shelter_restocked',site.id); return true
end
local food={['Base.TinnedBeans']=true,['Base.CannedCorn']=true}
local clothing={['Base.Shirt_FormalWhite']=true,['Base.Trousers_WhiteTINT']=true}
local function transfer(item,from,to)
    from:Remove(item)
    local ok,result=pcall(function() return to:AddItem(item) end)
    if not ok or not result then from:AddItem(item); return false end
    sendRemoveItemFromContainer(from,item); sendAddItemToContainer(to,item)
    return true
end
function Society.aid(site,bag,g,p,garment)
    local person=C.recruitment.person(p)
    local cooldown=garment and 'nextClothing' or 'nextAid'
    if hour()<(person[cooldown] or 0) or Society.score(g,p)<-5 then return false end
    local stock=bag:getInventory(); local items=stock:getItems()
    for i=0,items:size()-1 do
        local item=items:get(i)
        local allowed=garment and clothing[item:getFullType()] or (not garment and food[item:getFullType()])
        if allowed then
            if transfer(item,stock,p:getInventory()) then
                item:getModData().WhiteChorAid=true
                person[cooldown]=hour()+(garment and 72 or 24)
                tell(p,garment and 'Община выделила одну вещь из запаса одежды.' or 'Община выделила одну порцию. Следующая помощь — не раньше завтрашнего дня.'); return true
            end
        end
    end
    tell(p,'Запасы пункта помощи закончились.'); return false
end
function Society.donate(site,bag,g,p)
    local person=C.recruitment.person(p)
    if hour()<(person.nextDonation or 0) then return false end
    local items=p:getInventory():getItems(); local stock=bag:getInventory()
    if stock:getItems():size()>=40 then return false end
    for i=0,items:size()-1 do
        local item=items:get(i)
        if (food[item:getFullType()] or clothing[item:getFullType()]) and not item:getModData().WhiteChorAid and transfer(item,p:getInventory(),stock) then
            person.nextDonation=hour()+6; C.stories.memory(p,'supported')
            Society.record(g,p,'supported'); g.influence=clamp((g.influence or 0.5)+0.02,0,1)
            tell(p,'Припас передан пункту помощи. Община запомнит поддержку.'); return true
        end
    end
    return false
end
function Society.cache(p,id)
    local person=C.recruitment.person(p); local site=person.stash
    if not site or site.id~=id or C.distance(site,C.position(p))>4 then return end
    local q=sq(site); if not q then return end
    local objects=q:getWorldObjects()
    for i=0,objects:size()-1 do
        local item=objects:get(i):getItem()
        if item and item:getModData().WhiteChorCache==id then return person,item,site end
    end
end
function Society.recover(p,id,expose)
    local person,bag,site=Society.cache(p,id); if not bag then return false end
    local stock=bag:getInventory(); if stock:getItems():size()==0 then return false end
    local moved=0
    while stock:getItems():size()>0 do
        if not transfer(stock:getItems():get(0),stock,p:getInventory()) then break end
        moved=moved+1
    end
    if moved==0 then return false end
    if not site.recovered then C.stories.memory(p,'recovered'); site.recovered=true end
    local g=C.world.group(site.groupId)
    if g and not site.reputationGranted then
        site.reputationGranted=true
        Society.record(g,p,expose and 'exposed' or 'recovered')
        if expose then C.stories.memory(p,'exposed'); g.influence=clamp((g.influence or 0.5)-0.15,0,1) end
    end
    tell(p,expose and 'Вещи возвращены. Доказательства подрывают авторитет этой общины.' or 'Вещи из тайника возвращены.')
    return true
end
function Society.actor(p,args)
    local scene=C.server.scene
    if not scene or scene.variant~='patrol' or scene.phase~='walk' or type(args.uid)~='string' then return end
    local found=false; for _,uid in ipairs(scene.uids) do if uid==args.uid then found=true end end
    local a=ProjectALife.ActorRegistry.peek(args.uid); local b=ProjectALife.Watchdog.bindings[args.uid]
    if not found or not a or a.lifecycle~='active' or not C.role(a) or a.generation~=args.generation
        or not b or b.generation~=a.generation or not b.shell or b.shell:isDead()
        or C.distance(C.position(p),C.position(b.shell))>5 then return end
    return scene,a,b.shell,C.world.group(scene.groupId)
end
function Society.persuade(p,args)
    local scene,a,shell,g=Society.actor(p,args)
    if not g or C.role(a)~='novice' or scene.departure or hour()<(g.nextPersuasion or 0) then return false end
    local knowledge=g.knowledge and g.knowledge[key(p)]
    local memory=C.stories.memory(p)
    if not memory or C.stories.distrust(p) then return false end
    if not knowledge or (knowledge.score<2 and not knowledge.hasEvidence) then return false end
    local id=g.rendered and g.rendered.bindings[a.uid]; if not id then return false end
    local origin=C.position(shell)
    for _,offset in ipairs({{35,0},{-35,0},{0,35},{0,-35}}) do
        local target={x=origin.x+offset[1],y=origin.y+offset[2],z=0}
        local clear=true
        for _,uid in ipairs(scene.uids) do
            local other=ProjectALife.Watchdog.bindings[uid]
            if uid~=a.uid and other and other.shell and C.distance(target,C.position(other.shell))<25 then clear=false end
        end
        if clear and C.server.safe(target,false) then
            scene.departure={uid=a.uid,memberId=id,target=target,player=key(p),started=now()}
            g.pendingDeparture={memberId=id,player=key(p),hour=hour()}
            g.nextPersuasion=hour()+72
            ProjectALife.Speech.say(shell,'Я хочу уйти. Подождите, пока я отойду от остальных.')
            return true
        end
    end
    return false
end
function Society.departure(scene)
    local leave=scene.departure; if not leave then return false end
    local a=ProjectALife.ActorRegistry.peek(leave.uid); local b=ProjectALife.Watchdog.bindings[leave.uid]
    local g=C.world.group(scene.groupId)
    if not g or not a or a.lifecycle~='active' or not b or b.generation~=a.generation or not b.shell or b.shell:isDead()
        or now()-leave.started>90000 then if g then g.pendingDeparture=nil end; scene.departure=nil; return false end
    C.world.capture(g)
    if not C.server.safe(leave.target,false) then g.pendingDeparture=nil; scene.departure=nil; return false end
    C.server.directive(a,'walk',leave.target)
    -- The rest of the patrol waits; no other controller overwrites the departure.
    for _,uid in ipairs(scene.uids) do
        if uid~=a.uid then
            local other=ProjectALife.ActorRegistry.peek(uid); local binding=ProjectALife.Watchdog.bindings[uid]
            if other and other.lifecycle=='active' and binding and binding.generation==other.generation and binding.shell and not binding.shell:isDead() then
                C.server.directive(other,'hold',C.position(binding.shell))
            end
        end
    end
    if now()-leave.started>=15000 and C.distance(C.position(b.shell),leave.target)<4 then
        local here=C.position(b.shell)
        for _,e in ipairs(C.server.liveZombies()) do
            if not e.owned and C.distance(e.p,here)<10 then return true end
        end
        local player; local online=getOnlinePlayers()
        for i=0,online:size()-1 do local p=online:get(i); if key(p)==leave.player then player=p end end
        if not player then g.pendingDeparture=nil; scene.departure=nil; return false end
        local removed=false
        for i,m in ipairs(g.members) do if m.id==leave.memberId then table.remove(g.members,i); removed=true; break end end
        if removed then
            C.tales.saved(scene,leave.memberId,player,a.profileId)
            C.stories.memory(leave.player,'saved'); Society.record(g,leave.player,'departures')
            g.departures=(g.departures or 0)+1; g.rendered.bindings[a.uid]=nil
            ProjectALife.SpawnService.retire(a.uid,'white_chor_voluntary_departure')
            for i,uid in ipairs(scene.uids) do if uid==a.uid then table.remove(scene.uids,i); break end end
            C.world.note(g,'voluntary_departure',leave.memberId)
        end
        g.pendingDeparture=nil; scene.departure=nil
    end
    return true
end
function Society.command(module,command,p,args)
    if module~=C.module or command~='societyAction' or not p or p:isDead() or p:isGhostMode()
        or type(args)~='table' or args.protocol~=C.protocol then return end
    local person=C.recruitment.person(p)
    if now()<(person.nextSocietyCommand or 0) then return end
    person.nextSocietyCommand=now()+1500
    if args.action=='recover' or args.action=='expose' then Society.recover(p,args.cacheId,args.action=='expose'); return end
    if args.action=='aid' or args.action=='clothing' or args.action=='donate' then
        local site,bag,g=Society.site(args.siteId,p)
        if site then if args.action=='donate' then Society.donate(site,bag,g,p) else Society.aid(site,bag,g,p,args.action=='clothing') end
        else tell(p,'Этот пункт сейчас недоступен. Проверь сумку рядом с собой; старые указания могли устареть.') end
        return
    end
    if args.action=='persuade' then
        if not Society.persuade(p,args) then tell(p,'Сейчас он не готов уйти. Нужны доверие или доказательства кражи, спокойные отношения и безопасная дорога.') end
        return
    end
    local scene,a,shell,g=Society.actor(p,args)
    if not g or C.role(a)~='preacher' or args.action~='news' then return end
    local text=Society.newsText(g,p)
    if person.stash then text=text..' След пропавших вещей: '..person.stash.x..', '..person.stash.y..'.' end
    tell(p,text)
end
function Society.step(players)
    local h=hour(); if #players==0 or h<Society.nextTick then return end
    Society.nextTick=h+1
    local d=Society.store(); local contributions={}
    for _,g in ipairs(d.groups) do
        Society.branch(g); local r=Society.district(g)
        for _,m in pairs(g.knowledge or {}) do Society.decay(m) end
        if r and #g.members>0 then
            local viable=math.min(1,(g.supplies or 0)/math.max(1,#g.members*2))
            contributions[r.id]=(contributions[r.id] or 0)+#g.members/50*viable*(g.influence or 0.5)
        end
    end
    for id,r in pairs(d.districts) do
        local elapsed=clamp(h-r.lastHour,0,24); r.lastHour=h
        r.heat=clamp(r.heat+elapsed*((contributions[id] or 0)*0.025-0.008),0,1)
    end
    for _,event in ipairs(d.news) do
        if h-event.hour<168 then
            for _,receiver in ipairs(d.groups) do
                if #receiver.members>0 and not event.carriers[receiver.id] then
                    for _,carrier in ipairs(d.groups) do
                        local received=event.carriers[carrier.id]
                        if #carrier.members>0 and received and h>=received+Society.settings.newsDelay and C.distance(receiver,carrier)<Society.settings.contactRange then
                            Society.apply(receiver,event); event.carriers[receiver.id]=h; break
                        end
                    end
                end
            end
        end
    end
    for _,site in ipairs(d.shelters) do
        if site.status=='open' and sq(site) and not Society.bag(site) and not site.settled then site.status='abandoned'; site.abandonedHour=h end
        local g=C.world.group(site.groupId)
        if site.status=='open' and (not g or #g.members==0 or C.distance(g,site)>1500) then
            site.absentSince=site.absentSince or h
            if h-site.absentSince>=12 then site.status='abandoned'; site.abandonedHour=h end
        elseif site.status=='open' then site.absentSince=nil end
        if g and (Society.branch(g)=='mercy' or site.city) then Society.restock(g,site) end
    end
    for _,g in ipairs(d.groups) do
        if Society.branch(g)=='mercy' and not g.rendered and h>=(g.nextShelterSearch or 0) then
            g.nextShelterSearch=h+12
            for _,p in ipairs(players) do
                if C.distance(g,C.position(p))<200 then
                    for attempt=1,16 do
                        local point={x=math.floor(g.x)+ZombRand(-70,71),y=math.floor(g.y)+ZombRand(-70,71),z=0}
                        if Society.found(g,point,players) then break end
                    end
                    break
                end
            end
        end
    end
    local heat=0; for _,p in ipairs(players) do heat=math.max(heat,Society.heat(C.position(p))) end
    C.recruitment.settings.worldGap=C.recruitment.settings.baseWorldGap*(1-0.5*heat)
    C.world.presenceSettings.patrolMin=heat>=0.6 and 1 or 2
    C.world.presenceSettings.patrolMax=heat>=0.6 and 3 or 5
end
function C.installSociety()
    local W,S,R,H=C.world,C.server,C.recruitment,C.stories
    if not W or not S or not R or not S.recruitmentInstalled or S.societyInstalled then return end
    S.societyInstalled=true
    local recover,finish=W.recover,S.finish
    function W.recover()
        recover()
        for _,g in ipairs(W.store().groups) do
            if g.pendingDeparture then W.note(g,'departure_interrupted',g.pendingDeparture.memberId); g.pendingDeparture=nil end
        end
    end
    function S.finish(reason)
        local g=S.scene and W.group(S.scene.groupId)
        if g then g.pendingDeparture=nil end
        return finish(reason)
    end
    local step,tick,mischief,join,memory,recruit=W.step,S.sceneTick,R.mischief,R.join,H.memory,W.demography.recruit
    function W.step(players) step(players); Society.step(players) end
    function S.sceneTick()
        local scene=S.scene; local g=scene and W.group(scene.groupId)
        if scene and Society.departure(scene) then return end
        if g and Society.branch(g)=='mercy' and scene.phase=='gather' then scene.phase='exit'; scene.at=now() end
        return tick()
    end
    function R.mischief(person,scene,q)
        local g=W.group(scene.groupId); if not g or Society.branch(g)=='mercy' then return end
        return mischief(person,scene,q)
    end
    function R.join(p,args)
        local scene=S.scene; local g=scene and W.group(scene.groupId)
        if g and not Society.allowedJoin(g,p) then tell(p,'Эта община пока не доверяет тебе.'); return false end
        return join(p,args)
    end
    function H.memory(p,kind)
        local m=memory(p,kind)
        if kind=='saved' or kind=='attacks' or kind=='kills' or kind=='leaders' then
            local scene=S.scene; local g=scene and W.group(scene.groupId)
            if g then Society.record(g,p,kind) end
        end
        return m
    end
    function W.demography.recruit(g,at,enemies,players)
        local base=g.influence or 0.55; local effective=clamp(base*0.7+Society.heat(g)*0.3,0,1)
        g.influence=effective; local ok,err=pcall(recruit,g,at,enemies,players)
        g.influence=clamp(base+((g.influence or effective)-effective),0,1)
        if not ok then error(err) end
    end
    Events.OnClientCommand.Add(Society.command)
    print('[WHITE-CHOR] society installed: district influence, finite shelters, delayed news, branches, counterplay')
end
if C.server then C.installSociety() end
