if not isServer() then return end
require "GloomBox/WhiteChorShared"
require "GloomBox/WhiteChorWorld"
require "GloomBox/WhiteChorStories"
require "GloomBox/WhiteChorExperience"
require "ProjectALife/Records/ALifeCustomFactionAuthority"
require "ProjectALife/Records/ALifeCustomProfileAuthority"
local C = GloomBoxWhiteChor
if C.server then return end
local S = { ready=false, errors=0, errorTimes={}, hello={}, directives={}, sentAt={}, sequence=0, nextTick=0 }
C.server = S
S.settings = { enabled=true, firstDelayHours=1, minGapHours=14, maxGapHours=26,
    safehouseBuffer=120, constructionBuffer=12, warningMs=6000, blastRange=4,
    maxSceneMs=1200000, gatherMs=180000, radio=99600, blastRecheckMs=4000, minBlastZombies=3,
    blasts=true, errorLimit=3, errorWindowMs=600000, directiveRepeatMs=5000, helloResendMs=15000, haloLimit=90 }
local function now() return getTimestampMs() end
local function hour() return getGameTime():getWorldAgeHours() end
local function log(text) print("[WHITE-CHOR] "..text) end
-- One zombie snapshot per server step; outside a frame every call reads the cell anew.
function S.withFrame(fn,...)
    local outer=S.frame; S.frame=outer or {}
    local ok,result=pcall(fn,...)
    S.frame=outer
    if not ok then error(result,0) end
    return result
end
function S.liveZombies()
    local frame=S.frame
    if frame and frame.zombies then return frame.zombies end
    local out,list={},getCell():getZombieList()
    for i=0,list:size()-1 do
        local z=list:get(i)
        if not z:isDead() then
            local md=z:getModData()
            out[#out+1]={zombie=z,p=C.position(z),owned=md.ProjectALifeOwned,uid=md.ProjectALifeUID}
        end
    end
    if frame then frame.zombies=out end
    return out
end
-- Short replies stay above the head; longer ones go to the player's chat.
function S.notify(p,text)
    if not p or type(text)~='string' then return end
    if #text<=S.settings.haloLimit then p:transmitHaloNote(text); return end
    p:transmitHaloNote('Белый хор: ответ в чате')
    sendServerCommand(p,C.module,'notice',{protocol=C.protocol,text=string.sub(text,1,2000)})
end
local function sq(p) return getCell():getGridSquare(math.floor(p.x),math.floor(p.y),math.floor(p.z or 0)) end
local function role(actor) return C.role(actor) end
function S.store()
    local data = ModData.getOrCreate("GloomBoxWhiteChor_v1")
    if data.sequence == nil then data.sequence=0; data.nextHour=hour()+S.settings.firstDelayHours end
    data.history=data.history or {}
    return data
end
local function roster()
    local out, list = {}, getOnlinePlayers()
    for i=0,list:size()-1 do
        local p=list:get(i)
        if not p:isDead() and not p:isGhostMode() then out[#out+1]=p end
    end
    return out
end
function S.safe(point, full)
    if point.z ~= 0 then return false,'non_ground_level' end
    local square=sq(point)
    if square == nil then return false,'unloaded' end
    if not square:isOutside() or not square:hasFloor() then return false,'indoor_or_no_floor' end
    local houses=SafeHouse.getSafehouseList()
    for i=0,houses:size()-1 do
        local h,b=houses:get(i),S.settings.safehouseBuffer
        if point.x>=h:getX()-b and point.x<=h:getX2()+b
                and point.y>=h:getY()-b and point.y<=h:getY2()+b then return false,'safehouse' end
    end
    local b=full and S.settings.constructionBuffer or 2
    for dx=-b,b do for dy=-b,b do
        local x,y=math.floor(point.x+dx),math.floor(point.y+dy)
        local cache=S.planningCache; local key=cache and (x..':'..y)
        local inspected=cache and cache[key]
        local exists,protected,built,outside
        if inspected then
            exists,protected,built,outside=inspected.exists,inspected.protected,inspected.built,inspected.outside
        else
            local nearby=sq({x=x,y=y,z=0})
            exists=nearby~=nil
            if nearby then
                protected=C.safetyFloorProtected(nearby); outside=nearby:isOutside(); built=false
                local objects=not protected and nearby:getObjects()
                for i=0,(objects and objects:size() or 0)-1 do
                    local o=objects:get(i)
                    if instanceof(o,"IsoThumpable") or (o.hasModData and o:hasModData()
                        and (o:getModData().isMovedThumpable or o:getModData().playerConstruction)) then built=true; break end
                end
            end
            if cache then cache[key]={exists=exists,protected=protected,built=built,outside=outside} end
        end
        -- An unloaded damage footprint is not a safe place to detonate.
        if not exists then return false,'unloaded' end
        -- B42 getPlayerBuiltFloor() also returns ordinary outdoor terrain.
        -- Admit only known native ground/road tiles; unknown or crafted floors
        -- remain protected, including poured terrain and moved floor tiles.
        if protected then return false,'protected_floor' end
        if built then return false,'construction' end
        if full and math.abs(dx)<=S.settings.blastRange and math.abs(dy)<=S.settings.blastRange
                and not outside then return false,'indoor_blast_footprint' end
    end end
    if full then
        local vehicles=getCell():getVehicles():toArray()
        for _,vehicle in pairs(vehicles) do
            if C.distance(point,C.position(vehicle))<12 then return false,'vehicle' end
        end
    end
    return true
end
require "GloomBox/WhiteChorSafety"
function S.makeProfiles()
    local A=ProjectALife
    local faction=A.CustomFactions.blank(C.faction)
    faction.general.name="Белый хор"
    faction.general.description="White-clad cult. Its processions and rites are controlled by WhiteChor, not the random encounter pool."
    faction.spawn.enabled=false; faction.spawn.natural=false
    faction.relations.player="neutral"; faction.relations.unknown="neutral"
    faction.support.policy="disabled"
    local profiles={}
    for id,r in pairs(C.roles) do
        local p=A.CustomProfiles.blank(id)
        p.general.faction=C.faction; p.general.name=C.names[r]
        p.general.role=r; p.general.spawnWeight=0; p.general.behaviorProfile="patrol"
        p.general.healthHP=r=="preacher" and 80 or (r=="cleanser" and 60 or 40)
        p.general.primaryMagazines=0; p.general.dropAmmo=false; p.general.dropWeapon=false
        p.general.supportCaller=false; p.general.damageReduction=0; p.general.damageOutput=0
        p.general.notes="Controlled by WhiteChor; no natural spawns, no invulnerability."
        p.weapons={primary="none",secondary="none",melee="none"}; p.ammo={primary=0,secondary=0}
        if r=='guard' then
            p.general.healthHP=70; p.general.damageOutput=100
            p.general.ammoMode='rounds'; p.general.primaryMagazines=nil
            p.weapons.melee='Base.Nightstick'
            if id=='gloombox_chor_guard_shotgun' then p.weapons.primary='Base.Shotgun'; p.ammo.primary=12 end
            if id=='gloombox_chor_guard_rifle' then p.weapons.primary='Base.HuntingRifle'; p.ammo.primary=10 end
        end
        for slot in pairs(p.clothing) do p.clothing[slot]="none" end
        p.clothing.Top="Base.Shirt_FormalWhite"
        if r=='guard' then p.clothing.Top='Base.Shirt_Workman' end
        p.clothing.Pants="Base.Trousers_WhiteTINT"
        p.clothing.Shoes="Base.Shoes_TrainerTINT"
        p.outfits={A=C.copy(p.clothing)}; p.outfitSets=p.outfits
        p.outfitTints={A={Top="1,1,1",Pants="1,1,1",Shoes="1,1,1"}}
        for _,module in ipairs(A.BehaviorProfiles.overlayNames) do p.moduleOverrides[module]="off" end
        profiles[#profiles+1]=p
    end
    return faction,profiles
end
-- Server sandbox options override module defaults after every installer ran.
function S.applySandbox()
    local o=SandboxVars and SandboxVars.GloomBoxWhiteChor
    if type(o)~='table' then return false end
    local function number(v,low,high) return type(v)=='number' and v==v and v>=low and v<=high end
    if type(o.Enabled)=='boolean' then S.settings.enabled=o.Enabled end
    if type(o.PurificationBlasts)=='boolean' then S.settings.blasts=o.PurificationBlasts end
    local low=number(o.SceneGapMinHours,1,240) and math.floor(o.SceneGapMinHours) or S.settings.minGapHours
    local high=number(o.SceneGapMaxHours,1,480) and math.floor(o.SceneGapMaxHours) or S.settings.maxGapHours
    S.settings.minGapHours=math.min(low,high); S.settings.maxGapHours=math.max(low,high)
    local R=C.recruitment
    if R then
        if type(o.WorldLetters)=='boolean' then R.settings.worldLetters=o.WorldLetters end
        if number(o.WorldLetterGapHours,1,168) then R.settings.baseWorldGap=o.WorldLetterGapHours; R.settings.worldGap=o.WorldLetterGapHours end
        if type(o.Theft)=='boolean' then R.settings.theft=o.Theft end
    end
    if C.society and number(o.MaxShelters,0,64) then C.society.settings.maxShelters=math.floor(o.MaxShelters) end
    if C.caravans and type(o.Caravans)=='boolean' then C.caravans.settings.enabled=o.Caravans end
    log("sandbox applied: enabled="..tostring(S.settings.enabled).." blasts="..tostring(S.settings.blasts)
        .." gap="..S.settings.minGapHours.."-"..S.settings.maxGapHours)
    return true
end
function S.initialize()
    local A=ProjectALife
    if not A or not A.Runtime or not A.Runtime.started or not A.DebugService
            or not A.Executor or not A.Watchdog or not A.ActorRegistry or not A.BehaviorProfiles
            or not A.SpawnService or not IsoTrap or not IsoTrap.new then return false end
    assert(type(A.DebugService.spawnEncounter)=="function" and type(A.DebugService.watchGroup)=="function",
        "Unsupported A-Life spawn API")
    assert(type(A.Executor.killDelegated)=="function","Unsupported A-Life death API")
    local data=S.store()
    if data.profileVersion ~= C.version then
        local f,profiles=S.makeProfiles()
        local ok,err=A.CustomFactionAuthority.upsert(f.id,A.CustomFactions.serializeFaction(f))
        assert(ok, "Faction registration: "..tostring(err))
        for _,p in ipairs(profiles) do
            ok,err=A.CustomProfileAuthority.upsert(p.id,A.CustomProfiles.serializeProfile(p))
            assert(ok,"Profile registration: "..tostring(err))
        end
        data.profileVersion=C.version
    end
    if C.world then C.world.recover() end
    if C.stories then assert(C.stories.install(),"Unsupported A-Life story attribution API") end
    S.installModules(true)
    if C.installDefense then assert(C.defense.installed,'Unsupported A-Life defensive damage API') end
    S.applySandbox()
    -- Never resume a wall-clock fuse or orphan a prior procession after a restart.
    local stale={}
    A.ActorRegistry.each(function(a) if role(a) and a.lifecycle~="dead" then stale[#stale+1]=a.uid end end)
    for _,uid in ipairs(stale) do A.SpawnService.retire(uid,"white_chor_restart_cleanup") end
    S.ready=true
    log("server "..C.version.." ready; natural spawns disabled")
    return true
end
local function say(shell,key)
    if key=="procession" and S.scene and S.scene.story and S.scene.story.tradition=="silent" then return end
    local lines=C.lines[key]
    ProjectALife.Speech.say(shell,lines[ZombRand(#lines)+1],{earshot=70})
end
local function shellOf(actor)
    local b=actor and ProjectALife.Watchdog.bindings[actor.uid]
    if b and b.generation==actor.generation and b.shell and not b.shell:isDead() then return b.shell end
end
local function activeActors(scene)
    local out={}
    for _,uid in ipairs(scene.uids or {}) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        if a and a.lifecycle=="active" and role(a) then
            local shell=shellOf(a)
            if shell then out[#out+1]={actor=a,shell=shell} end
        end
    end
    return out
end
local function samePoint(a,b)
    if a==nil or b==nil then return a==b end
    return math.abs(a.x-b.x)<=0.25 and math.abs(a.y-b.y)<=0.25 and (a.z or 0)==(b.z or 0)
end
local function sameOffers(a,b)
    a,b=a or {},b or {}
    if #a~=#b then return false end
    for i=1,#a do if a[i].id~=b[i].id or a[i].name~=b[i].name then return false end end
    return true
end
local function sameDefense(a,b)
    if a==nil or b==nil then return a==b end
    return a.kind==b.kind and a.uid==b.uid and a.generation==b.generation and a.name==b.name
        and a.onlineId==b.onlineId and samePoint(a.anchor,b.anchor)
end
-- Every field the client acts on, except the sequence number.
function S.sameDirective(a,b)
    if not a or not b then return false end
    for _,key in ipairs({'uid','generation','phase','pace','rescuable','envoy','reunion',
            'recruitable','canDiscuss','canPersuade','canPact'}) do
        if a[key]~=b[key] then return false end
    end
    return samePoint(a.target,b.target) and sameOffers(a.tradeOffers,b.tradeOffers) and sameDefense(a.defense,b.defense)
end
function S.forget(uid)
    S.directives[uid]=nil; S.sentAt[uid]=nil
end
function S.directive(actor,phase,target,player,pace,defense)
    local d={protocol=C.protocol,uid=actor.uid,generation=actor.generation,
        phase=phase,target=C.copy(target),leaseMs=15000,pace=pace or "walk"}
    if defense then d.defense=C.copy(defense) end
    local h=S.scene and S.scene.story
    d.rescuable=h~=nil and h.doubtUid==actor.uid and not h.rescued and not h.escort
    d.envoy=h~=nil and h.envoy==true and actor.uid==h.leader and not h.relocation
    d.reunion=h~=nil and h.reunion~=nil and actor.uid==h.leader and not h.reunionChoice
    d.recruitable=S.scene~=nil and S.scene.variant=='patrol' and S.scene.phase=='walk' and role(actor)=='preacher'
    d.canDiscuss=d.recruitable
    d.canPersuade=S.scene~=nil and S.scene.variant=='patrol' and S.scene.phase=='walk' and role(actor)=='novice'
    if C.pacts and C.pacts.installed then C.pacts.decorate(actor,d) end
    -- Unchanged leases are refreshed every few seconds, not broadcast every tick.
    local prior=S.directives[actor.uid]
    if not player and S.sameDirective(prior,d) and now()-(S.sentAt[actor.uid] or -math.huge)<S.settings.directiveRepeatMs then return end
    S.sequence=S.sequence+1; d.sequence=S.sequence
    S.directives[actor.uid]=d
    if not player then S.sentAt[actor.uid]=now() end
    if player then sendServerCommand(player,C.module,"directive",d)
    else sendServerCommand(C.module,"directive",d) end
end
function S.onCommand(module,command,player,args)
    if module==C.module and command=="storyChoice" and player and C.tales then
        C.tales.request(player,args); return
    end
    if module==C.module and command=="rescue" and player and C.stories then
        C.stories.rescue(player,args); return
    end
    if module~=C.module or command~="hello" or player==nil or type(args)~="table"
            or args.protocol~=C.protocol then return end
    local key=player:getUsername(); local at=now(); local previous=S.hello[key] or -100000
    if at-previous>1000 then
        S.hello[key]=at
        -- Connected clients keep receiving refreshed leases; only new or returning ones need the full set.
        if at-previous>S.settings.helloResendMs then
            for _,d in pairs(S.directives) do sendServerCommand(player,C.module,"directive",d) end
        end
    end
end
function S.clientsReady(players)
    for _,p in ipairs(players) do
        if now()-(S.hello[p:getUsername()] or -100000)>40000 then return false end
    end
    return #players>0
end
local function zombiesAround(point,radius)
    local out={}
    for _,e in ipairs(S.liveZombies()) do
        if not e.owned and C.distance(point,e.p)<=radius then out[#out+1]=e.zombie end
    end
    return out
end
function S.spawnPositions(origin,count)
    local batches=math.ceil(count/8); local positions={}; local policy=ProjectALife.SpawnPolicy
    for batch=1,batches do
        local offset=batches==1 and {x=0,y=0} or {x=((batch-1)%3-1)*4,y=(math.floor((batch-1)/3)-1)*4}
        local point={x=origin.x+offset.x,y=origin.y+offset.y,z=0}
        local safe,why=S.safe(point,true)
        if not safe then return nil,'unsafe_spawn:'..tostring(why or 'protected') end
        if policy then
            local context=policy.context and policy.context({playerKeepOut=30}) or nil
            for dx=-2,2,2 do for dy=-2,2,2 do
                local accepted,reason=policy.check({x=point.x+dx,y=point.y+dy,z=0},{playerKeepOut=30},context)
                if not accepted then return nil,'spawn_policy:'..tostring(reason or 'refused') end
            end end
        end
        positions[batch]=point
    end
    return positions
end
function S.placeSearch(players,group,options,state)
    options=options or {}
    state=state or {playerIndex=1,attempt=0,checked=0,lastReason='no_route'}
    local count=options.roster and #options.roster or (group and #group.members)
        or (options.variant=='procession' and 50 or 4)
    if options.variant~='procession' and not options.roster then count=math.min(6,count) end
    local online=getOnlinePlayers()
    local player=players[state.playerIndex]
    if player then
        local origin=C.position(player)
        if origin.z==0 then
                state.attempt=state.attempt+1
                local angle=ZombRandFloat(0,math.pi*2); local distance=ZombRand(45,61)
                local p={x=math.floor(origin.x+math.cos(angle)*distance),y=math.floor(origin.y+math.sin(angle)*distance),z=0}
                local allowed=(not group or C.distance(p,group)<=120) and not (C.defense and C.defense.protected(p))
                for i=0,online:size()-1 do
                    local other=online:get(i)
                    if not other:isDead() and C.distance(p,C.position(other))<35 then allowed=false end
                end
                if allowed and S.safe(p,true) then
                    local route={p}; local dx,dy=-math.sin(angle)*8,math.cos(angle)*8
                    for step=1,3 do
                        local q={x=math.floor(p.x+dx*step),y=math.floor(p.y+dy*step),z=0}
                        if S.safe(q,true) then route[#route+1]=q else break end
                    end
                    if #route>=3 then
                        local sites,why=S.spawnPositions(route[1],count)
                        if not sites then state.lastReason=why
                        else
                        if options.patrol or not C.rituals then return true,player,route end
                        state.checked=state.checked+1
                        if options.variant=='vigil' then route={p,C.copy(p),C.copy(p)} end
                        local plan=C.rituals.assess(route,count)
                        if plan and (not state.best or plan.score>state.best.plan.score) then state.best={route=route,plan=plan} end
                        if not plan then state.lastReason='no_rite_site' end
                        end
                    end
                end
            if state.attempt<45 and state.checked<(C.rituals and C.rituals.settings.maxCandidates or 6) then return false end
        end
        if state.best then return true,player,state.best.route,state.best.plan end
        state.playerIndex=state.playerIndex+1; state.attempt=0; state.checked=0; state.best=nil
        if players[state.playerIndex] then return false end
    end
    return true,nil,nil,nil,state.lastReason
end
function S.choosePlace(players,group,options)
    local state={playerIndex=1,attempt=0,checked=0,lastReason='no_route'}
    while true do
        local done,player,route,plan,reason=S.placeSearch(players,group,options,state)
        if done then return player,route,plan,reason end
    end
end
function S.begin(players,group)
    if S.scene or not S.clientsReady(players) then return false end
    if group then
        local nearby={}
        for _,p in ipairs(players) do if C.distance(C.position(p),group)<181 then nearby[#nearby+1]=p end end
        if #nearby==0 or group.rendered then return false end
        players=nearby
    end
    local player,route=S.choosePlace(players,group)
    if route==nil then return false end
    local data=S.store(); data.sequence=data.sequence+1
    local variant=({"procession","vigil","call"})[(data.sequence-1)%3+1]
    local story=group and C.stories and C.stories.prepare(group)
    local cast={"gloombox_chor_preacher","gloombox_chor_novice","gloombox_chor_novice",
        "gloombox_chor_cleanser"}
    if variant=="procession" then
        cast[#cast+1]="gloombox_chor_novice"; cast[#cast+1]="gloombox_chor_cleanser"
    end
    if group then
        cast={}; for _,m in ipairs(group.members) do cast[#cast+1]=m.profile end
        if story and C.tales then cast=C.tales.cast(group,story) or cast end
        if #cast==0 then return false end
    end
    local id="white-chor:"..data.sequence..":"..now()
    local ok,err=ProjectALife.DebugService.spawnEncounter(player,
        {requestId=id,profileIds=cast,mode="patrol",x=route[1].x,y=route[1].y,z=0,
         radius=6,distance=0,separation=2,playerKeepOut=30,atomicGroup=true},false)
    if not ok then log("spawn refused: "..tostring(err)); return false end
    S.scene={id=id,phase="spawning",variant=variant,route=route,step=2,uids={},at=now(),created=now(),members={}}
    local scene=S.scene
    scene.story=story
    if group then
        scene.groupId=group.id
        group.rendered={scene=id,bindings={}} -- reserve while asynchronous spawn settles
    end
    local watched,watchError=ProjectALife.DebugService.watchGroup(id,function(outcome)
        if S.scene~=scene then
            for _,uid in ipairs(outcome.actorUids or {}) do
                ProjectALife.SpawnService.retire(uid,"white_chor_cancelled_spawn")
            end
            return
        end
        scene.uids=outcome.actorUids or {}
        if outcome.ok~=true or #scene.uids~=#cast then S.finish("partial_spawn"); return end
        if group then C.world.bind(group,scene) end
        if story then C.stories.bind(scene) end
        scene.phase=variant=="vigil" and "gather" or "walk"; scene.at=now()
        log("started "..id.." variant="..variant.." actors="..#scene.uids)
        getZomboidRadio():SendTransmission(0,0,S.settings.radio,
            "Белый хор: замечены люди в белом у "..route[1].x..", "..route[1].y..
            ". Слышны призывы. Не приближайтесь к обряду.",nil,"",0.9,0.9,0.9,-1,false)
    end)
    assert(watched,"Spawn completion listener: "..tostring(watchError))
    data.nextHour=hour()+ZombRand(S.settings.minGapHours,S.settings.maxGapHours+1)
    return true
end
function S.finish(reason)
    local scene=S.scene
    if scene==nil then return end
    if C.world and scene.groupId then C.world.capture(C.world.group(scene.groupId)) end
    if C.stories and scene.story then C.stories.finish(scene,reason) end
    if C.world and scene.groupId then C.world.finish(scene,reason) end
    local uids=C.copy(scene.uids)
    local seen={}; for _,uid in ipairs(uids) do seen[uid]=true end
    ProjectALife.ActorRegistry.each(function(a)
        if role(a) and not seen[a.uid] and a.lifecycle~="dead" and not (C.defense and C.defense.owns(a.uid)) then
            uids[#uids+1]=a.uid; seen[a.uid]=true
        end
    end)
    for _,uid in ipairs(uids) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        if a and a.lifecycle~="dead" then ProjectALife.SpawnService.retire(uid,"white_chor_"..reason) end
        local d=S.directives[uid]
        if d then sendServerCommand(C.module,"remove",{uid=uid,generation=d.generation}) end
        S.forget(uid)
    end
    local data=S.store(); data.history[#data.history+1]={id=scene.id,reason=reason,hour=hour()}
    while #data.history>20 do table.remove(data.history,1) end
    log("finished "..scene.id.." reason="..reason)
    if C.experience then C.experience.finish(scene,reason) end
    S.scene=nil
end
function S.detonate(actor,shell)
    local p=C.position(shell)
    if not S.settings.blasts or role(actor)=='guard' or (C.defense and C.defense.protected(p)) then return false end
    if not S.safe(p,true) then return false end
    -- Native place() broadcasts AddExplosiveTrap, including the altered weapon
    -- parameters; local zombie owners receive the engine's real damage/effects.
    local weapon=assert(instanceItem("GloomBoxWhiteChor.PurificationCharge"),"Internal charge missing")
    weapon:setExplosionRange(S.settings.blastRange); weapon:setExplosionPower(70)
    weapon:setFireRange(0); weapon:setFireStartingChance(0); weapon:setFireStartingEnergy(0)
    weapon:setSmokeRange(0); weapon:setNoiseRange(80); weapon:setExplosionDuration(0)
    weapon:setExplosionTimer(0); weapon:setSensorRange(0)
    weapon:setRemoteControlID(-1); weapon:setCanBeRemote(false)
    assert(weapon:isInstantExplosion(),"Native explosion must be instant")
    local trap=IsoTrap.new(weapon,getCell(),sq(p))
    trap:place()
    ProjectALife.Executor.killDelegated(shell,actor.uid,"white_chor_purification")
    log("detonated "..actor.uid.." at "..math.floor(p.x)..","..math.floor(p.y))
    return true
end
function S.sceneTick()
    local scene=S.scene; local at=now()
    if C.world and scene.groupId then C.world.capture(C.world.group(scene.groupId)) end
    if at-scene.created>S.settings.maxSceneMs then S.finish("timeout"); return end
    if scene.phase=="spawning" then
        if at-scene.at>60000 then S.finish("spawn_timeout") end
        return
    end
    local actors=activeActors(scene)
    if #actors==0 then S.finish("no_survivors"); return end
    if C.rituals and C.rituals.lossTick(scene,actors) then return end
    local preacher
    for _,entry in ipairs(actors) do if role(entry.actor)=="preacher" then preacher=entry end end
    if scene.returning then
        preacher=nil
        for _,entry in ipairs(actors) do if entry.actor.uid==scene.returnLeader then preacher=entry; break end end
    end
    local center=scene.route[math.min(scene.step,#scene.route)]
    if not S.safe(center,true) then S.finish("unsafe_area"); return end
    if not scene.returning and C.stories and scene.story and C.stories.tick(scene,actors) then return end
    if scene.phase=="walk" then
        if not scene.returning and C.tales and scene.story and C.tales.pause(scene,actors) then return end
        if scene.variant=='procession' and S.updateFormation then S.updateFormation(scene,actors) end
        if scene.variant=='procession' and S.assistProcession and S.assistProcession(scene,actors) then return end
        local arrived=0; local leaderReady=false
        for i,entry in ipairs(actors) do
            local target=(scene.variant=='procession' and S.formationTarget) and S.formationTarget(scene,i,entry.actor.uid) or center
            if C.distance(C.position(entry.shell),target)<5 then
                arrived=arrived+1; if entry==preacher then leaderReady=true end
            end
        end
        local sharp=scene.variant=='procession' and S.sharpTurn and S.sharpTurn(scene)
        local ready=leaderReady and arrived>=math.ceil(#actors*(sharp and 0.95 or 0.85)) and not (scene.formation and scene.formation.blocked)
        if sharp and ready then
            scene.turnReadyAt=scene.turnReadyAt or at
            ready=at-scene.turnReadyAt>=2000
        else scene.turnReadyAt=nil end
        if scene.variant=='procession' and at-scene.at>180000 and not ready then S.finish('route_blocked'); return end
        if preacher and (ready or (scene.variant~='procession' and at-scene.at>45000)) then
            scene.step=scene.step+1; scene.at=at
            scene.turnReadyAt=nil
            if scene.step>#scene.route then
                if scene.returning then
                    scene.departurePosition=C.position(preacher.shell)
                    S.finish('procession_returned'); return
                end
                scene.step=#scene.route; scene.phase="gather"
                if C.experience then C.experience.record(scene.variant,'arrived',nil,scene) end
            end
            return
        elseif not preacher then S.finish('leader_lost'); return end
        for i,entry in ipairs(actors) do
            if scene.returning or not (C.stories and scene.story and C.stories.control(scene,entry)) then
            local target={x=center.x,y=center.y+(i-1)*2,z=0}
            if scene.variant=='procession' and S.formationTarget then target=S.formationTarget(scene,i,entry.actor.uid,true) end
            if not S.safe(target,false) or (scene.formation and scene.formation.blocked) then
                S.directive(entry.actor,'hold',C.position(entry.shell))
            else S.directive(entry.actor,"walk",target) end
            end
        end
        if preacher and at-(scene.lastSaid or 0)>15000 then say(preacher.shell,"procession"); scene.lastSaid=at end
        return
    end
    if scene.phase=="exit" then
        local escort=scene.story and scene.story.escort
        local waiting=escort and not scene.story.rescued and at-escort.started<90000
        if at-scene.at>30000 and not waiting then S.finish("rite_complete"); return end
        for _,entry in ipairs(actors) do
            if not (C.stories and scene.story and C.stories.control(scene,entry)) then
                S.directive(entry.actor,"walk",scene.route[1])
            end
        end
        return
    end
    local pending=0
    if C.experience then C.experience.record(scene.variant,'observed',nil,scene) end
    for _,entry in ipairs(actors) do
        if not (C.stories and scene.story and C.stories.control(scene,entry)) then
        local a,shell=entry.actor,entry.shell; local r=role(a)
        local member=scene.members[a.uid] or {at=at}; scene.members[a.uid]=member
        if r=="preacher" then
            local post=scene.ritePlan and scene.ritePlan.preacher or {x=center.x-14,y=center.y,z=0}
            S.directive(a,S.safe(post,false) and "walk" or "hold",S.safe(post,false) and post or C.position(shell))
            if at-(member.said or 0)>22000 then say(shell,"preacher"); member.said=at end
        elseif not member.done then
            pending=pending+1
            local p=C.position(shell)
            if not S.safe(p,true) then S.finish("unsafe_member"); return end
            local nearby=zombiesAround(p,8)
            if r=="guard" then
                S.directive(a,'hold',p) -- never treat a keeper as a cleanser
            elseif r=="novice" then
                S.directive(a,"surrender",p)
                if at-(member.said or 0)>17000 then say(shell,"novice"); member.said=at end
            else
                -- A previous blast invalidates all earlier crowd assessments.
                -- Every later charge must gather a fresh crowd and warn again.
                if member.fuse and (scene.lastBlastAt or 0)>(member.armedBlastAt or 0) then
                    member.fuse=nil; member.reassessAt=scene.lastBlastAt+S.settings.blastRecheckMs
                end
                if member.fuse then
                    S.directive(a,"hold",p)
                    if at>=member.fuse then
                        if #nearby<S.settings.minBlastZombies then
                            member.fuse=nil; member.reassessAt=at+S.settings.blastRecheckMs
                            S.directive(a,'gather',p)
                        else
                        if not (C.tales and C.tales.refuse(scene,a,shell,member)) then
                        -- Mark before side effects: never repeat a blast after an API error.
                        member.done=true
                        if not S.detonate(a,shell) then log("blast cancelled in protected area")
                        else
                            scene.lastBlastAt=at
                            if C.experience then C.experience.record(scene.variant,'blast',nil,scene) end
                            if C.world and scene.groupId then
                                local g=C.world.group(scene.groupId)
                                local identity=g and g.rendered and g.rendered.bindings[a.uid]
                                if identity then C.world.loss(g,identity,"purification") end
                            end
                        end
                        end
                        end
                    end
                else
                    S.directive(a,"gather",p)
                    if S.settings.blasts and at>=(member.reassessAt or 0) and at>=(scene.lastBlastAt or -100000)+S.settings.blastRecheckMs
                        and (#nearby>=5 or (#nearby>=S.settings.minBlastZombies and at-member.at>90000)) then
                        member.fuse=at+S.settings.warningMs; member.armedBlastAt=scene.lastBlastAt or 0; say(shell,"warning")
                        playServerSound("Shout",sq(p))
                    end
                end
            end
            if at-(member.noise or 0)>8000 and not member.done and not member.fuse and not member.refused then
                addSound(shell,math.floor(p.x),math.floor(p.y),0,r=="cleanser" and 50 or 30,30)
                if r=="cleanser" then say(shell,"gather") end
                member.noise=at
            end
        end
        else
            -- An escort keeps the scene alive long enough to lead the NPC out.
            if scene.story and scene.story.escort and not scene.story.rescued then pending=pending+1 end
        end
    end
    if pending==0 or at-scene.at>S.settings.gatherMs then
        if preacher then say(preacher.shell,"exit") end
        scene.phase="exit"; scene.at=at
    end
end
-- Only a burst of failures disables the mod; isolated errors over a long uptime do not.
function S.fail(err)
    local at=now(); local window=S.settings.errorWindowMs; local kept={}
    for _,t in ipairs(S.errorTimes) do if at-t<window then kept[#kept+1]=t end end
    kept[#kept+1]=at; S.errorTimes=kept; S.errors=S.errors+1
    log("ERROR "..#kept.."/"..S.settings.errorLimit.." in window: "..tostring(err))
    if S.scene then pcall(S.finish,"error") end
    if #kept>=S.settings.errorLimit then
        S.settings.enabled=false; log("disabled after repeated errors; existing A-Life unaffected")
    end
end
function S.tick()
    local at=now()
    if at<S.nextTick then return end
    S.nextTick=at+1000
    if not S.settings.enabled then if S.scene then S.finish("disabled") end; return end
    local ok,err=pcall(S.withFrame,function()
        if not S.ready then S.nextTick=at+10000; S.initialize(); return end
        local players=roster()
        if C.world then C.world.step(players) end
        if #players==0 then return end -- PauseEmpty remains the server's normal setting.
        if S.scene then
            if C.experience then C.experience.sample(S.scene) end
            if not S.clientsReady(players) then S.finish("client_not_ready"); return end
            S.sceneTick()
        elseif hour()>=S.store().nextHour then
            local group=C.world and C.world.select(players)
            if not group or not S.begin(players,group) then S.store().nextHour=hour()+0.5 end
        end
    end)
    if not ok then S.fail(err) end
end
require "GloomBox/WhiteChorRituals"
-- Installation order is behaviour: each installer wraps the functions left by the
-- previous ones and checks its predecessor's flag. The game may preload modules
-- before this controller exists, so every installer runs again here and is idempotent.
--   Processions  S.directive, S.begin                 Presence    W.plan/bind/finish/step, S.begin/sceneTick
--   Recruitment  W.step/recover, S.sceneTick/finish   Society     W.step/recover, S.sceneTick/finish, R.join/mischief
--   Observers    W.step/bind/finish/recover, S.sceneTick
--   Planner      S.begin/sceneTick/finish            Defense     W.plan, A-Life damage hooks
--   City/Caravans/Background/Rhythm  W.step/recover/finish/select, S.begin
--   Pacts/Market/Council  W.step/recover, society.record/donate, caravans.start/finish, S.directive
S.modules={
    {name='Processions',path='GloomBox/WhiteChorProcessions',installed=function() return S.populationInstalled end},
    {name='Presence',path='GloomBox/WhiteChorPresence',installed=function() return C.world and C.world.presenceInstalled end},
    {name='Recruitment',path='GloomBox/WhiteChorRecruitment',installed=function() return S.recruitmentInstalled end},
    {name='Society',path='GloomBox/WhiteChorSociety',installed=function() return S.societyInstalled end},
    {name='Observers',path='GloomBox/WhiteChorObservers',installed=function() return S.observersInstalled end},
    {name='Planner',path='GloomBox/WhiteChorPlanner',installed=function() return S.plannerInstalled end},
    {name='Defense',path='GloomBox/WhiteChorDefense',installed=function() return C.defense and C.defense.installed end},
    {name='City',path='GloomBox/WhiteChorCity',installed=function() return C.city and C.city.installed end},
    {name='Caravans',path='GloomBox/WhiteChorCaravans',installed=function() return C.caravans and C.caravans.installed end},
    {name='Background',path='GloomBox/WhiteChorBackground',installed=function() return C.background and C.background.installed end},
    {name='Rhythm',path='GloomBox/WhiteChorRhythm',installed=function() return C.rhythm and C.rhythm.installed end},
    {name='Pacts',path='GloomBox/WhiteChorPacts',installed=function() return C.pacts and C.pacts.installed end},
    {name='Market',path='GloomBox/WhiteChorMarket',installed=function() return C.market and C.market.installed end},
    {name='Council',path='GloomBox/WhiteChorCouncil',installed=function() return C.council and C.council.installed end},
}
function S.installModules(report)
    local installed,skipped={},{}
    for _,m in ipairs(S.modules) do
        if not report then require(m.path) end
        local install=C['install'..m.name]
        if install then install() end
        if m.installed() then installed[#installed+1]=m.name else skipped[#skipped+1]=m.name end
    end
    if report then
        log("installed: "..table.concat(installed,", ").." / skipped: "..(#skipped>0 and table.concat(skipped,", ") or "none"))
    end
    return installed,skipped
end
S.installModules(false)
Events.OnTick.Add(S.tick)
Events.OnClientCommand.Add(S.onCommand)
