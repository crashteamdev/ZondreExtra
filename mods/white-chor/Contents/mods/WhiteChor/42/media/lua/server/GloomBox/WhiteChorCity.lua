if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local U={nextTick=0,settings={radius=1200,linkRange=220,routeHours=12,growthHours=24,maxNodes=12,routeBudget=64,maxVisited=4096}}
C.city=U
local function hour() return getGameTime():getWorldAgeHours() end
local function square(p) return getCell():getGridSquare(p.x,p.y,0) end
local function key(p) return p.x..':'..p.y end
local function point(p) return {x=math.floor(p.x),y=math.floor(p.y),z=0} end
local function push(heap,p)
    local i=#heap+1
    while i>1 do
        local parent=math.floor(i/2)
        if heap[parent].score<=p.score then break end
        heap[i]=heap[parent]; i=parent
    end
    heap[i]=p
end
local function pop(heap)
    local first=heap[1]; local last=table.remove(heap)
    if #heap>0 then
        local i=1
        while i*2<=#heap do
            local child=i*2
            if heap[child+1] and heap[child+1].score<heap[child].score then child=child+1 end
            if heap[child].score>=last.score then break end
            heap[i]=heap[child]; i=child
        end
        heap[i]=last
    end
    return first
end
local function site(id)
    for _,s in ipairs(C.society.store().shelters) do if s.id==id then return s end end
end
function U.store()
    local d=C.world.store(); d.city=d.city or {version=1,nodes={},links={},nextGrowth=0}
    return d.city
end
-- Only loaded, ordinary public space can be used. Unknown cells never mean clear roads.
function U.passable(p)
    local q=square(p)
    if not q or not C.experience.walkable(p) or SafeHouse.getSafeHouse(q) then return false end
    local homes=SafeHouse.getSafehouseList()
    for i=0,homes:size()-1 do
        local h=homes:get(i)
        if p.x>=h:getX()-2 and p.x<=h:getX2()+2 and p.y>=h:getY()-2 and p.y<=h:getY2()+2 then return false end
    end
    for _,person in pairs(C.recruitment.store().people) do
        if person.home and C.distance(person.home,p)<16 then return false end
    end
    if q:getBuildingDef() then return C.society.publicSquare(q) end
    return not C.safetyFloorProtected(q)
end
function U.route(a,b,done)
    if U.job or C.distance(a,b)>U.settings.linkRange then return false end
    local first,last=point(a),point(b)
    if not U.passable(first) or not U.passable(last) then return false end
    first.cost=0; first.score=0
    U.job={first=first,last=last,queue={first},seen={[key(first)]=true},parents={},
        count=1,started=getTimestampMs(),done=done}
    return true
end
function U.routeStep()
    local j=U.job; if not j then return end
    local function finish(path)
        U.job=nil; j.done(path)
    end
    if getTimestampMs()-j.started>120000 then finish(nil); return end
    if j.path then
        for _=1,U.settings.routeBudget do
            local p=j.path[j.validate]; if not p then finish(j.path); return end
            if not U.passable(p) or (j.validate>1 and not C.experience.pathClear(j.path[j.validate-1],p,U.passable)) then finish(nil); return end
            j.validate=j.validate+1
        end
        return
    end
    for _=1,U.settings.routeBudget do
        local p=pop(j.queue); if not p then finish(nil); return end
        if key(p)==key(j.last) then
            local path={p}; local previous=j.parents[key(p)]
            while previous do table.insert(path,1,previous); previous=j.parents[key(previous)] end
            j.path=path; j.validate=1; return
        end
        for _,offset in ipairs({{1,0},{-1,0},{0,1},{0,-1}}) do
            local n={x=p.x+offset[1],y=p.y+offset[2],z=0}; local k=key(n)
            -- A bounded corridor keeps the search small without walking through walls.
            if not j.seen[k] and C.distance(j.first,n)+C.distance(n,j.last)<=C.distance(j.first,j.last)+20 then
                j.seen[k]=true; j.count=j.count+1
                if j.count>U.settings.maxVisited then finish(nil); return end
                if p.cost<480 and U.passable(n) and C.experience.pathClear(p,n,U.passable) then
                    local remaining=math.abs(n.x-j.last.x)+math.abs(n.y-j.last.y)
                    n.cost=p.cost+1; n.score=n.cost+remaining*1.001
                    j.parents[k]=p; push(j.queue,n)
                end
            end
        end
    end
end
function U.connected()
    local d=U.store(); local result={}
    local root=d.root and site(d.root)
    if root and root.status=='open' then result[root.id]=true end
    for _=1,#d.nodes do
        for _,link in ipairs(d.links) do
            local a,b=site(link.from),site(link.to)
            if a and b and a.status=='open' and b.status=='open' and (link.untilHour or 0)>=hour() then
                if result[a.id] then result[b.id]=true end
                if result[b.id] then result[a.id]=true end
            end
        end
    end
    return result
end
function U.chooseMembers(g)
    if #g.members<30 or (g.supplies or 0)<#g.members*3 then return end
    local bound={}; for _,id in pairs(g.rendered and g.rendered.bindings or {}) do bound[id]=true end
    local chosen,ids={},{}
    for _,m in ipairs(g.members) do
        if not bound[m.id] and m.profile=='gloombox_chor_preacher' then chosen[1]=m; ids[m.id]=true; break end
    end
    if #chosen==0 then return end
    for _,m in ipairs(g.members) do
        if not bound[m.id] and m.profile=='gloombox_chor_novice' and #chosen<6 then chosen[#chosen+1]=m; ids[m.id]=true end
    end
    if #chosen<6 then return end
    for _,m in ipairs(g.members) do
        if not bound[m.id] and not ids[m.id] and #chosen<10 then chosen[#chosen+1]=m; ids[m.id]=true end
    end
    if #chosen==10 then return chosen,ids end
end
function U.expand(parent,origin,target,path,players)
    if C.cityBackground and C.cityBackground.settings.enabled and C.background then
        local d=C.cityBackground.store()
        if hour()+C.background.store().hours<(d.nextGrowth or 0) then return false end
    end
    local d=U.store(); local world=C.world.store(); local chosen,ids=U.chooseMembers(parent)
    if not chosen or not path or origin.status~='open' or #d.nodes>=U.settings.maxNodes
        or C.world.group(parent.id)~=parent or origin.groupId~=parent.id
        or not C.world.demography.canCreate(true) or not U.connected()[origin.id]
        or C.distance(d.center,target)>U.settings.radius or not C.society.accessible(target) then return false end
    -- Prepare without registering a new group. A refused world item cannot duplicate residents.
    local child=C.world.demography.community({id=parent.town,x=target.x,y=target.y},'White Choir city '..(world.sequence+1),true)
    child.members=chosen; child.supplies=40; child.parentId=parent.id
    child.cityColony=true
    child.doctrine=parent.doctrine; child.influence=(parent.influence or 0.5)*0.8
    child.nextFounding=hour()+168
    if not C.society.found(child,target,players,true) then return false end
    local kept={}; for _,m in ipairs(parent.members) do if not ids[m.id] then kept[#kept+1]=m end end
    parent.members=kept; parent.supplies=parent.supplies-40
    world.sequence=world.sequence+1; world.groups[#world.groups+1]=child
    local newSite=site(child.homeSite); newSite.city=true; newSite.control=0; newSite.cityState='outpost'
    d.nodes[#d.nodes+1]=newSite.id
    d.links[#d.links+1]={from=origin.id,to=newSite.id,path=path,untilHour=hour()+U.settings.routeHours,nextSupply=hour()+12}
    d.nextGrowth=hour()+U.settings.growthHours
    if C.cityBackground and C.background then
        C.cityBackground.store().nextGrowth=hour()+C.background.store().hours+U.settings.growthHours
    end
    C.world.note(parent,'city_expansion',newSite.id..':10 existing residents')
    return true
end
function U.observe(s)
    local h=hour(); local gap=h-(s.observedHour or h)
    local elapsed=math.max(0,math.min(1,gap))
    if gap>1 then elapsed=0; s.unsupportedHours=0; s.unsupportedSince=nil end
    s.observedHour=h
    local q=square(s); local base=C.defense.active[s.id]; local g=C.world.group(s.groupId)
    if q and not C.society.publicSquare(q) then
        s.status='abandoned'; s.cityState='lost'; s.control=0; return
    end
    local guards=0
    if base and base.ready then
        for uid in pairs(base.bindings) do
            local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
            if a and a.lifecycle=='active' and C.role(a)=='guard' and b and b.generation==a.generation
                and b.shell and not b.shell:isDead() and C.distance(C.position(b.shell),s)<=24 then guards=guards+1 end
        end
    end
    if not q or guards==0 then s.cityState='unknown'; s.unsupportedSince=nil; s.unsupportedHours=0; return end
    local danger=0
    for _,e in ipairs(C.server.liveZombies()) do
        if not e.owned and not e.uid and C.distance(e.p,s)<=24 then danger=danger+1 end
    end
    local bag=C.society.bag(s); local food=false
    if bag then
        local items=bag:getInventory():getItems()
        for i=0,items:size()-1 do
            local kind=items:get(i):getFullType()
            if kind=='Base.TinnedBeans' or kind=='Base.CannedCorn' then food=true; break end
        end
    end
    local supplied=g and #g.members>=6 and (g.supplies or 0)>=#g.members and food
    local hostile=false
    for _,v in pairs(base.attackers) do
        if getTimestampMs()<=v.untilMs and not v.shell:isDead() and C.distance(C.position(v.shell),s)<=24 then hostile=true end
    end
    local safe=guards>=2 and supplied and danger<3 and not hostile and U.connected()[s.id]
    s.control=math.max(0,math.min(1,(s.control or 0)+elapsed*(safe and 0.08 or -0.2)))
    s.cityState=safe and (s.control>=0.6 and 'controlled' or 'outpost') or 'contested'
    if safe then s.unsupportedSince=nil; s.unsupportedHours=0
    else s.unsupportedSince=s.unsupportedSince or h; s.unsupportedHours=(s.unsupportedHours or 0)+elapsed end
    if (s.unsupportedHours or 0)>=48 and s.control==0 then
        s.status='abandoned'; s.cityState='lost'; C.world.note(g or base.group,'city_lost',s.id)
    end
end
function U.supply(link)
    if hour()<(link.nextSupply or 0) or (link.untilHour or 0)<hour() then return end
    link.nextSupply=hour()+12
    local a,b=site(link.from),site(link.to)
    if not a or not b or a.cityState~='controlled' or b.cityState=='unknown' or not U.connected()[b.id] then return end
    local from,to=C.world.group(a.groupId),C.world.group(b.groupId)
    if not from or not to then return end
    -- Strategic supplies only. No inventory items or physical caravan are invented here.
    local amount=math.max(0,math.min(20,(from.supplies or 0)-#from.members*2,#to.members*4-(to.supplies or 0)))
    from.supplies=from.supplies-amount; to.supplies=(to.supplies or 0)+amount
    if amount>0 then C.world.note(to,'city_supplied',amount..':strategic reserve from '..from.id) end
end
function U.patrol(base,actor,shell)
    if not base.site.city then return base.site end
    local offsets={{8,0},{0,8},{-8,0},{0,-8}}
    local index=(math.floor(hour()*2)+(tonumber(string.match(actor.uid,'(%d+)$')) or 0))%4+1
    local o=offsets[index]; local p={x=base.site.x+o[1],y=base.site.y+o[2],z=0}
    if U.passable(p) and C.experience.pathClear(base.site,p,U.passable) and C.experience.pathClear(C.position(shell),p,U.passable) then return p end
    return base.site
end
function U.protected(p)
    for _,link in ipairs(U.store().links) do
        local a,b=site(link.from),site(link.to)
        if a and b and a.status=='open' and b.status=='open' and (link.untilHour or 0)>=hour() then
            if C.distance(p,link.path[#link.path])<=24 then return true end
            for i=1,#link.path,8 do if C.distance(p,link.path[i])<=24 then return true end end
        end
    end
    return false
end
function U.report()
    local d=U.store(); if not d.root then return '' end
    local controlled,open=0,0; local connected=U.connected()
    for _,id in ipairs(d.nodes) do local s=site(id)
        if s and s.status=='open' then open=open+1
            if s.cityState=='controlled' and connected[id] and hour()-(s.observedHour or -100)>1 then s.cityState='unknown' end
            if s.cityState=='controlled' and connected[id] then controlled=controlled+1 end
        end
    end
    local stage=controlled>=6 and 'городская община' or controlled>=3 and 'белый квартал' or controlled>=1 and 'опорное убежище' or 'неустойчивая сеть'
    return '\nБелый город: '..stage..'. Пунктов: '..open..', подтверждённо удерживаемых: '..controlled..'. Нас ждут новые улицы. Приходи к '..math.floor(d.center.x)..', '..math.floor(d.center.y)..'.'
end
function U.step(players)
    if #players==0 or not C.server.settings.enabled then U.job=nil; return end
    U.players=players
    if getTimestampMs()<U.nextTick then return end; U.nextTick=getTimestampMs()+1000
    U.routeStep()
    local d=U.store()
    local live={}; local liveIds={}
    for _,id in ipairs(d.nodes) do local s=site(id)
        if s and s.status=='open' then live[#live+1]=id; liveIds[id]=true end
    end
    d.nodes=live
    local links={}; for _,link in ipairs(d.links) do if liveIds[link.from] and liveIds[link.to] then links[#links+1]=link end end
    d.links=links
    if d.root and not liveIds[d.root] then
        d.root=d.nodes[1] -- loss of the first refuge does not kill all surviving colonies
        local g=d.root and C.world.group(site(d.root).groupId)
        if g then C.world.note(g,'city_new_center',d.root) end
    end
    if not d.root then
        for _,s in ipairs(C.society.store().shelters) do
            local g=C.world.group(s.groupId)
            if s.status=='open' and s.settled and g and U.chooseMembers(g) then
                d.root=s.id; d.center=point(s); d.nodes={s.id}; s.city=true; s.control=0; break
            end
        end
    end
    if not d.root then return end
    if hour()>=(U.nextObservation or 0) then
        U.nextObservation=hour()+0.25
        for _,id in ipairs(d.nodes) do local s=site(id); if s and s.status=='open' then U.observe(s) end end
        for _,link in ipairs(d.links) do U.supply(link) end
        for _,id in ipairs(d.nodes) do
            local s=site(id); local g=s and C.world.group(s.groupId)
            -- World.step handles virtual communities; do not recruit twice. The same finite
            -- local arrival pool also operates when six residents are physically rendered.
            if s and s.cityState=='controlled' and g and g.rendered and hour()>=(g.nextRecruit or 0) then
                C.world.demography.recruit(g,hour(),{},players)
            end
        end
    end
    if U.job then return end
    for _,link in ipairs(d.links) do
        local a,b=site(link.from),site(link.to)
        if a and b and a.status=='open' and b.status=='open' and hour()>=(link.nextCheck or 0) and square(a) and square(b) then
            link.nextCheck=hour()+6
            if U.route(a,b,function(path)
                link.strategicBlocked=not path
                if path then link.path=path; link.untilHour=hour()+U.settings.routeHours else link.untilHour=0 end
            end) then return end
        end
    end
    if hour()<d.nextGrowth or #d.nodes>=U.settings.maxNodes then return end
    local connected=U.connected()
    for _,id in ipairs(d.nodes) do
        local origin=site(id); local g=origin and C.world.group(origin.groupId)
        if origin and origin.cityState=='controlled' and connected[id] and g and U.chooseMembers(g) then
            for _,existing in ipairs(C.society.store().shelters) do
                local resident=C.world.group(existing.groupId)
                if not existing.city and existing.status=='open' and resident and #resident.members>=6
                    and C.distance(existing,origin)<=U.settings.linkRange and C.distance(d.center,existing)<=U.settings.radius
                    and C.society.accessible(existing) then
                    if U.route(origin,existing,function(path)
                        if path and origin.status=='open' and existing.status=='open' and not existing.city and U.connected()[origin.id] then
                            existing.city=true; existing.control=0; existing.cityState='outpost'
                            d.nodes[#d.nodes+1]=existing.id
                            d.links[#d.links+1]={from=origin.id,to=existing.id,path=path,untilHour=hour()+U.settings.routeHours,nextSupply=hour()+12}
                            d.nextGrowth=hour()+U.settings.growthHours
                            C.world.note(resident,'city_joined',existing.id)
                        end
                    end) then return end
                end
            end
            local p={x=origin.x+ZombRand(-220,221),y=origin.y+ZombRand(-220,221),z=0}
            local q=square(p); local separated=true
            for _,s in ipairs(C.society.store().shelters) do if C.distance(s,p)<150 then separated=false; break end end
            if separated and q and C.society.publicSquare(q) and C.distance(d.center,p)<=U.settings.radius and C.society.accessible(p) then
                U.route(origin,p,function(path) U.expand(g,origin,p,path,U.players or players) end)
            end
            return -- one building candidate per tick, never scan a city in a frame
        end
    end
end
function C.installCity()
    if U.installed or not C.defense or not C.defense.installed then return end
    U.installed=true
    local step=C.world.step
    function C.world.step(players,...)
        local result=step(players,...)
        local ok,err=pcall(U.step,players)
        if not ok then U.job=nil; U.nextTick=getTimestampMs()+10000; print('[WHITE-CHOR-CITY] '..tostring(err)) end
        return result
    end
end
if C.server then C.installCity() end
return U
