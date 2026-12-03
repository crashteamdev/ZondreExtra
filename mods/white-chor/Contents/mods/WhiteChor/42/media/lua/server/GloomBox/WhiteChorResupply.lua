if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
-- Off-screen missions only. Stocks below are abstract supply units, not container loot.
local R={settings={enabled=true,maxActive=4,maxRegions=128,scanBudget=64,forageRange=800,aidRange=3500,
    reserveResidents=6,maxCouriers=8,carryPerPerson=20,regionStock=180,maxHours=24},scan=0}
C.resupply=R
local foodRooms={grocery=true,store=true,conveniencestore=true,warehouse=true,storage=true,
    gasstore=true,restaurant=true,cafe=true}
local function site(id)
    for _,s in ipairs(C.society.store().shelters) do if s.id==id then return s end end
end
local function group(s) return s and C.world.group(s.groupId) end
function R.store()
    local d=C.cityBackground.store()
    d.resupply=d.resupply or {version=1,sequence=0,missions={},regions={},regionCount=0,history={},cursor=0}
    return d.resupply
end
function R.settled(g)
    if not R.settings.enabled or not C.cityBackground or not C.cityBackground.settings.enabled then return false end
    local s=g.homeSite and site(g.homeSite)
    return s and s.status=='open' and s.groupId==g.id
end
local function threatened(p,enemies)
    if C.cityBackground.protected(p) then return true end
    for _,e in ipairs(enemies) do if C.distance(p,e)<150 then return true end end
    return false
end
local function quiet(s,players,enemies)
    return s and s.status=='open' and group(s) and C.cityBackground.offscreen(s,players) and not threatened(s,enemies)
end
local function away(p,g,players,enemies)
    return C.cityBackground.offscreen({x=p.x,y=p.y,z=0,groupId=g.id},players) and not threatened(p,enemies)
end
local function reserved(uid)
    for _,m in ipairs(R.store().missions) do
        if m.state=='travelling' then for _,id in ipairs(m.people) do if id==uid then return true end end end
    end
end
local function homeCount(g)
    local count=0
    for _,m in ipairs(g.members) do if not reserved(m.id) then count=count+1 end end
    return count
end
function R.people(g)
    if g.rendered then return end
    local awayCount=0
    for _,m in ipairs(g.members) do if reserved(m.id) then awayCount=awayCount+1 end end
    local take=math.min(R.settings.maxCouriers,math.floor(#g.members/4)-awayCount,
        #g.members-R.settings.reserveResidents-awayCount)
    if take<2 then return end
    local selected={}
    -- Keep preachers at home, and never invent a replacement identity.
    for _,m in ipairs(g.members) do
        if m.profile~='gloombox_chor_preacher' and not reserved(m.id) and #selected<take then selected[#selected+1]=m.id end
    end
    if #selected==take then return selected end
end
local function present(g,ids)
    local live={};for _,m in ipairs(g and g.members or {}) do live[m.id]=true end
    for _,id in ipairs(ids) do if not live[id] then return false end end
    return true
end
local function busy(id)
    for _,m in ipairs(R.store().missions) do if m.state=='travelling' and (m.from==id or m.to==id) then return true end end
    for _,j in ipairs(C.cityBackground.store().journeys) do
        if j.state=='travelling' and (j.from==id or j.to==id) then return true end
    end
    for _,m in pairs(C.caravans.active) do
        if m.source.id==id or m.destination.id==id then return true end
    end
    return false
end
function R.finish(m,reason,deliver,at)
    if m.state~='travelling' then return false end
    local target=group(site(m.to)); local sender=group(site(m.from))
    m.state=deliver and target and 'delivered' or 'returned';m.reason=reason
    if m.state=='delivered' then target.supplies=(target.supplies or 0)+m.amount
    elseif m.kind=='forage' then
        local region=R.store().regions[m.region]
        if region then region.remaining=region.remaining+m.amount end
    elseif sender then sender.supplies=(sender.supplies or 0)+m.amount end
    local d=R.store();d.history[#d.history+1]={id=m.id,kind=m.kind,from=m.from,to=m.to,
        amount=m.amount,people=#m.people,state=m.state,reason=reason,hour=at}
    while #d.history>40 do table.remove(d.history,1) end
    C.cityBackground.note('resupply_'..m.state,m.id..':'..m.amount,at)
    return true
end
function R.target(origin,g,players,enemies)
    if not getWorld then return end
    local buildings=getWorld():getMetaGrid():getBuildings();local n=buildings:size();if n==0 then return end
    local d=R.store()
    for _=1,math.min(R.settings.scanBudget,n) do
        R.scan=R.scan%n;local b=buildings:get(R.scan);R.scan=R.scan+1
        local key=tostring(b:getX())..':'..tostring(b:getY())
        local existing=d.regions[key]
        if (not existing and d.regionCount<R.settings.maxRegions or existing and existing.remaining>0)
            and C.distance(origin,{x=b:getX(),y=b:getY(),z=0})<=R.settings.forageRange+80 then
            local rooms=b:getRooms();local private=rooms:size()>128;local p
            for i=0,math.min(128,rooms:size())-1 do local room=rooms:get(i);local name=string.lower(room:getName() or '')
                if name=='bedroom' or name=='livingroom' then private=true end
                if not p and foodRooms[name] and room:getZ()==0 and room:getW()>=2 and room:getH()>=2 then
                    p={x=room:getX()+math.floor(room:getW()/2),y=room:getY()+math.floor(room:getH()/2),z=0,room=name}
                end
            end
            local occupied=false
            if p then for _,s in ipairs(C.society.store().shelters) do
                if s.status=='open' and C.distance(s,p)<150 then occupied=true;break end
            end end
            if p and not private and not occupied and not C.cityBackground.protected(p,b)
                and C.distance(origin,p)<=R.settings.forageRange and away(p,g,players,enemies) then return key,p end
        end
    end
end
function R.launch(kind,from,to,people,amount,p,region,at)
    local d=R.store()
    if #d.missions>=R.settings.maxActive or amount<=0 or busy(from.id) or busy(to.id) then return false end
    local donor=group(from);if not donor or not present(donor,people) then return false end
    if #people<2 or #people>R.settings.maxCouriers or #donor.members-#people<R.settings.reserveResidents then return false end
    local awayCount=0
    for _,resident in ipairs(donor.members) do if reserved(resident.id) then awayCount=awayCount+1 end end
    if awayCount+#people>math.floor(#donor.members/4) or #donor.members-awayCount-#people<R.settings.reserveResidents then return false end
    local seen={}
    for _,id in ipairs(people) do if seen[id] or reserved(id) then return false end;seen[id]=true end
    if kind=='forage' then
        if not d.regions[region] then
            if d.regionCount>=R.settings.maxRegions then return false end
            d.regions[region]={remaining=R.settings.regionStock,x=p.x,y=p.y,room=p.room}
            d.regionCount=d.regionCount+1
        end
        if d.regions[region].remaining<amount then return false end
        d.regions[region].remaining=d.regions[region].remaining-amount
    else
        if (donor.supplies or 0)-amount<#donor.members*3 then return false end
        donor.supplies=donor.supplies-amount
    end
    d.sequence=d.sequence+1
    local distance=C.distance(from,p)
    local duration=math.min(R.settings.maxHours,math.max(4,distance/150*(kind=='forage' and 2 or 1)+2))
    local m={id='chor-resupply:'..d.sequence,kind=kind,from=from.id,to=to.id,people=people,
        amount=amount,region=region,target=C.copy(p),started=at,arrives=at+duration,expires=at+duration+12,state='travelling'}
    d.missions[#d.missions+1]=m
    C.cityBackground.note('resupply_departed',m.id..':'..#people..' residents:'..amount,at)
    return true
end
function R.request(to,players,enemies,at)
    local recipient=group(to);local d=R.store()
    if not quiet(to,players,enemies) or busy(to.id) or (recipient.supplies or 0)>=#recipient.members*3
        or #recipient.members<8 or at<(to.nextResupply or 0) then return false end
    local need=math.max(0,#recipient.members*4-(recipient.supplies or 0))
    local candidates={}
    if C.caravans.settings.enabled then
        for _,s in ipairs(C.society.store().shelters) do local donor=group(s)
            if s.id~=to.id and donor and donor.id~=recipient.id and quiet(s,players,enemies) and not busy(s.id)
                and C.distance(s,to)<=R.settings.aidRange then
                local people=R.people(donor)
                local amount=people and math.floor(math.min(need,#people*R.settings.carryPerPerson,(donor.supplies or 0)-#donor.members*3)) or 0
                if amount>=10 then candidates[#candidates+1]={s=s,people=people,amount=amount,distance=C.distance(s,to)} end
            end
        end
        table.sort(candidates,function(a,b)if a.distance==b.distance then return a.s.id<b.s.id end;return a.distance<b.distance end)
        for _,v in ipairs(candidates) do
            if R.launch('aid',v.s,to,v.people,v.amount,to,nil,at) then to.nextResupply=at+6;return true end
        end
    end
    local people=R.people(recipient);if not people then return false end
    if #d.missions>=R.settings.maxActive then return false end
    to.nextResupply=at+1
    local key,p=R.target(to,recipient,players,enemies)
    if not p then return false end
    local remaining=d.regions[key] and d.regions[key].remaining or R.settings.regionStock
    local amount=math.floor(math.min(need,#people*R.settings.carryPerPerson,remaining))
    if R.launch('forage',to,to,people,amount,p,key,at) then to.nextResupply=at+6;return true end
    return false
end
function R.step(players,enemies,at)
    if not R.settings.enabled then return end
    local d=R.store();if at<(d.nextStep or 0) then return end;d.nextStep=at+1
    local pending={}
    for _,m in ipairs(d.missions) do
        local from,to=site(m.from),site(m.to);local donor=group(from)
        if m.state~='travelling' then
        elseif not quiet(from,players,enemies) or not quiet(to,players,enemies)
            or not donor or not present(donor,m.people) or homeCount(donor)<R.settings.reserveResidents
            or not away(m.target,donor,players,enemies)
            or (m.kind=='aid' and not C.caravans.settings.enabled) then R.finish(m,'unsafe_or_live_area',false,at)
        elseif at>=m.expires then R.finish(m,'travel_timeout',false,at)
        elseif at>=m.arrives then R.finish(m,'returned_with_supplies',true,at)
        else pending[#pending+1]=m end
    end
    d.missions=pending
    -- At most one departure and one metadata batch per strategic hour.
    local shelters=C.society.store().shelters
    for _=1,#shelters do
        d.cursor=d.cursor%#shelters+1;local s=shelters[d.cursor]
        if R.request(s,players,enemies,at) then break end
        -- A metadata batch was attempted: defer other foraging until the next step.
        if s.nextResupply==at+1 then break end
    end
end
function R.report()
    return '\nРасчётных вылазок и отправок помощи в пути: '..#R.store().missions..'. Это не видимые отряды.'
end
return R
