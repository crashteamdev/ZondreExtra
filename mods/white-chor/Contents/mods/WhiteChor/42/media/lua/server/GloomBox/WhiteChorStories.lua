if not isServer() then return end
require "GloomBox/WhiteChorShared"
require "GloomBox/WhiteChorTales"
local C=GloomBoxWhiteChor
local H=C.stories or {cooldowns={}} -- retain installed damage hooks on server-only reload
C.stories=H
local function now() return getTimestampMs() end
local function hour() return getGameTime():getWorldAgeHours() end
local function say(shell,text) ProjectALife.Speech.say(shell,text,{earshot=70}) end
local function key(player)
    return ProjectALife.Reputation and ProjectALife.Reputation.playerKey(player)
end
local function group(scene) return C.world.group(scene.groupId) end
function H.memory(player,kind)
    local k=type(player)=="string" and player or key(player)
    if not k then return end
    local d=C.world.store(); d.people=d.people or {}; d.peopleOrder=d.peopleOrder or {}
    if not d.people[k] then
        d.people[k]={saved=0,attacks=0,kills=0,leaders=0}
        d.peopleOrder[#d.peopleOrder+1]=k
        while #d.peopleOrder>128 do
            local expired=table.remove(d.peopleOrder,1); d.people[expired]=nil; H.cooldowns[expired]=nil
        end
    end
    local m=d.people[k]
    if (m.attacks or 0)>0 and not m.lastAttack then m.lastAttack=m.hour or hour(); m.attackRun=m.attacks end
    if kind then
        m[kind]=math.min(1000,(m[kind] or 0)+1); m.hour=hour()
        if kind=='attacks' then
            if not m.lastAttack or hour()-m.lastAttack>24 then m.attackRun=0 end
            m.attackRun=math.min(100,(m.attackRun or 0)+1); m.lastAttack=hour()
        end
    end
    return m
end
function H.distrust(player)
    local m=H.memory(player); if not m then return false end
    if (m.kills or 0)>0 or (m.leaders or 0)>0 then return true end
    if (m.attacks or 0)==0 then return false end
    -- Old saves have no dedicated attack timestamp. Migrate conservatively once.
    if not m.lastAttack then m.lastAttack=m.hour or hour(); m.attackRun=m.attacks end
    local gap=(m.attackRun or 1)>1 and 168 or 48
    return hour()-m.lastAttack<gap
end
function H.prepare(g)
    if not g then return end
    g.doctrine=g.doctrine or (tonumber(string.match(g.id,"(%d+)$"))%2==0 and "mercy" or "purity")
    local story={doctrine=g.doctrine,people={},escape={},seenHits={}}
    if not g.pendingSplit and #C.world.store().groups<C.world.settings.groupCap and #g.members>=4 and (g.visits or 0)>=1
            and hour()>=(g.nextSchism or 0) and ZombRand(100)<20 then
        local selected={}
        for _,m in ipairs(g.members) do if m.profile=="gloombox_chor_novice" and #selected<2 then selected[#selected+1]=m.id end end
        if #selected==2 then
            for _,m in ipairs(g.members) do if m.id==selected[1] then m.profile="gloombox_chor_preacher" end end
            g.pendingSplit=selected; g.nextSchism=hour()+72
        end
    end
    story.splitIds=C.copy(g.pendingSplit)
    story.splitDoctrine=g.doctrine=="purity" and "mercy" or "purity"
    if ZombRand(100)<35 then
        for _,m in ipairs(g.members) do
            local split=false; for _,id in ipairs(story.splitIds or {}) do if m.id==id then split=true end end
            if m.profile=="gloombox_chor_novice" and not split then story.doubtId=m.id; break end
        end
    end
    if C.tales then C.tales.prepare(g,story) end
    return story
end
function H.bind(scene)
    local g=group(scene); if not g or not scene.story then return end
    local h=scene.story; h.started=now(); h.splitUids={}
    for uid,id in pairs(g.rendered.bindings) do
        if id==h.doubtId then h.doubtUid=uid end
        for _,splitId in ipairs(h.splitIds or {}) do if splitId==id then h.splitUids[uid]=true end end
        local a=ProjectALife.ActorRegistry.peek(uid)
        if a and a.profileId=="gloombox_chor_preacher" and not h.splitUids[uid] then h.leader=uid end
    end
    if C.tales then C.tales.bind(scene) end
end
local function body(uid)
    local a=ProjectALife.ActorRegistry.peek(uid)
    local b=ProjectALife.Watchdog.bindings[uid]
    if a and a.lifecycle=="active" and b and b.generation==a.generation and b.shell and not b.shell:isDead() then return a,b.shell end
end
function H.observe(kind,player,uid)
    local scene=C.server.scene; local h=scene and scene.story
    if not h or not group(scene) then return end
    local found=false; for _,id in ipairs(scene.uids) do if id==uid then found=true end end
    if not found then return end
    local k=type(player)=="string" and player or key(player)
    if not k then return end
    local token=kind..":"..k..":"..uid
    local previous=h.seenHits[token]
    if previous and (kind~='attacks' or type(previous)~='number' or now()-previous<3000) then return end
    h.seenHits[token]=now(); H.memory(k,kind)
    if kind=="kills" and uid==h.leader then H.memory(k,"leaders"); h.leaderKilled=true end
end
function H.install()
    if H.installed then return true end
    local A=ProjectALife
    if not A.Health or not A.KillAttribution or not A.Reputation then return false end
    local hit,death=A.Health.onDamage,A.KillAttribution.resolve
    if type(hit)~="function" or type(death)~="function" then return false end
    A.Health.onDamage=function(attacker,target,zone,remaining,maximum,at,forgiven)
        -- Observe only A-Life's server-side damage pipeline; clients cannot accuse players.
        pcall(function()
            if not forgiven and target then
                local k=key(attacker); local uid=target:getModData().ProjectALifeUID
                if k and uid then H.observe("attacks",k,uid) end
            end
        end)
        return hit(attacker,target,zone,remaining,maximum,at,forgiven)
    end
    A.KillAttribution.resolve=function(shell)
        local kind,k,x,y,killer=death(shell)
        pcall(function()
            if kind=="player" and k then H.observe("kills",k,shell:getModData().ProjectALifeUID) end
        end)
        return kind,k,x,y,killer
    end
    H.installed=true; return true
end
function H.rescue(player,args)
    local S=C.server; local scene=S.scene; local h=scene and scene.story
    if not h or type(args)~="table" or args.protocol~=C.protocol or args.uid~=h.doubtUid then return false end
    local k=key(player); local at=now()
    if not k or player:isDead() or player:isGhostMode() or at-(H.cooldowns[k] or -100000)<1500 then return false end
    H.cooldowns[k]=at
    local memory=H.memory(k)
    if H.distrust(k) then return false end
    local a,shell=body(args.uid)
    if not a or args.generation~=a.generation or h.rescued or h.escort
            or C.distance(C.position(player),C.position(shell))>5 then return false end
    h.escort={player=k,uid=a.uid,started=at}; say(shell,"Я не хочу умирать. Выведи меня подальше от хора!")
    return true
end
local function livePlayer(k)
    local list=getOnlinePlayers()
    for i=0,list:size()-1 do local p=list:get(i)
        if not p:isDead() and not p:isGhostMode() and key(p)==k then return p end
    end
end
function H.tick(scene,actors)
    local h=scene.story; if not h then return false end
    local g=group(scene); if not g then return false end
    if C.tales and C.tales.tick(scene,actors) then return true end
    local leader=h.leader and ProjectALife.ActorRegistry.peek(h.leader)
    if (h.leaderKilled or (leader and leader.lifecycle=="dead")) and not h.broken then
        h.broken=true; C.world.note(g,"rite_broken","leader killed")
        for _,e in ipairs(actors) do
            if C.role(e.actor)~="preacher" and (e.actor.uid==h.doubtUid or ZombRand(100)<55) then
                h.escape[e.actor.uid]=true
                scene.members[e.actor.uid]=scene.members[e.actor.uid] or {}
                scene.members[e.actor.uid].fuse=nil
                say(e.shell,"Проповедник мёртв! Я не останусь здесь!")
            end
        end
    end
    for _,e in ipairs(actors) do
        if e.actor.uid==h.doubtUid and not h.asked then
            h.asked=true; say(e.shell,"Мне страшно. Я не хочу в хор. Подойди и помоги мне уйти.")
        end
        if C.role(e.actor)=="preacher" then
            local list=getOnlinePlayers()
            for i=0,list:size()-1 do local p=list:get(i); local k=key(p)
                if k and not h.people[k] and not p:isDead() and not p:isGhostMode()
                        and C.distance(C.position(p),C.position(e.shell))<20 then
                    h.people[k]=true; local m=H.memory(k)
                    if m.leaders>0 then say(e.shell,"Я помню тебя. Ты убивал наших проповедников. Уходи!")
                    elseif H.distrust(k) then say(e.shell,"Хор помнит твоё оружие. Мы не подпустим тебя близко.")
                    elseif m.saved>0 then say(e.shell,h.doctrine=="mercy" and "Ты сохранил жизнь нашему человеку. Я помню добро."
                        or "Ты уже отнял у хора голос, спасая послушника. Не вмешивайся снова.") end
                end
            end
        end
    end
    if h.splitIds and not h.splitReady and not h.broken then
        local center=scene.route[scene.step]
        if now()-(h.lastDebate or 0)>12000 then
            h.lastDebate=now()
            for _,e in ipairs(actors) do
                if C.role(e.actor)=="preacher" then
                    local text
                    if h.splitUids[e.actor.uid] then
                        text=h.splitDoctrine=="mercy" and "Чистота не требует смерти. Кто хочет жить — идите за мной!"
                            or "Вы забыли очищение! Кто готов отдать жизнь — идите за мной!"
                    else
                        text=h.doctrine=="mercy" and "Останьтесь! Я не отдам ваши жизни ради обряда."
                            or "Отступники! Не смейте уводить голоса из хора!"
                    end
                    say(e.shell,text)
                end
            end
        end
        for _,e in ipairs(actors) do
            local p={x=center.x+(h.splitUids[e.actor.uid] and 18 or -8),y=center.y,z=0}
            C.server.directive(e.actor,C.server.safe(p,false) and "walk" or "hold",C.server.safe(p,false) and p or C.position(e.shell))
        end
        if now()-h.started<45000 then return true end
        local reached=0
        for _,e in ipairs(actors) do
            if h.splitUids[e.actor.uid] and C.distance(C.position(e.shell),{x=center.x+18,y=center.y,z=0})<5 then reached=reached+1 end
        end
        if reached<2 then
            if now()-h.started<65000 then return true end
            h.splitIds=nil; h.splitUids={}; g.pendingSplit=nil
            C.world.note(g,"schism_cancelled","departure blocked")
            return false
        end
        h.splitReady=true; C.world.note(g,"schism","followers chose another preacher")
    end
    return false
end
function H.control(scene,entry)
    local h=scene.story; if not h then return false end
    local uid=entry.actor.uid; local S=C.server
    if C.role(entry.actor)=="preacher" then
        local list=getOnlinePlayers()
        for i=0,list:size()-1 do local p=list:get(i)
            if not p:isDead() and not p:isGhostMode() and C.distance(C.position(p),C.position(entry.shell))<12 then
                local k=key(p); local m=k and H.memory(k)
                if m and (m.attacks>0 or m.kills>0) then
                    local a,b=C.position(entry.shell),C.position(p)
                    local len=math.max(1,C.distance(a,b))
                    local target={x=a.x+(a.x-b.x)*10/len,y=a.y+(a.y-b.y)*10/len,z=0}
                    S.directive(entry.actor,S.safe(target,false) and "walk" or "hold",S.safe(target,false) and target or a)
                    return true
                end
            end
        end
    end
    if h.splitReady and h.splitUids[uid] then
        local c=scene.route[scene.step]; local p={x=c.x+22,y=c.y,z=0}
        S.directive(entry.actor,S.safe(p,false) and "walk" or "hold",S.safe(p,false) and p or C.position(entry.shell)); return true
    end
    if h.escort and h.escort.uid==uid then
        local p=livePlayer(h.escort.player)
        if not p or C.distance(C.position(p),C.position(entry.shell))>30 then
            h.escort=nil; h.escape[uid]=true
        else
            local target=C.position(p)
            if target.z==0 and S.safe(target,false) then
                S.directive(entry.actor,"walk",target)
                if not h.rescued and now()-h.escort.started>=30000
                        and C.distance(C.position(entry.shell),scene.route[scene.step])>=25
                        and C.distance(C.position(entry.shell),target)<=8 then
                    local danger=false; local here=C.position(entry.shell)
                    for _,e in ipairs(C.server.liveZombies()) do
                        if not e.owned and C.distance(e.p,here)<6 then danger=true; break end
                    end
                    if not danger then
                        local g=group(scene); local id=g.rendered.bindings[uid]
                        for i,m in ipairs(g.members) do if m.id==id then table.remove(g.members,i); break end end
                        h.rescued=true; H.memory(p,"saved"); C.world.note(g,"rescued",id)
                        if C.tales then C.tales.saved(scene,id,p,entry.actor.profileId) end
                        say(entry.shell,"Спасибо. Я уйду и больше не вернусь к хору.")
                    end
                end
                return true
            end
            S.directive(entry.actor,"hold",C.position(entry.shell)); return true
        end
    end
    if C.tales and C.tales.control(scene,entry) then return true end
    if h.escape[uid] then
        local c=scene.route[1]; local target={x=c.x-22,y=c.y-12,z=0}
        S.directive(entry.actor,S.safe(target,false) and "walk" or "hold",S.safe(target,false) and target or C.position(entry.shell),nil,"run")
        return true
    end
    return false
end
function H.finish(scene,reason)
    local h=scene.story; local g=group(scene); if not h or not g then return end
    if C.tales then C.tales.finish(scene,reason) end
    if h.splitReady and not h.broken and #C.world.store().groups<C.world.settings.groupCap then
        local moved,kept={},{}
        for _,m in ipairs(g.members) do
            local take=false; for _,id in ipairs(h.splitIds) do if m.id==id then take=true end end
            if take then moved[#moved+1]=m else kept[#kept+1]=m end
        end
        local hasLeader=false; for _,m in ipairs(moved) do if m.profile=="gloombox_chor_preacher" then hasLeader=true end end
        if #moved>=2 and hasLeader then
            local d=C.world.store(); d.sequence=d.sequence+1
            local n={id="chor-group:"..d.sequence,name=h.splitDoctrine=="mercy" and "Незамкнутый круг" or "Последний зов",
                doctrine=h.splitDoctrine,members=moved,
                x=scene.route[scene.step].x+22,y=scene.route[scene.step].y,z=0,town=g.town,state="rest",untilHour=hour()+8,lastHour=hour(),
                nextRecruit=hour()+48,nextConflict=hour()+12,nextScene=hour()+16,morale=0.7,
                supplies=12,visits=0,losses=0,nextSchism=hour()+168}
            d.groups[#d.groups+1]=n; g.members=kept
            C.world.note(g,"split",n.id); C.world.note(n,"founded","from "..g.id)
        end
    end
    g.pendingSplit=nil
    local d=C.world.store(); d.echoes=d.echoes or {}
    d.echoes[#d.echoes+1]={name=g.name,count=#g.members,losses=g.losses or 0,
        rescued=h.rescued==true,broken=h.broken==true,hour=hour(),reason=reason}
    while #d.echoes>12 do table.remove(d.echoes,1) end
end
function H.rumor()
    local d=C.world.store(); local echo=d.echoes and d.echoes[1]
    if not echo or hour()-echo.hour<6 then return end
    table.remove(d.echoes,1)
    getZomboidRadio():SendTransmission(0,0,99600,"Снова слышали «"..echo.name.."». После встречи осталось "..
        echo.count.." человек. "..(echo.rescued and "Говорят, один отказался от обряда и ушёл живым." or
        echo.broken and "Их обряд сорвался после гибели проповедника." or "Белая дорога продолжается."),nil,"",0.9,0.9,0.9,-1,false)
end
return H
