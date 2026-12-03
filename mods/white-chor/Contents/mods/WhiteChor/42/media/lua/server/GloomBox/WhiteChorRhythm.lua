if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local Rhythm={nextTick=0,stock={},greetings={},settings={preludeHours=2,intentHours=18,stockAlertHours=24,blockedMs=15000}}
C.rhythm=Rhythm
local function hour() return getGameTime():getWorldAgeHours() end
local function now() return getTimestampMs() end
local characters={
    helpers={name='Руки помощи',cycle={'call','vigil','call'},observerGap=36},
    watchers={name='Тихие свидетели',cycle={'vigil','call','vigil'},observerGap=12},
    zealots={name='Голоса очищения',cycle={'vigil','call','vigil'},observerGap=24}
}
function Rhythm.character(g)
    if not characters[g.character] then
        local n=0; for i=1,#g.id do n=(n+string.byte(g.id,i))%3 end
        g.character=({'helpers','watchers','zealots'})[n+1]
    end
    return characters[g.character]
end
function Rhythm.intent(g)
    local p=g and g.processionIntent
    if p and hour()>=p.expires then
        C.world.note(g,'procession_plan_expired',p.id); g.processionIntent=nil; return nil
    end
    return p
end
function Rhythm.busy(g)
    for _,m in pairs(C.caravans.active) do
        if m.source.groupId==g.id or m.destination.groupId==g.id then return 'supply_in_transit' end
    end
    for _,base in pairs(C.defense.active) do
        if base.group.id==g.id then
            for _,attacker in pairs(base.attackers) do if now()<attacker.untilMs then return 'defending_refuge' end end
        end
    end
    if hour()<(g.stockAlertUntil or 0) then return 'protecting_stock' end
end
function Rhythm.ready(g)
    if #g.members<30 then return false,'small_community' end
    if (g.supplies or 0)<#g.members*2 then return false,'low_supplies' end
    if (g.morale or 1)<0.35 then return false,'low_morale' end
    local busy=Rhythm.busy(g); return not busy,busy
end
function Rhythm.fears(g,p)
    local key=ProjectALife.Reputation.playerKey(p)
    local memory=key and g.knowledge and g.knowledge[key]
    return memory and (memory.serious or (memory.score or 0)<=-5) or false
end
function Rhythm.variant(g)
    local profile=Rhythm.character(g)
    if hour()>=(C.world.store().nextProcession or 0) and Rhythm.ready(g) then return 'procession' end
    local index=(g.rhythmMeetings or 0)%#profile.cycle+1
    return profile.cycle[index]
end
function Rhythm.prepare(g,p)
    if Rhythm.intent(g) then return g.processionIntent end
    g.rhythmPlanSequence=(g.rhythmPlanSequence or 0)+1
    local delay=g.character=='zealots' and 1 or g.character=='helpers' and 3 or Rhythm.settings.preludeHours
    g.processionIntent={id=g.id..':gather:'..g.rhythmPlanSequence,target=p:getUsername(),
        x=g.x,y=g.y,z=g.z or 0,created=hour(),notBefore=hour()+delay,
        expires=hour()+Rhythm.settings.intentHours,state='assembling'}
    C.world.note(g,'procession_preparing',g.processionIntent.id)
    return g.processionIntent
end
local function playerByName(players,name)
    for _,p in ipairs(players) do if p:getUsername()==name then return p end end
end
-- A letter is placed by an actual returning scout, not teleported into a home.
function Rhythm.leaveSign(scene,g)
    local plan=Rhythm.intent(g)
    if not plan or plan.id~=scene.processionPrelude or plan.letter then return false end
    if not scene.observation or not scene.observation.watchedAt then return false end
    for _,uid in ipairs(scene.uids) do
        local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
        if a and a.lifecycle=='active' and b and b.generation==a.generation and b.shell and not b.shell:isDead() then
            local p=C.position(b.shell)
            local q=getCell():getGridSquare(math.floor(p.x),math.floor(p.y),p.z or 0)
            if q and q:isOutside() and C.experience.walkable(p) and C.server.safe(p,true) then
                local item=C.recruitment.letter(g)
                local placed=q:AddWorldInventoryItem(item,0.5,0.5,0)
                if placed then
                    item:getModData().WhiteChorGathering=plan.id
                    plan.letter=true; plan.signX=p.x; plan.signY=p.y
                    C.world.note(g,'procession_sign_left',plan.id); return true
                end
            end
        end
    end
    return false
end
function Rhythm.advance(g,players)
    local plan=Rhythm.intent(g); if not plan then return end
    if C.distance(g,plan)>60 or #g.members<30 then g.processionIntent=nil; return end
    local p=playerByName(players,plan.target)
    if not p or p:isDead() or p:isGhostMode() or C.distance(g,C.position(p))>=181 then return end
    if C.tales and not C.tales.canMeet(g) then return end
    local ready,reason=Rhythm.ready(g); plan.waitReason=reason
    if not ready then return end
    if plan.state=='assembling' and not C.server.scene and not g.rendered
        and C.experience.allowed(p) and hour()>=(g.nextObservers or 0) then
        Rhythm.launching=true
        local ok,result=pcall(C.observers.begin,p,g)
        Rhythm.launching=false
        if not ok then error(result) end
        if result and C.server.scene then
            C.server.scene.processionPrelude=plan.id; plan.state='scouting'
        else plan.state='ready' end -- no safe scout site: retain an optional prelude, not a spawn bypass
    end
    if hour()>=plan.notBefore and plan.state~='scouting' then plan.state='ready' end
end
function Rhythm.food(bag)
    local result={}; local items=bag:getInventory():getItems()
    for i=0,math.min(items:size(),40)-1 do
        local item=items:get(i); local kind=item:getFullType()
        if kind=='Base.TinnedBeans' or kind=='Base.CannedCorn' then result[item]=true end
    end
    return result
end
function Rhythm.snapshot(site)
    local bag=C.society.bag(site)
    Rhythm.stock[site.id]=bag and {bag=bag,items=Rhythm.food(bag)} or nil
end
function Rhythm.inspectStock(base)
    local bag=C.society.bag(base.site); local previous=Rhythm.stock[base.site.id]
    if not bag then Rhythm.stock[base.site.id]=nil; return end
    local current=Rhythm.food(bag); local missing=0
    if previous and previous.bag==bag then
        for item in pairs(previous.items) do if not current[item] then missing=missing+1 end end
    end
    Rhythm.stock[base.site.id]={bag=bag,items=current}
    if missing>0 then
        base.group.stockAlertUntil=hour()+Rhythm.settings.stockAlertHours
        C.world.note(base.group,'stock_missing',base.site.id..':food='..missing)
        -- An unexplained loss tightens posts, but is not proof against a nearby player.
    end
end
function Rhythm.witness(base,p)
    if p:isDead() or p:isGhostMode() then return end
    for uid in pairs(base.bindings) do
        local a=ProjectALife.ActorRegistry.peek(uid); local b=ProjectALife.Watchdog.bindings[uid]
        if a and a.lifecycle=='active' and b and b.generation==a.generation and b.shell and not b.shell:isDead()
            and C.distance(C.position(b.shell),C.position(p))<=12
            and C.experience.visible(C.position(b.shell),C.position(p))==true then return b.shell end
    end
end
function Rhythm.greet(base,p)
    local memory=base.group.knowledge and base.group.knowledge[ProjectALife.Reputation.playerKey(p)]
    if not memory then return end
    local shell=Rhythm.witness(base,p); if not shell then return end
    local key=base.site.id..':'..p:getUsername()
    if hour()<(Rhythm.greetings[key] or 0) then return end
    Rhythm.greetings[key]=hour()+24
    if memory.serious or (memory.score or 0)<0 then
        ProjectALife.Speech.say(shell,'Мы помним боль. Подойди к слову, но не к нашим припасам. Хор всё ещё зовёт тебя.')
    elseif (memory.score or 0)>=2 then
        ProjectALife.Speech.say(shell,'Твою помощь помнят. У пункта можно попросить белую одежду; у проповедника — вступить в хор.')
    else return end
end
function Rhythm.step(players)
    if not C.server.ready or not C.server.settings.enabled or #players==0 or now()<Rhythm.nextTick then return end
    Rhythm.nextTick=now()+5000
    for _,g in ipairs(C.world.store().groups) do Rhythm.character(g); Rhythm.advance(g,players) end
    local count=0; local live={}
    for id,base in pairs(C.defense.active) do
        count=count+1; if count>6 then break end
        live[id]=true
        if base.ready then
            Rhythm.inspectStock(base)
            for _,p in ipairs(players) do
                if C.distance(base.site,C.position(p))<24 then Rhythm.greet(base,p) end
            end
        end
    end
    for id in pairs(Rhythm.stock) do if not live[id] then Rhythm.stock[id]=nil end end
    -- Bound transient speech cooldowns even across many different visitors.
    local count=0; for key,untilHour in pairs(Rhythm.greetings) do
        count=count+1; if hour()>=untilHour or count>256 then Rhythm.greetings[key]=nil end
    end
end
function Rhythm.caravanContext(to,targetFood)
    if (to.supplies or 0)<#to.members or targetFood==0 then return 'emergency' end
    return 'routine'
end
function Rhythm.waitBlocked(m)
    if m.phase~='outbound' then return false end
    if m.blockedIndex~=m.index then
        m.blockedIndex=m.index; m.blockedUntil=now()+Rhythm.settings.blockedMs
        m.log.circumstance='waiting_for_passage'
    end
    return now()<(m.blockedUntil or 0)
end
function Rhythm.recover()
    Rhythm.stock={}; Rhythm.greetings={}; Rhythm.nextTick=0
    for _,g in ipairs(C.world.store().groups) do
        local plan=Rhythm.intent(g)
        if plan and plan.state=='scouting' then plan.state='ready' end
    end
end
function Rhythm.migrate()
    local d=C.world.store()
    if d.rhythmVersion==1 then return end
    d.rhythmVersion=1
    if d.nextProcession then d.nextProcession=math.min(d.nextProcession,hour()+36) end
    local s=C.server.store(); s.nextHour=math.min(s.nextHour or hour()+8,hour()+16)
    for _,g in ipairs(d.groups) do
        Rhythm.character(g)
        if g.nextScene then g.nextScene=math.min(g.nextScene,hour()+16) end
    end
end
function C.installRhythm()
    if Rhythm.installed or not C.background or not C.background.installed then return end
    Rhythm.installed=true
    Rhythm.migrate()
    local S,W=C.server,C.world
    local begin,step,finish,recover,plan,travel=S.begin,W.step,W.finish,W.recover,W.plan,W.travel
    function S.begin(players,g,options)
        if not g or (options and options.patrol) then
            if g and Rhythm.intent(g) and not Rhythm.launching then return false end
            if g then for _,p in ipairs(players) do if Rhythm.fears(g,p) then return false end end end
            return begin(players,g,options)
        end
        if S.scene or g.rendered then return false end
        local opts=C.copy(options or {}); opts.variant=opts.variant or Rhythm.variant(g)
        -- A known violent visitor still receives appeals, but not a whole
        -- community or quiet pair exposed to them. Other players remain eligible.
        local calm={}
        for _,p in ipairs(players) do if not Rhythm.fears(g,p) then calm[#calm+1]=p end end
        if #calm==0 then
            opts.variant='call'; g.processionIntent=nil
        elseif opts.variant=='procession' then players=calm end
        if opts.variant=='procession' then
            if not Rhythm.ready(g) then return false end
            local intent=Rhythm.intent(g)
            if not intent then
                local candidates=C.experience.order(players,'procession')
                for _,p in ipairs(candidates) do
                    if C.distance(g,C.position(p))<181 then Rhythm.prepare(g,p); return false end
                end
                return false
            end
            if intent.state~='ready' or hour()<intent.notBefore then return false end
        end
        local ok=begin(players,g,opts)
        if ok then g.rhythmMeetings=(g.rhythmMeetings or 0)+1 end
        return ok
    end
    local select=W.select
    function W.select(players)
        for _,p in ipairs(C.experience.order(players,'procession')) do
            for _,g in ipairs(W.store().groups) do
                if Rhythm.intent(g) and not g.rendered and Rhythm.ready(g) and hour()>=(g.nextScene or 0)
                    and (not C.tales or C.tales.canMeet(g)) and C.distance(g,C.position(p))<181 then return g end
            end
        end
        return select(players)
    end
    function W.step(players)
        local ok,err=pcall(Rhythm.step,players)
        if not ok then
            Rhythm.errors=(Rhythm.errors or 0)+1; Rhythm.nextTick=now()+10000
            print('[WHITE-CHOR-RHYTHM] '..tostring(err))
        end
        return step(players)
    end
    function W.plan(g,enemies) if Rhythm.intent(g) then return false end; return plan(g,enemies) end
    function W.travel(g,budget) if Rhythm.intent(g) then return end; return travel(g,budget) end
    function W.finish(scene,reason)
        local g=W.group(scene.groupId)
        if g and scene.processionPrelude then
            local intent=Rhythm.intent(g)
            if intent and intent.id==scene.processionPrelude then
                if reason=='complete' or reason=='observers_complete' then Rhythm.leaveSign(scene,g) end
                intent.state='ready'
                if scene.observation and scene.observation.reason=='danger' then intent.notBefore=math.max(intent.notBefore,hour()+4) end
            end
        end
        local result=finish(scene,reason)
        if g and scene.variant=='procession' then
            g.processionIntent=nil
            g.nextScene=math.min(g.nextScene or hour()+8,hour()+8)
        end
        return result
    end
    function W.recover(...) Rhythm.migrate(); Rhythm.recover(); return recover(...) end
    local observers=C.observers.begin
    function C.observers.begin(p,g)
        if Rhythm.fears(g,p) then return false end
        if not Rhythm.launching and (Rhythm.intent(g) or Rhythm.busy(g)) then return false end
        local ok=observers(p,g)
        if ok then g.nextObservers=hour()+Rhythm.character(g).observerGap end
        return ok
    end
    local patrol=C.city.patrol
    function C.city.patrol(base,a,shell)
        if hour()<(base.group.stockAlertUntil or 0) then return base.site end
        return patrol(base,a,shell)
    end
    local aid,donate=C.society.aid,C.society.donate
    function C.society.aid(site,bag,g,p,garment)
        local result=aid(site,bag,g,p,garment); Rhythm.snapshot(site)
        if result and not garment and Rhythm.character(g)==characters.helpers then
            C.recruitment.person(p).nextAid=hour()+12
        end
        return result
    end
    function C.society.donate(site,...)
        local result=donate(site,...); Rhythm.snapshot(site); return result
    end
    local start,unload=C.caravans.start,C.caravans.unload
    function C.caravans.start(link)
        local result=start(link)
        if result then for _,site in ipairs(C.society.store().shelters) do if site.id==link.from then Rhythm.snapshot(site); break end end end
        return result
    end
    C.city.supply=C.caravans.start
    function C.caravans.unload(m,site,refund)
        local result=unload(m,site,refund); Rhythm.snapshot(site); return result
    end
    local attack=C.defense.attack
    function C.defense.attack(target,attacker)
        local result=attack(target,attacker)
        if attacker and attacker.getUsername and target and target.getModData then
            local uid=target:getModData().ProjectALifeUID
            for _,base in pairs(C.defense.active) do
                local evidence=base.attackers[attacker:getUsername()]
                base.rhythmHits=base.rhythmHits or {}
                local previous=base.rhythmHits[attacker:getUsername()]
                if base.bindings[uid] and evidence and evidence.shell==attacker
                    and (not previous or now()-previous>=3000) then
                    base.rhythmHits[attacker:getUsername()]=now()
                    evidence.rhythmRecorded=true
                    C.society.record(base.group,attacker,'attacks')
                end
            end
        end
        return result
    end
    local death=ProjectALife.KillAttribution.resolve
    ProjectALife.KillAttribution.resolve=function(shell)
        local kind,key,x,y,killer=death(shell)
        if kind=='player' and key and shell and shell.getModData then
            local md=shell:getModData(); local uid=md.ProjectALifeUID
            local a=uid and ProjectALife.ActorRegistry.peek(uid)
            local b=uid and ProjectALife.Watchdog.bindings[uid]
            if a and b and b.shell==shell and b.generation==a.generation and md.ProjectALifeGeneration==a.generation
                and (a.lifecycle=='dead' or shell:isDead()) then
                for _,base in pairs(C.defense.active) do
                    if base.bindings[uid] then
                        base.rhythmDeaths=base.rhythmDeaths or {}
                        if not base.rhythmDeaths[uid] then base.rhythmDeaths[uid]=true; C.society.record(base.group,key,'kills') end
                    end
                end
            end
        end
        return kind,key,x,y,killer
    end
    local letter=C.recruitment.letter
    function C.recruitment.letter(g,person,context)
        local item=letter(g,person,context); local intent=g and Rhythm.intent(g)
        if g then
            local profile=Rhythm.character(g)
            local words={helpers='Неси живому воду, прежде чем требовать от него веры. Мы встретим тебя делом, но вновь позовём к белому.',
                watchers='Мы смотрим молча, чтобы услышать то, что скрывают слова. Не называй наше терпение отказом: мы всё ещё ждём тебя.',
                zealots='Город не очистится одним рассветом. Мы возвращаемся на белую дорогу и снова зовём тебя стать её голосом.'}
            item:addPage(3,profile.name..'. '..words[g.character])
        end
        if intent then
            item:addPage(2,'Старшие собирают белую дорогу возле '..math.floor(intent.x)..', '..math.floor(intent.y)..
                '. Мы ещё проверяем путь. Припасы и опасность могут задержать сбор; это намерение, не обещание. Мы ждём твоего голоса.')
        end
        return item
    end
    local news=C.society.newsText
    function C.society.newsText(g,p)
        local text=news(g,p)..'\nНаш обычай: '..Rhythm.character(g).name..'.'
        if Rhythm.intent(g) then text=text..' Старшие готовят большую белую дорогу.' end
        if hour()<(g.stockAlertUntil or 0) then text=text..' В запасах недостача; хранители остаются у пункта. Мы не знаем, кто забрал припасы.' end
        return text
    end
end
if C.server then C.installRhythm() end
return Rhythm
