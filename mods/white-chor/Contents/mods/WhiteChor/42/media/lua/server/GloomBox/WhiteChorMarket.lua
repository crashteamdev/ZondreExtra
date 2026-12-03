if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local M={traders={},settings={maxGoods=2}}
C.market=M
local function hour() return getGameTime():getWorldAgeHours() end
local goods={['Base.Shirt_FormalWhite']=true,['Base.Trousers_WhiteTINT']=true,['Base.Soap2']=true,
    ['Base.Bandage']=true,['Base.Disinfectant']=true,['Base.NailsBox']=true,['Base.Twine']=true}
local payments={food={['Base.TinnedBeans']=true,['Base.CannedCorn']=true},
    medical={['Base.Bandage']=true,['Base.Disinfectant']=true},
    materials={['Base.NailsBox']=true,['Base.Plank']=true,['Base.Twine']=true}}
function M.load(m)
    local Pacts=C.pacts; local member=m.members[2]
    if M.traders[member.uid] then return false end
    local a,shell=Pacts.body(member.uid,member.generation)
    local bag=C.society.bag(m.source)
    if not a or not shell.getInventory or not bag or C.distance(C.position(shell),m.source)>10 then return false end
    local trader={uid=a.uid,generation=a.generation,groupId=m.source.groupId,mission=m.id,source=m.source,goods={}}
    local stock=bag:getInventory(); local inv=shell:getInventory()
    for _,item in ipairs(Pacts.items(stock)) do
        if #trader.goods<M.settings.maxGoods and goods[item:getFullType()] and not item:getModData().WhiteChorAid
            and Pacts.itemId(item) and Pacts.transfer(item,stock,inv) then
            trader.goods[#trader.goods+1]=Pacts.itemId(item)
        end
    end
    -- A single real notebook travels with the same escort; never make a copy.
    local relic=Pacts.store().relics[m.source.groupId]
    if relic and (relic.state=='kept' or relic.state=='recovered') then
        local item=Pacts.find(stock,relic.itemId)
        if item and Pacts.transfer(item,stock,inv) then
            trader.relicId=relic.itemId; relic.state='travelling'; relic.mission=m.id
            relic.x,relic.y=shell:getX(),shell:getY(); relic.lastHour=hour()
        end
    end
    if #trader.goods==0 and not trader.relicId then return false end
    M.traders[a.uid]=trader; Pacts.refresh(m.source)
    local g=C.world.group(trader.groupId)
    if g then C.world.note(g,'exchange_departed',m.id..':goods='..#trader.goods) end
    return true
end
function M.offers(a)
    local Pacts=C.pacts; local t=M.traders[a.uid]; local out={}
    local live,shell; if t then live,shell=Pacts.body(t.uid,t.generation) end
    if not live or not shell.getInventory then return out end
    for _,id in ipairs(t.goods) do
        local item=Pacts.find(shell:getInventory(),id)
        if item then out[#out+1]={id=id,name=item.getDisplayName and item:getDisplayName() or item:getFullType()} end
    end
    return out
end
function M.trade(a,p,itemId,paymentType)
    local Pacts=C.pacts; local t=M.traders[a.uid]
    local live,shell
    if t then live,shell=Pacts.body(t.uid,t.generation) end
    if not live or live~=a or not shell.getInventory or C.distance(C.position(p),C.position(shell))>5
        or C.experience.visible(C.position(p),C.position(shell))~=true then return false end
    local g=C.world.group(t.groupId); if not g or C.rhythm.fears(g,p) then return false end
    local inv=shell:getInventory(); local offer,offerIndex
    if itemId~=nil and (type(itemId)~='string' or #itemId>64) then return false end
    paymentType=paymentType or 'food'
    if type(paymentType)~='string' or not payments[paymentType] then return false end
    for i,id in ipairs(t.goods) do local item=Pacts.find(inv,id)
        if item and (not itemId or id==itemId) then offer,offerIndex=item,i; break end
    end
    if not offer then Pacts.tell(p,'У обменщика закончились вещи. Новых товаров из воздуха не будет.'); return false end
    local cost={}; local playerInv=p:getInventory()
    for _,item in ipairs(Pacts.items(playerInv)) do
        if #cost<2 and payments[paymentType][item:getFullType()] and not item:getModData().WhiteChorAid
            and not item:getModData().WhiteChorRelic and not item:getModData().WhiteChorCourier then cost[#cost+1]=item end
    end
    if #cost<2 then Pacts.tell(p,'Нужны два припаса выбранного вида оплаты: консервы, материалы или медицинские припасы. Полученную помощь не принимают обратно как плату.'); return false end
    local moved={}
    for _,item in ipairs(cost) do
        if not Pacts.transfer(item,playerInv,inv) then
            for _,old in ipairs(moved) do Pacts.transfer(old,inv,playerInv) end
            return false
        end
        moved[#moved+1]=item
    end
    if not Pacts.transfer(offer,inv,playerInv) then
        for _,old in ipairs(moved) do Pacts.transfer(old,inv,playerInv) end
        return false
    end
    table.remove(t.goods,offerIndex)
    -- Payments are returned to the community, not immediately offered for resale.
    t.payments=t.payments or {}
    for _,item in ipairs(moved) do
        t.payments[#t.payments+1]=Pacts.itemId(item)
    end
    Pacts.tell(p,'Обмен завершён: '..(offer.getDisplayName and offer:getDisplayName() or offer:getFullType())..' за два настоящих припаса. Хор зовёт тебя и без сделки.')
    return true
end
function M.finish(m,reason)
    local Pacts=C.pacts; local member=m.members[2]; local t=M.traders[member.uid]
    if not t or t.mission~=m.id then return end
    local a,shell=Pacts.body(t.uid,t.generation)
    local record=ProjectALife.ActorRegistry.peek(t.uid); local b=ProjectALife.Watchdog.bindings[t.uid]
    local same=b and record and record.generation==t.generation and b.generation==t.generation
    local corpse=same and b.shell
    local relic=Pacts.store().relics[t.groupId]
    local carried={}
    if a and shell.getInventory then
        for _,id in ipairs(t.goods) do local item=Pacts.find(shell:getInventory(),id); if item then carried[#carried+1]=item end end
        for _,id in ipairs(t.payments or {}) do local item=Pacts.find(shell:getInventory(),id); if item then carried[#carried+1]=item end end
        local item=t.relicId and Pacts.find(shell:getInventory(),t.relicId); if item then carried[#carried+1]=item end
        local target
        if C.distance(C.position(shell),m.source)<=6 and C.society.accessible(m.source) then
            local bag=C.society.bag(m.source); target=bag and bag:getInventory()
        elseif #carried>0 then
            local p=C.position(shell); local q=getCell():getGridSquare(math.floor(p.x),math.floor(p.y),p.z or 0)
            if q and C.city.passable(p) then
                local bag=instanceItem('Base.Bag_DuffelBag')
                if bag then
                    bag:setName('Белая дорога — вещи прерванного рейса')
                    if q:AddWorldInventoryItem(bag,0.5,0.5,0) then target=bag:getInventory() end
                end
            end
        end
        for _,item in ipairs(carried) do
            if target and Pacts.transfer(item,shell:getInventory(),target) and t.relicId==Pacts.itemId(item) and relic then
                relic.x,relic.y=shell:getX(),shell:getY(); relic.lastHour=hour()
                relic.state=C.distance(C.position(shell),m.source)<=6 and 'kept' or 'lost'
                relic.lossReason=reason
            end
        end
        Pacts.refresh(m.source)
    end
    if relic and t.relicId and relic.state=='travelling' then
        relic.state=corpse and (corpse:isDead() or record.lifecycle=='dead') and 'lost' or 'unknown'
        if corpse then relic.x,relic.y=corpse:getX(),corpse:getY(); relic.lastHour=hour() end
        relic.lossReason=reason
    end
    M.traders[member.uid]=nil
end
function M.step()
    local Pacts=C.pacts
    for uid,t in pairs(M.traders) do
        local _,shell=Pacts.body(uid,t.generation)
        local relic=t.relicId and Pacts.store().relics[t.groupId]
        if shell and relic and Pacts.find(shell:getInventory(),t.relicId) then
            relic.x,relic.y=shell:getX(),shell:getY(); relic.lastHour=hour()
        end
    end
end
function M.recover()
    M.traders={}
    for _,relic in pairs(C.pacts.store().relics) do
        if relic.state=='travelling' then relic.state='unknown'; relic.lossReason='restart' end
    end
end
function C.installMarket()
    if M.installed or not C.pacts or not C.pacts.installed then return end
    M.installed=true
    local start,finish=C.caravans.start,C.caravans.finish
    function C.caravans.start(link)
        local result=start(link)
        if result then for _,m in pairs(C.caravans.active) do
            if m.source.id==link.from and m.destination.id==link.to then
                local ok,err=pcall(M.load,m)
                if not ok then print('[WHITE-CHOR-MARKET] '..tostring(err)) end
                break
            end
        end end
        return result
    end
    C.city.supply=C.caravans.start
    function C.caravans.finish(m,reason)
        local ok,err=pcall(M.finish,m,reason)
        if not ok then print('[WHITE-CHOR-MARKET] '..tostring(err)) end
        return finish(m,reason)
    end
    local recover=C.world.recover
    function C.world.recover(...) M.recover(); return recover(...) end
    local step=C.pacts.step
    function C.pacts.step(players) local result=step(players); if #players>0 then M.step() end; return result end
end
if C.server then C.installMarket() end
return M
