if not isServer() then return end
local C=GloomBoxWhiteChor
function C.installProcessions()
    local S=C.server
    if not S or S.populationInstalled then return end
    S.populationInstalled=true
    local function now() return getTimestampMs() end
    local function hour() return getGameTime():getWorldAgeHours() end
    local function log(s) print('[WHITE-CHOR] '..s) end
    local originalDirective=S.directive
    local function slot(scene,index,columns)
        local center=scene.route[math.min(scene.step,#scene.route)]
        local previous=scene.route[math.max(1,scene.step-1)]
        local dx,dy=center.x-previous.x,center.y-previous.y
        local length=math.sqrt(dx*dx+dy*dy)
        if length<0.01 then dx,dy,length=0,1,1 end
        dx,dy=dx/length,dy/length
        local column=((index-1)%columns-(columns-1)/2)*2
        local row=math.floor((index-1)/columns)*1.5
        return {x=math.floor(center.x-dy*column-dx*row),y=math.floor(center.y+dx*column-dy*row),z=0}
    end
    local function passable(target)
        local q=getCell():getGridSquare(math.floor(target.x),math.floor(target.y),0)
        return q and (not q.canStand or q:canStand()) and S.safe(target,false)
    end
    function S.updateFormation(scene,actors)
        local at=now(); local f=scene.formation or {order={},smooth={},goals={},lagSince={}}
        scene.formation=f
        local live={}; for _,entry in ipairs(actors) do live[entry.actor.uid]=entry end
        local order,seen={},{}
        for _,uid in ipairs(f.order) do if live[uid] then order[#order+1]=uid; seen[uid]=true end end
        for _,entry in ipairs(actors) do if not seen[entry.actor.uid] then order[#order+1]=entry.actor.uid end end
        -- Truly lagging followers move to the tail, rather than leaving permanent holes.
        for i,uid in ipairs(order) do
            local old=f.goals[uid]; local entry=live[uid]
            if old and C.role(entry.actor)~='preacher' and C.distance(C.position(entry.shell),old)>30 then
                f.lagSince[uid]=f.lagSince[uid] or at
                if i<#order and at-f.lagSince[uid]>10000 and at-(f.lastReorder or 0)>10000 then
                    table.remove(order,i); order[#order+1]=uid; f.lastReorder=at; break
                end
            else f.lagSince[uid]=nil end
        end
        f.order=order; f.index={}; for i,uid in ipairs(order) do f.index[uid]=i end
        local chosen,goals
        local widest=(scene.detourUntil and scene.step<=scene.detourUntil) and 3 or 7
        if scene.ritePlan then widest=math.min(widest,scene.ritePlan.width) end
        for _,width in ipairs({math.min(widest,#order),math.min(3,#order),1}) do
            local candidate={}; local valid=true
            for i,uid in ipairs(order) do
                candidate[uid]=slot(scene,i,width)
                if not passable(candidate[uid]) then valid=false; break end
            end
            if valid then chosen,goals=width,candidate; break end
        end
        -- Widen only after a stable clear interval; narrowing applies to the whole group.
        if chosen and f.width and chosen>f.width then
            if f.wider~=chosen then f.wider=chosen; f.clearSince=at end
            if at-(f.clearSince or at)<6000 then
                local keep={}; local valid=true
                for i,uid in ipairs(order) do keep[uid]=slot(scene,i,f.width); if not passable(keep[uid]) then valid=false end end
                if valid then chosen,goals=f.width,keep end
            end
        else f.wider=nil; f.clearSince=nil end
        f.blocked=not chosen
        if chosen then f.width=chosen; f.goals=goals end
        local elapsed=math.min(2,math.max(0,(at-(f.lastUpdate or at-1000))/1000))
        local smooth={}
        for _,uid in ipairs(order) do
            local target=chosen and goals[uid] or C.position(live[uid].shell)
            local start=f.smooth[uid] or C.position(live[uid].shell)
            local distance=C.distance(start,target); local fraction=distance>0 and math.min(1,2*elapsed/distance) or 1
            local nextPoint={x=start.x+(target.x-start.x)*fraction,y=start.y+(target.y-start.y)*fraction,z=0}
            -- These are walking goals only. Native pathfinding handles walls between them.
            smooth[uid]=passable(nextPoint) and nextPoint or target
        end
        f.smooth=smooth; f.lastUpdate=at
        local remaining=0
        for _,uid in ipairs(order) do remaining=remaining+C.distance(C.position(live[uid].shell),f.goals[uid] or C.position(live[uid].shell)) end
        remaining=remaining/math.max(1,#order)
        if f.progressStep~=scene.step or not f.remaining or remaining<f.remaining-1 then
            f.progressAt=at; f.remaining=remaining; f.progressStep=scene.step
        end
        f.progressAt=f.progressAt or at
    end
    function S.tryDetour(scene,actors)
        local E=C.experience; local f=scene.formation
        if not E or not f or #actors==0 or (scene.detours or 0)>=2 then return false end
        local leader
        for _,entry in ipairs(actors) do if (scene.returning and entry.actor.uid==scene.returnLeader)
            or (not scene.returning and C.role(entry.actor)=='preacher') then leader=entry; break end end
        if not leader then return false end
        local origin=C.position(leader.shell); local goal=scene.route[scene.step]
        local dx,dy=goal.x-origin.x,goal.y-origin.y; local length=math.sqrt(dx*dx+dy*dy)
        if length<4 or length>60 then return false end
        dx,dy=dx/length,dy/length
        for _,side in ipairs({8,-8,14,-14,20,-20}) do
            local corner={x=math.floor((origin.x+goal.x)/2-dy*side),y=math.floor((origin.y+goal.y)/2+dx*side),z=0}
            if S.safe(corner,true) then
                local candidate={route={origin,corner,goal},step=2}; local valid=true
                for i,entry in ipairs(actors) do
                    local index=f.index[entry.actor.uid] or i
                    local midway=slot(candidate,index,math.min(3,#actors))
                    candidate.step=3; local destination=slot(candidate,index,math.min(3,#actors)); candidate.step=2
                    if not E.pathClear(C.position(entry.shell),midway,passable) or not E.pathClear(midway,destination,passable) then valid=false; break end
                end
                if valid then
                    table.insert(scene.route,scene.step,corner); scene.detourUntil=scene.step+1
                    scene.detours=(scene.detours or 0)+1; scene.at=now(); f.progressAt=now(); f.remaining=nil
                    f.wider=nil; f.clearSince=nil; f.goals={}; f.smooth={}
                    E.record('procession','detour','shared_corridor',scene); return true
                end
            end
        end
        return false
    end
    function S.assistProcession(scene,actors)
        local f=scene.formation; local at=now()
        if not f or at-scene.at>180000 or at-(scene.detourAttempt or 0)<10000 then return false end
        if f.blocked or at-(f.progressAt or at)>15000 then
            scene.detourAttempt=at
            return S.tryDetour(scene,actors)
        end
        return false
    end
    function S.sharpTurn(scene)
        local a,b,c=scene.route[scene.step-1],scene.route[scene.step],scene.route[scene.step+1]
        if not a or not b or not c then return false end
        local x,y=b.x-a.x,b.y-a.y; local u,v=c.x-b.x,c.y-b.y
        local lengths=math.sqrt((x*x+y*y)*(u*u+v*v))
        return lengths>0 and (x*u+y*v)/lengths<0.707
    end
    function S.formationTarget(scene,index,uid,smooth)
        local f=scene.formation
        if f and uid then
            local target=(smooth and f.smooth or f.goals)[uid]
            if target then return target end
        end
        return slot(scene,index,math.min(7,math.max(1,#scene.uids)))
    end
    if not S.preservePopulationDirective then
    function S.directive(actor,phase,target,player,pace,defense)
        local scene=S.scene
        if scene and scene.phase=='walk' and scene.variant=='procession' and #scene.uids>8 and phase=='walk' then
            local center=scene.route[math.min(scene.step,#scene.route)]
            for i,uid in ipairs(scene.uids) do
                if uid==actor.uid and target.x==center.x and target.y==center.y+(i-1)*2 then
                    if not scene.formation then target=S.formationTarget(scene,i) end
                    break
                end
            end
        end
        return originalDirective(actor,phase,target,player,pace,defense)
    end
    end
    function S.begin(players,group,options)
        options=options or {}
        if S.scene or not S.clientsReady(players) then return false end
        local data=S.store(); local nextSequence=data.sequence+1
        local variant=options.variant or ({'procession','vigil','call'})[(nextSequence-1)%3+1]
        if C.experience then players=C.experience.order(players,variant) end
        if #players==0 then return false end
        if group then
            local nearby={}
            for _,p in ipairs(players) do if C.distance(C.position(p),group)<181 then nearby[#nearby+1]=p end end
            if #nearby==0 or group.rendered then return false end
            players=nearby
        end
        if C.experience then C.experience.record(variant,'selected') end
        local function reject(reason)
            if C.experience then C.experience.record(variant,'cancelled',reason) end
            return false
        end
        options.variant=variant
        local player,route,ritePlan,routeReason=S.choosePlace(players,group,options)
        if not route then return reject(routeReason or 'no_route') end
        local story=not options.patrol and group and C.stories and C.stories.prepare(group)
        if not story then story=nil end
        -- A large procession uses its own full roster. A reunion/envoy belongs
        -- to a separate delegation and must not replace an existing identity.
        if story and variant=='procession' then story.envoy=nil; story.reunion=nil end
        local cast={}
        if group then
            for _,m in ipairs(group.members) do cast[#cast+1]=m.profile end
            local special=variant~='procession' and story and C.tales and C.tales.cast(group,story)
            if options.roster then
                cast={}; for _,m in ipairs(options.roster) do cast[#cast+1]=m.profile end
            elseif special then cast=special
            elseif variant~='procession' and #cast>6 then
                -- A small delegation of existing identities, not a new group.
                local delegation={}; local used={}
                for _,profile in ipairs({'gloombox_chor_preacher','gloombox_chor_cleanser'}) do
                    for i,p in ipairs(cast) do if p==profile then delegation[#delegation+1]=p; used[i]=true; break end end
                end
                for i,p in ipairs(cast) do if #delegation<6 and not used[i] then delegation[#delegation+1]=p end end
                cast=delegation
            end
        else
            local temporary={members={}}
            local n=variant=='procession' and C.world.settings.memberCap or 4
            for i=1,n do
                local profile=C.world.recruitProfile(temporary)
                cast[#cast+1]=profile; temporary.members[#temporary.members+1]={profile=profile}
            end
        end
        if #cast==0 or #cast>50 then return reject('invalid_roster') end
        local batchCount=math.ceil(#cast/8)
        -- Fresh validation: the selected site may have changed while planning.
        local positions,siteReason=S.spawnPositions(route[1],#cast)
        if not positions then return reject(siteReason or 'spawn_policy') end
        data.sequence=nextSequence
        local scene={id='white-chor:'..data.sequence..':'..now(),phase='spawning',variant=variant,route=route,
            step=2,uids={},at=now(),created=now(),members={},story=story,roster=options.roster,targetPlayer=player:getUsername(),ritePlan=ritePlan}
        S.scene=scene
        if group then scene.groupId=group.id; group.rendered={scene=scene.id,bindings={}} end
        if not options.patrol then data.nextHour=hour()+ZombRand(S.settings.minGapHours,S.settings.maxGapHours+1) end
        local batch=0
        local function nextBatch()
            if S.scene~=scene then return end
            batch=batch+1
            if batch>batchCount then
                if group then C.world.bind(group,scene) end
                if story then C.stories.bind(scene) end
                scene.phase=variant=='vigil' and 'gather' or 'walk'; scene.at=now()
                if C.experience then C.experience.record(variant,'spawned',nil,scene) end
                log('started '..scene.id..' variant='..variant..' actors='..#scene.uids)
                if not options.patrol then getZomboidRadio():SendTransmission(0,0,S.settings.radio,
                    'Белый хор: замечены люди в белом у '..route[1].x..', '..route[1].y..
                    '. Слышны призывы. Не приближайтесь к обряду.',nil,'',0.9,0.9,0.9,-1,false) end
                return
            end
            local profiles={}
            for i=(batch-1)*8+1,math.min(batch*8,#cast) do profiles[#profiles+1]=cast[i] end
            local p=positions[batch]; local id=scene.id..':batch:'..batch
            local ok,err=ProjectALife.DebugService.spawnEncounter(player,{requestId=id,profileIds=profiles,mode='patrol',
                x=p.x,y=p.y,z=0,radius=2,distance=0,separation=2,playerKeepOut=30,atomicGroup=true},false)
            if not ok then log('spawn refused: '..tostring(err)); S.finish('spawn_refused'); return end
            local watched,why=ProjectALife.DebugService.watchGroup(id,function(outcome)
                if S.scene~=scene then
                    for _,uid in ipairs(outcome.actorUids or {}) do ProjectALife.SpawnService.retire(uid,'white_chor_cancelled_spawn') end
                    return
                end
                for _,uid in ipairs(outcome.actorUids or {}) do scene.uids[#scene.uids+1]=uid end
                if outcome.ok~=true or #(outcome.actorUids or {})~=#profiles then S.finish('partial_spawn'); return end
                nextBatch()
            end)
            if not watched then log('watch refused: '..tostring(why)); S.finish('watch_failed') end
        end
        nextBatch()
        return S.scene==scene
    end
    log('population policy installed: target=50, recruitment=3/24 game hours, batch<=8')
end
if C.server then C.installProcessions() end
