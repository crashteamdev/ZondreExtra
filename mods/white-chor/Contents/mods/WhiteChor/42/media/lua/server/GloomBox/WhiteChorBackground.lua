if not isServer() then return end
require 'GloomBox/WhiteChorShared'
require 'GloomBox/WhiteChorCityBackground'
local C=GloomBoxWhiteChor
local B={nextTick=0,settings={hoursPerRealHour=12,maxCatchupHours=24,planGapHours=12,ttlHours=96,maxPlans=12,maxPerGroup=2,maxNewPerStep=3,retryMs=10000}}
C.background=B
local function now() return getTimestampMs() end
local function hour() return getGameTime():getWorldAgeHours() end
local function site(id)
    for _,s in ipairs(C.society.store().shelters) do if s.id==id then return s end end
end
function B.store()
    local d=C.world.store(); d.background=d.background or {version=1,hours=0,sequence=0,plans={},history={},cursor=1,nextPlanHour=0}
    -- Existing plan deadlines were relative to the accumulated offline supplement.
    if d.background.planHours==nil then d.background.planHours=d.background.hours end
    return d.background
end
function B.clock(players)
    local d=B.store(); local at=now(); local elapsed=math.max(0,at-(d.lastMs or at))
    -- A long process gap is treated as downtime, with bounded catch-up. No game clock is advanced.
    local gameHour=hour()
    local nativeElapsed=math.max(0,gameHour-(d.lastGameHour or gameHour))
    local supplement=0
    if d.empty or #players==0 or elapsed>120000 then
        local nominal=math.min(B.settings.maxCatchupHours,elapsed/3600000*B.settings.hoursPerRealHour)
        supplement=math.max(0,nominal-nativeElapsed)
    end
    d.hours=d.hours+supplement -- city simulation already includes native game time
    d.planHours=d.planHours+nativeElapsed+supplement
    d.lastMs=at; d.lastGameHour=gameHour; d.empty=#players==0
end
function B.finish(plan,state,reason)
    local d=B.store(); local found=false
    for i,p in ipairs(d.plans) do if p==plan then table.remove(d.plans,i); found=true; break end end
    if not found then return end
    d.history[#d.history+1]={id=plan.id,kind=plan.kind,groupId=plan.groupId,state=state,reason=reason,hours=d.planHours}
    while #d.history>32 do table.remove(d.history,1) end
end
function B.fulfill(kind,groupId,from,to)
    for _,p in ipairs(B.store().plans) do
        if p.kind==kind and p.groupId==groupId and (not from or p.from==from) and (not to or p.to==to) then
            B.finish(p,kind=='supply' and 'dispatched' or 'realized','physical_prerequisites_met'); return
        end
    end
end
function B.pending(plan)
    for _,p in ipairs(B.store().plans) do if p==plan then return true end end
    return false
end
function B.enqueue(kind,g,from,to)
    local d=B.store(); if #d.plans>=B.settings.maxPlans then return false end
    local n=0
    for _,p in ipairs(d.plans) do
        if p.groupId==g.id then n=n+1 end
        if p.kind==kind and p.groupId==g.id and p.from==from and p.to==to then return false end
    end
    if n>=B.settings.maxPerGroup then return false end
    d.sequence=d.sequence+1
    d.plans[#d.plans+1]={id='chor-plan:'..d.sequence,kind=kind,groupId=g.id,from=from,to=to,
        created=d.planHours,expires=d.planHours+B.settings.ttlHours,state='queued'}
    return true
end
local function planFromHome(g,home,budget)
    local links=C.city.store().links
    -- Slot zero is expansion; the other slots are routes. Resume after the
    -- last successful enqueue so a newly free slot can serve a different plan.
    local first=g.nextBackgroundPlanIndex or 0
    for offset=0,#links do
        local index=(first+offset)%(#links+1)
        local added
        if index==0 then
            if home.city and #g.members>=30 and (g.supplies or 0)>=#g.members*3 then
                added=B.enqueue('expand',g,home.id)
            end
        else
            local link=links[index]
            local destination=link.from==home.id and site(link.to)
            if destination and destination.status=='open' then
                added=B.enqueue('supply',g,home.id,destination.id)
            end
        end
        if added then
            g.nextBackgroundPlanIndex=index+1
            budget=budget-1
            if budget==0 then break end
        end
    end
    return budget
end
function B.generate()
    local d=B.store(); if d.planHours<d.nextPlanHour then return end
    d.nextPlanHour=d.planHours+B.settings.planGapHours
    local groups=C.world.store().groups; local budget=B.settings.maxNewPerStep
    for _=1,#groups do
        if budget<=0 then break end
        if d.cursor>#groups then d.cursor=1 end
        local g=groups[d.cursor]; d.cursor=d.cursor+1
        if g and #g.members>=10 and (g.supplies or 0)>=#g.members*2 then
            local home=g.homeSite and site(g.homeSite)
            if not home or home.status~='open' then
                if B.enqueue('settle',g) then budget=budget-1 end
            elseif home.groupId==g.id then
                budget=planFromHome(g,home,budget)
            end
        end
    end
end
local function nearby(p,players,radius)
    for _,player in ipairs(players) do if C.distance(p,C.position(player))<radius then return true end end
    return false
end
function B.try(plan,players)
    local g=C.world.group(plan.groupId)
    if not g or #g.members==0 then B.finish(plan,'cancelled','community_lost'); return end
    if plan.kind=='settle' then
        if g.homeSite and site(g.homeSite) and site(g.homeSite).status=='open' then B.finish(plan,'realized','already_settled'); return end
        if C.cityBackground and C.cityBackground.settings.enabled and C.cityBackground.offscreen(g,players) then
            if C.cityBackground.found(g,players) then B.finish(plan,'realized','strategic_site_reserved')
            else plan.lastReason='no_eligible_public_site_or_resources' end
            return
        end
        if g.rendered or #g.members<10 or not nearby(g,players,200) then return end
        -- One live candidate per attempt. The native society layer checks homes, stock and entrances.
        local p={x=math.floor(g.x)+ZombRand(-70,71),y=math.floor(g.y)+ZombRand(-70,71),z=0}
        if C.society.found(g,p,players,true) then B.fulfill('settle',g.id) end
        return
    end
    local origin=site(plan.from)
    if not origin or origin.status~='open' or origin.groupId~=g.id then B.finish(plan,'cancelled','source_lost'); return end
    if not nearby(origin,players,100) or origin.cityState~='controlled' then return end
    if plan.kind=='supply' then
        local destination=site(plan.to)
        if not destination or destination.status~='open' then B.finish(plan,'cancelled','destination_lost'); return end
        for _,link in ipairs(C.city.store().links) do
            if link.from==origin.id and link.to==destination.id then
                if C.caravans.start(link) then return end
                -- A stale connection is rechecked physically, not extended by the background clock.
                if not C.city.job and C.society.accessible(origin) and C.society.accessible(destination)
                    and hour()>=(link.nextCheck or 0) then
                    plan.state='working'; plan.workMs=now(); link.nextCheck=hour()+0.5
                    local started=C.city.route(origin,destination,function(path)
                        if not B.pending(plan) then return end
                        plan.state='queued'; plan.nextAttemptMs=now()+B.settings.retryMs
                        link.strategicBlocked=not path
                        if path then link.path=path; link.untilHour=hour()+C.city.settings.routeHours
                            C.caravans.start(link)
                        else link.untilHour=0 end
                    end)
                    if not started then plan.state='queued' end
                end
                return
            end
        end
        B.finish(plan,'cancelled','connection_lost'); return
    end
    if plan.kind=='expand' then
        local city=C.city.store()
        if C.city.job or hour()<city.nextGrowth or #city.nodes>=C.city.settings.maxNodes
            or not C.city.connected()[origin.id] or not C.city.chooseMembers(g) then return end
        local p={x=origin.x+ZombRand(-220,221),y=origin.y+ZombRand(-220,221),z=0}
        if C.distance(city.center,p)>C.city.settings.radius or C.distance(origin,p)>C.city.settings.linkRange then return end
        for _,s in ipairs(C.society.store().shelters) do if C.distance(p,s)<150 then return end end
        if not C.society.accessible(p) then return end
        plan.state='working'; plan.workMs=now()
        local started=C.city.route(origin,p,function(path)
            if not B.pending(plan) then return end
            plan.state='queued'; plan.nextAttemptMs=now()+B.settings.retryMs
            if path then C.city.expand(g,origin,p,path,C.city.players or B.players or players) end
        end)
        if not started then plan.state='queued' end
    end
end
function B.step(players)
    if not C.server.ready or not C.server.settings.enabled then return end
    if now()<B.nextTick then return end; B.nextTick=now()+1000
    B.players=players; B.clock(players)
    if C.cityBackground then C.cityBackground.step(players) end
    local d=B.store(); local remove={}
    for _,p in ipairs(d.plans) do
        if d.planHours>=p.expires then remove[#remove+1]=p
        elseif p.state=='working' and now()-(p.workMs or 0)>130000 then p.state='queued' end
    end
    for _,p in ipairs(remove) do B.finish(p,'expired','planning_lifetime') end
    B.generate()
    local liveReady=#players>0 and C.server.clientsReady(players)
    for _=1,#d.plans do
        d.attemptCursor=(d.attemptCursor or 0)%#d.plans+1
        local p=d.plans[d.attemptCursor]
        if p.state=='queued' and now()>=(p.nextAttemptMs or 0) then
            if not liveReady and (p.kind~='settle' or not C.cityBackground.settings.enabled) then
                p.lastReason='waiting_for_loaded_area'
            else
                p.nextAttemptMs=now()+B.settings.retryMs
                B.try(p,players); return -- at most one bounded attempt per step; no head-of-line starvation
            end
        end
    end
end
function B.recover()
    for _,p in ipairs(B.store().plans) do p.state='queued'; p.workMs=nil; p.nextAttemptMs=0 end
    B.players=nil; B.nextTick=0
end
function B.report()
    local n=#B.store().plans
    return n>0 and ('\nУ старших подготовлено замыслов: '..n..'. Дороги и новые дома ещё предстоит проверить.') or ''
end
function C.installBackground()
    if B.installed or not C.caravans or not C.caravans.installed then return end
    B.installed=true
    local step=C.world.step
    function C.world.step(players,...)
        local result=step(players,...)
        local ok,err=pcall(B.step,players)
        if not ok then print('[WHITE-CHOR-BACKGROUND] '..tostring(err)); B.nextTick=now()+10000 end
        return result
    end
    local recover=C.world.recover
    function C.world.recover(...) B.recover(); return recover(...) end
    local found=C.society.found
    function C.society.found(g,...)
        local ok=found(g,...); if ok then B.fulfill('settle',g.id) end; return ok
    end
    local expand=C.city.expand
    function C.city.expand(g,...)
        local ok=expand(g,...); if ok then B.fulfill('expand',g.id) end; return ok
    end
    local start=C.caravans.start
    function C.caravans.start(link)
        local ok=start(link)
        local origin=ok and site(link.from)
        if origin then B.fulfill('supply',origin.groupId,link.from,link.to) end
        return ok
    end
    C.city.supply=C.caravans.start
    local news=C.society.newsText
    function C.society.newsText(...)
        return news(...)..B.report()..(C.cityBackground and C.cityBackground.report() or '')
    end
end
if C.server then C.installBackground() end
return B
