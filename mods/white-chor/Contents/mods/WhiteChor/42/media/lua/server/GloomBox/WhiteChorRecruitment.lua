if not isServer() then return end
require 'GloomBox/WhiteChorLetters'
require 'GloomBox/WhiteChorCorrespondence'
local C=GloomBoxWhiteChor
local R={nextTick=0}; C.recruitment=R
R.settings={enabled=true,worldLetters=true,worldGap=8,baseWorldGap=8,visitGap=48,maxSites=96,siteHours=336,maxHomes=256,theft=true}
local function hour() return getGameTime():getWorldAgeHours() end
local function square(p) return getCell():getGridSquare(math.floor(p.x),math.floor(p.y),0) end
function R.store()
    local d=ModData.getOrCreate('GloomBoxWhiteChorRecruitment_v1')
    d.people=d.people or {}; d.sites=d.sites or {}; d.sequence=d.sequence or 0; d.homes=d.homes or {}
    return d
end
function R.person(p)
    local d=R.store(); local key=p:getUsername()
    d.people[key]=d.people[key] or {encounters=0,nextVisit=hour()+24,nextJoin=0}
    d.people[key].reputationKey=ProjectALife.Reputation.playerKey(p)
    return d.people[key]
end
function R.uniform(p)
    local worn=p:getWornItems(); local top,bottom=false,false
    for i=0,worn:size()-1 do
        local item=worn:getItemByIndex(i); local md=item:getModData()
        if md.WhiteChorUniform=='top' then top=true elseif md.WhiteChorUniform=='bottom' then bottom=true end
    end
    return top and bottom
end
function R.friendly(p) return R.person(p).joined==true and R.uniform(p) end
function R.visitTime()
    local clock=getGameTime()
    return clock.getTimeOfDay and clock:getTimeOfDay() or hour()%24
end
function R.homeKey(point,q)
    q=q or square(point)
    if not q then return end -- unloaded geometry is not evidence of a shared house
    local house=SafeHouse.getSafeHouse(q)
    if house and house.getX and house.getY and house.getX2 and house.getY2 then
        return 'safehouse:'..house:getX()..':'..house:getY()..':'..house:getX2()..':'..house:getY2()
    end
    local building=q:getBuilding(); local def=building and building.getDef and building:getDef()
    if def and def.getX and def.getY then return 'building:'..def:getX()..':'..def:getY() end
    return 'tile:'..math.floor(point.x)..':'..math.floor(point.y)..':'..math.floor(point.z or 0)
end
function R.household(person)
    if not person.home then return end
    local home=person.home; home.key=home.key or R.homeKey(home)
    if not home.key then return end
    local d=R.store(); local h=d.homes[home.key]
    if not h then
        local count,oldest,oldHour=0,nil,math.huge
        for key,v in pairs(d.homes) do
            count=count+1
            if not v.pending and (v.lastUsed or 0)<oldHour then oldest,oldHour=key,v.lastUsed or 0 end
        end
        if count>=R.settings.maxHomes then
            if not oldest then return end
            d.homes[oldest]=nil
        end
        h={nextVisit=0,encounters=0}; d.homes[home.key]=h
        -- Preserve the strongest existing cooldown; do not sum residents' old encounters.
        for _,other in pairs(d.people) do
            if other.home then
                other.home.key=other.home.key or R.homeKey(other.home)
                if other.home.key==home.key then
                    h.nextVisit=math.max(h.nextVisit,other.nextVisit or 0)
                    h.encounters=math.max(h.encounters,other.encounters or 0)
                end
            end
        end
    end
    h.lastUsed=hour(); return h
end
function R.residents(home)
    local result={}; local online=getOnlinePlayers(); local key=home.key or R.homeKey(home)
    if not key then return result end
    for i=0,online:size()-1 do
        local p=online:get(i); local person=R.store().people[p:getUsername()]
        if person and person.home then
            person.home.key=person.home.key or R.homeKey(person.home)
            if person.home.key==key and not p:isDead() then result[#result+1]=p end
        end
    end
    return result
end
function R.completeVisit(person,reason,success)
    local pending=person.pendingVisit
    local house=(pending and pending.homeKey and R.store().homes[pending.homeKey]) or R.household(person)
    person.pendingVisit=nil; person.lastVisitReason=reason; person.lastVisitHour=hour()
    person.visitAttempts=((person.visitAttempts or 0)+1)%1024
    person.visitHistory=person.visitHistory or {}
    person.visitHistory[#person.visitHistory+1]={reason=reason,hour=hour()}
    while #person.visitHistory>4 do table.remove(person.visitHistory,1) end
    if success then person.encounters=person.encounters+1; person.visitFailures=0
    else person.visitFailures=math.min(4,(person.visitFailures or 0)+1) end
    if reason=='owner_returned' or reason=='resident_returned' then
        person.ownerReturns=math.min(4,(person.ownerReturns or 0)+1)
        person.visitPhase=(R.visitTime()+8)%24 -- shift the next attempt, not the NPC position
    end
    if reason=='visit_unreachable' then person.blockedVisits=math.min(4,(person.blockedVisits or 0)+1)
    elseif reason=='visit_delivered' then person.blockedVisits=0 end
    person.nextVisit=hour()+R.settings.visitGap*(success and 1.5 or 2^person.visitFailures)
    if house then
        house.pending=nil; house.nextVisit=math.max(house.nextVisit or 0,person.nextVisit)
        house.encounters=(house.encounters or 0)+(success and 1 or 0)
        house.lastReason=reason
    end
end
function R.deliveryPlace(person,home)
    local E=C.experience; if not E then return end
    local key=home.key or R.homeKey(home); if not key then return end
    local candidates={}; local preferred=({'table','entrance','floor'})[(person.visitAttempts or 0)%3+1]
    for dx=-3,3 do for dy=-3,3 do
        local point={x=math.floor(home.x)+dx,y=math.floor(home.y)+dy,z=0}; local q=square(point)
        if q and q:hasFloor() and not q:isOutside() and R.homeKey(point,q)==key and (not q.haveFire or not q:haveFire()) then
            local height,kind=0,(q.isDoorSquare and q:isDoorSquare()) and 'entrance' or 'floor'
            local objects=q:getObjects()
            for i=0,objects:size()-1 do
                local object=objects:get(i)
                if object.isTableSurface and object:isTableSurface() and object.getSurfaceOffset then
                    local offset=object:getSurfaceOffset()
                    if type(offset)=='number' and offset>0 and offset<=96 then height,kind=offset/96,'table'; break end
                end
            end
            for _,offset in ipairs({{0,0},{1,0},{-1,0},{0,1},{0,-1}}) do
                local approach={x=point.x+offset[1],y=point.y+offset[2],z=0}; local a=square(approach)
                if a and not a:isOutside() and E.walkable(approach) and R.homeKey(approach,a)==key
                    and E.visible(approach,point)==true then
                    candidates[#candidates+1]={target=approach,drop={x=point.x,y=point.y,z=0,height=height,kind=kind},
                        score=(kind==preferred and 100 or 0)+(kind=='table' and 10 or 0)-C.distance(point,home)}
                    break
                end
            end
        end
    end end
    table.sort(candidates,function(a,b) return a.score>b.score end)
    if candidates[1] then return candidates[1].target,candidates[1].drop end
end
function R.visitTarget(person,home,owner)
    if (person.blockedVisits or 0)<2 and person.lastVisitReason~='visit_left_outside' then
        local target,drop=R.deliveryPlace(person,home)
        return target or C.copy(home),false,drop
    end
    for _,radius in ipairs({6,10,14}) do
        local directions={{radius,0},{-radius,0},{0,radius},{0,-radius}}
        for i=1,4 do
            local offset=directions[(i-1+(person.visitAttempts or 0))%4+1]
            local point={x=home.x+offset[1],y=home.y+offset[2],z=0}; local q=square(point)
            if q and q:hasFloor() and q:isOutside() and (not q.canStand or q:canStand())
                and not SafeHouse.getSafeHouse(q) then return point,true end
        end
    end
end
function R.letterRange(g,person,context)
    local branch=g and C.society and C.society.branch(g) or 'mercy'
    if person.joined then return 81,100 end
    if context=='home' then return branch=='purity' and 31 or 1,branch=='purity' and 80 or 60 end
    if branch=='purity' then return 61,80 end
    return 1,60
end
function R.letter(g,person,context)
    local d=R.store(); d.sequence=d.sequence+1
    local n=assert(instanceItem('Base.Notebook'),'Notebook missing')
    n:setName('Белый хор — послание '..d.sequence)
    local index=(d.sequence-1)%#C.letters+1
    local narrative=C.correspondence and C.correspondence.context(g,person)
    if person then
        person.letters=person.letters or {}
        -- Theme ranges follow the authored collection; history belongs to the recipient.
        local first,last=R.letterRange(g,person,context)
        local pool={}
        for i=first,last do
            local seen=false; for _,old in ipairs(person.letters) do if old==i then seen=true end end
            if not seen then pool[#pool+1]=i end
        end
        if #pool==0 then
            -- Keep history for other themes when this theme is exhausted.
            local keep={}; for _,i in ipairs(person.letters) do if i<first or i>last then keep[#keep+1]=i end end
            person.letters=keep; for i=first,last do pool[#pool+1]=i end
        end
        local preferred={}
        if narrative then for _,i in ipairs(pool) do
            if C.correspondence.preferred(narrative,i) then preferred[#preferred+1]=i end
        end end
        local choice=#preferred>0 and preferred or pool
        index=choice[ZombRand(#choice)+1]
        person.letters[#person.letters+1]=index
        while #person.letters>100 do table.remove(person.letters,1) end
    end
    local text=C.letters[index]
    if narrative then text=text..'\n\n'..C.correspondence.text(narrative) end
    local memory=person and person.reputationKey and g and g.knowledge and g.knowledge[person.reputationKey]
    if memory and hour()-(memory.hour or 0)<=168 then
        local mercy=not C.society or C.society.branch(g)=='mercy'
        local replies={supported='Твой припас дошёл до наших людей. За жестом мы увидели человека, и благодарим не только за еду.',
            saved=mercy and 'Мы слышали, что ты сохранил нашему человеку жизнь. Ни один обряд не стоит этого голоса.' or 'Ты вывел человека из обряда. Нам трудно принять это, но его выбор нельзя назвать твоей кражей.',
            recovered=mercy and 'Ты вернул свои вещи. Мы не станем называть нашу чужую собственность.' or 'Ты забрал вещи из тайника. Старшие называют это уроком привязанности. Но урок, которого не просили, похож на насилие.',
            exposed=mercy and 'Ты показал следы кражи. Мы признаём: нельзя приглашать к свету, пряча чужие вещи в темноте.' or 'Ты открыл наш тайник. Одни оправдывают это очищением, другие молчат от стыда. Не принимай их молчание за невиновность.',
            departures=mercy and 'Тот, кто ушёл с твоей помощью, остаётся живым человеком, а не потерянным голосом.' or 'Наш круг стал тише после его ухода. Мы спорим, было ли это потерей или свободой.',
            attacks='После столкновения нам трудно приблизиться без страха. Дай людям время; доверие не возвращается приказом.',
            kills='Мы помним умерших. Письмо не отменяет этой памяти и не обещает тебе прощения.',
            leaders='Наш проповедник погиб. Мы ещё произносим его имя; приглашение не стирает сделанного.'}
        if replies[memory.lastKind] then text=text..'\n\n'..replies[memory.lastKind] end
    end
    if g and C.society then
        text=text..'\n\n'..(C.society.branch(g)=='mercy' and 'Не отдавай жизнь обряду. Белое означает помощь живым, а не право распоряжаться ими.' or 'Очищение требует свидетелей, но решение вступить остаётся твоим. Не приближайся к взрывоопасному обряду.')
    end
    if g then text=text..'\n\nОбщина: '..g.name..'. Записано на '..math.floor(hour())..'-м игровом часу мира. Тогда мы были возле '..math.floor(g.x)..', '..math.floor(g.y)..'. Это старый след, а не обещание сегодняшней встречи: мы можем уйти дальше. Подойди к проповеднику и попроси принять тебя в хор.' end
    n:addPage(1,text); n:getModData().WhiteChorLetter=d.sequence; n:getModData().WhiteChorText=index; n:getModData().WhiteChorWrittenHour=hour()
    if narrative then n:getModData().WhiteChorLetterStage=narrative.stage; n:getModData().WhiteChorLetterBranch=narrative.branch end
    return n
end
local function permitted(p,sq)
    local house=SafeHouse.getSafeHouse(sq)
    if not house then return true end
    local name=p:getUsername(); if house:getOwner()==name then return true end
    local members=house:getPlayers()
    for i=0,members:size()-1 do if members:get(i)==name then return true end end
    return false
end
function R.markHome(p)
    local q=square(C.position(p))
    if not q or not q:getBuilding() or p:getZ()~=0 or not permitted(p,q) then return false end
    -- Explicit player selection, not every building the player visits.
    local person=R.person(p)
    if person.pendingVisit or hour()<(person.nextHome or 0) then return false end
    person.home={x=math.floor(p:getX()),y=math.floor(p:getY()),z=0,key=R.homeKey(C.position(p),q)}; person.nextHome=hour()+24
    R.household(person)
    C.server.notify(p,'Белый хор: жилище отмечено. Люди в белом могут искать тебя здесь.')
    return true
end
function R.stash(person,scene)
    if person.stash then
        local q=square(person.stash); if not q then return end
        local objects=q:getWorldObjects()
        for i=0,objects:size()-1 do
            local item=objects:get(i):getItem()
            if item and item:getModData().WhiteChorCache==person.stash.id then return item:getInventory() end
        end
        return -- never recreate missing/looted caches
    end
    local point=scene.route[1]; local q=square(point)
    if not q or not q:isOutside() or SafeHouse.getSafeHouse(q) then return end
    local bag=instanceItem('Base.Bag_DuffelBag'); if not bag then return end
    local id=scene.id..':cache'; bag:setName('Белый хор — найденные вещи'); bag:getModData().WhiteChorCache=id
    if not q:AddWorldInventoryItem(bag,0.5,0.5,0) then return end
    person.stash={x=point.x,y=point.y,z=0,id=id,groupId=scene.groupId}
    return bag:getInventory()
end
local stealable={['Base.TinnedBeans']=true,['Base.CannedCorn']=true,['Base.Soap2']=true,['Base.Candle']=true}
function R.mischief(person,scene,q)
    if not R.settings.theft or hour()<(person.lastWhite or -1000)+72 then return end
    local house=R.household(person)
    if house and hour()<(house.lastWhite or -1000)+72 then return end
    local cache=R.stash(person,scene); if not cache then return end
    local objects=q:getObjects()
    for i=0,objects:size()-1 do
        local container=objects:get(i):getContainer()
        if container then
            local items=container:getItems()
            for j=0,items:size()-1 do
                local item=items:get(j)
                if stealable[item:getFullType()] then
                    -- Move the actual item; a failed insertion leaves the original intact.
                    container:Remove(item)
                    local ok,added=pcall(function() return cache:AddItem(item) end)
                    if not ok or not added then container:AddItem(item); return end
                    sendRemoveItemFromContainer(container,item); sendAddItemToContainer(cache,item)
                    return
                end
            end
        end
    end
end
function R.deposit(person,scene,point,inside,delivery)
    local drop=delivery or point
    if delivery and (C.distance(point,drop)>2 or not C.experience or C.experience.visible(point,drop)~=true) then return false end
    local q=square(drop); if not q or not q:hasFloor() or (q.haveFire and q:haveFire()) then return false end
    if delivery and inside and (q:isOutside() or R.homeKey(drop,q)~=(person.home and person.home.key)) then return false end
    local height=delivery and delivery.height or 0
    if type(height)~='number' or height<0 or height>1 then return false end
    -- Recheck a table still exists: moving furniture cannot leave a floating note.
    if height>0 then
        local found=false; local objects=q:getObjects()
        for i=0,objects:size()-1 do local object=objects:get(i)
            if object.isTableSurface and object:isTableSurface() and object.getSurfaceOffset
                and math.abs(object:getSurfaceOffset()/96-height)<0.01 then found=true end
        end
        if not found then return false end
    end
    local house=R.household(person)
    local g=C.world.group(scene.groupId)
    local history=C.copy(person.letters or {})
    local note=R.letter(g,person,'home')
    if not q:AddWorldInventoryItem(note,0.5,0.5,height) then person.letters=history; return false end
    if C.correspondence then C.correspondence.commit(person,note) end
    local encounters=house and house.encounters or person.encounters
    if encounters<2 then
        local gift=instanceItem('Base.Apple'); if gift then q:AddWorldInventoryItem(gift,0.7,0.5,0) end
    end
    if inside and encounters>=2 and hour()>=(person.lastWhite or -1000)+72 and hour()>=(house and house.lastWhite or -1000)+72
        and (not C.society or (g and C.society.branch(g)=='purity')) then
        R.mischief(person,scene,q)
        local apple=instanceItem('Base.Apple')
        if apple then apple:setAge(10000); q:AddWorldInventoryItem(apple,0.7,0.5,0) end
    end
    if C.experience then
        C.experience.record('visit','delivered',delivery and delivery.kind or (inside and 'floor' or 'outside'),scene)
        if scene.visitor then
            C.experience.touch(scene.visitor.key,'visit',scene)
            for _,resident in ipairs(R.residents(scene.visitor.home)) do C.experience.touch(resident,'visit',scene) end
        end
    end
    return true
end
function R.join(p,args)
    if type(args)~='table' or args.protocol~=C.protocol or type(args.uid)~='string' then return false end
    local S=C.server; local scene=S.scene
    if not scene or scene.phase~='walk' or scene.variant~='patrol' then return false end
    local belongs=false; for _,uid in ipairs(scene.uids) do if uid==args.uid then belongs=true end end
    local a=ProjectALife.ActorRegistry.peek(args.uid); local b=ProjectALife.Watchdog.bindings[args.uid]
    if not belongs or not a or C.role(a)~='preacher' or a.lifecycle~='active' or a.generation~=args.generation
        or not b or b.generation~=a.generation or not b.shell or b.shell:isDead()
        or C.distance(C.position(p),C.position(b.shell))>5 or p:isDead() then return false end
    local person=R.person(p); if hour()<person.nextJoin or (person.joined and R.uniform(p)) then return false end
    local top=instanceItem('Base.Shirt_FormalWhite'); local bottom=instanceItem('Base.Trousers_WhiteTINT')
    if not top or not bottom then return false end
    -- TINT items need an explicit white tint rather than a random creation colour.
    if bottom:getVisual() then bottom:getVisual():setTint(ImmutableColor.white) end
    -- Native clothing, persistent provenance; ordinary white loot is not membership.
    top:getModData().WhiteChorUniform='top'; bottom:getModData().WhiteChorUniform='bottom'
    top:setName('Белый хор — рубашка принятого'); bottom:setName('Белый хор — брюки принятого')
    local inv=p:getInventory()
    local ok,added=pcall(function() return inv:AddItem(top) end)
    if not ok or not added then return false end
    ok,added=pcall(function() return inv:AddItem(bottom) end)
    if not ok or not added then inv:Remove(top); return false end
    sendAddItemToContainer(inv,top); sendAddItemToContainer(inv,bottom)
    person.joined=true; person.lastWhite=hour(); person.nextJoin=hour()+168; person.nextVisit=hour()+R.settings.visitGap
    local cache=person.stash and R.stash(person,scene)
    if cache then
        while cache:getItems():size()>0 do
            local item=cache:getItems():get(0); cache:Remove(item)
            local ok,added=pcall(function() return inv:AddItem(item) end)
            if not ok or not added then cache:AddItem(item); break end
            sendRemoveItemFromContainer(cache,item); sendAddItemToContainer(inv,item)
        end
    end
    ProjectALife.Speech.say(b.shell,'Хор слышит тебя. Надень белое, и мы узнаем тебя на дороге. Не подходи к очищению: оно опасно для всех.')
    return true
end
function R.command(module,command,p,args)
    if not R.settings.enabled or module~=C.module or not p or p:isDead() or type(args)~='table' or args.protocol~=C.protocol then return end
    if command=='chorHome' then R.markHome(p)
    elseif command=='chorJoin' then R.join(p,args) end
end
-- A site stays reserved while its letter lies there, at most two game weeks.
function R.letterPresent(site,q)
    local objects=q:getWorldObjects()
    for i=0,objects:size()-1 do
        local item=objects:get(i):getItem()
        if item and item:getModData().WhiteChorLetter==site.letter then return true end
    end
    return false
end
function R.pruneSites(d)
    local kept={}; local h=hour()
    for _,site in ipairs(d.sites) do
        site.hour=site.hour or h -- legacy entries expire from the upgrade onwards
        local q=site.letter and square(site)
        if h-site.hour<R.settings.siteHours and not (q and not R.letterPresent(site,q)) then kept[#kept+1]=site end
    end
    d.sites=kept
end
function R.worldLetter(players)
    local d=R.store(); if not R.settings.worldLetters or hour()<(d.nextWorld or 0) then return end
    R.pruneSites(d); if #d.sites>=R.settings.maxSites then return end
    d.nextWorld=hour()+R.settings.worldGap
    for _,p in ipairs(players) do
        for attempt=1,16 do
            local point={x=math.floor(p:getX())+ZombRand(-60,61),y=math.floor(p:getY())+ZombRand(-60,61),z=0}
            local q=square(point)
            if q and q:hasFloor() and q:isOutside() and C.server.safe(point,false) and not SafeHouse.getSafeHouse(q) then
                local nearPlayer=false
                for _,other in ipairs(players) do if C.distance(point,C.position(other))<25 then nearPlayer=true end end
                local occupied=false; for _,site in ipairs(d.sites) do if C.distance(site,point)<30 then occupied=true end end
                local g,range=nil,1200
                for _,community in ipairs(C.world.store().groups) do local r=C.distance(point,community); if #community.members>0 and r<range then g,range=community,r end end
                if not nearPlayer and not occupied and g then
                    local person=R.person(p); local history=C.copy(person.letters or {})
                    local note=R.letter(g,person,'world')
                    if q:AddWorldInventoryItem(note,0.5,0.5,0) then
                        point.letter=note:getModData().WhiteChorLetter; point.hour=hour()
                        d.sites[#d.sites+1]=point; return
                    end
                    person.letters=history
                end
            end
        end
    end
end
function C.installRecruitment()
    local S,W=C.server,C.world
    if not S or not W or not W.presenceInstalled or S.recruitmentInstalled then return end
    S.recruitmentInstalled=true
    local oldStep,oldScene=W.step,S.sceneTick
    function W.step(players)
        oldStep(players)
        if not R.settings.enabled or #players==0 or hour()<R.nextTick then return end
        R.nextTick=hour()+0.25; R.worldLetter(players)
        for _,p in ipairs(players) do
            local person=R.person(p)
            if R.friendly(p) then
                person.lastWhite=hour(); local house=R.household(person)
                if house then house.lastWhite=hour() end
            end
        end
        local candidates=C.experience and C.experience.order(players,'visit') or players
        for _,p in ipairs(candidates) do
            local person=R.person(p); local scene=S.scene
            local house=R.household(person)
            if scene and scene.variant=='patrol' and not scene.visitor and person.home
                and hour()>=person.nextVisit and house and not house.pending and hour()>=(house.nextVisit or 0) and not R.friendly(p) then
                local g=W.group(scene.groupId)
                if g and C.distance(g,person.home)<181 and C.distance(C.position(p),person.home)>30 then
                    local q=square(person.home)
                    local phase=R.visitTime(); local gap=person.visitPhase and (phase-person.visitPhase)%24
                    if q and q:getBuilding() and permitted(p,q) and (not gap or gap<4) then
                        local target,outside,delivery=R.visitTarget(person,person.home,p)
                        if not target then person.nextVisit=hour()+24; break end
                        scene.visitor={key=p:getUsername(),home=C.copy(person.home),target=target,outside=outside,delivery=delivery,started=getTimestampMs()}
                        person.pendingVisit={groupId=scene.groupId,homeKey=person.home.key,started=hour(),target=C.copy(target),outside=outside}
                        person.nextVisit=hour()+R.settings.visitGap
                        house.pending={player=p:getUsername(),scene=scene.id}; house.nextVisit=person.nextVisit
                        if C.experience then
                            C.experience.record('visit','selected',nil,scene)
                            C.experience.record('visit','spawned','patrol_delegation',scene)
                        end
                        break
                    end
                end
            end
        end
    end
    function S.sceneTick()
        local scene=S.scene; local visit=scene and scene.visitor
        if not visit or scene.phase=='spawning' then return oldScene() end
        local person=R.store().people[visit.key]
        if not person or not R.settings.enabled then S.finish('visit_cancelled'); return end
        local function finish(reason,success)
            R.completeVisit(person,reason,success)
            S.finish(reason)
        end
        local q=square(visit.home); if not q then finish('home_unloaded'); return end
        local owner; local online=getOnlinePlayers()
        for i=0,online:size()-1 do local p=online:get(i); if p:getUsername()==visit.key then owner=p end end
        if not owner or not permitted(owner,q) or R.friendly(owner) then finish('visit_cancelled'); return end
        if C.distance(C.position(owner),visit.home)<=30 then finish('owner_returned'); return end
        for _,resident in ipairs(R.residents(visit.home)) do
            if R.friendly(resident) then finish('resident_protected'); return end
            if C.distance(C.position(resident),visit.home)<=30 then finish('resident_returned'); return end
        end
        local target=visit.target or visit.home
        for _,e in ipairs(S.liveZombies()) do
            if not e.owned and C.distance(e.p,visit.home)<20 then finish('visit_danger'); return end
        end
        W.capture(W.group(scene.groupId))
        local living=0
        for _,uid in ipairs(scene.uids) do
            local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
            if a and a.lifecycle=='active' and b and b.generation==a.generation and b.shell and not b.shell:isDead() then
                living=living+1; local point=C.position(b.shell)
                -- Actual movement only. No teleport, door breaking or safety override for charges.
                if C.distance(point,target)<2 then
                    local here=square(point)
                    if C.experience then C.experience.record('visit','arrived',nil,scene) end
                    if here and (not visit.outside or here:isOutside()) and R.deposit(person,scene,point,not visit.outside,visit.delivery) then
                        finish(visit.outside and 'visit_left_outside' or 'visit_delivered',true); return
                    end
                elseif getTimestampMs()-visit.started>90000 then
                    local here=square(point)
                    if here and here:isOutside() and C.distance(point,visit.home)<25 then
                        if R.deposit(person,scene,point,false) then finish('visit_left_outside',true); return end
                    end
                end
                S.directive(a,'walk',target)
            end
        end
        if living==0 or getTimestampMs()-visit.started>180000 then finish('visit_unreachable') end
    end
    Events.OnClientCommand.Add(R.command)
    local recover,oldFinish=W.recover,S.finish
    function S.finish(reason)
        local visit=S.scene and S.scene.visitor; local person=visit and R.store().people[visit.key]
        if person and person.pendingVisit then R.completeVisit(person,reason,false) end
        return oldFinish(reason)
    end
    function W.recover()
        recover()
        for _,person in pairs(R.store().people) do
            person.nextSocietyCommand=nil -- wall-clock throttles cannot survive a host clock change
            if person.pendingVisit then
                R.completeVisit(person,'restart_interrupted',false)
            end
        end
        -- Reservations are wall-clock scenes, not persistent ownership of a home.
        for _,house in pairs(R.store().homes) do house.pending=nil end
    end
end
if C.server then C.installRecruitment() end
