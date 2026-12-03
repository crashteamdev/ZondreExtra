if not isServer() then return end
require "GloomBox/WhiteChorShared"
local C=GloomBoxWhiteChor
local W={settings={groupCap=4,memberCap=50,speed=150,recruitHours=24,recruitBatch=3,rumorHours=18}}
C.world=W
local function hours() return getGameTime():getWorldAgeHours() end
local function graph() return ProjectALife and ProjectALife.RoadGraph end
local function distance(a,b) return C.distance(a,b) end
local function radio(text)
    getZomboidRadio():SendTransmission(0,0,99600,text,nil,"",0.9,0.9,0.9,-1,false)
end
function W.store()
    local d=ModData.getOrCreate("GloomBoxWhiteChorWorld_v1")
    d.groups=d.groups or {}; d.sequence=d.sequence or 0; d.memberSequence=d.memberSequence or 0
    d.history=d.history or {}; d.nextRumor=d.nextRumor or hours()+3
    return d
end
function W.note(g,kind,detail)
    local d=W.store()
    d.history[#d.history+1]={group=g.id,kind=kind,detail=detail,hour=hours()}
    while #d.history>40 do table.remove(d.history,1) end
end
function W.addMember(g,profile)
    if #g.members>=W.settings.memberCap then return false end
    local d=W.store(); d.memberSequence=d.memberSequence+1
    g.members[#g.members+1]={id="chor-person:"..d.memberSequence,profile=profile}
    return true
end
function W.capacity(g) return W.settings.memberCap end
function W.recruitProfile(g)
    local priests,cleansers=0,0
    for _,m in ipairs(g.members) do
        if m.profile=="gloombox_chor_preacher" then priests=priests+1 end
        if m.profile=="gloombox_chor_cleanser" then cleansers=cleansers+1 end
    end
    local n=#g.members+1
    return priests<math.ceil(n/12) and "gloombox_chor_preacher"
        or cleansers<math.ceil(n/7) and "gloombox_chor_cleanser" or "gloombox_chor_novice"
end
function W.loss(g,id,why)
    for i,m in ipairs(g.members) do
        if m.id==id then
            table.remove(g.members,i); g.losses=(g.losses or 0)+1
            g.morale=math.max(0,(g.morale or 1)-0.15)
            W.note(g,"loss",id..":"..why); return true
        end
    end
    return false
end
local function nearPlayers(p,players,r)
    for _,player in ipairs(players) do if distance(p,C.position(player))<r then return true end end
    return false
end
function W.hostiles()
    local A=ProjectALife; local result={}
    if not A.SquadLedger or not A.Relations then return result end
    for _,id in ipairs(A.SquadLedger.ids()) do
        local q=A.SquadLedger.peek(id)
        if q and q.state=="offline" and type(q.members)=="table" and #q.members>0
                and C.finite(q.x) and C.finite(q.y) then
            local ours={uid="chor-meta",factionId=C.faction}
            local theirs={uid=q.id,factionId=q.factionId}
            if A.Relations.hostile(theirs,ours) or A.Relations.hostile(ours,theirs) then
                result[#result+1]={x=q.x,y=q.y,z=0,id=q.id}
            end
        end
    end
    return result
end
local function danger(p,enemies)
    local n=math.huge
    for _,q in ipairs(enemies) do n=math.min(n,distance(p,q)) end
    return n
end
function W.plan(g,enemies)
    local G=graph(); if not G or not G.nearest or not G.route then return false end
    local from=G.nearest(g.x,g.y)
    if not from then return false end
    local choices={}
    for _,id in ipairs(G.towns or {}) do
        local n=G.nodes[id]
        if n and id~=g.town and danger(n,enemies)>=700 then
            local chain=G.route(from,id)
            if chain and #chain>0 then choices[#choices+1]={id=id,chain=chain} end
        end
    end
    if #choices==0 then g.state="rest"; g.untilHour=hours()+6; return false end
    local pick=choices[ZombRand(#choices)+1]
    g.route={}
    for _,id in ipairs(pick.chain) do
        local n=G.nodes[id]; g.route[#g.route+1]={x=n.x,y=n.y,z=0}
    end
    g.destination=pick.id; g.destinationName=G.displayName and G.displayName(pick.id) or pick.id
    g.leg=1; g.state="travel"; W.note(g,"route",g.destinationName)
    return true
end
function W.seed(players)
    local d,G=W.store(),graph()
    if #d.groups>0 or not G or #(G.towns or {})==0 then return end
    local towns={}; local first=players[1] and G.nearest(C.position(players[1]).x,C.position(players[1]).y,"town")
    if first then towns[#towns+1]=first end
    for _,id in ipairs(G.towns) do if id~=first then towns[#towns+1]=id end end
    local names={"Тихие ладони","Белая дорога","Последний рассвет"}
    for i=1,math.min(W.settings.groupCap,#towns) do
        local n=G.nodes[towns[i]]; d.sequence=d.sequence+1
        local g={id="chor-group:"..d.sequence,name=names[i],x=n.x,y=n.y,z=0,town=towns[i],
            members={},state="rest",untilHour=hours()+6+i*2,lastHour=hours(),nextRecruit=hours()+24,
            nextConflict=hours(),nextScene=hours()+1,morale=1,supplies=200,visits=0,losses=0,targetSize=50}
        for member=1,W.capacity(g) do W.addMember(g,W.recruitProfile(g)) end
        d.groups[#d.groups+1]=g; W.note(g,"founded",g.name)
    end
end
function W.travel(g,budget)
    while budget>0 and g.route and g.leg<=#g.route do
        local p=g.route[g.leg]; local len=distance(g,p)
        if len<=budget then g.x,g.y=p.x,p.y; budget=budget-len; g.leg=g.leg+1
        else g.x=g.x+(p.x-g.x)*budget/len; g.y=g.y+(p.y-g.y)*budget/len; budget=0 end
    end
    if not g.route or g.leg>#g.route then
        g.town=g.destination; g.state="rest"; g.untilHour=hours()+ZombRand(6,13); g.route=nil
        g.supplies=math.min(math.max(36,#g.members*6),g.supplies+math.max(12,#g.members*2)); W.note(g,"arrival",g.destinationName)
    end
end
function W.step(players)
    W.seed(players)
    if C.tales then C.tales.step() end
    local at=hours(); local enemies=W.hostiles(); local d=W.store()
    for _,g in ipairs(d.groups) do
        g.targetSize=W.capacity(g) -- migrate the target, never refill an existing roster
        if not g.populationPolicy then
            g.populationPolicy=2
            g.nextRecruit=math.min(g.nextRecruit or at+24,at+24)
        end
        local elapsed=math.max(0,math.min(24,at-(g.lastHour or at))); g.lastHour=at
        if not g.rendered then
            g.supplies=math.max(0,g.supplies-elapsed*0.15*#g.members)
            g.morale=math.max(0,math.min(1,g.morale+(g.state=="rest" and elapsed*0.03 or -elapsed*0.005)))
            if #g.members==0 then
                g.state="rest"; g.untilHour=at+6 -- new recruits, never restore dead identities
            elseif g.state=="travel" and g.supplies<math.max(6,#g.members) then
                g.state="rest"; g.untilHour=at+8; g.route=nil
                W.note(g,"rest","low supplies")
            elseif g.state=="travel" then W.travel(g,elapsed*W.settings.speed*(0.7+0.3*g.morale))
            elseif at>=(g.untilHour or 0) then
                if not (C.resupply and C.resupply.settled(g)) then
                    g.supplies=math.min(math.max(36,#g.members*6),g.supplies+math.max(12,#g.members*2))
                end
                W.plan(g,enemies)
            end
            if at>=g.nextRecruit then
                if W.demography then W.demography.recruit(g,at,enemies,players) else
                g.nextRecruit=at+W.settings.recruitHours
                for recruit=1,math.min(W.settings.recruitBatch,W.capacity(g)-#g.members) do
                    local p=W.recruitProfile(g)
                    W.addMember(g,p); W.note(g,"recruit",p)
                end
                end
            end
            if at>=g.nextConflict and not nearPlayers(g,players,250) and danger(g,enemies)<100 then
                g.nextConflict=at+12
                if #g.members>0 and ZombRand(100)<35 then
                    W.loss(g,g.members[ZombRand(#g.members)+1].id,"hostile_encounter")
                end
                W.plan(g,enemies) -- escape rather than conquer; foreign squads stay unchanged
            end
        end
    end
    if W.demography then W.demography.step(players,enemies) end
    if #players>0 and at>=d.nextRumor and #d.groups>0 then
        d.nextRumor=at+W.settings.rumorHours
        if C.stories then C.stories.rumor() end
        local g=d.groups[ZombRand(#d.groups)+1]
        if #g.members>0 then
            radio("Слух: «"..g.name.."», люди в белом ("..#g.members..
                "), замечены около "..math.floor(g.x)..", "..math.floor(g.y)..
                (g.state=="travel" and ". Идут к "..tostring(g.destinationName) or ". Остановились для обряда.")..
                " Сообщение может устареть.")
        end
    end
end
function W.select(players)
    if C.experience and C.experience.settings.enabled then
        for _,p in ipairs(C.experience.order(players,'procession')) do
            local best,range=nil,181
            for _,g in ipairs(W.store().groups) do
                if not g.rendered and #g.members>0 and hours()>=(g.nextScene or 0)
                    and (not C.tales or C.tales.canMeet(g)) then
                    local r=distance(g,C.position(p)); if r<range then best,range=g,r end
                end
            end
            if best then return best end
        end
        return nil
    end
    local best,range=nil,181
    for _,g in ipairs(W.store().groups) do
        if not g.rendered and #g.members>0 and hours()>=(g.nextScene or 0)
                and (not C.tales or C.tales.canMeet(g)) then
            for _,p in ipairs(players) do
                local r=distance(g,C.position(p)); if r<range then best,range=g,r end
            end
        end
    end
    return best
end
function W.bind(g,scene)
    local used={}; local map={}
    for _,uid in ipairs(scene.uids) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        local reunion=scene.story and scene.story.reunion
        if reunion and a and a.profileId==reunion.profile then
            assert(not used[reunion.id],"Duplicate returning voice")
            map[uid]=reunion.id; used[reunion.id]=true
        end
        for _,m in ipairs(g.members) do
            if not map[uid] and a and a.profileId==m.profile and not used[m.id] then map[uid]=m.id; used[m.id]=true; break end
        end
        assert(map[uid],"Persistent choir member binding failed")
    end
    g.rendered={scene=scene.id,bindings=map}; scene.groupId=g.id
end
function W.group(id)
    for _,g in ipairs(W.store().groups) do if g.id==id then return g end end
end
function W.capture(g)
    if not g or not g.rendered then return end
    for uid,id in pairs(g.rendered.bindings or {}) do
        local a=ProjectALife.ActorRegistry.peek(uid)
        local b=ProjectALife.Watchdog.bindings[uid]
        if (a and a.lifecycle=="dead") or (a and b and b.generation==a.generation and b.shell and b.shell:isDead()) then
            W.loss(g,id,"observed_death")
        end
    end
end
function W.finish(scene,reason)
    local g=W.group(scene.groupId); if not g then return end
    W.capture(g); g.rendered=nil; g.visits=g.visits+1; g.lastHour=hours()
    g.nextScene=hours()+ZombRand(14,27)
    if scene.story and scene.story.envoy then g.nextScene=hours()+2 end
    g.state="rest"; g.untilHour=hours()+3; g.route=nil
    -- Keep the real group's departure position, not the old distant waypoint.
    local departure=scene.departurePosition or (scene.route and scene.route[1])
    if departure then g.x,g.y=departure.x,departure.y end
    W.note(g,"departure",reason)
    if W.demography then W.demography.outcome(g,scene,reason) end
end
function W.recover()
    for _,g in ipairs(W.store().groups) do
        if g.rendered then
            W.capture(g); g.rendered=nil; g.lastHour=hours(); g.nextScene=hours()+3
            W.note(g,"restart","survivors retained; no fuse resumed")
        end
    end
end
require "GloomBox/WhiteChorDemography"
if C.installDemography then C.installDemography() end
return W
