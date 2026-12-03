if not isServer() then return end
require 'GloomBox/WhiteChorShared'
require 'GloomBox/WhiteChorResupply'
local C=GloomBoxWhiteChor
-- Strategic outcomes are not observations of loaded tiles or collision-free roads.
local F={settings={enabled=true,maxCatchup=24,buildingBudget=64,playerRange=250},scan=0}
C.cityBackground=F
local public={church=true,churchhall=true,classroom=true,school=true,office=true,offices=true,
    restaurant=true,cafe=true,store=true,grocery=true,conveniencestore=true,pharmacy=true,
    medical=true,clinic=true,warehouse=true,storage=true,factory=true,gasstore=true}
local function hour() return getGameTime():getWorldAgeHours() end
local function site(id)
    for _,s in ipairs(C.society.store().shelters) do if s.id==id then return s end end
end
function F.store()
    local d=C.city.store()
    d.strategic=d.strategic or {version=1,nextGrowth=0,journeys={},sequence=0,history={}}
    return d.strategic
end
function F.note(kind,detail,at)
    local d=F.store(); d.history[#d.history+1]={kind=kind,detail=detail,hour=at}
    while #d.history>40 do table.remove(d.history,1) end
end
function F.protected(p,bounds)
    local houses=SafeHouse.getSafehouseList()
    local x,y,x2,y2=p.x-20,p.y-20,p.x+20,p.y+20
    if bounds then x,y,x2,y2=bounds:getX(),bounds:getY(),bounds:getX2(),bounds:getY2() end
    for i=0,houses:size()-1 do local h=houses:get(i)
        if x<h:getX2()+20 and x2>h:getX()-20 and y<h:getY2()+20 and y2>h:getY()-20 then return true end
    end
    for _,person in pairs(C.recruitment.store().people) do local h=person.home
        if h and h.x>=x-20 and h.x<=x2+20 and h.y>=y-20 and h.y<=y2+20 then return true end
    end
    local Z=ZondreSettlement
    if Z and Z.State and Z.State.territories then
        for _,t in pairs(Z.State.territories) do for _,r in ipairs(t.rects or {}) do
            if r.x1 and r.y1 and r.x2 and r.y2 and x<r.x2+21 and x2>r.x1-20 and y<r.y2+21 and y2>r.y1-20 then return true end
        end end
    end
    return false
end
function F.offscreen(s,players)
    local g=C.world.group(s.groupId or s.id)
    if not g or g.rendered or C.defense.active[s.id] then return false end
    for _,p in ipairs(players) do if C.distance(s,C.position(p))<F.settings.playerRange then return false end end
    if #players>0 and getCell():getGridSquare(s.x,s.y,0) then return false end
    return true
end
function F.connected(at)
    local d=C.city.store(); local result={}; local root=d.root and site(d.root)
    if root and root.status=='open' then result[root.id]=true end
    for _=1,#d.nodes do for _,l in ipairs(d.links) do local a,b=site(l.from),site(l.to)
        if a and b and a.status=='open' and b.status=='open' and not l.strategicBlocked
            and ((l.strategicUntil or 0)>=at or (l.untilHour or 0)>=hour()) then
            if result[a.id] then result[b.id]=true end; if result[b.id] then result[a.id]=true end
        end
    end end
    return result
end
function F.observe(s,players,enemies,at)
    local g=C.world.group(s.groupId)
    if not g then
        s.status='abandoned'; s.cityState='lost'; s.virtualState='lost'
        s.pendingCityStock=false; s.reservedStock=0
        return
    end
    if not F.offscreen(s,players) then
        -- Unknown/loading is not evidence that prior strategic consolidation was lost.
        if s.cityState and s.cityState~='unknown' then s.virtualControl=s.control or 0 end
        s.virtualState=s.cityState or 'unknown'; return
    end
    local threat=false
    for _,e in ipairs(enemies) do if C.distance(e,s)<150 then threat=true; break end end
    local supported=#g.members>=6 and (g.supplies or 0)>=#g.members and (g.morale or 0)>=0.25
    local control=s.virtualControl or s.control or 0
    local private=F.protected(s)
    if supported and not threat and not private then control=math.min(1,control+0.04); s.virtualUnsupported=0
    else control=math.max(0,control-0.06); s.virtualUnsupported=(s.virtualUnsupported or 0)+1 end
    s.virtualControl=control; s.virtualHour=at
    s.virtualState=private and 'blocked' or threat and 'contested' or supported and control>=0.6-0.000001 and 'controlled' or 'outpost'
    if #g.members==0 or (s.virtualUnsupported or 0)>=48 then
        s.status='abandoned'; s.cityState='lost'; s.virtualState='lost'
        if s.pendingCityStock then g.supplies=(g.supplies or 0)+(s.reservedStock or 0); s.pendingCityStock=false; s.reservedStock=0 end
        if g.homeSite==s.id then g.homeSite=nil end
        F.note('city_lost',s.id,at)
    end
end
function F.finishCargo(j,reason,refund,at)
    if j.state~='travelling' then return end
    j.state=refund and 'returned' or 'delivered'; j.reason=reason
    local g=C.world.group(refund and j.fromGroup or j.toGroup)
    if g then g.supplies=(g.supplies or 0)+j.amount end
    F.note('supply_'..j.state,j.id..':'..j.amount,at)
end
function F.economy(players,elapsed,enemies)
    -- Native World.step already accounts for game-time consumption/foraging.
    -- Only the extra paused/offline clock is accounted here, once and with a finite local pool.
    if elapsed<=0 then return end
    local handled={}
    for _,s in ipairs(C.society.store().shelters) do local g=C.world.group(s.groupId)
        if g and s.status=='open' and not handled[g.id] and F.offscreen(s,players) then
            handled[g.id]=true
            s.virtualForagePool=s.virtualForagePool or #g.members*6
            local threat=F.protected(s)
            for _,e in ipairs(enemies) do if C.distance(e,s)<150 then threat=true; break end end
            local gathered=threat and 0 or math.min(s.virtualForagePool,elapsed*#g.members*0.3)
            s.virtualForagePool=math.max(0,s.virtualForagePool-gathered)
            g.supplies=math.max(0,(g.supplies or 0)+gathered-elapsed*#g.members*0.15)
        end
    end
end
function F.hasCargo(link)
    for _,j in ipairs(F.store().journeys) do
        if j.state=='travelling' and j.from==link.from and j.to==link.to then return true end
    end
    return false
end
function F.logistics(players,at)
    local d=F.store(); local pending,busy={},{}
    if not C.caravans.settings.enabled then
        for _,j in ipairs(d.journeys) do F.finishCargo(j,'caravans_disabled',true,at) end
        d.journeys={}; return
    end
    for _,j in ipairs(d.journeys) do local a,b=site(j.from),site(j.to); local link
        for _,l in ipairs(C.city.store().links) do if l.from==j.from and l.to==j.to then link=l; break end end
        if j.state~='travelling' then -- terminal entries can survive a failed tick; never credit twice
        elseif not a or not b or a.status~='open' or b.status~='open' or not link or link.strategicBlocked
            or F.protected(a) or F.protected(b) then F.finishCargo(j,'site_or_route_lost',true,at)
        elseif at>=j.arrives and F.offscreen(a,players) and F.offscreen(b,players) then F.finishCargo(j,'strategic_delivery',false,at)
        elseif at-j.arrives>=24 then F.finishCargo(j,'physical_area_active',true,at)
        else pending[#pending+1]=j; busy[j.from..'>'..j.to]=true end
    end
    d.journeys=pending; local connected=F.connected(at)
    for _,l in ipairs(C.city.store().links) do local a,b=site(l.from),site(l.to)
        local physical=false
        for _,m in pairs(C.caravans.active) do if m.source.id==l.from and m.destination.id==l.to then physical=true end end
        if not physical and #d.journeys<2 and a and b and a.status=='open' and b.status=='open' and not busy[l.from..'>'..l.to]
            and not l.strategicBlocked and connected[b.id] and at>=(l.nextStrategicSupply or 0)
            and a.virtualState=='controlled' and not F.protected(a) and not F.protected(b)
            and F.offscreen(a,players) and F.offscreen(b,players) then
            local from,to=C.world.group(a.groupId),C.world.group(b.groupId)
            if from and to then
                local amount=math.floor(math.max(0,math.min(20,(from.supplies or 0)-#from.members*2,#to.members*4-(to.supplies or 0))))
                if amount>0 then
                    from.supplies=from.supplies-amount; d.sequence=d.sequence+1
                    local j={id='chor-strategic-cargo:'..d.sequence,from=a.id,to=b.id,fromGroup=from.id,toGroup=to.id,
                        amount=amount,arrives=at+math.max(2,C.distance(a,b)/75),state='travelling'}
                    d.journeys[#d.journeys+1]=j; l.nextStrategicSupply=at+12; F.note('supply_departed',j.id,at)
                end
            end
        end
    end
end
function F.link(origin,target,at)
    local d=C.city.store(); target.city=true; d.nodes[#d.nodes+1]=target.id
    -- No physical path or connectivity is fabricated; native routing must check it after load.
    d.links[#d.links+1]={from=origin.id,to=target.id,untilHour=0,strategicUntil=at+48,nextSupply=hour()+12}
    F.store().nextGrowth=at+C.city.settings.growthHours
    d.nextGrowth=hour()+C.city.settings.growthHours; F.note('city_joined',target.id,at)
end
function F.reserve(parent,origin,p,players,at)
    local d=C.city.store(); local world=C.world.store(); local chosen,ids=C.city.chooseMembers(parent)
    if C.society.settings.maxShelters<=0 or not chosen or C.world.group(parent.id)~=parent or origin.status~='open' or origin.virtualState~='controlled'
        or not public[p.room] or F.protected(origin) or not F.offscreen(origin,players) or not F.offscreen({groupId=parent.id,x=p.x,y=p.y,z=0},players)
        or F.protected(p) or #d.nodes>=C.city.settings.maxNodes or not C.world.demography.canCreate(true)
        or not F.connected(at)[origin.id] or C.distance(origin,p)>C.city.settings.linkRange
        or C.distance(d.center,p)>C.city.settings.radius then return false end
    local open=0
    for _,s in ipairs(C.society.store().shelters) do if s.status=='open' then
        open=open+1; if C.distance(s,p)<150 then return false end
    end end
    if open>=C.society.settings.maxShelters+C.city.settings.maxNodes then return false end
    local child=C.world.demography.community({id=parent.town,x=p.x,y=p.y},'White Choir city '..(world.sequence+1),true)
    child.members=chosen; child.supplies=30; child.parentId=parent.id; child.doctrine=parent.doctrine; child.nextFounding=hour()+168
    child.cityColony=true
    local kept={}; for _,m in ipairs(parent.members) do if not ids[m.id] then kept[#kept+1]=m end end
    parent.members=kept; parent.supplies=parent.supplies-40
    world.sequence=world.sequence+1; world.groups[#world.groups+1]=child
    local sd=C.society.store(); local sequence=sd.shelterSequence or 0
    for _,s in ipairs(sd.shelters) do sequence=math.max(sequence,tonumber(string.match(s.id,'(%d+)$')) or 0) end
    sd.shelterSequence=sequence+1
    local s={id='chor-shelter:'..sd.shelterSequence,groupId=child.id,x=p.x,y=p.y,z=0,room=p.room,
        status='open',settled=true,cityState='unknown',control=0,pendingCityStock=true,reservedStock=10,created=hour()}
    sd.shelters[#sd.shelters+1]=s; C.defense.settle(child,s); F.link(origin,s,at)
    F.note('city_reserved',s.id..':10 existing residents',at); return true
end
function F.candidate(origin,radius)
    radius=radius or C.city.settings.linkRange
    if not getWorld then return end
    local buildings=getWorld():getMetaGrid():getBuildings(); local n=buildings:size(); if n==0 then return end
    for _=1,math.min(F.settings.buildingBudget,n) do
        F.scan=F.scan%n; local b=buildings:get(F.scan); F.scan=F.scan+1
        if C.distance(origin,{x=b:getX(),y=b:getY(),z=0})<=radius+80 then
            local rooms=b:getRooms(); local residential,p=rooms:size()>128,nil
            for i=0,math.min(128,rooms:size())-1 do local r=rooms:get(i); local name=string.lower(r:getName() or '')
                if name=='bedroom' or name=='livingroom' then residential=true end
                if not p and r:getZ()==0 and public[name] and r:getW()>=2 and r:getH()>=2 then
                    p={x=r:getX()+math.floor(r:getW()/2),y=r:getY()+math.floor(r:getH()/2),z=0,room=name}
                end
            end
            local occupied=false
            if p then for _,s in ipairs(C.society.store().shelters) do
                if C.distance(s,p)<150 then occupied=true; break end
            end end
            if p and not occupied and not residential and not F.protected(p,b) and C.distance(origin,p)<=radius then return p end
        end
    end
end
function F.found(g,players)
    local sd=C.society.store(); local open=0
    if C.world.group(g.id)~=g or #g.members<10 or (g.supplies or 0)<#g.members+10
        or hour()<(g.nextShelter or 0) or not F.offscreen(g,players) then return false end
    for _,s in ipairs(sd.shelters) do
        if s.status=='open' then
            open=open+1; if s.groupId==g.id then return false end
        end
    end
    if open>=C.society.settings.maxShelters then return false end
    local p=F.candidate(g,200)
    if not p or not F.offscreen({groupId=g.id,x=p.x,y=p.y,z=0},players) then return false end
    local sequence=sd.shelterSequence or 0
    for _,s in ipairs(sd.shelters) do sequence=math.max(sequence,tonumber(string.match(s.id,'(%d+)$')) or 0) end
    sd.shelterSequence=sequence+1
    local s={id='chor-shelter:'..sd.shelterSequence,groupId=g.id,x=p.x,y=p.y,z=0,room=p.room,
        status='open',settled=true,created=hour(),cityState='unknown',control=0,pendingCityStock=true,reservedStock=10}
    -- Existing residents settle; finite stock is escrowed, never generated on reload.
    g.supplies=g.supplies-10; g.nextShelter=hour()+168
    sd.shelters[#sd.shelters+1]=s; C.defense.settle(g,s)
    while #sd.shelters>96 do
        local removed=false
        for i,old in ipairs(sd.shelters) do if old.status~='open' then table.remove(sd.shelters,i); removed=true;break end end
        if not removed then break end
    end
    C.world.note(g,'settled_strategic',s.id); F.note('site_reserved',s.id,F.store().at or hour())
    return true
end
function F.materialize(players)
    if #players==0 or not C.server.clientsReady(players) then return end
    for _,s in ipairs(C.society.store().shelters) do
        if s.pendingCityStock and s.status=='open' and getCell():getGridSquare(s.x,s.y,0) then
            local g=C.world.group(s.groupId)
            if not g or F.protected(s) or not C.society.accessible(s) then
                s.status='abandoned'; s.cityState='lost'; s.pendingCityStock=false
                if g then g.supplies=(g.supplies or 0)+(s.reservedStock or 0); g.homeSite=nil end
                s.reservedStock=0; F.note('city_load_rejected',s.id,F.store().at or 0)
            else
                local bag=C.society.bag(s)
                if not bag then
                    bag=instanceItem('Base.Bag_DuffelBag')
                    if bag then
                        bag:setName('Белый хор — пункт помощи'); bag:getModData().WhiteChorShelter=s.id
                        local ok=true
                        for _=1,math.floor((s.reservedStock or 0)/5) do
                            local item=instanceItem('Base.TinnedBeans')
                            if not item or not bag:getInventory():AddItem(item) then ok=false end
                        end
                        if not ok or not getCell():getGridSquare(s.x,s.y,0):AddWorldInventoryItem(bag,0.5,0.5,0) then bag=nil end
                    end
                end
                if bag then s.pendingCityStock=false; s.reservedStock=0; s.nextGuard=0; F.note('city_materialized',s.id,F.store().at or 0) end
            end
            return
        end
    end
end
function F.step(players)
    if not F.settings.enabled then return end
    local d=F.store(); local at=hour()+C.background.store().hours
    if not d.at then
        d.at=at; d.planningHours=C.background.store().hours; d.nextGrowth=at+C.city.settings.growthHours
        return
    end
    at=math.max(d.at,at); d.at=math.max(d.at,at-F.settings.maxCatchup)
    local city=C.city.store(); local live={}; local liveIds={}
    for _,id in ipairs(city.nodes) do local s=site(id)
        if s and s.status=='open' then live[#live+1]=id; liveIds[id]=true end
    end
    city.nodes=live
    local links={}
    for _,l in ipairs(city.links) do if liveIds[l.from] and liveIds[l.to] then links[#links+1]=l end end
    city.links=links
    if not liveIds[city.root] then
        city.root=live[1]
        if city.root then local s=site(city.root); city.center={x=s.x,y=s.y,z=0} end
    end
    if not city.root then
        for _,s in ipairs(C.society.store().shelters) do
            local g=C.world.group(s.groupId)
            if s.status=='open' and s.settled and g and C.city.chooseMembers(g)
                and F.offscreen(s,players) and not F.protected(s) then
                city.root=s.id;city.center={x=s.x,y=s.y,z=0};city.nodes={s.id};s.city=true
                F.note('city_center_reserved',s.id,d.at);break
            end
        end
    end
    local enemies=C.world.hostiles()
    local planning=C.background.store().hours
    local elapsed=math.min(F.settings.maxCatchup,math.max(0,planning-(d.planningHours or planning)))
    d.planningHours=math.max(d.planningHours or planning,planning)
    F.economy(players,elapsed,enemies)
    if C.resupply then C.resupply.step(players,enemies,d.at) end
    for _=1,F.settings.maxCatchup do
        if d.at+1>at then break end; d.at=d.at+1
        if C.resupply then C.resupply.step(players,enemies,d.at) end
        for _,s in ipairs(C.society.store().shelters) do
            if s.status=='open' and s.settled then F.observe(s,players,enemies,d.at) end
        end
        for _,l in ipairs(C.city.store().links) do local a,b=site(l.from),site(l.to)
            if a and b and a.status=='open' and b.status=='open' and not l.strategicBlocked
                and F.offscreen(a,players) and F.offscreen(b,players) then l.strategicUntil=d.at+48 end
        end
        F.logistics(players,d.at)
    end
    F.materialize(players)
    if not city.root or not city.center or d.at<d.nextGrowth
        or #city.nodes>=C.city.settings.maxNodes then return end
    local connected=F.connected(d.at)
    for _,id in ipairs(city.nodes) do local origin=site(id); local g=origin and C.world.group(origin.groupId)
        if origin and origin.status=='open' and origin.virtualState=='controlled' and connected[id]
            and F.offscreen(origin,players) and g and C.city.chooseMembers(g) then
            for _,s in ipairs(C.society.store().shelters) do
                if not s.city and s.status=='open' and s.settled and F.offscreen(s,players) and not F.protected(s)
                    and C.distance(origin,s)<=C.city.settings.linkRange and C.distance(city.center,s)<=C.city.settings.radius then
                    F.link(origin,s,d.at); return
                end
            end
            local p=F.candidate(origin); if p then F.reserve(g,origin,p,players,d.at) end
            return
        end
    end
end
function F.report()
    local d=F.store(); local count=0; local connected=F.connected(d.at or 0)
    for _,id in ipairs(C.city.store().nodes) do local s=site(id)
        if s and s.status=='open' and s.virtualState=='controlled' and connected[id] then count=count+1 end
    end
    return '\nПо расчётным сведениям общин закреплено пунктов: '..count..
        '. Грузов в пути вне экрана: '..#d.journeys..'. Это не подтверждение безопасности улиц.'..
        (C.resupply and C.resupply.report() or '')
end
return F
