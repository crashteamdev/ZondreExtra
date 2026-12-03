if not isServer() then return end
local C=GloomBoxWhiteChor
function C.installDemography()
    local W=C.world
    if not W or W.demography then return end
    local D={settings={initialPopulation=1000,groupCap=52,diasporaCap=40,cityReserve=12,populationCap=2000,foundingSize=10},nextTick=0}
    W.demography=D; W.settings.groupCap=D.settings.groupCap
    local function hour() return getGameTime():getWorldAgeHours() end
    local function nearby(g,players)
        for _,p in ipairs(players) do if C.distance(g,C.position(p))<250 then return true end end
        return false
    end
    function D.population()
        local n=0; for _,g in ipairs(W.store().groups) do n=n+#g.members end; return n
    end
    function D.canCreate(city)
        local groups=W.store().groups; local ordinary,colonies=0,0
        for _,g in ipairs(groups) do
            if g.cityColony then colonies=colonies+1 else ordinary=ordinary+1 end
        end
        return #groups<D.settings.groupCap and (city and colonies<D.settings.cityReserve
            or not city and ordinary<D.settings.diasporaCap)
    end
    local function init(g)
        g.targetSize=50; g.influence=g.influence or 0.55
        g.departures=g.departures or 0; g.foundedHour=g.foundedHour or hour()
        g.nextMortality=g.nextMortality or hour()+24
        g.nextFounding=g.nextFounding or hour()+72
    end
    function D.community(node,name,prepareOnly)
        local d=W.store(); local sequence=d.sequence+1
        local g={id='chor-group:'..sequence,name=name or ('White Choir '..sequence),
            x=node.x,y=node.y,z=0,town=node.id,members={},state='rest',untilHour=hour()+8,
            lastHour=hour(),nextRecruit=hour()+24,nextConflict=hour()+12,nextScene=hour()+6,
            morale=0.8,supplies=0,visits=0,losses=0,populationPolicy=2}
        init(g)
        if not prepareOnly then d.sequence=sequence; d.groups[#d.groups+1]=g end
        return g
    end
    function D.bootstrap(players)
        local d=W.store(); if d.demographyVersion then return true end
        local G=ProjectALife and ProjectALife.RoadGraph
        if not G or #(G.towns or {})==0 then return false end
        for _,g in ipairs(d.groups) do if g.rendered then return false end end
        local towns={}
        for _,id in ipairs(G.towns) do
            local p=G.nodes[id]
            if p and not nearby(p,players) then towns[#towns+1]={id=id,x=p.x,y=p.y,z=0} end
        end
        if #towns==0 then return false end
        local need=math.max(0,D.settings.initialPopulation-D.population())
        -- One authorised expansion: add new identities, never reset losses/old IDs.
        for _,g in ipairs(d.groups) do
            init(g)
            while need>0 and #g.members<50 do W.addMember(g,W.recruitProfile(g)); need=need-1 end
            g.supplies=math.max(g.supplies or 0,#g.members*4)
        end
        while need>0 and #d.groups<D.settings.groupCap do
            -- Greedy spatial spread; reuse a town only when all are represented.
            local best,score=nil,-1
            for _,p in ipairs(towns) do
                local nearest=math.huge
                for _,g in ipairs(d.groups) do nearest=math.min(nearest,C.distance(p,g)) end
                if nearest>score then best,score=p,nearest end
            end
            local g=D.community(best)
            for i=1,math.min(50,need) do W.addMember(g,W.recruitProfile(g)); need=need-1 end
            g.supplies=#g.members*4; W.note(g,'founded','initial diaspora')
        end
        d.demographyVersion=1; d.initialExpansionHour=hour()
        W.note(d.groups[1],'expansion','population='..D.population())
        print('[WHITE-CHOR-DEMOGRAPHY] bootstrap population='..D.population()..' groups='..#d.groups)
        return true
    end
    W.seed=D.bootstrap
    function D.recruit(g,at,enemies,players)
        init(g); g.nextRecruit=at+24
        if #g.members==0 or #g.members>=50 or D.population()>=D.settings.populationCap then return end
        if (g.supplies or 0)<#g.members or (g.morale or 0)<0.25 then return end
        local influence=math.max(0,math.min(1,g.influence))
        if ZombRand(100)>=35+influence*50 then return end
        local d=W.store(); d.recruitmentPools=d.recruitmentPools or {}
        local key=tostring(g.town or g.destination or 'wanderers')
        local pool=d.recruitmentPools[key] or {available=80,lastHour=at}
        local days=math.floor(math.max(0,at-pool.lastHour)/24)
        if days>0 then pool.available=math.min(120,pool.available+days*2); pool.lastHour=at end
        d.recruitmentPools[key]=pool
        local wanted=math.min(1+math.floor(influence*4),50-#g.members,pool.available,D.settings.populationCap-D.population())
        for i=1,wanted do
            W.addMember(g,W.recruitProfile(g)); pool.available=pool.available-1
            g.supplies=math.max(0,g.supplies-1)
        end
        if wanted>0 then
            g.influence=math.min(1,g.influence+wanted*0.002)
            W.note(g,'recruit',wanted..':local arrivals pool')
        end
    end
    function D.outcome(g,scene,reason)
        init(g)
        if reason=='rite_complete' then
            g.influence=math.min(1,g.influence+0.04)
            if scene.story and scene.story.rescued then g.influence=math.max(0,g.influence-0.08) end
        elseif reason=='leader_lost' then g.influence=math.max(0,g.influence-0.1) end
    end
    function D.found(g)
        local d=W.store()
        if not D.canCreate(false) or #g.members<45 or g.influence<0.6
            or g.supplies<#g.members*3 then return false end
        local chosen={}; local leader
        for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_preacher' then leader=m; break end end
        if not leader then return false end
        chosen[leader.id]=true
        local count=1
        for _,m in ipairs(g.members) do if count<D.settings.foundingSize and not chosen[m.id] then chosen[m.id]=true; count=count+1 end end
        local child=D.community({id=g.town,x=g.x,y=g.y},'White Choir daughter '..(d.sequence+1))
        local kept={}
        for _,m in ipairs(g.members) do
            if chosen[m.id] then child.members[#child.members+1]=m else kept[#kept+1]=m end
        end
        g.members=kept; child.supplies=#child.members*4; g.supplies=g.supplies-child.supplies
        child.influence=g.influence*0.8; child.doctrine=g.doctrine
        child.parentId=g.id; child.nextFounding=hour()+168
        W.note(g,'daughter',child.id); W.note(child,'founded','existing members from '..g.id)
        return true
    end
    function D.step(players,enemies)
        local at=hour(); if at<D.nextTick then return end; D.nextTick=at+0.25
        local d=W.store(); local extinct={}
        -- Work on the current length; newly founded groups wait for the next step.
        for i=1,#d.groups do
            local g=d.groups[i]; init(g)
            if not g.rendered and not nearby(g,players) then
                if at>=g.nextMortality then
                    g.nextMortality=at+24
                    if g.supplies>=#g.members*2 and g.morale>=0.5 then
                        g.influence=math.min(1,g.influence+0.02)
                    end
                    if #g.members>0 and g.supplies<#g.members and ZombRand(100)<25 then
                        W.loss(g,g.members[ZombRand(#g.members)+1].id,'starvation')
                        g.influence=math.max(0,g.influence-0.04)
                    end
                    if #g.members>0 and ZombRand(100)<10 then
                        for _,m in ipairs(g.members) do if m.profile=='gloombox_chor_cleanser' then
                            W.loss(g,m.id,'offline_rite'); break
                        end end
                    end
                    if #g.members>0 and g.morale<0.35 and ZombRand(100)<25 then
                        local m=table.remove(g.members,ZombRand(#g.members)+1)
                        g.departures=g.departures+1; g.influence=math.max(0,g.influence-0.03)
                        W.note(g,'departure_member',m.id..':disillusionment')
                    end
                end
                if at>=g.nextFounding then
                    g.nextFounding=at+24
                    if ZombRand(100)<20 then D.found(g) end
                end
                if #g.members==0 then extinct[#extinct+1]=i end
            end
        end
        d.extinctGroups=d.extinctGroups or {}
        for i=#extinct,1,-1 do
            local g=table.remove(d.groups,extinct[i])
            d.extinctGroups[#d.extinctGroups+1]={id=g.id,name=g.name,hour=at,losses=g.losses,departures=g.departures}
            while #d.extinctGroups>80 do table.remove(d.extinctGroups,1) end
        end
    end
    print('[WHITE-CHOR-DEMOGRAPHY] policy installed: initial=1000 soft target, hard limit=2000/52 groups (40 diaspora + 12 city)')
end
if C.world then C.installDemography() end
