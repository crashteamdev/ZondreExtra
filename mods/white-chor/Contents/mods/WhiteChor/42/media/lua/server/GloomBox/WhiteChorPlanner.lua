if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local P={settings={enabled=true,maxMs=30000,maxMove=60},stats={started=0,yields=0,cancelled=0,maxSliceMs=0}}
C.planner=P
local function now() return getTimestampMs() end
local function hour() return getGameTime():getWorldAgeHours() end
function P.release(job,reason)
    local S=C.server
    if job.group and job.group.rendered and job.group.rendered.scene==job.scene.id then job.group.rendered=nil end
    if S.scene==job.scene then S.scene=nil end
    if P.job==job then P.job=nil end
    if reason then
        P.stats.cancelled=P.stats.cancelled+1
        C.experience.record(job.options.variant,'selected',nil,job.scene)
        C.experience.record(job.options.variant,'cancelled',reason,job.scene)
        S.store().nextHour=math.max(S.store().nextHour or 0,hour()+0.5)
    end
end
function P.step()
    local job=P.job; if not job then return end
    local S=C.server
    if not S.settings.enabled then P.release(job,'disabled'); return end
    if S.scene~=job.scene then P.release(job,'planning_superseded'); return end
    if now()-job.started>P.settings.maxMs then P.release(job,'planning_timeout'); return end
    local online=getOnlinePlayers(); local live={}
    for i=0,online:size()-1 do local p=online:get(i); live[p:getUsername()]=p end
    local players={}
    for i,name in ipairs(job.names) do
        local p=live[name]
        if not p or p:isDead() or p:isGhostMode() then P.release(job,'planning_target_gone'); return end
        if C.distance(C.position(p),job.origins[i])>P.settings.maxMove or p:getZ()~=0 then P.release(job,'planning_target_moved'); return end
        players[#players+1]=p
    end
    if not S.clientsReady(players) then P.release(job,'planning_client_not_ready'); return end
    if C.rhythm and job.group and job.options.variant=='procession' then
        local intent=C.rhythm.intent(job.group)
        if not intent or intent.state~='ready' or not C.rhythm.ready(job.group) then
            P.release(job,'community_not_ready'); return
        end
    end
    local started=now()
    local oldCache=S.planningCache
    S.planningCache={}
    local ok,done,player,route,plan,reason=pcall(S.placeSearch,players,job.group,job.options,job.search)
    S.planningCache=oldCache
    local elapsed=now()-started
    P.stats.maxSliceMs=math.max(P.stats.maxSliceMs,elapsed)
    if not ok then
        print('[WHITE-CHOR-PLANNER] error='..tostring(done)); P.release(job,'planning_error'); return
    end
    if not done then P.stats.yields=P.stats.yields+1; return end
    if not route then P.release(job,reason or 'no_rite_site'); return end
    if not C.experience.allowed(player) then P.release(job,'planning_player_quiet'); return end
    P.release(job)
    -- Use the fully assessed route once. The ordinary begin function still
    -- revalidates every spawn batch with fresh safety/SpawnPolicy observations.
    local choose=S.choosePlace
    S.choosePlace=function() return player,route,plan end
    local called,accepted=pcall(P.originalBegin,players,job.group,job.options)
    S.choosePlace=choose
    if not called then
        print('[WHITE-CHOR-PLANNER] begin_error='..tostring(accepted))
        if S.scene then pcall(S.finish,'planning_begin_error') end
        S.store().nextHour=hour()+0.5
    elseif not accepted then S.store().nextHour=hour()+0.5 end
end
function C.installPlanner()
    local S=C.server
    if not S or S.plannerInstalled then return end
    S.plannerInstalled=true
    local begin,tick,finish=S.begin,S.sceneTick,S.finish
    P.originalBegin=begin
    function S.begin(players,group,options)
        if not P.settings.enabled then return begin(players,group,options) end
        if options and options.patrol then return begin(players,group,options) end
        if S.scene or P.job or not S.clientsReady(players) then return false end
        if group and group.rendered then return false end
        local opts=C.copy(options or {})
        opts.variant=opts.variant or ({'procession','vigil','call'})[S.store().sequence%3+1]
        local nextProcession=C.world.store().nextProcession or 0
        if opts.variant=='procession' and hour()<nextProcession then opts.variant='vigil' end
        local candidates=C.experience.order(players,opts.variant); local selected={}
        for _,p in ipairs(candidates) do
            if not group or C.distance(C.position(p),group)<181 then selected[#selected+1]=p end
        end
        if #selected==0 then return false end
        local scene={id='white-chor:planning:'..now(),phase='planning',variant=opts.variant,uids={},members={},created=now(),at=now()}
        local job={scene=scene,group=group,options=opts,started=now(),names={},origins={}}
        for i,p in ipairs(selected) do job.names[i]=p:getUsername(); job.origins[i]=C.position(p) end
        job.search={playerIndex=1,attempt=0,checked=0,lastReason='no_route'}
        S.scene=scene; P.job=job
        if group then group.rendered={scene=scene.id,bindings={},kind='planning'} end
        P.stats.started=P.stats.started+1
        return true
    end
    function S.sceneTick()
        if S.scene and S.scene.phase=='planning' then return end
        return tick()
    end
    function S.finish(reason)
        if P.job and S.scene==P.job.scene then P.release(P.job,reason); return end
        return finish(reason)
    end
    Events.OnTick.Add(P.step)
end
if C.server then C.installPlanner() end
return P
