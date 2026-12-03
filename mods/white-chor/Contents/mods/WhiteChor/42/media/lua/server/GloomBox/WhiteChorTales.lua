if not isServer() then return end
require "GloomBox/WhiteChorShared"
local C=GloomBoxWhiteChor
local T={nextTick=0}
C.tales=T
local function now() return getTimestampMs() end
local function hour() return getGameTime():getWorldAgeHours() end
local function say(shell,text) ProjectALife.Speech.say(shell,text,{earshot=70}) end
local function key(p) return ProjectALife.Reputation.playerKey(p) end
local function group(scene) return C.world.group(scene.groupId) end
local function players()
    local out,list={},getOnlinePlayers()
    for i=0,list:size()-1 do local p=list:get(i)
        if not p:isDead() and not p:isGhostMode() then out[#out+1]=p end
    end
    return out
end
local function findPlayer(k)
    for _,p in ipairs(players()) do if key(p)==k then return p end end
end
function T.voices()
    local d=C.world.store(); d.voices=d.voices or {}; return d.voices
end
function T.saved(scene,id,player,profile)
    for _,v in ipairs(T.voices()) do if v.id==id then return end end
    local g=group(scene); local list=T.voices()
    local uid=scene.story and scene.story.escort and scene.story.escort.uid
    local actor=uid and ProjectALife.ActorRegistry.peek(uid)
    list[#list+1]={id=id,player=key(player),profile=profile,source=g.id,sourceName=g.name,
        liveUid=uid,generation=actor and actor.generation,sceneId=scene.id,
        status="free",rescuedHour=hour(),thanksHour=hour()+12,returnHour=hour()+48,attempts=0}
    while #list>16 do table.remove(list,1) end
end
function T.tradition(g)
    local index=((tonumber(string.match(g.id,"(%d+)$")) or 1)-1)%3+1
    g.tradition=g.tradition or ({"silent","crossroads","night"})[index]
    return g.tradition
end
function T.canMeet(g)
    if T.tradition(g)~="night" then return true end
    local clock=getGameTime(); local h=clock.getHour and clock:getHour() or hour()%24
    return h>=20 or h<6
end
function T.prepare(g,h)
    h.tradition=T.tradition(g)
    if h.splitIds then return end -- never stack an envoy/reunion on a leadership split
    for _,v in ipairs(T.voices()) do
        local p=findPlayer(v.player)
        if v.source==g.id and v.status=="free" and v.attempts<2 and hour()>=v.returnHour
                and p and C.distance(C.position(p),g)<181 then
            h.reunion=v; h.doubtId=nil; return
        end
    end
    if (g.visits or 0)>=2 and hour()>=(g.nextEnvoy or 0) and ZombRand(100)<18 then
        h.envoy=true; h.doubtId=nil
    end
end
function T.cast(g,h)
    if not h.envoy and not h.reunion then return end
    for _,m in ipairs(g.members) do
        if m.profile=="gloombox_chor_preacher" then
            local cast={m.profile}; if h.reunion then cast[#cast+1]=h.reunion.profile end
            return cast
        end
    end
    h.envoy=nil; h.reunion=nil
end
function T.bind(scene)
    local h=scene.story; local g=group(scene)
    if h.envoy then g.nextEnvoy=hour()+72 end
    if h.reunion then
        h.reunion.status="meeting"; h.reunion.attempts=h.reunion.attempts+1
        for uid,id in pairs(g.rendered.bindings) do if id==h.reunion.id then
            h.voiceUid=uid; h.reunion.liveUid=uid
            local a=ProjectALife.ActorRegistry.peek(uid); h.reunion.generation=a and a.generation
        end end
    end
    if h.tradition=="crossroads" and not h.envoy and not h.reunion then
        local G=ProjectALife.RoadGraph; local best,range=nil,41
        for id,n in pairs(G and G.nodes or {}) do
            local degree=0; for _ in pairs(G.adjacency and G.adjacency[id] or {}) do degree=degree+1 end
            local dist=C.distance(n,scene.route[1])
            if degree>=3 and dist<range then
                local p={x=math.floor(n.x),y=math.floor(n.y),z=0}
                if C.server.safe(p,true) then best,range=p,dist end
            end
        end
        if best then scene.route[2]=best end
    end
end
function T.voiceDead(v)
    local a=v.liveUid and ProjectALife.ActorRegistry.peek(v.liveUid)
    local b=v.liveUid and ProjectALife.Watchdog.bindings[v.liveUid]
    return (a and a.generation==v.generation and a.lifecycle=="dead")
        or (a and a.generation==v.generation and b and b.generation==a.generation and b.shell and b.shell:isDead()) or false
end
function T.step()
    if now()<T.nextTick then return end
    T.nextTick=now()+10000
    for _,v in ipairs(T.voices()) do
        if v.sceneId then
            if T.voiceDead(v) then v.status="dead" end
            if not C.server.scene or C.server.scene.id~=v.sceneId then v.sceneId=nil end
        end
        if v.status=="meeting" then
            local sc=C.server.scene
            if not sc or not sc.story or sc.story.reunion~=v then
                v.status=T.voiceDead(v) and "dead" or "free"; v.returnHour=hour()+24
            end
        end
        if v.status=="free" and not v.thanked and hour()>=v.thanksHour and findPlayer(v.player) then
            local g=C.world.group(v.source)
            if g then
                getZomboidRadio():SendTransmission(0,0,99600,"Это голос, который вы вывели из «"..v.sourceName..
                    "». Я жив. Спасибо. Последний слух о хоре: "..math.floor(g.x)..", "..math.floor(g.y)..
                    (g.state=="travel" and ". Они идут к "..tostring(g.destinationName) or ". Они остановились.")..
                    " Координаты могут устареть.",nil,"",0.9,0.9,0.9,-1,false)
                v.thanked=true
            end
        end
    end
end
local function relocate(scene)
    local c=scene.route[1]
    for _,offset in ipairs({{65,0},{-65,0},{0,65},{0,-65},{50,50},{-50,-50}}) do
        local p={x=c.x+offset[1],y=c.y+offset[2],z=0}; local allowed=true
        for _,other in ipairs(players()) do if C.distance(p,C.position(other))<50 then allowed=false end end
        if allowed and C.server.safe(p,true) then return p end
    end
end
function T.request(player,args)
    local sc=C.server.scene; local h=sc and sc.story
    if not h or type(args)~="table" or args.protocol~=C.protocol or args.uid~=h.leader then return false end
    local a=ProjectALife.ActorRegistry.peek(args.uid); local b=ProjectALife.Watchdog.bindings[args.uid]
    if not a or a.lifecycle~="active" or a.generation~=args.generation or not b or b.generation~=a.generation
            or not b.shell or b.shell:isDead() or player:isDead() or player:isGhostMode()
            or C.distance(C.position(player),C.position(b.shell))>5 then return false end
    local k=key(player); local at=now(); if not k then return false end
    if at-(C.stories.cooldowns[k] or -100000)<1500 then return false end
    C.stories.cooldowns[k]=at
    local memory=C.stories.memory(k)
    if C.stories.distrust(k) then return false end
    if args.choice=="relocate" and h.envoy and not h.relocation then
        local p=relocate(sc)
        if not p then say(b.shell,"Я не вижу безопасной дороги. Здесь мы не изменим место обряда."); return false end
        h.relocation=p; h.relocationAt=at
        say(b.shell,"Хорошо. Уведу хор с этой дороги. Не следуйте к месту очищения."); return true
    end
    if h.reunion and not h.reunionChoice and h.reunion.player==k
            and (args.choice=="protect" or args.choice=="letDecide") then
        h.reunionChoice=args.choice
        say(b.shell,args.choice=="protect" and "Ты снова вмешиваешься. Пусть он сам назовёт свой путь."
            or "Мы выслушаем его решение.")
        return true
    end
    return false
end
function T.tick(scene,actors)
    local h=scene.story; if not h then return false end
    if h.envoy or h.reunion then
        local leader,voice
        for _,e in ipairs(actors) do
            if e.actor.uid==h.leader then leader=e end
            if e.actor.uid==h.voiceUid then voice=e end
        end
        if not leader then C.server.finish("envoy_lost"); return true end
        if h.envoy then
            if not h.envoySaid then
                h.envoySaid=true; say(leader.shell,"Наш хор придёт сюда. Уходите с дороги. Если хотите договориться — подойдите.")
            end
            local target=h.relocation
            if target then
                if not C.server.safe(target,true) then h.relocation=nil
                elseif C.distance(C.position(leader.shell),target)<4 then
                    scene.route[1]=C.copy(target); h.relocated=true
                    C.world.note(group(scene),"relocated","envoy agreed and reached safe destination")
                    C.server.finish("envoy_complete"); return true
                end
            end
            if not target then
                local nearest,range
                for _,p in ipairs(players()) do
                    local d=C.distance(C.position(p),C.position(leader.shell))
                    if not range or d<range then nearest,range=p,d end
                end
                if nearest and range>4 then target=C.position(nearest) end
            end
            C.server.directive(leader.actor,target and C.server.safe(target,false) and "walk" or "hold",
                target and C.server.safe(target,false) and target or C.position(leader.shell))
            if now()-h.started>120000 then C.server.finish("envoy_complete") end
            return true
        end
        if not voice then
            local a=ProjectALife.ActorRegistry.peek(h.voiceUid)
            local b=ProjectALife.Watchdog.bindings[h.voiceUid]
            local dead=(a and a.lifecycle=="dead") or (a and b and b.generation==a.generation and b.shell and b.shell:isDead())
            if dead then h.reunion.status="dead"; C.server.finish("voice_lost")
            elseif now()-h.started>120000 then C.server.finish("voice_unbound") end
            return true
        end
        if not h.reunionSaid then
            h.reunionSaid=true
            say(leader.shell,"Твой голос всё ещё принадлежит хору. Вернись добровольно.")
            say(voice.shell,"Вы помогли мне уйти. Теперь они зовут обратно. Я не знаю, что делать.")
        end
        if not h.reunionChoice and now()-h.started>45000 then h.reunionChoice="letDecide" end
        if h.reunionChoice then
            if h.returning==nil then
                h.returning=h.reunionChoice=="letDecide" and #group(scene).members<C.world.capacity(group(scene)) and ZombRand(100)<40
                say(voice.shell,h.returning and "Я сам выбираю вернуться. Не заставляйте меня остаться."
                    or "Нет. Я больше не ваш голос. Дайте мне уйти.")
            end
            local p=findPlayer(h.reunion.player)
            local target=h.returning and C.position(leader.shell) or p and C.position(p)
                or {x=scene.route[1].x-22,y=scene.route[1].y,z=0}
            C.server.directive(voice.actor,C.server.safe(target,false) and "walk" or "hold",
                C.server.safe(target,false) and target or C.position(voice.shell))
            if now()-h.started>75000 then
                if h.returning and C.distance(C.position(voice.shell),C.position(leader.shell))<5 then
                    local g=group(scene); local found=false
                    for _,m in ipairs(g.members) do if m.id==h.reunion.id then found=true end end
                    if not found and #g.members<C.world.capacity(g) then g.members[#g.members+1]={id=h.reunion.id,profile=h.reunion.profile} end
                    h.reunion.status="returned"; C.world.note(g,"voice_returned",h.reunion.id)
                else
                    h.reunion.status="free"; h.reunion.returnHour=hour()+96
                    C.world.note(group(scene),"voice_refused",h.reunion.id)
                end
                C.server.finish("reunion_complete"); return true
            end
        else C.server.directive(voice.actor,"hold",C.position(voice.shell)) end
        C.server.directive(leader.actor,"hold",C.position(leader.shell))
        return true
    end
    if scene.phase=="gather" and not h.overwhelmed then
        local center=scene.route[scene.step]; local count=0
        for _,e in ipairs(C.server.liveZombies()) do
            if not e.owned and C.distance(e.p,center)<24 then count=count+1 end
        end
        if count>=18 then
            h.overwhelmed=true; h.splitReady=nil; h.splitIds=nil; h.splitUids={}; group(scene).pendingSplit=nil
            local faithful
            for _,e in ipairs(actors) do
                local m=scene.members[e.actor.uid]
                if C.role(e.actor)=="cleanser" and e.actor.uid~=h.doubtUid and not (m and m.refused) then faithful=e.actor.uid; break end
            end
            for _,e in ipairs(actors) do
                if e.actor.uid~=faithful then
                    h.escape[e.actor.uid]=true; scene.members[e.actor.uid]=scene.members[e.actor.uid] or {}
                    scene.members[e.actor.uid].fuse=nil
                end
                if C.role(e.actor)=="preacher" then say(e.shell,"Их слишком много! Отходим! Я не отдам весь хор этой толпе!") end
            end
            C.world.note(group(scene),"overwhelmed","retreat; one convinced cleanser may remain")
        end
    end
    return false
end
function T.refuse(scene,actor,shell,member)
    local h=scene.story
    if not h or member.refusalTested then return false end
    member.refusalTested=true
    if h.overwhelmed or h.escort or h.doubtUid or ZombRand(100)>=20 then return false end
    member.fuse=nil; member.refused=true; h.doubtUid=actor.uid
    say(shell,"Нет! Я не могу! Я хочу жить! Не подходите, помогите мне уйти!")
    for _,uid in ipairs(scene.uids) do local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
        if a and C.role(a)=="preacher" and b and b.generation==a.generation and b.shell and not b.shell:isDead() then
            say(b.shell,"Ты дал слово хору. Закончи обряд!"); break
        end
    end
    C.world.note(group(scene),"refused_purification",actor.uid)
    return true
end
function T.control(scene,entry)
    local m=scene.members[entry.actor.uid]
    if m and m.refused and not scene.story.escape[entry.actor.uid] then
        C.server.directive(entry.actor,"hold",C.position(entry.shell)); return true
    end
    return false
end
function T.pause(scene,actors)
    local h=scene.story
    if not h or h.tradition~="crossroads" then return false end
    h.pausedSteps=h.pausedSteps or {}
    local center=scene.route[scene.step]; local reached=false
    for _,e in ipairs(actors) do if e.actor.uid==h.leader and C.distance(C.position(e.shell),center)<3 then reached=true end end
    if reached and not h.pausedSteps[scene.step] then h.pausedSteps[scene.step]=now()+8000 end
    if now()<(h.pausedSteps[scene.step] or 0) then
        for _,e in ipairs(actors) do
            if not C.stories.control(scene,e) then C.server.directive(e.actor,"hold",C.position(e.shell)) end
        end
        return true
    end
    return false
end
function T.finish(scene,reason)
    local h=scene.story
    if h.reunion and h.reunion.status=="meeting" then
        h.reunion.status=T.voiceDead(h.reunion) and "dead" or "free"; h.reunion.returnHour=hour()+24
    end
    for _,v in ipairs(T.voices()) do if v.sceneId==scene.id then
        if T.voiceDead(v) then v.status="dead" end
        v.sceneId=nil
    end end
    if h.envoy or h.reunion then C.world.note(group(scene),h.envoy and "envoy" or "reunion",reason) end
end
return T
