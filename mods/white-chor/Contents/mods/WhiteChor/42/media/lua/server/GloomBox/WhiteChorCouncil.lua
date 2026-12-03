if not isServer() then return end
require 'GloomBox/WhiteChorShared'
local C=GloomBoxWhiteChor
local Council={delegates={},nextTick=0,settings={gapHours=48,maxMs=600000,debateMs=90000}}
C.council=Council
local function hour() return getGameTime():getWorldAgeHours() end
local function now() return getTimestampMs() end
function Council.store()
    local d=C.pacts.store(); d.councils=d.councils or {sequence=0,journal={},nextHour=hour()+6}
    return d.councils
end
function Council.eligible(base)
    return base and base.ready and not C.rhythm.busy(base.group) and not C.caravans.keeps(base)
        and C.society.accessible(base.site)
end
function Council.preacher(base)
    for uid in pairs(base.bindings) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        local shell
        if a then local actor; actor,shell=C.pacts.body(uid,a.generation) end
        if a and C.role(a)=='preacher' and shell and C.distance(C.position(shell),base.site)<=12
            and C.experience.pathClear(C.position(shell),base.site,C.city.passable) then return a,shell end
    end
end
function Council.path(link)
    if type(link.path)~='table' or #link.path<2 or #link.path>481 or (link.untilHour or 0)<hour() then return end
    local out={}; for i=#link.path,1,-1 do out[#out+1]=C.copy(link.path[i]) end
    return out
end
function Council.start(host)
    if Council.active or C.server.scene or not Council.eligible(host) then return false end
    local a,shell=Council.preacher(host); if not a then return false end
    local entries={{uid=a.uid,generation=a.generation,base=host,memberId=host.bindings[a.uid],
        path={C.copy(host.site),C.copy(host.site)},index=1,reached=1}}
    local seen={[host.group.id]=true}
    for _,link in ipairs(C.city.store().links) do
        local guest=link.from==host.site.id and C.defense.active[link.to]
        if #entries<3 and Council.eligible(guest) and not seen[guest.group.id] and C.distance(host.site,guest.site)<=300 then
            local actor=Council.preacher(guest); local path=Council.path(link)
            if actor and path and C.distance(path[1],guest.site)<=1.5 and C.distance(path[#path],host.site)<=1.5 then
                entries[#entries+1]={uid=actor.uid,generation=actor.generation,base=guest,memberId=guest.bindings[actor.uid],
                    path=path,index=1,reached=1}
                seen[guest.group.id]=true
            end
        end
    end
    if #entries<2 then return false end
    local d=Council.store(); d.sequence=d.sequence+1
    local log={id='chor-council:'..d.sequence,state='assembling',host=host.site.id,hour=hour()}
    d.journal[#d.journal+1]=log; while #d.journal>32 do table.remove(d.journal,1) end
    Council.active={id=log.id,host=host,entries=entries,started=now(),state='assembling',log=log,aid=0}
    for _,e in ipairs(entries) do
        C.rhythm.character(e.base.group)
        Council.delegates[e.uid]=e
        if not C.caravans.leash({uid=e.uid,generation=e.generation},e.path[1]) then Council.abort('leash_failed'); return false end
    end
    d.nextHour=hour()+Council.settings.gapHours
    return true
end
function Council.retire(e)
    local a=ProjectALife.ActorRegistry.peek(e.uid)
    if a and a.generation==e.generation then
        C.world.capture(e.base.group)
        if a.lifecycle~='dead' then ProjectALife.SpawnService.retire(e.uid,'chor_council_unavailable') end
    end
    if e.base.bindings[e.uid]==e.memberId then e.base.bindings[e.uid]=nil end
    Council.delegates[e.uid]=nil; e.done=true
end
function Council.release(e)
    if not C.caravans.leash({uid=e.uid,generation=e.generation},e.base.site) then Council.retire(e); return end
    Council.delegates[e.uid]=nil; e.done=true
end
function Council.abort(reason)
    local c=Council.active; if not c then return end
    c.state='returning'; c.log.state='returning'; c.log.reason=reason
    for _,e in ipairs(c.entries) do
        e.returning=true; e.index=e.reached or 1
        C.caravans.leash({uid=e.uid,generation=e.generation},e.path[e.index])
    end
end
function Council.decide()
    local c=Council.active; local votes={supply=c.aid>0 and 3 or 0,security=0,ritual=0}
    for _,e in ipairs(c.entries) do
        local g=e.base.group
        local choice=(g.supplies or 0)<#g.members*2 and 'supply' or
            g.character=='helpers' and 'supply' or g.character=='zealots' and 'ritual' or 'security'
        votes[choice]=votes[choice]+1
    end
    local outcome=votes.supply>=votes.security and votes.supply>=votes.ritual and 'supply' or
        votes.security>=votes.ritual and 'security' or 'ritual'
    c.log.outcome=outcome
    for _,e in ipairs(c.entries) do
        local g=e.base.group
        if outcome=='supply' then
            g.councilQuietUntil=hour()+12
            for _,link in ipairs(C.city.store().links) do
                if link.from==e.base.site.id then C.background.enqueue('supply',g,link.from,link.to) end
            end
        elseif outcome=='security' then g.stockAlertUntil=math.max(g.stockAlertUntil or 0,hour()+8)
        else g.nextScene=math.min(g.nextScene or hour()+6,hour()+6) end
        C.world.note(g,'council_decision',c.id..':'..outcome)
    end
    Council.abort('debate_complete')
end
function Council.move(e)
    local a,shell=C.pacts.body(e.uid,e.generation)
    if not a or C.defense.active[e.base.site.id]~=e.base or e.base.site.status~='open' then
        Council.retire(e); if Council.active.state~='returning' then Council.abort('delegate_lost') end; return
    end
    local point=C.position(shell)
    if not C.city.passable(point) then Council.retire(e); return end
    local threat=C.defense.threat(e.base,shell,point)
    if threat and not e.returning then Council.abort('danger') end
    local target=e.path[e.index]
    if C.distance(point,target)>3 then return end
    if e.returning and e.index==1 then Council.release(e); return end
    if not e.returning then e.reached=e.index end
    if not e.returning and e.index==#e.path then e.arrived=true; return end
    local direction=e.returning and -1 or 1
    local nextIndex=math.max(1,math.min(#e.path,e.index+direction*6))
    local previous=target
    for i=e.index+direction,nextIndex,direction do
        local p=e.path[i]
        if not C.city.passable(p) or not C.experience.pathClear(previous,p,C.city.passable) then
            if e.returning then Council.retire(e) else Council.abort('blocked') end
            return
        end
        previous=p
    end
    e.index=nextIndex
    if not C.caravans.leash({uid=e.uid,generation=e.generation},e.path[e.index]) then Council.retire(e) end
end
function Council.tick()
    local c=Council.active; if not c then return end
    if now()-c.started>Council.settings.maxMs then
        for _,e in ipairs(c.entries) do if not e.done then Council.retire(e) end end
        c.log.state='interrupted'; c.log.reason='timeout'; Council.active=nil; return
    end
    local allArrived,allDone=true,true
    for _,e in ipairs(c.entries) do
        if not e.done then Council.move(e) end
        if not e.arrived or e.done then allArrived=false end
        if not e.done then allDone=false end
    end
    if c.state=='returning' and allDone then c.log.state='finished'; Council.active=nil; return end
    if c.state=='assembling' and allArrived then
        c.state='debating'; c.debateAt=now(); c.nextSpeech=now(); c.speaker=1; c.log.state='debating'
    end
    if c.state=='debating' then
        if now()>=c.nextSpeech and c.speaker<=#c.entries then
            local e=c.entries[c.speaker]; local _,shell=C.pacts.body(e.uid,e.generation)
            local lines={helpers='Сначала накормим живых. Пусть дорога несёт пищу, прежде чем нести очищение.',
                watchers='Наши дома слышны издалека. Нам нужны осторожность, свидетели и хранители у запасов.',
                zealots='Мы не можем вечно ждать сытости. Белая дорога должна вновь пройти по городу.'}
            if shell then ProjectALife.Speech.say(shell,lines[e.base.group.character] or lines.watchers,{earshot=35}) end
            c.speaker=c.speaker+1; c.nextSpeech=now()+20000
        end
        if now()-c.debateAt>=Council.settings.debateMs then Council.decide() end
    end
end
function Council.step(players)
    if now()<Council.nextTick then return end; Council.nextTick=now()+1000
    if not C.server.ready or not C.server.settings.enabled or #players==0 then
        if Council.active then
            for _,e in ipairs(Council.active.entries) do if not e.done then Council.retire(e) end end
            Council.active.log.state='interrupted'; Council.active.log.reason='inactive'; Council.active=nil
        end
        return
    end
    if Council.active then Council.tick(); return end
    local d=Council.store(); if hour()<d.nextHour or C.server.scene then return end
    d.nextHour=hour()+2
    for _,host in pairs(C.defense.active) do if Council.start(host) then return end end
end
function Council.recover()
    Council.active=nil; Council.delegates={}; Council.nextTick=0
    for _,log in ipairs(Council.store().journal) do
        if log.state=='assembling' or log.state=='debating' or log.state=='returning' then log.state='interrupted'; log.reason='restart' end
    end
end
function C.installCouncil()
    if Council.installed or not C.market or not C.market.installed then return end
    Council.installed=true
    local busy=C.rhythm.busy
    function C.rhythm.busy(g)
        if hour()<(g.councilQuietUntil or 0) then return 'council_supply_priority' end
        if Council.active then for _,e in ipairs(Council.active.entries) do if e.base.group.id==g.id then return 'council' end end end
        return busy(g)
    end
    local directive=C.server.directive
    function C.server.directive(actor,phase,target,player,pace,defense)
        local e=Council.delegates[actor.uid]
        if e and actor.generation==e.generation and not e.done then
            local p=e.path[e.index]; phase=e.arrived and not e.returning and 'hold' or 'walk'
            target=p; pace='walk'; defense=nil
        end
        return directive(actor,phase,target,player,pace,defense)
    end
    local anchor=C.caravans.anchor
    function C.caravans.anchor(uid) local e=Council.delegates[uid]; return e and e.path[e.index] or anchor(uid) end
    local donate=C.society.donate
    function C.society.donate(site,bag,g,p)
        local result=donate(site,bag,g,p)
        if result and Council.active and Council.active.host.site.id==site.id and Council.active.state=='debating' then Council.active.aid=Council.active.aid+1 end
        return result
    end
    local step=C.world.step
    function C.world.step(players)
        local ok,err=pcall(Council.step,players)
        if not ok then
            Council.nextTick=now()+10000; print('[WHITE-CHOR-COUNCIL] '..tostring(err))
            if Council.active then Council.abort('error') end
        end
        return step(players)
    end
    local recover=C.world.recover
    function C.world.recover(...) Council.recover(); return recover(...) end
end
if C.server then C.installCouncil() end
return Council
