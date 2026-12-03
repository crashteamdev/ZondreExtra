if not isServer() then return end
local C=GloomBoxWhiteChor
function C.installPresence()
    local W,S=C.world,C.server
    if not W or not S or not S.populationInstalled or W.presenceInstalled then return end
    W.presenceInstalled=true
    local function hour() return getGameTime():getWorldAgeHours() end
    local function now() return getTimestampMs() end
    local settings={patrolMin=2,patrolMax=5,communityMin=6,communityMax=10,processionMin=24,processionMax=36}
    W.presenceSettings=settings
    S.settings.minGapHours=8; S.settings.maxGapHours=16
    local oldPlan,oldBind,oldFinish,oldStep,oldBegin,oldSceneTick=W.plan,W.bind,W.finish,W.step,S.begin,S.sceneTick
    function W.plan(g,enemies)
        local G=ProjectALife.RoadGraph
        if not G or not G.nearest or not G.route then return oldPlan(g,enemies) end
        local from=G.nearest(g.x,g.y); if not from then return false end
        local choices,total={},0
        local localJourney=ZombRand(100)<80
        for _,id in ipairs(G.towns or {}) do
            local n=G.nodes[id]; local safe=n~=nil
            if safe then for _,e in ipairs(enemies or {}) do if C.distance(n,e)<700 then safe=false; break end end end
            if safe and id~=g.town and id~=from then
                local distance=C.distance(g,n)
                if distance>100 and (not localJourney or distance<=4000) then
                    local chain=G.route(from,id)
                    if chain and #chain>0 then
                        -- Town-zone density is a proxy for developed districts, not live players.
                        local density=0
                        for _,other in ipairs(G.towns or {}) do
                            local q=G.nodes[other]; if q and C.distance(n,q)<1200 then density=density+1 end
                        end
                        local weight=math.max(1,math.min(12,density))*math.max(1,math.floor(12/(1+distance/1000)))
                        total=total+weight; choices[#choices+1]={id=id,chain=chain,weight=weight}
                    end
                end
            end
        end
        if total==0 then return oldPlan(g,enemies) end
        local roll=ZombRand(total); local pick=choices[#choices]
        for _,choice in ipairs(choices) do roll=roll-choice.weight; if roll<0 then pick=choice; break end end
        g.route={}
        for _,id in ipairs(pick.chain) do local n=G.nodes[id]; g.route[#g.route+1]={x=n.x,y=n.y,z=0} end
        g.destination=pick.id; g.destinationName=G.displayName and G.displayName(pick.id) or pick.id
        g.leg=1; g.state='travel'; W.note(g,'route',g.destinationName)
        return true
    end
    function W.bind(g,scene)
        if not scene.roster then return oldBind(g,scene) end
        local used,map={},{}
        for _,uid in ipairs(scene.uids) do
            local a=ProjectALife.ActorRegistry.peek(uid)
            for _,m in ipairs(scene.roster) do
                if a and a.profileId==m.profile and not used[m.id] then map[uid]=m.id; used[m.id]=true; break end
            end
            assert(map[uid],'Patrol identity binding failed')
        end
        g.rendered={scene=scene.id,bindings=map}; scene.groupId=g.id
    end
    function W.finish(scene,reason)
        if scene.variant~='patrol' then return oldFinish(scene,reason) end
        local g=W.group(scene.groupId); if not g then return end
        W.capture(g); g.rendered=nil; g.lastHour=hour()
        -- Patrols do not move the parent community or postpone its major encounter.
        g.nextPatrol=hour()+ZombRand(settings.communityMin,settings.communityMax+1)
        W.note(g,'patrol_return',reason)
    end
    function S.begin(players,g,options)
        if options and options.patrol then return oldBegin(players,g,options) end
        local d=W.store(); local sequence=S.store().sequence+1
        local variant=options and options.variant or ({'procession','vigil','call'})[(sequence-1)%3+1]
        if variant=='procession' and hour()<(d.nextProcession or 0) then variant='vigil' end
        local ok=oldBegin(players,g,{variant=variant})
        if ok and variant=='procession' then d.nextProcession=hour()+ZombRand(settings.processionMin,settings.processionMax+1) end
        return ok
    end
    function S.beginPatrol(players,g)
        if not g or g.rendered or hour()<(g.nextPatrol or 0) then return false end
        local roster={}; local limit=ZombRand(3,6)
        for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_preacher' then roster[1]=m; break end end
        for _,m in ipairs(g.members) do
            if #roster<limit and m.profile=='gloombox_chor_novice' then roster[#roster+1]=m end
        end
        if #roster<2 then return false end
        return S.begin(players,g,{variant='patrol',patrol=true,roster=roster})
    end
    function S.sceneTick()
        local scene=S.scene
        if not scene or scene.variant~='patrol' then return oldSceneTick() end
        W.capture(W.group(scene.groupId))
        local at=now()
        if at-scene.created>240000 then S.finish('patrol_complete'); return end
        if scene.phase=='spawning' then if at-scene.at>60000 then S.finish('spawn_timeout') end; return end
        local center=scene.route[math.min(scene.step,#scene.route)]
        if not S.safe(center,true) then S.finish('unsafe_area'); return end
        local count,reached=0,false
        for _,uid in ipairs(scene.uids) do
            local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
            if a and a.lifecycle=='active' and b and b.generation==a.generation and b.shell and not b.shell:isDead() then
                count=count+1
                if C.distance(C.position(b.shell),center)<3 then reached=true end
                S.directive(a,'walk',center)
            end
        end
        if count==0 then S.finish('no_survivors'); return end
        if reached and C.experience then C.experience.record('patrol','arrived',nil,scene) end
        if (reached and at-scene.at>12000) or at-scene.at>45000 then
            scene.step=scene.step+1; scene.at=at
            if scene.step>#scene.route then S.finish('patrol_complete') end
        end
    end
    function W.step(players)
        oldStep(players)
        if S.scene or #players==0 or not S.clientsReady(players) then return end
        local d=W.store(); local h=hour()
        if not d.nextPatrol then d.nextPatrol=h+settings.patrolMin end
        -- A due major scene takes precedence over a patrol.
        if h<d.nextPatrol or h>=S.store().nextHour then return end
        local candidates=C.experience and C.experience.order(players,'patrol') or players
        local best,recipient
        for _,p in ipairs(candidates) do
        local range=181
        for _,g in ipairs(d.groups) do
            if not g.rendered and #g.members>=2 and h>=(g.nextPatrol or 0) and (not C.tales or C.tales.canMeet(g)) then
                local distance=C.distance(g,C.position(p)); if distance<range then best,range=g,distance end
            end
        end
        if best then recipient=p; break end
        end
        if best and S.beginPatrol({recipient},best) then d.nextPatrol=h+ZombRand(settings.patrolMin,settings.patrolMax+1)
        else d.nextPatrol=h+0.5 end
    end
    print('[WHITE-CHOR] presence installed: patrols=3-5, urban routes, processions=24-36h')
end
if C.server then C.installPresence() end
