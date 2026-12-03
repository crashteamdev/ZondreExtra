if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local E={settings={enabled=true,maxPeople=256,maxRecent=64,maxReasons=24,
    quietHours={observers=6,patrol=4,visit=12,procession=12,vigil=10,call=8}}}
C.experience=E
local kinds={observers=true,patrol=true,visit=true,procession=true,vigil=true,call=true}
local stages={selected=true,spawned=true,arrived=true,visible=true,observed=true,
    delivered=true,finished=true,cancelled=true,detour=true,blast=true,regroup=true,returning=true}
local function hour() return getGameTime():getWorldAgeHours() end
function E.store()
    local d=ModData.getOrCreate('GloomBoxWhiteChorExperience_v1')
    d.people=d.people or {}; d.stats=d.stats or {}; d.recent=d.recent or {}
    return d
end
function E.person(p)
    local key=type(p)=='string' and p or p:getUsername(); local d=E.store()
    if not d.people[key] then
        local count,oldest,oldHour=0,nil,math.huge
        for name,v in pairs(d.people) do
            count=count+1
            if (v.lastSeen or 0)<oldHour then oldest,oldHour=name,v.lastSeen or 0 end
        end
        if count>=E.settings.maxPeople and oldest then d.people[oldest]=nil end
        d.people[key]={firstHour=hour(),nextHour=0}
    end
    d.people[key].lastSeen=hour()
    return d.people[key],key
end
function E.allowed(p)
    return not E.settings.enabled or hour()>=(E.person(p).nextHour or 0)
end
function E.order(players,kind)
    if not E.settings.enabled then return players end
    local ranked={}
    for _,p in ipairs(players) do
        if not p:isDead() and not p:isGhostMode() and E.allowed(p) then
            local person,key=E.person(p)
            local idle=math.max(0,math.min(72,hour()-(person.lastContact or person.firstHour)))
            ranked[#ranked+1]={player=p,key=key,score=idle+(person.lastKind~=kind and 6 or 0)+ZombRandFloat(0,3)}
        end
    end
    table.sort(ranked,function(a,b) return a.score>b.score or (a.score==b.score and a.key<b.key) end)
    local result={}; for _,v in ipairs(ranked) do result[#result+1]=v.player end
    return result
end
function E.touch(p,kind,scene)
    if not E.settings.enabled or not kinds[kind] then return end
    local person,key=E.person(p)
    if scene then
        scene.experienceContacts=scene.experienceContacts or {}
        if scene.experienceContacts[key]==kind then return end
        scene.experienceContacts[key]=kind
    end
    person.lastContact=hour(); person.lastKind=kind
    person.nextHour=math.max(person.nextHour or 0,hour()+(E.settings.quietHours[kind] or 4))
end
function E.record(kind,stage,reason,scene)
    if not E.settings.enabled or not kinds[kind] or not stages[stage] then return end
    if scene and stage~='detour' and stage~='blast' and stage~='regroup' then
        scene.experienceStages=scene.experienceStages or {}
        local key=kind..':'..stage
        if scene.experienceStages[key] then return end
        scene.experienceStages[key]=true
    end
    local d=E.store(); local s=d.stats[kind] or {reasons={}}; d.stats[kind]=s
    s[stage]=(s[stage] or 0)+1
    if reason then
        reason=tostring(reason):sub(1,64)
        local count=0; for _ in pairs(s.reasons) do count=count+1 end
        if not s.reasons[reason] and count>=E.settings.maxReasons then reason='other' end
        s.reasons[reason]=(s.reasons[reason] or 0)+1
    end
    d.recent[#d.recent+1]={kind=kind,stage=stage,reason=reason,hour=hour(),id=scene and scene.id}
    while #d.recent>E.settings.maxRecent do table.remove(d.recent,1) end
end
function E.kind(scene) return scene.visitor and 'visit' or scene.variant end
function E.square(p)
    return getCell():getGridSquare(math.floor(p.x),math.floor(p.y),math.floor(p.z or 0))
end
function E.walkable(p)
    local q=E.square(p)
    return q and q:hasFloor() and (not q.canStand or q:canStand()) and (not q.haveFire or not q:haveFire())
end
function E.pathClear(a,b,policy)
    if C.distance(a,b)>64 or (a.z or 0)~=(b.z or 0) then return false end
    local steps=math.ceil(math.max(math.abs(b.x-a.x),math.abs(b.y-a.y))*2)
    local previous=E.square(a); if not previous then return false end
    for i=0,steps do
        local k=steps>0 and i/steps or 0
        local point={x=a.x+(b.x-a.x)*k,y=a.y+(b.y-a.y)*k,z=a.z or 0}
        local q=E.square(point)
        if not q or not E.walkable(point) or (policy and not policy(point)) then return false end
        if q~=previous then
            if not previous.isBlockedTo or previous:isBlockedTo(q) or q:isBlockedTo(previous) then return false end
            -- A diagonal must not squeeze through two blocked cardinal neighbours.
            local px,py=previous:getX(),previous:getY()
            if q:getX()~=px and q:getY()~=py then
                local x=E.square({x=q:getX(),y=py,z=point.z})
                local y=E.square({x=px,y=q:getY(),z=point.z})
                if not x or not y or previous:isBlockedTo(x) or previous:isBlockedTo(y)
                    or x:isBlockedTo(q) or y:isBlockedTo(q) then return false end
            end
        end
        previous=q
    end
    return true
end
-- Tri-state: unloaded cells or unavailable native LOS never prove invisibility.
function E.visible(a,b)
    if not LosUtil or not LosUtil.lineClear then return nil end
    if math.abs(a.x-b.x)>100 or math.abs(a.y-b.y)>100 then return false end
    local steps=math.ceil(math.max(math.abs(a.x-b.x),math.abs(a.y-b.y)))
    for i=0,steps do
        local k=steps>0 and i/steps or 0
        if not E.square({x=a.x+(b.x-a.x)*k,y=a.y+(b.y-a.y)*k,z=(a.z or 0)+((b.z or 0)-(a.z or 0))*k}) then return nil end
    end
    local ok,result=pcall(LosUtil.lineClear,getCell(),math.floor(a.x),math.floor(a.y),math.floor(a.z or 0),
        math.floor(b.x),math.floor(b.y),math.floor(b.z or 0),false)
    if not ok then return nil end
    local name=tostring(result)
    if name=='Clear' or name=='ClearThroughOpenDoor' or name=='ClearThroughWindow' then return true end
    if name=='Blocked' or name=='ClearThroughClosedDoor' then return false end
    return nil
end
function E.hidden(actors,players)
    for _,entry in ipairs(actors) do for _,p in ipairs(players) do
        if not p:isDead() and E.visible(C.position(entry.shell),C.position(p))~=false then return false end
    end end
    return true
end
function E.sample(scene)
    if not E.settings.enabled or scene.phase=='spawning' then return end
    local online=getOnlinePlayers(); local A=ProjectALife
    for i=0,online:size()-1 do
        local p=online:get(i)
        if not p:isDead() and not p:isGhostMode() and (not scene.experienceContacts or scene.experienceContacts[p:getUsername()]~=E.kind(scene)) then
            for _,uid in ipairs(scene.uids or {}) do
                local a=A.ActorRegistry.peek(uid); local b=A.Watchdog.bindings[uid]
                if a and a.lifecycle=='active' and b and b.generation==a.generation and b.shell and not b.shell:isDead()
                    and C.distance(C.position(b.shell),C.position(p))<=60 and E.visible(C.position(b.shell),C.position(p))==true then
                    E.record(E.kind(scene),'visible',nil,scene); E.touch(p,E.kind(scene),scene); break
                end
            end
        end
    end
end
function E.finish(scene,reason)
    if not E.settings.enabled then return end
    local kind=E.kind(scene)
    local success=reason=='rite_complete' or reason=='patrol_complete' or reason=='visit_delivered'
        or reason=='visit_left_outside' or reason=='observers_complete'
    E.record(kind,success and 'finished' or 'cancelled',reason,scene)
    if scene.visitor then E.record('patrol','finished','delegated_visit',scene) end
    for key,contactKind in pairs(scene.experienceContacts or {}) do
        local person=E.person(key)
        person.nextHour=math.max(person.nextHour or 0,hour()+(E.settings.quietHours[contactKind] or 4))
    end
end
function E.diagnostics() return C.copy(E.store()) end
return E
