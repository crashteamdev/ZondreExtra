if not isClient() or isServer() then return end
require "GloomBox/WhiteChorShared"
local C = GloomBoxWhiteChor
if C.client then return end
local K = { directives = {}, walks = {}, errors = 0 }
C.client = K
local function now() return getTimestampMs() end
local function cancel(actor, shell)
    local A = ProjectALife
    A.ActionLedger.cancelActor(actor.uid, actor.generation, "white_chor_directive")
    A.Movement.stop(shell)
    K.walks[actor.uid] = nil
    if K.fights then K.fights[actor.uid]=nil end
end
-- Long community replies: chat line first, vanilla modal text second, halo last.
function K.chatLine(text)
    if not ISChat or not ISChat.instance or type(ISChat.addLineInChat)~='function' then return false end
    local line='[Белый хор] '..text
    local message={getText=function() return line end,getTextWithPrefix=function() return line end,
        isServerAlert=function() return false end,isShowAuthor=function() return false end}
    -- Unknown ChatMessage getters answer nil instead of failing outright.
    setmetatable(message,{__index=function() return function() return nil end end})
    ISChat.addLineInChat(message,0)
    return true
end
function K.notice(text)
    if type(text)~='string' or text=='' then return end
    text=string.sub(text,1,2000)
    local ok,shown=pcall(K.chatLine,text)
    if ok and shown then return end
    local p=getSpecificPlayer(0)
    if ISModalRichText and ISModalRichText.new and getCore then
        local width=math.min(520,getCore():getScreenWidth()-40)
        local modal=ISModalRichText:new((getCore():getScreenWidth()-width)/2,getCore():getScreenHeight()/3,width,200,text,false)
        modal:initialise(); modal:addToUIManager(); return
    end
    if p and p.setHaloNote then p:setHaloNote(text) end
end
function K.receive(module, command, d)
    if module ~= C.module then return end
    if command == "notice" and type(d) == "table" and d.protocol == C.protocol then K.notice(d.text); return end
    if command == "remove" and type(d) == "table" and type(d.uid) == "string" then
        local prior = K.directives[d.uid]
        if prior and prior.generation == d.generation then K.directives[d.uid] = nil; K.walks[d.uid] = nil end
        return
    end
    if command ~= "directive" or not C.validDirective(d) then return end
    local prior = K.directives[d.uid]
    if prior and prior.generation == d.generation and d.sequence < prior.sequence then return end
    d = C.copy(d); d.expiresAt = now() + d.leaseMs
    K.directives[d.uid] = d
end
function K.control(actor, shell, at)
    local A, d = ProjectALife, K.directives[actor.uid]
    -- Identity and owner checks are essential during an A-Life ownership handoff.
    if not A.Executor.authorityFor(shell) then return end
    if d and d.generation ~= actor.generation then d = nil end
    local phase = d and at <= d.expiresAt and d.phase or "hold"
    if phase=='guard' and C.role(actor)=='guard' then K.guard(actor,shell,d,at); return end
    if K.fights and K.fights[actor.uid] then cancel(actor,shell) end
    local target = d and d.target or C.position(shell)
    local pace=d and d.pace or "walk"
    local walk = K.walks[actor.uid]
    if phase == "walk" and C.distance(C.position(shell), target) > 1.5 then
        if walk == nil or walk.generation ~= actor.generation or walk.action.status ~= "running"
                or C.distance(walk.target, target) > 2 or walk.pace~=pace then
            cancel(actor, shell)
            A.Animations.clear(shell)
            local action = A.Movement.begin(actor, shell, target,
                { pace=pace, doorsOnly=true, tolerance=1.2, timeoutMs=20000 })
            if action then K.walks[actor.uid] = { action=action, target=C.copy(target), generation=actor.generation,pace=pace } end
        end
        A.DecisionLoop.states[actor.uid] = {kind="idle",intent="white_chor_walk",cooldownUntilMs=at+1000}
    else
        if walk ~= nil or not K.held or K.held[actor.uid] ~= phase then cancel(actor, shell) end
        K.held = K.held or {}; K.held[actor.uid] = phase
        if phase == "surrender" then A.Animations.apply(shell, "surrender")
        else A.Animations.clear(shell) end
        if phase=='watch' and shell.faceLocationF then shell:faceLocationF(target.x,target.y) end
        A.DecisionLoop.states[actor.uid] = {kind="idle",intent="white_chor_"..phase,cooldownUntilMs=at+1000}
    end
    local activity = phase == "walk" and "moving" or "idle"
    if actor.activity ~= activity or actor.intent ~= "white_chor_"..phase then
        A.ActorRegistry.setActivity(actor.uid, actor.revision, activity, "white_chor_"..phase, true)
    end
end
function K.guard(actor,shell,d,at)
    local A=ProjectALife; local defense=d.defense; local anchor=defense.anchor
    local md=shell:getModData()
    if md.ProjectALifeAdminManaged==true then
        md.ProjectALifeLeashX=anchor.x; md.ProjectALifeLeashY=anchor.y; md.ProjectALifeLeashZ=0
        md.ProjectALifeLeashRadius=14; md.ProjectALifeAdminStationary=false
    end
    local target
    if defense.kind=='actor' then
        local a=A.ActorRegistry.peek(defense.uid); local b=A.Watchdog.bindings[defense.uid]
        if a and not C.role(a) and a.lifecycle=='active' and a.generation==defense.generation and b and b.generation==a.generation then target=b.shell end
    elseif defense.kind=='player' then
        local list=getOnlinePlayers()
        for i=0,list:size()-1 do local p=list:get(i); if p:getUsername()==defense.name then target=p; break end end
        if not target and type(getSpecificPlayer)=='function' then
            for i=0,3 do local p=getSpecificPlayer(i); if p and p:getUsername()==defense.name then target=p; break end end
        end
    elseif defense.kind=='zombie' then
        local list=getCell():getZombieList()
        for i=0,list:size()-1 do local z=list:get(i)
            if z:getOnlineID()==defense.onlineId and not z:getModData().ProjectALifeOwned and not z:getModData().ProjectALifeUID then target=z; break end
        end
    end
    if target and (target:isDead() or C.distance(C.position(target),anchor)>24 or C.distance(C.position(shell),anchor)>16
        or (target.isGhostMode and target:isGhostMode()) or not A.Combat or not A.TargetPolicy or not A.TargetPolicy.canAttack(target)) then target=nil end
    K.fights=K.fights or {}; local fight=K.fights[actor.uid]
    if fight and (fight.generation~=actor.generation or fight.target~=target or fight.action.status~='running'
        or (fight.anchor and C.distance(fight.anchor,anchor)>2)) then
        cancel(actor,shell); K.fights[actor.uid]=nil; fight=nil
    end
    if target then
        if not fight then
            cancel(actor,shell); A.Animations.clear(shell)
            -- Scoped native leash; normal AI never chooses a visitor as target.
            local fighter=C.copy(actor); fighter.memory=fighter.memory or {}
            fighter.memory.stance='defend'; fighter.memory.stanceAnchor=C.copy(anchor)
            fighter.memory.garrisonPost=C.copy(anchor); fighter.memory.holdPost=false
            fighter.memory.admin=fighter.memory.admin or {}; fighter.memory.admin.leash={x=anchor.x,y=anchor.y,z=0,radius=14}
            local action=A.Combat.begin(fighter,shell,target,{targetKind=defense.kind,timeoutMs=15000,mode='defend'})
            if action then K.fights[actor.uid]={target=target,action=action,generation=actor.generation,anchor=C.copy(anchor)} end
        end
        A.DecisionLoop.states[actor.uid]={kind='idle',intent='white_chor_defend',cooldownUntilMs=at+1000}
        return
    end
    -- The server may rotate a local patrol post, always inside the same native leash.
    local post=d.target and C.distance(d.target,anchor)<=10 and d.target or anchor
    local home=C.copy(d); home.phase=C.distance(C.position(shell),post)>2 and 'walk' or 'hold'
    home.target=C.copy(post); home.defense=nil
    local saved=K.directives[actor.uid]; K.directives[actor.uid]=home
    K.control(actor,shell,at); K.directives[actor.uid]=saved
end
function K.install()
    local A = ProjectALife
    if not A or not A.DecisionLoop or not A.Executor or not A.Movement
            or not A.Watchdog or not A.ActorRegistry or not A.Animations or not A.ActionLedger then return false end
    if K.installed then return true end
    local original = A.DecisionLoop.think
    K.originalThink = original
    A.DecisionLoop.think = function(uid, at)
        local actor = A.ActorRegistry.peek(uid)
        if not C.role(actor) or actor.lifecycle ~= "active" then return original(uid, at) end
        local binding = A.Watchdog.bindings[uid]
        if binding == nil or binding.generation ~= actor.generation or binding.shell == nil then return end
        local ok, err = pcall(K.control, actor, binding.shell, at)
        if not ok then
            K.errors = K.errors + 1
            if K.errors <= 3 then print("[WHITE-CHOR] client error: "..tostring(err)) end
            -- Fail closed: never fall back to suicidal NPCs' normal combat AI.
            pcall(cancel, actor, binding.shell)
        end
    end
    K.installed = true
    print("[WHITE-CHOR] client controller "..C.version.." ready")
    return true
end
local nextHello = 0
function K.tick()
    local at = now()
    K.install()
    if K.installed and at >= nextHello then
        nextHello = at + 10000
        sendClientCommand(C.module, "hello", { protocol=C.protocol })
        for uid, d in pairs(K.directives) do
            if at > d.expiresAt + 60000 then K.directives[uid] = nil; K.walks[uid] = nil end
        end
    end
end
Events.OnServerCommand.Add(K.receive)
Events.OnTick.Add(K.tick)
function K.rescue(playerNum,uid,generation)
    local player=getSpecificPlayer(playerNum)
    if player then sendClientCommand(player,C.module,"rescue",{protocol=C.protocol,uid=uid,generation=generation}) end
end
function K.choice(playerNum,uid,generation,choice)
    local player=getSpecificPlayer(playerNum)
    if player then sendClientCommand(player,C.module,"storyChoice",{protocol=C.protocol,uid=uid,generation=generation,choice=choice}) end
end
-- Client-side hint only; the server still validates the real item before acting.
function K.carries(inventory,key,depth)
    depth=depth or 0
    if not inventory or depth>3 or type(inventory.getItems)~='function' then return false end
    local items=inventory:getItems()
    for i=0,math.min(items:size(),256)-1 do
        local item=items:get(i); local md=item.getModData and item:getModData()
        if md and md[key] and not md[key..'Delivered'] and not md[key..'Cancelled'] then return true end
        if item.getInventory and K.carries(item:getInventory(),key,depth+1) then return true end
    end
    return false
end
function K.menu(playerNum,context,objects,test)
    if test then return end
    local p=getSpecificPlayer(playerNum)
    if not p or p:isDead() then return end
    -- All choir actions share one submenu, created only when something applies.
    local sub
    local function add(label,...)
        if not sub then
            local root=context:addOption('Белый хор',nil,nil)
            sub=ISContextMenu:getNew(context); context:addSubMenu(root,sub)
        end
        return sub:addOption(label,...)
    end
    local square=p:getSquare()
    if square and square:getBuilding() and p:getZ()==0 then
        add('Это моё жилище',playerNum,K.recruitmentCommand,'chorHome')
    end
    local inventory=p.getInventory and p:getInventory()
    local courier=K.carries(inventory,'WhiteChorCourier')
    local relic=K.carries(inventory,'WhiteChorRelic')
    local seen={}
    local function addBag(item)
        if not item or type(item.getModData)~='function' then return end
        local md=item:getModData()
        if md.WhiteChorShelter and not seen[md.WhiteChorShelter] then
            local site=md.WhiteChorShelter; seen[site]=true
            add('Попросить порцию из пункта помощи',playerNum,K.societyCommand,'aid',nil,nil,site)
            add('Попросить одежду из запаса',playerNum,K.societyCommand,'clothing',nil,nil,site)
            add('Передать припас или одежду общине',playerNum,K.societyCommand,'donate',nil,nil,site)
            add('Поручения, долги и утраченная тетрадь',playerNum,K.pactCommand,'status',nil,nil,site)
            if courier then
                add('Доставить курьерское письмо',playerNum,K.pactCommand,'deliver',nil,nil,site)
                add('Отказаться от текущего письма',playerNum,K.pactCommand,'cancelCourier',nil,nil,site)
            else
                add('Взять курьерское письмо',playerNum,K.pactCommand,'courier',nil,nil,site)
            end
            add('Попросить исполнить долг припасом',playerNum,K.pactCommand,'debt',nil,nil,site)
            if relic then
                add('Вернуть тетрадь первого голоса',playerNum,K.pactCommand,'relic',nil,nil,site)
                add('Обменять тетрадь на две порции помощи',playerNum,K.pactCommand,'relicTrade',nil,nil,site)
            end
        end
        if md.WhiteChorCache and not seen[md.WhiteChorCache] then
            seen[md.WhiteChorCache]=true
            add('Вернуть своё из тайника',playerNum,K.societyCommand,'recover',nil,nil,nil,md.WhiteChorCache)
            add('Вернуть вещи и разоблачить кражу',playerNum,K.societyCommand,'expose',nil,nil,nil,md.WhiteChorCache)
        end
    end
    -- Ground containers are not always included in the object list by vanilla menus.
    for _,object in ipairs(objects or {}) do if type(object.getItem)=='function' then addBag(object:getItem()) end end
    if square and type(square.getWorldObjects)=='function' then
        local ground=square:getWorldObjects()
        for i=0,ground:size()-1 do addBag(ground:get(i):getItem()) end
    end
    for uid,d in pairs(K.directives) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        local b=ProjectALife.Watchdog.bindings[uid]
        if now()<=d.expiresAt and a and C.role(a)
                and a.generation==d.generation and b and b.generation==a.generation and b.shell
                and not b.shell:isDead() and C.distance(C.position(p),C.position(b.shell))<=5 then
            if C.role(a)=='preacher' and d.recruitable==true then
                add('Попросить принять в хор',playerNum,K.recruitmentCommand,'chorJoin',uid,a.generation)
            end
            if d.canDiscuss==true then
                add('Расспросить об общине и пропавших вещах',playerNum,K.societyCommand,'news',uid,a.generation)
            end
            if d.canPact==true then
                add('Расспросить о поручениях и обещаниях',playerNum,K.pactCommand,'status',uid,a.generation)
                if C.role(a)=='guard' then
                    for _,offer in ipairs(d.tradeOffers or {}) do
                        if type(offer.id)=='string' and type(offer.name)=='string' then
                            local option=add('Обменять на '..offer.name)
                            local goods=ISContextMenu:getNew(sub); sub:addSubMenu(option,goods)
                            for _,recipe in ipairs({{'food','2 консервы'},{'materials','2 материала'},{'medical','2 медприпаса'}}) do
                                goods:addOption('Отдать '..recipe[2],playerNum,K.pactCommand,'trade',uid,a.generation,nil,offer.id,recipe[1])
                            end
                        end
                    end
                end
            end
            if d.canPersuade==true then
                add('Предложить уйти из общины',playerNum,K.societyCommand,'persuade',uid,a.generation)
            end
            if d.rescuable==true then
                add('Помочь сомневающемуся уйти',playerNum,K.rescue,uid,a.generation)
            end
            if d.envoy==true then
                add('Попросить перенести обряд',playerNum,K.choice,uid,a.generation,'relocate')
            elseif d.reunion==true then
                add('Защитить ушедшего',playerNum,K.choice,uid,a.generation,'protect')
                add('Пусть решит сам',playerNum,K.choice,uid,a.generation,'letDecide')
            end
        end
    end
end
function K.recruitmentCommand(playerNum,command,uid,generation)
    local p=getSpecificPlayer(playerNum)
    if p then sendClientCommand(p,C.module,command,{protocol=C.protocol,uid=uid,generation=generation}) end
end
function K.societyCommand(playerNum,action,uid,generation,siteId,cacheId)
    local p=getSpecificPlayer(playerNum)
    if p then sendClientCommand(p,C.module,'societyAction',{protocol=C.protocol,action=action,uid=uid,generation=generation,siteId=siteId,cacheId=cacheId}) end
end
function K.pactCommand(playerNum,action,uid,generation,siteId,itemId,payment)
    local p=getSpecificPlayer(playerNum)
    if p then sendClientCommand(p,C.module,'pactAction',{protocol=C.protocol,action=action,uid=uid,generation=generation,siteId=siteId,itemId=itemId,payment=payment}) end
end
if Events.OnFillWorldObjectContextMenu then Events.OnFillWorldObjectContextMenu.Add(K.menu) end
