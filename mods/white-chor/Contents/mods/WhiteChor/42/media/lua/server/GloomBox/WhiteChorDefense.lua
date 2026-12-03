if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local D={active={},retiring={},nextTick=0,settings={radius=24,renderRange=100,alertMs=30000,maxBases=6}}
C.defense=D
local function now() return getTimestampMs() end
local function hour() return getGameTime():getWorldAgeHours() end
local function body(uid)
    local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
    if a and a.lifecycle=='active' and b and b.generation==a.generation and b.shell and not b.shell:isDead() then return a,b.shell end
end
function D.owns(uid)
    local a=ProjectALife.ActorRegistry.peek(uid); local group=a and a.memory and a.memory.groupId
    if group and D.retiring[group] then return true end
    for _,base in pairs(D.active) do
        if base.bindings[uid] or (group and group==base.nativeGroup) then return true end
    end
    return false
end
function D.protected(point)
    if not C.society then return false end
    for _,site in ipairs(C.society.store().shelters) do
        if site.status=='open' and C.distance(point,site)<=D.settings.radius then return true end
    end
    return C.city and C.city.protected(point) or false
end
function D.settle(g,site)
    site.settled=true
    g.homeSite=site.id; g.x,g.y=site.x,site.y
    g.state='rest'; g.route=nil; g.untilHour=hour()+12
end
function D.refuge(base,shell,threat)
    if not threat then return C.copy(base.site) end
    local cell=getCell(); local source=cell:getGridSquare(base.site.x,base.site.y,0)
    local building=source and source:getBuildingDef(); if not building then return C.position(shell) end
    local best=C.position(shell); local score=C.distance(best,C.position(threat))
    for dx=-6,6,3 do for dy=-6,6,3 do
        local p={x=base.site.x+dx,y=base.site.y+dy,z=0}; local q=cell:getGridSquare(p.x,p.y,0)
        if q and q:getBuildingDef()==building and C.society.publicSquare(q) and C.experience.walkable(p)
            and C.experience.pathClear(C.position(shell),p) then
            local value=C.distance(p,C.position(threat))-C.distance(p,C.position(shell))*0.2
            if value>score then best,score=p,value end
        end
    end end
    return best
end
function D.attack(target,attacker)
    if not target or not attacker or not attacker.getModData then return end
    local uid=target:getModData().ProjectALifeUID
    local victim=uid and ProjectALife.ActorRegistry.peek(uid)
    local binding=uid and ProjectALife.Watchdog.bindings[uid]
    if not victim or not binding or binding.shell~=target or binding.generation~=victim.generation
        or target:getModData().ProjectALifeGeneration~=victim.generation then return end
    for _,base in pairs(D.active) do
        local anchor=C.caravans and C.caravans.anchor(uid) or base.site
        if base.bindings[uid] and C.distance(C.position(attacker),anchor)<=D.settings.radius then
            local md=attacker:getModData(); local a=md.ProjectALifeUID and ProjectALife.ActorRegistry.peek(md.ProjectALifeUID)
            if a and (C.role(a) or a.generation~=md.ProjectALifeGeneration) then return end
            local key=a and a.uid or (attacker.getUsername and attacker:getUsername())
            if not key then return end -- ordinary zombies are selected by proximity
            local n=0; for _ in pairs(base.attackers) do n=n+1 end
            if n>=8 and not base.attackers[key] then return end
            base.attackers[key]={shell=attacker,uid=a and a.uid,generation=a and a.generation,
                name=not a and attacker:getUsername(),untilMs=now()+D.settings.alertMs}
            if a and ProjectALife.Relations and ProjectALife.Relations.provoke then
                for guardUid in pairs(base.bindings) do
                    local guard=ProjectALife.ActorRegistry.peek(guardUid)
                    if C.role(guard)=='guard' then ProjectALife.Relations.provoke(guard,a) end
                end
            end
        end
    end
end
function D.threat(base,shell,anchor)
    anchor=anchor or base.site
    local best,stamp,range=nil,nil,D.settings.radius
    for key,v in pairs(base.attackers) do
        local a=v.uid and ProjectALife.ActorRegistry.peek(v.uid)
        if now()>v.untilMs or v.shell:isDead() or (v.uid and (not a or a.generation~=v.generation or a.lifecycle~='active')) then base.attackers[key]=nil
        elseif C.distance(C.position(v.shell),anchor)<=D.settings.radius then
            local d=C.distance(C.position(shell),C.position(v.shell))
            if d<range and C.experience.visible(C.position(shell),C.position(v.shell))==true then
                best,range=v.shell,d; stamp=v.uid and {kind='actor',uid=v.uid,generation=v.generation} or {kind='player',name=v.name}
            end
        end
    end
    -- Cheap distance filters first; resident positions are read once per call.
    local own=C.position(shell); local residents
    for _,e in ipairs(C.server.liveZombies()) do
        local z,p=e.zombie,e.p
        if not e.owned and not e.uid and C.distance(p,anchor)<=D.settings.radius then
            local d=C.distance(own,p)
            if d<range and z.getOnlineID and z:getOnlineID()>=0 then
                if not residents then
                    residents={}
                    for uid in pairs(base.bindings) do local _,resident=body(uid); if resident then residents[#residents+1]=C.position(resident) end end
                end
                local close=false
                for _,r in ipairs(residents) do if C.distance(p,r)<=6 then close=true; break end end
                if close and C.experience.visible(own,p)==true then
                    best,range=z,d; stamp={kind='zombie',onlineId=z:getOnlineID()}
                end
            end
        end
    end
    if stamp then stamp.anchor=C.copy(anchor) end
    return best,stamp
end
function D.release(base,reason)
    if C.caravans then C.caravans.detach(base,reason) end
    if base.nativeGroup then
        D.retiring[base.nativeGroup]=now()+120000
        ProjectALife.ActorRegistry.each(function(a)
            if C.role(a) and a.memory and a.memory.groupId==base.nativeGroup and not base.bindings[a.uid] then base.bindings[a.uid]='unbound' end
        end)
    end
    C.world.capture(base.group)
    for uid in pairs(base.bindings) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        if a and a.lifecycle~='dead' then ProjectALife.SpawnService.retire(uid,'chor_base_'..reason) end
        C.server.forget(uid)
        if a then sendServerCommand(C.module,'remove',{uid=uid,generation=a.generation}) end
    end
    if base.group.rendered and base.group.rendered.scene==base.id then base.group.rendered=nil; base.group.lastHour=hour() end
    base.site.nextGuard=hour()+1; D.active[base.site.id]=nil
    C.world.note(base.group,'base_guard_return',reason)
end
function D.spawn(site,g,players)
    if site.pendingCityStock then return false end -- validate deferred location/stock before NPCs
    if g.rendered or #g.members<6 or (g.supplies or 0)<6 or hour()<(site.nextGuard or 0) or C.distance(g,site)>120
        or not C.society.accessible(site) or (not site.settled and not C.society.bag(site)) or not C.server.clientsReady(players) then return false end
    local count=0; for _ in pairs(D.active) do count=count+1 end; if count>=D.settings.maxBases then return false end
    local selected={}; local preacher
    for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_preacher' then preacher=m; break end end
    if not preacher then return false end
    selected[1]=preacher
    for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_novice' and #selected<6 then selected[#selected+1]=m end end
    if #selected<6 then return false end
    local origin
    for attempt=1,16 do
        local p={x=site.x+ZombRand(-12,13),y=site.y+ZombRand(-12,13),z=0}
        if C.society.accessible(p) and C.experience.pathClear(p,site)
            and ProjectALife.SpawnPolicy.check(p,{playerKeepOut=30}) then origin=p; break end
    end
    if not origin then site.nextGuard=hour()+0.5; return false end
    local id='chor-base:'..site.id..':'..now()
    local base={id=id,site=site,group=g,bindings={},attackers={},started=now()}
    local profiles={'gloombox_chor_preacher','gloombox_chor_novice','gloombox_chor_guard','gloombox_chor_guard','gloombox_chor_guard_shotgun','gloombox_chor_guard_rifle'}
    D.active[site.id]=base; g.rendered={scene=id,bindings=base.bindings,kind='garrison'}
    local ok,_,result=ProjectALife.DebugService.spawnEncounter(players[1],{requestId=id,mode='patrol',profileIds=profiles,
        x=origin.x,y=origin.y,z=0,radius=2,separation=2,distance=0,playerKeepOut=30,atomicGroup=true,stance='defend',leashRadius=14},false)
    base.nativeGroup=type(result)=='table' and result.groupId or nil
    if not ok then D.release(base,'spawn_refused'); return false end
    local watched=ProjectALife.DebugService.watchGroup(id,function(outcome)
        if D.active[site.id]~=base then
            for _,uid in ipairs(outcome.actorUids or {}) do ProjectALife.SpawnService.retire(uid,'chor_base_cancelled') end; return
        end
        for _,uid in ipairs(outcome.actorUids or {}) do base.bindings[uid]='unbound' end
        if not outcome.ok or #(outcome.actorUids or {})~=6 then D.release(base,'partial_spawn'); return end
        local used,seen={},{}
        for _,uid in ipairs(outcome.actorUids) do
            local actor=ProjectALife.ActorRegistry.peek(uid); local matched=false
            if seen[uid] then D.release(base,'duplicate_identity'); return end; seen[uid]=true
            for i,profile in ipairs(profiles) do
                if actor and actor.profileId==profile and not used[i] then
                    base.bindings[uid]=selected[i].id; used[i]=true; matched=true; break
                end
            end
            if not matched then D.release(base,'identity_failed'); return end
        end
        for uid in pairs(base.bindings) do
            local a=ProjectALife.ActorRegistry.peek(uid)
            if a and C.role(a)=='guard' and ProjectALife.ActorRegistry.update then
                local updated=ProjectALife.ActorRegistry.update(uid,a.revision,function(current)
                    current.memory=current.memory or {}; current.memory.stance='defend'
                    current.memory.stanceAnchor=C.copy(site); current.memory.garrisonPost=C.copy(site); current.memory.holdPost=false
                    current.memory.admin=current.memory.admin or {}
                    current.memory.admin.leash={x=site.x,y=site.y,z=0,radius=14}
                end)
                if not updated then D.release(base,'leash_failed'); return end
            end
        end
        g.supplies=math.max(0,g.supplies-6); D.settle(g,site)
        base.ready=true; C.world.note(g,'base_guard_deployed',site.id)
    end)
    if not watched then D.release(base,'watch_failed'); return false end
    return true
end
function D.step()
    if now()<D.nextTick then return end; D.nextTick=now()+1000
    if not C.server.ready then return end
    ProjectALife.ActorRegistry.each(function(a)
        local group=a.memory and a.memory.groupId
        if C.role(a) and a.lifecycle~='dead' and group and D.retiring[group] then ProjectALife.SpawnService.retire(a.uid,'chor_base_late_cleanup') end
    end)
    for group,untilMs in pairs(D.retiring) do if now()>untilMs then D.retiring[group]=nil end end
    local players={}; local online=getOnlinePlayers()
    for i=0,online:size()-1 do local p=online:get(i); if not p:isDead() and not p:isGhostMode() then players[#players+1]=p end end
    for _,base in pairs(D.active) do
        local close=false; for _,p in ipairs(players) do if C.distance(C.position(p),base.site)<D.settings.renderRange then close=true end end
        local q=getCell():getGridSquare(base.site.x,base.site.y,0)
        local caravan=C.caravans and C.caravans.keeps(base)
        if not C.server.settings.enabled or (not close and not caravan) or base.site.status~='open' or (not C.society.publicSquare(q) and not (caravan and not q))
            or (not base.site.settled and not C.society.bag(base.site)) or not C.server.clientsReady(players) then D.release(base,'unavailable')
        elseif not base.ready and now()-base.started>30000 then D.release(base,'spawn_timeout')
        elseif base.ready then
            C.world.capture(base.group)
            local alive=0
            for uid in pairs(base.bindings) do
                local a,shell=body(uid)
                if a then
                    alive=alive+1
                    if C.caravans and C.caravans.control(base,a,shell) then
                        -- Existing residents temporarily assigned to physical cargo escort.
                    elseif C.role(a)=='guard' then
                        local _,stamp=D.threat(base,shell)
                        local post=C.city and C.city.patrol(base,a,shell) or base.site
                        C.server.directive(a,'guard',post,nil,'walk',stamp or {kind='none',anchor=C.copy(base.site)})
                    else
                        local threat=D.threat(base,shell); local destination=D.refuge(base,shell,threat)
                        C.server.directive(a,C.distance(C.position(shell),destination)>2 and 'walk' or 'hold',destination,nil,threat and 'run' or 'walk')
                    end
                end
            end
            if alive==0 then
                base.emptySince=base.emptySince or now()
                if now()-base.emptySince>30000 then D.release(base,'no_loaded_residents') end
            else base.emptySince=nil end -- allow normal A-Life rehydration first
        end
    end
    if not C.server.settings.enabled or #players==0 then return end
    for _,site in ipairs(C.society.store().shelters) do
        if site.status=='open' and not D.active[site.id] then
            local nearby={}; for _,p in ipairs(players) do if C.distance(C.position(p),site)<D.settings.renderRange then nearby[#nearby+1]=p end end
            local g=C.world.group(site.groupId); if g and #nearby>0 then D.spawn(site,g,nearby) end
        end
    end
end
function C.installDefense()
    if D.installed or not C.server or not C.server.plannerInstalled then return end
    if not ProjectALife.Health or type(ProjectALife.Health.onDamage)~='function' then return end
    D.installed=true
    local plan=C.world.plan
    function C.world.plan(g,enemies)
        if g.homeSite and #g.members>=6 then
            for _,site in ipairs(C.society.store().shelters) do
                if site.id==g.homeSite and site.groupId==g.id and site.status=='open' then D.settle(g,site); return true end
            end
            g.homeSite=nil
        end
        return plan(g,enemies)
    end
    local damage=ProjectALife.Health.onDamage
    ProjectALife.Health.onDamage=function(attacker,target,zone,remaining,maximum,at,forgiven)
        local result=damage(attacker,target,zone,remaining,maximum,at,forgiven)
        if not forgiven then pcall(D.attack,target,attacker) end
        return result
    end
    local relay=ProjectALife.NPCHitRelay
    if relay and type(relay.apply)=='function' then
        local apply=relay.apply
        relay.apply=function(player,message)
            local ok,points,zone=apply(player,message)
            if ok then
                local binding=ProjectALife.Watchdog.bindings[message.targetUid]; local _,attacker=body(message.uid)
                pcall(D.attack,binding and binding.shell,attacker)
            end
            return ok,points,zone
        end
    end
    Events.OnTick.Add(function()
        local ok,err=pcall(C.server.withFrame,D.step)
        if not ok then
            print('[WHITE-CHOR-DEFENSE] error='..tostring(err))
            for _,base in pairs(D.active) do pcall(D.release,base,'error') end
            D.nextTick=now()+10000
        end
    end)
end
if C.server then C.installDefense() end
return D
