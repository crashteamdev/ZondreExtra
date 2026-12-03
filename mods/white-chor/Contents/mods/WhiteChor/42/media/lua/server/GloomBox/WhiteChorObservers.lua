if not isServer() then return end
local C=GloomBoxWhiteChor
local O={settings={enabled=true,firstMin=6,firstMax=12,gapMin=12,gapMax=24,playerGap=48,
    watchMinMs=60000,watchMaxMs=180000,approachMs=90000,leaveMs=60000}}
C.observers=O
local function hour() return getGameTime():getWorldAgeHours() end
local function now() return getTimestampMs() end
local function square(p) return getCell():getGridSquare(math.floor(p.x),math.floor(p.y),p.z or 0) end
function O.store()
    local d=C.world.store(); d.observers=d.observers or {people={}}
    d.observers.people=d.observers.people or {}; d.observers.peopleOrder=d.observers.peopleOrder or {}; return d.observers
end
function O.visible(point,target)
    if not LosUtil or not LosUtil.lineClear then return false end -- unknown visibility is not calm observation
    local steps=math.ceil(C.distance(point,target)); if steps>60 then return false end
    for i=0,steps do
        local k=steps>0 and i/steps or 0
        if not square({x=point.x+(target.x-point.x)*k,y=point.y+(target.y-point.y)*k,z=0}) then return false end
    end
    local ok,result=pcall(LosUtil.lineClear,getCell(),math.floor(point.x),math.floor(point.y),0,
        math.floor(target.x),math.floor(target.y),0,false)
    if not ok then return false end
    local name=tostring(result)
    return name=='Clear' or name=='ClearThroughOpenDoor' or name=='ClearThroughWindow'
end
function O.stand(point)
    local q=square(point)
    return q and q:hasFloor() and q:isOutside() and (not q.canStand or q:canStand())
        and (not q.haveFire or not q:haveFire()) and C.server.safe(point,false)
end
function O.danger(point,radius)
    local A=ProjectALife
    for _,e in ipairs(C.server.liveZombies()) do
        if not e.owned and C.distance(point,e.p)<radius then return C.copy(e.p) end
    end
    local threat
    if A.Relations and A.Relations.hostile then
        local ours={uid='chor-observers',factionId=C.faction}
        A.ActorRegistry.each(function(a)
            if not threat and a.lifecycle=='active' and a.factionId~=C.faction then
                local b=A.Watchdog.bindings[a.uid]
                if b and b.generation==a.generation and b.shell and not b.shell:isDead()
                    and C.distance(point,C.position(b.shell))<radius
                    and (A.Relations.hostile(a,ours) or A.Relations.hostile(ours,a)) then threat=C.position(b.shell) end
            end
        end)
    end
    return threat
end
function O.plan(p)
    local origin=C.position(p); if origin.z~=0 or p:isDead() or p:isGhostMode() or O.danger(origin,18) then return end
    local start=ZombRand(8)
    for i=0,7 do
        local angle=(i+start)*math.pi/4; local dx,dy=math.cos(angle),math.sin(angle)
        for _,range in ipairs({18,24}) do
            local a={x=math.floor(origin.x+dx*range),y=math.floor(origin.y+dy*range),z=0}
            local b={x=math.floor(a.x-dy*3),y=math.floor(a.y+dx*3),z=0}
            local quiet=true; local players=getOnlinePlayers()
            for j=0,players:size()-1 do local other=players:get(j)
                if C.distance(a,C.position(other))<12 or C.distance(b,C.position(other))<12 then quiet=false end
            end
            if quiet and O.stand(a) and O.stand(b) and not O.danger(a,12) and not O.danger(b,12)
                and O.visible(a,origin) and O.visible(b,origin) then return {a,b},origin end
        end
    end
end
function O.begin(p,g)
    if not O.settings.enabled or C.server.scene or not g or g.rendered or hour()<(g.nextObservers or 0) then return false end
    local candidates,roster={},{}
    for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_novice' then candidates[#candidates+1]=m end end
    if #candidates<2 then return false end
    local cursor=(g.observerCursor or 0)%#candidates
    for i=1,2 do roster[i]=candidates[(cursor+i-1)%#candidates+1] end
    local points,origin=O.plan(p); if not points then return false end
    local ok=C.server.begin({p},g,{variant='observers',patrol=true,roster=roster})
    local scene=C.server.scene
    if not ok or not scene or scene.variant~='observers' then return false end
    scene.observation={player=p:getUsername(),origin=origin,points=points,state='approach',started=now(),health={},
        duration=ZombRand(O.settings.watchMinMs,O.settings.watchMaxMs+1)}
    local d=O.store(); local name=p:getUsername()
    if not d.people[name] then d.peopleOrder[#d.peopleOrder+1]=name end
    d.people[name]={nextHour=hour()+O.settings.playerGap,lastGroup=g.id}
    while #d.peopleOrder>128 do d.people[table.remove(d.peopleOrder,1)]=nil end
    g.observerCursor=(cursor+2)%#candidates
    g.nextObservers=hour()+24; d.nextHour=hour()+ZombRand(O.settings.gapMin,O.settings.gapMax+1)
    return true
end
local function player(name)
    local online=getOnlinePlayers()
    for i=0,online:size()-1 do local p=online:get(i)
        if p:getUsername()==name and not p:isDead() and not p:isGhostMode() then return p end
    end
end
local function health(shell)
    local simulation=ProjectALife.ShellSimulation
    if simulation and simulation.trueHealth then return tonumber(simulation.trueHealth(shell)) end
    return shell.getHealth and shell:getHealth() or nil
end
function O.live(scene)
    local actors={}
    for _,uid in ipairs(scene.uids) do
        local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
        if a and a.lifecycle=='active' and C.role(a)=='novice' and b and b.generation==a.generation and b.shell and not b.shell:isDead() then
            actors[#actors+1]={actor=a,shell=b.shell}
        end
    end
    return actors
end
function O.escapePlan(scene,actors)
    local watch=scene.observation; local E=C.experience
    if #actors==0 or not E then return false end
    local origin=C.position(actors[1].shell); local avoid=watch.avoid or watch.origin
    local direction=math.atan2 and math.atan2(origin.y-avoid.y,origin.x-avoid.x) or 0
    -- Both actors use the same corridor, with separate adjacent walking slots.
    for _,turn in ipairs({0,1,-1,2,-2,3,-3,4}) do
        local angle=direction+turn*math.pi/4; local dx,dy=math.cos(angle),math.sin(angle)
        for _,side in ipairs({0,8,-8}) do
            local routes,exits={},{}; local valid=true
            for i,entry in ipairs(actors) do
                local offset=(i-1)*3
                local corner={x=math.floor(origin.x+dx*12-dy*(side+offset)),y=math.floor(origin.y+dy*12+dx*(side+offset)),z=0}
                local exit={x=math.floor(origin.x+dx*35-dy*offset),y=math.floor(origin.y+dy*35+dx*offset),z=0}
                if C.distance(exit,avoid)<=C.distance(origin,avoid)+10 or O.danger(corner,12) or O.danger(exit,12)
                    or not E.pathClear(C.position(entry.shell),corner,O.stand) or not E.pathClear(corner,exit,O.stand) then valid=false; break end
                routes[entry.actor.uid]={corner,exit}; exits[entry.actor.uid]=exit
            end
            if valid then
                watch.escapeRoutes=routes; watch.exits=exits; watch.escapeLegs={}; watch.progress={}; watch.plannedAt=now()
                return true
            end
        end
    end
    watch.escapeRoutes={}; watch.exits={}; watch.plannedAt=now(); return false
end
function O.leave(scene,reason,threat)
    local watch=scene.observation
    if watch.state=='leave' then return end
    watch.state='leave'; watch.leftAt=now(); watch.reason=reason; watch.replans=0
    local p=player(watch.player)
    watch.avoid=threat or (p and C.position(p)) or watch.origin
    watch.urgent=threat~=nil or reason~='complete'
    O.escapePlan(scene,O.live(scene))
end
function O.depart(scene,actors)
    local watch=scene.observation; local E=C.experience; local at=now()
    if #actors==0 then C.server.finish('observers_'..watch.reason); return end
    local online,players=getOnlinePlayers(),{}
    for i=0,online:size()-1 do players[#players+1]=online:get(i) end
    if at-watch.leftAt>2000 and E and E.hidden(actors,players) then
        C.server.finish('observers_'..watch.reason); return
    end
    local replan=false
    for _,entry in ipairs(actors) do
        local uid=entry.actor.uid; local point=C.position(entry.shell)
        local danger=O.danger(point,12)
        if danger then watch.urgent=true; watch.avoid=danger; replan=true end
        local route=watch.escapeRoutes and watch.escapeRoutes[uid]
        local leg=watch.escapeLegs and watch.escapeLegs[uid] or 1
        if route then
            if C.distance(point,route[#route])<4 then leg=#route+1 end
            while leg<=#route and C.distance(point,route[leg])<3 do leg=leg+1 end
            watch.escapeLegs[uid]=leg
        end
        local progress=watch.progress and watch.progress[uid]
        if not progress or C.distance(point,progress.point)>0.8 then
            watch.progress=watch.progress or {}; watch.progress[uid]={point=point,at=at}
        elseif at-progress.at>8000 then replan=true end
        local target=route and route[leg]
        if not target or not O.stand(target) or O.danger(target,12) then replan=true; C.server.directive(entry.actor,'hold',point)
        else
            local wait=false
            if not watch.urgent then
                for _,other in ipairs(actors) do
                    if other~=entry and C.distance(point,C.position(other.shell))>8
                        and C.distance(point,target)<C.distance(C.position(other.shell),target) then wait=true end
                end
            end
            C.server.directive(entry.actor,wait and 'hold' or 'walk',wait and point or target,nil,watch.urgent and 'run' or 'walk')
        end
    end
    if replan and (watch.replans or 0)<2 and at-(watch.plannedAt or watch.leftAt)>=4000 then
        watch.replans=(watch.replans or 0)+1; O.escapePlan(scene,actors)
    end
    -- Visible retirement is an explicit bounded emergency, never a normal exit.
    local limit=O.settings.leaveMs*(watch.urgent and 1 or 2)
    if at-watch.leftAt>limit then C.server.finish('observers_escape_timeout') end
end
function O.tick(scene)
    local S,W=C.server,C.world; local watch=scene.observation; local at=now()
    if not watch then S.finish('observers_uninitialized'); return end
    W.capture(W.group(scene.groupId))
    if scene.phase=='spawning' then if at-scene.at>60000 then S.finish('observer_spawn_timeout') end; return end
    local actors=O.live(scene); local p=player(watch.player)
    if watch.state~='leave' then
        if not O.settings.enabled or not p or p:getZ()~=0 or C.distance(C.position(p),watch.origin)>25 then O.leave(scene,'target_gone')
        elseif #actors~=2 then O.leave(scene,'pair_interrupted')
        else
            local threat=O.danger(C.position(p),18)
            for _,entry in ipairs(actors) do
                local current=health(entry.shell); local old=watch.health[entry.actor.uid]
                watch.health[entry.actor.uid]=current
                threat=threat or O.danger(C.position(entry.shell),12)
                if (current and old and current<old) or (entry.shell.isOnFire and entry.shell:isOnFire()) then threat=threat or C.position(entry.shell) end
                if C.distance(C.position(p),C.position(entry.shell))<6 then threat=threat or C.position(p) end
            end
            if threat then O.leave(scene,'danger',threat) end
        end
    end
    if watch.state=='leave' then
        O.depart(scene,actors)
        return
    end
    local arrived=true
    for i,entry in ipairs(actors) do
        local point=watch.points[i]
        if not O.stand(point) then O.leave(scene,'no_quiet_place'); return end
        if C.distance(C.position(entry.shell),point)>3 then arrived=false; S.directive(entry.actor,'walk',point)
        elseif watch.state~='watch' then S.directive(entry.actor,'hold',C.position(entry.shell)) end
    end
    if watch.state=='approach' then
        if arrived and O.visible(watch.points[1],C.position(p)) and O.visible(watch.points[2],C.position(p)) then
            watch.state='watch'; watch.watchedAt=at
            if C.experience then
                C.experience.record('observers','arrived',nil,scene)
                C.experience.record('observers','observed',nil,scene)
                C.experience.touch(p,'observers',scene)
            end
        elseif at-watch.started>O.settings.approachMs then O.leave(scene,'unreachable') end
    elseif watch.state=='watch' then
        if not arrived or not O.visible(C.position(actors[1].shell),C.position(p)) or not O.visible(C.position(actors[2].shell),C.position(p)) then
            if arrived then for _,entry in ipairs(actors) do S.directive(entry.actor,'hold',C.position(entry.shell)) end end
            watch.obscuredAt=watch.obscuredAt or at
            if at-watch.obscuredAt>10000 then O.leave(scene,'lost_sight') end
        else
            watch.obscuredAt=nil
            for _,entry in ipairs(actors) do S.directive(entry.actor,'watch',{x=p:getX(),y=p:getY(),z=0}) end
        end
        if at-watch.watchedAt>=watch.duration then O.leave(scene,'complete') end
    end
end
function O.step(players)
    local S,W=C.server,C.world; local h=hour()
    if not O.settings.enabled or #players==0 or S.scene or not S.clientsReady(players) then return end
    local d=O.store(); d.nextHour=d.nextHour or h+ZombRand(O.settings.firstMin,O.settings.firstMax+1)
    if h<d.nextHour or h>=S.store().nextHour then return end -- major events retain priority
    d.nextHour=h+2 -- retry only later if the area cannot support calm observation
    local candidates=C.experience and C.experience.order(players,'observers') or players
    for _,p in ipairs(candidates) do
        local known=d.people[p:getUsername()]
        if not known or h>=(known.nextHour or 0) then
            for _,g in ipairs(W.store().groups) do
                if C.distance(g,C.position(p))<181 and (not C.tales or C.tales.canMeet(g)) and O.begin(p,g) then return end
            end
        end
    end
end
function C.installObservers()
    local W,S=C.world,C.server
    if not W or not S or not S.societyInstalled or S.observersInstalled then return end
    S.observersInstalled=true
    local step,tick,finish,bind,recover=W.step,S.sceneTick,W.finish,W.bind,W.recover
    function W.bind(g,scene)
        bind(g,scene)
        if scene.variant=='observers' and g.rendered then g.rendered.kind='observers' end
    end
    function W.recover()
        local clocks={}
        for _,g in ipairs(W.store().groups) do
            if g.rendered and g.rendered.kind=='observers' then clocks[g.id]={nextScene=g.nextScene} end
        end
        recover()
        for _,g in ipairs(W.store().groups) do if clocks[g.id] then g.nextScene=clocks[g.id].nextScene end end
    end
    function W.step(players) O.step(players); return step(players) end
    function S.sceneTick()
        if S.scene and S.scene.variant=='observers' then return O.tick(S.scene) end
        return tick()
    end
    function W.finish(scene,reason)
        if scene.variant~='observers' then return finish(scene,reason) end
        local g=W.group(scene.groupId); if not g then return end
        W.capture(g); g.rendered=nil; g.lastHour=hour(); g.nextObservers=math.max(g.nextObservers or 0,hour()+24)
        W.note(g,'observers_return',reason) -- no relocation, rite delay, recruitment or new population
    end
end
if C.server then C.installObservers() end
