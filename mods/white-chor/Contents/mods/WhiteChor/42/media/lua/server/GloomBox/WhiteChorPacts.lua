if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local Pacts={nextTick=0,settings={maxTasks=128,maxActive=16,courierHours=168,courierGap=48,maxDebts=128,maxCredit=8,maxRelics=40}}
C.pacts=Pacts
local function hour() return getGameTime():getWorldAgeHours() end
local function now() return getTimestampMs() end
function Pacts.key(p)
    if type(p)=='string' then return p end
    return p and ProjectALife.Reputation.playerKey(p)
end
function Pacts.tell(p,text) C.server.notify(p,text) end
function Pacts.store()
    local d=C.world.store(); d.pacts=d.pacts or {sequence=0,tasks={},debts={},debtOrder={},relics={}}
    return d.pacts
end
function Pacts.site(id)
    for _,s in ipairs(C.society.store().shelters) do if s.id==id then return s end end
end
function Pacts.body(uid,generation)
    local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
    if a and a.lifecycle=='active' and a.generation==generation and b and b.generation==generation
        and b.shell and not b.shell:isDead() then return a,b.shell end
end
function Pacts.itemId(item)
    if not item or not item.getID then return end
    return tostring(item:getID())
end
function Pacts.items(inv)
    if not inv or not inv.getItems then return {} end
    local out={}; local list=inv:getItems()
    for i=0,math.min(list:size(),256)-1 do out[#out+1]=list:get(i) end
    return out
end
function Pacts.contains(inv,item)
    for _,v in ipairs(Pacts.items(inv)) do if v==item then return true end end
    return false
end
function Pacts.find(inv,id)
    for _,item in ipairs(Pacts.items(inv)) do if Pacts.itemId(item)==id then return item end end
end
function Pacts.seek(inv,id,depth,budget)
    depth=depth or 0; budget=budget or {left=512,seen={}}
    if not inv or depth>3 or budget.seen[inv] then return end
    budget.seen[inv]=true
    for _,item in ipairs(Pacts.items(inv)) do
        if budget.left<=0 then return end; budget.left=budget.left-1
        if Pacts.itemId(item)==id then return item,inv end
        if item.getInventory then
            local found,owner=Pacts.seek(item:getInventory(),id,depth+1,budget)
            if found then return found,owner end
        end
    end
end
function Pacts.transfer(item,from,to)
    if not Pacts.contains(from,item) or from==to then return false end
    return C.caravans.transfer(item,from,to)
end
function Pacts.food(item)
    local kind=item:getFullType(); return kind=='Base.TinnedBeans' or kind=='Base.CannedCorn'
end
function Pacts.refresh(site) if C.rhythm then C.rhythm.snapshot(site) end end
function Pacts.contact(p,args)
    if type(args.siteId)=='string' and #args.siteId<=64 then return C.society.site(args.siteId,p) end
    if type(args.uid)~='string' or #args.uid>64 or not C.finite(args.generation) then return end
    local a,shell=Pacts.body(args.uid,args.generation)
    if not a or not C.role(a) or C.distance(C.position(p),C.position(shell))>5
        or C.experience.visible(C.position(p),C.position(shell))~=true then return end
    local g,site
    for _,base in pairs(C.defense.active) do
        if base.bindings[a.uid] then g=base.group; site=base.site; break end
    end
    if not g and C.server.scene then
        for _,uid in ipairs(C.server.scene.uids or {}) do if uid==a.uid then g=C.world.group(C.server.scene.groupId); break end end
    end
    if not g or #g.members==0 then return end
    site=site or (g.homeSite and Pacts.site(g.homeSite))
    local bag=site and C.distance(C.position(p),site)<=4 and C.society.bag(site)
    return site,bag,g,a,shell
end
function Pacts.debt(g,p)
    local key=Pacts.key(p); if not g or not key then return end
    return Pacts.store().debts[g.id..':'..key],g.id..':'..key
end
function Pacts.credit(g,p,amount)
    local entry,key=Pacts.debt(g,p); if not key then return false end
    local d=Pacts.store()
    if not entry then
        if #d.debtOrder>=Pacts.settings.maxDebts then
            for i,k in ipairs(d.debtOrder) do
                if d.debts[k].credit==0 then d.debts[k]=nil; table.remove(d.debtOrder,i); break end
            end
        end
        if #d.debtOrder>=Pacts.settings.maxDebts then return false end
        entry={credit=0,contributions=0}; d.debts[key]=entry; d.debtOrder[#d.debtOrder+1]=key
    end
    entry.credit=math.min(Pacts.settings.maxCredit,entry.credit+amount)
    return true
end
function Pacts.contribute(g,p,kind)
    if kind~='supported' and kind~='saved' then return end
    if not Pacts.credit(g,p,0) then return end
    local entry=Pacts.debt(g,p)
    if kind=='saved' then entry.credit=math.min(Pacts.settings.maxCredit,entry.credit+2)
    else
        entry.contributions=entry.contributions+1
        if entry.contributions%3==0 then entry.credit=math.min(Pacts.settings.maxCredit,entry.credit+1) end
    end
end
function Pacts.reward(bag,p,reserve)
    local inv=bag:getInventory(); local food={}
    for _,item in ipairs(Pacts.items(inv)) do if Pacts.food(item) then food[#food+1]=item end end
    if #food<=reserve then return false end
    local item=food[1]
    local previous=item:getModData().WhiteChorAid
    item:getModData().WhiteChorAid=true
    if not Pacts.transfer(item,inv,p:getInventory()) then item:getModData().WhiteChorAid=previous; return false end
    return true
end
function Pacts.freeFood(bag)
    local n=0; for _,item in ipairs(Pacts.items(bag:getInventory())) do if Pacts.food(item) then n=n+1 end end
    return math.max(0,n-2)
end
function Pacts.promiseRoom(g,p,amount)
    if amount==0 then return true end
    if not Pacts.credit(g,p,0) then return false end
    return Pacts.debt(g,p).credit+amount<=Pacts.settings.maxCredit
end
function Pacts.redeem(g,site,bag,p)
    local entry=Pacts.debt(g,p)
    if not entry or entry.credit<1 then Pacts.tell(p,'Эта община пока не обещала тебе ответную помощь.'); return false end
    if C.rhythm.fears(g,p) or C.society.score(g,p)<-5 then
        Pacts.tell(p,'Долг не забыт, но после насилия люди не готовы приблизиться. Письма всё ещё зовут тебя.'); return false
    end
    if not bag or not Pacts.reward(bag,p,2) then
        Pacts.tell(p,'Обещание осталось в силе. Сейчас нет свободной порции сверх запаса общины.'); return false
    end
    entry.credit=entry.credit-1; Pacts.refresh(site)
    Pacts.tell(p,'Община исполнила часть долга настоящим припасом. Мы всё ещё ждём тебя в белом.')
    return true
end
function Pacts.active(p)
    local key=Pacts.key(p)
    for _,task in ipairs(Pacts.store().tasks) do
        if task.player==key and task.state=='carrying' then
            if hour()>=task.expires then task.state='expired' else return task end
        end
    end
end
function Pacts.trimTasks()
    local tasks=Pacts.store().tasks
    while #tasks>=Pacts.settings.maxTasks do
        local removed=false
        for i,t in ipairs(tasks) do if t.state~='carrying' then table.remove(tasks,i); removed=true; break end end
        if not removed then return false end
    end
    return true
end
function Pacts.offer(g,site,bag,p)
    if not site or not bag or C.rhythm.fears(g,p) then return false end
    local key=Pacts.key(p); if not key then return false end
    local existing=Pacts.active(p)
    if existing then Pacts.tell(p,'У тебя уже есть письмо для '..existing.destinationName..'. След: '..existing.x..', '..existing.y..'.'); return false end
    local person=C.recruitment.person(p)
    if hour()<(person.nextCourier or 0) then Pacts.tell(p,'Старшие пока не подготовили для тебя нового письма.'); return false end
    local count=0; for _,t in ipairs(Pacts.store().tasks) do if t.state=='carrying' then count=count+1 end end
    if count>=Pacts.settings.maxActive or not Pacts.trimTasks() then return false end
    local destination,recipient
    for _,s in ipairs(C.society.store().shelters) do
        local other=C.world.group(s.groupId)
        if s.status=='open' and other and other.id~=g.id and #other.members>0 and C.distance(site,s)>100 and C.distance(site,s)<=4000 then
            if not destination or C.distance(site,s)<C.distance(site,destination) then destination,recipient=s,other end
        end
    end
    if not destination then Pacts.tell(p,'Пока нет другого известного пункта, которому можно доверить письмо.'); return false end
    local note=instanceItem('Base.Notebook'); if not note or not Pacts.itemId(note) then return false end
    local d=Pacts.store(); d.sequence=d.sequence+1
    local id='chor-courier:'..d.sequence
    note:setName('Запечатанное письмо Белого хора — '..recipient.name)
    note:addPage(1,'От '..g.name..' к '..recipient.name..'. Мы просим услышать наших живых, прежде чем считать наши потери. '..
        'Доставь эту тетрадь в пункт '..destination.x..', '..destination.y..'. Это последнее известное место, не гарантия безопасности. Хор ждёт тебя.')
    note:getModData().WhiteChorCourier=id
    if not p:getInventory():AddItem(note) then return false end
    sendAddItemToContainer(p:getInventory(),note)
    d.tasks[#d.tasks+1]={id=id,itemId=Pacts.itemId(note),player=key,source=g.id,destination=destination.id,
        recipient=recipient.id,destinationName=recipient.name,x=destination.x,y=destination.y,
        created=hour(),expires=hour()+Pacts.settings.courierHours,state='carrying'}
    person.nextCourier=hour()+Pacts.settings.courierGap
    Pacts.tell(p,'Письмо выдано. Пункт '..recipient.name..': '..destination.x..', '..destination.y..'. На доставку семь игровых суток.')
    return true
end
function Pacts.deliver(g,site,bag,p)
    local task=Pacts.active(p)
    if not task then Pacts.tell(p,'У тебя нет действующего курьерского письма.'); return false end
    if not site or not bag or task.destination~=site.id or task.recipient~=g.id then
        Pacts.tell(p,'Это другой получатель. Последний пункт адресата: '..task.x..', '..task.y..'.'); return false
    end
    if bag:getInventory():getItems():size()>=40 then Pacts.tell(p,'В сумке адресата нет места для письма.'); return false end
    local note,owner=Pacts.seek(p:getInventory(),task.itemId)
    if not note or note:getModData().WhiteChorCourier~=task.id then
        Pacts.tell(p,'Нужно выданное тебе настоящее письмо, а не другая тетрадь. Проверь инвентарь и рюкзак.'); return false
    end
    if Pacts.freeFood(bag)<1 and not Pacts.promiseRoom(g,p,1) then
        Pacts.tell(p,'Нет свободной еды, а предел непогашенных обещаний достигнут. Письмо остаётся у тебя.'); return false
    end
    if not Pacts.transfer(note,owner,bag:getInventory()) then return false end
    task.state='delivered'; task.deliveredHour=hour(); note:getModData().WhiteChorCourierDelivered=true
    if Pacts.reward(bag,p,2) then task.reward='food'
    else Pacts.credit(g,p,1); task.reward='debt' end
    C.society.record(g,p,'supported')
    local origin=C.world.group(task.source)
    if origin then C.society.record(origin,p,'supported') end
    Pacts.refresh(site)
    Pacts.tell(p,task.reward=='food' and 'Письмо дошло. Получена порция из настоящего запаса. Хор снова приглашает тебя.' or
        'Письмо дошло. Сейчас нет свободной еды; община записала долг перед тобой.')
    return true
end
function Pacts.cancel(p)
    local task=Pacts.active(p); if not task then return false end
    task.state='cancelled'
    local note=Pacts.seek(p:getInventory(),task.itemId)
    if note then note:getModData().WhiteChorCourierCancelled=true end
    Pacts.tell(p,'Старшие больше не ждут это письмо. Оно не удалено, но награда за него больше не выдаётся.')
    return true
end
function Pacts.seedRelic(site,g,bag)
    local d=Pacts.store(); if d.relics[g.id] then return end
    local n=0; for _ in pairs(d.relics) do n=n+1 end; if n>=Pacts.settings.maxRelics then return end
    for _,item in ipairs(Pacts.items(bag:getInventory())) do
        if item:getFullType()=='Base.Notebook' and not item:getModData().WhiteChorCourier and Pacts.itemId(item) then
            d.sequence=d.sequence+1
            local id='chor-relic:'..d.sequence
            item:setName('Тетрадь первого голоса — '..g.name)
            item:getModData().WhiteChorRelic=id
            item:addPage(4,'Не чудо и не оружие. Здесь старшие сохранили первые слова своей общины. Для них потеря этой тетради — потеря памяти.')
            sendRemoveItemFromContainer(bag:getInventory(),item); sendAddItemToContainer(bag:getInventory(),item)
            d.relics[g.id]={id=id,itemId=Pacts.itemId(item),groupId=g.id,site=site.id,state='kept',x=site.x,y=site.y,z=0,lastHour=hour()}
            return
        end
    end
end
function Pacts.relic(g,site,bag,p,bargain)
    local relic=Pacts.store().relics[g.id]
    if not relic then return false end
    local item,owner=Pacts.seek(p:getInventory(),relic.itemId)
    if not item or item:getModData().WhiteChorRelic~=relic.id then
        Pacts.tell(p,'Последний подтверждённый след тетради: '..math.floor(relic.x)..', '..math.floor(relic.y)..
            '. Состояние: '..relic.state..'. Это не отметка её нынешнего положения.'); return false
    end
    if relic.rewarded then Pacts.tell(p,'За эту тетрадь уже была обещана помощь. Повторной награды нет.'); return false end
    if not bag or bag:getInventory():getItems():size()>=40 then return false end
    local needed=bargain and math.max(0,2-Pacts.freeFood(bag)) or 2
    if not Pacts.promiseRoom(g,p,needed) then
        Pacts.tell(p,'Сначала попроси исполнить старые обещания. Община пока не может обещать награду за тетрадь; она остаётся у тебя.'); return false
    end
    if not Pacts.transfer(item,owner,bag:getInventory()) then return false end
    relic.state='recovered'; relic.rewarded=true; relic.site=site.id; relic.x,relic.y=site.x,site.y; relic.lastHour=hour()
    if bargain then
        local paid=0; for _=1,2 do if Pacts.reward(bag,p,2) then paid=paid+1 end end
        if paid<2 then Pacts.credit(g,p,2-paid) end
        Pacts.tell(p,'Тетрадь принята в обмен на помощь: выдано порций '..paid..', недостающее записано как долг. Повторной награды за эту тетрадь не будет.')
    else Pacts.credit(g,p,2); C.society.record(g,p,'supported'); Pacts.tell(p,'Общине возвращена память. Старшие записали долг перед тобой и снова зовут в белое.') end
    Pacts.refresh(site); return true
end
function Pacts.status(g,p)
    local debt=Pacts.debt(g,p); local text='Община '..g.name..'. Обещанная помощь: '..(debt and debt.credit or 0)..' порций.'
    local task=Pacts.active(p)
    if task then text=text..' Письмо: '..task.destinationName..', последний пункт '..task.x..', '..task.y..'.' end
    local relic=Pacts.store().relics[g.id]
    if relic and relic.state~='kept' and relic.state~='recovered' then
        text=text..' Утрачена тетрадь первого голоса. Последний след '..math.floor(relic.x)..', '..math.floor(relic.y)..'.'
    end
    Pacts.tell(p,text..' Старые сведения могут устареть. Хор всё ещё ждёт твоего обращения.')
end
function Pacts.command(module,command,p,args)
    if module~=C.module or command~='pactAction' or not C.server.ready or not C.server.settings.enabled
        or not p or p:isDead() or p:isGhostMode() or type(args)~='table' or args.protocol~=C.protocol
        or type(args.action)~='string' then return end
    local person=C.recruitment.person(p)
    if now()<(person.nextPactCommand or 0) then return end
    person.nextPactCommand=now()+1500
    local site,bag,g,a,shell=Pacts.contact(p,args)
    if not g then return end
    if args.action=='status' then Pacts.status(g,p)
    elseif args.action=='courier' then Pacts.offer(g,site,bag,p)
    elseif args.action=='deliver' then Pacts.deliver(g,site,bag,p)
    elseif args.action=='cancelCourier' then Pacts.cancel(p)
    elseif args.action=='debt' then Pacts.redeem(g,site,bag,p)
    elseif args.action=='relic' then Pacts.relic(g,site,bag,p,false)
    elseif args.action=='relicTrade' then Pacts.relic(g,site,bag,p,true)
    elseif args.action=='trade' and C.market and a then C.market.trade(a,p,args.itemId,args.payment) end
end
function Pacts.step(players)
    if not C.server.ready or not C.server.settings.enabled or #players==0 or now()<Pacts.nextTick then return end
    Pacts.nextTick=now()+5000
    for _,t in ipairs(Pacts.store().tasks) do
        if t.state=='carrying' and hour()>=t.expires then t.state='expired' end
        if t.state=='carrying' then
            local s=Pacts.site(t.destination); local g=C.world.group(t.recipient)
            if not s or s.status~='open' or s.groupId~=t.recipient or not g or #g.members==0 then t.state='destination_lost' end
        end
    end
    for _,base in pairs(C.defense.active) do
        if base.ready and C.society.accessible(base.site) then
            local bag=C.society.bag(base.site)
            if bag then
                Pacts.seedRelic(base.site,base.group,bag)
                local relic=Pacts.store().relics[base.group.id]
                if relic and (relic.state=='kept' or relic.state=='recovered') then
                    if Pacts.find(bag:getInventory(),relic.itemId) then relic.lastHour=hour(); relic.x,relic.y=base.site.x,base.site.y
                    else relic.state='missing' end
                end
            end
        end
    end
end
function Pacts.decorate(actor,d)
    d.canPact=C.role(actor)=='preacher' or (C.market and C.market.traders[actor.uid]~=nil)
    if C.market and C.market.traders[actor.uid] then d.tradeOffers=C.market.offers(actor) end
end
function C.installPacts()
    if Pacts.installed or not C.rhythm or not C.rhythm.installed then return end
    Pacts.installed=true
    local step=C.world.step
    function C.world.step(players)
        local ok,err=pcall(Pacts.step,players)
        if not ok then Pacts.nextTick=now()+10000; print('[WHITE-CHOR-PACTS] '..tostring(err)) end
        return step(players)
    end
    local record=C.society.record
    function C.society.record(g,p,kind)
        local result=record(g,p,kind); Pacts.contribute(g,p,kind); return result
    end
    Events.OnClientCommand.Add(Pacts.command)
end
if C.server then C.installPacts() end
return Pacts
