if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local R={settings={regroupMs=8000,maxRegroupMs=20000,returnFraction=0.60,maxCandidates=6}}
C.rituals=R
local function now() return getTimestampMs() end
local function passable(p)
    local S,E=C.server,C.experience
    return E and E.walkable(p) and S.safe(p,false)
end
local function offset(p,x,y) return {x=math.floor(p.x+x),y=math.floor(p.y+y),z=0} end
function R.slots(route,count,width)
    local b,a=route[#route],route[math.max(1,#route-1)]
    local dx,dy=b.x-a.x,b.y-a.y; local length=math.sqrt(dx*dx+dy*dy)
    if length<0.01 then dx,dy,length=0,1,1 end
    dx,dy=dx/length,dy/length
    local out={}
    for i=1,count do
        local column=((i-1)%width-(width-1)/2)*2
        local row=math.floor((i-1)/width)*1.5
        out[i]=offset(b,-dy*column-dx*row,dx*column-dy*row)
    end
    return out
end
-- Bounded event-time evaluation, never a per-NPC per-tick search.
function R.assess(route,count)
    local S,E=C.server,C.experience
    if not E or #route<3 or count<1 or count>50 then return end
    local center=route[#route]
    if not S.safe(center,true) then return end
    local checked={}
    local function sitePassable(p)
        local key=math.floor(p.x)..':'..math.floor(p.y)
        if checked[key]==nil then checked[key]=passable(p)==true end
        return checked[key]
    end
    local plan
    for _,width in ipairs({math.min(7,count),math.min(3,count),1}) do
        local posts=R.slots(route,count,width); local valid=true
        for _,post in ipairs(posts) do if not S.safe(post,true) then valid=false; break end end
        for step=2,#route do
            if not valid then break end
            local before=R.slots({route[step-1],route[step-1]},count,width)
            if step>2 then before=R.slots({route[step-2],route[step-1]},count,width) end
            local after=R.slots({route[step-1],route[step]},count,width)
            for i=1,count do
                if not E.pathClear(before[i],after[i],sitePassable) then valid=false; break end
            end
            if not valid then break end
        end
        if valid then plan={width=width,posts=posts}; break end
    end
    if not plan then return end
    local preacher=offset(center,-14,0)
    if not sitePassable(preacher) or not E.pathClear(plan.posts[1],preacher,sitePassable) then return end
    local approaches,escape=0,nil
    local crowd=0
    local zombies=C.server.liveZombies()
    for _,e in ipairs(zombies) do
        if not e.owned and C.distance(center,e.p)<=24 then crowd=crowd+1 end
    end
    for i=0,7 do
        local angle=i*math.pi/4; local dx,dy=math.cos(angle),math.sin(angle)
        local entrance=offset(center,dx*12,dy*12)
        if E.pathClear(center,entrance,sitePassable) then
            approaches=approaches+1
            local exit=offset(center,dx*24,dy*24); local corridor=true
            for side=-1,1 do
                if not E.pathClear(offset(center,-dy*side*2,dx*side*2),offset(exit,-dy*side*2,dx*side*2),sitePassable) then corridor=false; break end
            end
            if corridor then
                local risk=0
                for _,e in ipairs(zombies) do
                    if not e.owned and C.distance(exit,e.p)<10 then risk=risk+1 end
                end
                if not escape or risk<escape.risk then escape={point=exit,risk=risk} end
            end
        end
    end
    if approaches<3 or not escape then return end
    plan.preacher=preacher; plan.escape=escape.point; plan.approaches=approaches
    plan.score=approaches*3+math.min(crowd,8)-math.max(0,crowd-20)-escape.risk*3
    return plan
end
function R.confirmedLosses(scene)
    local total=0; local preacherLost=false
    scene.lossDeaths=scene.lossDeaths or {}
    for _,uid in ipairs(scene.uids) do
        local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
        local dead=a and (a.lifecycle=='dead' or (b and b.generation==a.generation and b.shell and b.shell:isDead()))
        if dead then scene.lossDeaths[uid]=C.role(a) end
        if scene.lossDeaths[uid] then total=total+1; if scene.lossDeaths[uid]=='preacher' then preacherLost=true end end
    end
    return total,preacherLost
end
function R.returnHome(scene,actors)
    local leader
    for _,entry in ipairs(actors) do if C.role(entry.actor)=='preacher' then leader=entry; break end end
    leader=leader or actors[1]; if not leader then return end
    local path={C.position(leader.shell)}
    for i=math.min(scene.step-1,#scene.route),1,-1 do
        if C.distance(path[#path],scene.route[i])>2 then path[#path+1]=C.copy(scene.route[i]) end
    end
    if #path==1 then path[2]=C.copy(path[1]) end
    scene.returning=true; scene.returnLeader=leader.actor.uid; scene.route=path; scene.step=2
    scene.at=now(); scene.formation=nil; scene.detours=0; scene.detourUntil=nil
    scene.turnReadyAt=nil; scene.lossResponse=nil
    if C.experience then C.experience.record('procession','returning','heavy_losses',scene) end
end
function R.lossTick(scene,actors)
    if scene.variant~='procession' or scene.phase~='walk' then return false end
    local at=now(); local losses,preacherLost=R.confirmedLosses(scene)
    if scene.returning then
        for _,entry in ipairs(actors) do if entry.actor.uid==scene.returnLeader then return false end end
        scene.returnLeader=actors[1] and actors[1].actor.uid; return false
    end
    if losses>(scene.confirmedLosses or 0) then
        scene.confirmedLosses=losses
        local leader=actors[1]
        for _,entry in ipairs(actors) do if C.role(entry.actor)=='preacher' then leader=entry; break end end
        if not leader then return false end
        local regroup=scene.lossResponse or {started=at,center=C.position(leader.shell)}
        regroup.untilMs=math.min(regroup.started+R.settings.maxRegroupMs,at+R.settings.regroupMs)
        regroup.retreat=regroup.retreat or preacherLost or (#scene.uids-losses)<=#scene.uids*R.settings.returnFraction
        scene.lossResponse=regroup; scene.formation=nil; scene.turnReadyAt=nil
        if C.experience then C.experience.record('procession','regroup','confirmed_death',scene) end
    end
    local regroup=scene.lossResponse; if not regroup then return false end
    if at>=regroup.untilMs then
        if regroup.retreat then R.returnHome(scene,actors)
        else scene.lossResponse=nil; scene.formation=nil; scene.at=at end
        return true
    end
    local goals=R.slots({scene.route[math.max(1,scene.step-1)],regroup.center},#actors,math.min(3,#actors))
    for i,entry in ipairs(actors) do
        local from=C.position(entry.shell); local target=goals[i]
        if C.experience.pathClear(from,target,passable) then C.server.directive(entry.actor,'walk',target)
        else C.server.directive(entry.actor,'hold',from) end
    end
    return true
end
return R
