-- Runs in both stock Lua (without next) and the game's unmodified Kahlua.
local base='mods/zondre-wandering-zombies/Contents/mods/ZondreWanderingZombies/42/media/lua/'
local function load(path)
    if loadTestFile then return loadTestFile(path,'') end
    return dofile(path)
end
local function withoutNext(fn)
    -- This direct-VM fixture must not leak its globals into the other suites.
    local saved={}
    for k,v in pairs(_G) do saved[k]=v end
    next=nil
    local ok,err=pcall(fn)
    local introduced={}
    for k in pairs(_G) do if saved[k]==nil then introduced[#introduced+1]=k end end
    for _,k in ipairs(introduced) do _G[k]=nil end
    for k,v in pairs(saved) do _G[k]=v end
    if not ok then error(err) end
end
local function boot()
    local world={now=100000,zombies={},messages={},paths={}}
    ZWZOrders=nil
    Events={OnTick={handlers={}},OnServerCommand={handlers={}}}
    for _,event in pairs(Events) do
        local handlers=event.handlers
        event.Add=function(fn) handlers[#handlers+1]=fn end
    end
    isClient=function() return true end
    isServer=function() return false end
    getTimestampMs=function() return world.now end
    getCell=function() return {getZombieList=function() return {
        size=function() return #world.zombies end,
        get=function(_,i) return world.zombies[i+1] end,
    } end} end
    SandboxVars={WanderingZombies={Hordes=true},ZondreHordes={ServerHordes=true}}
    sendClientCommand=function(module,command,args)
        world.messages[#world.messages+1]={module=module,command=command,args=args}
    end
    local loaded={}
    require=function(name)
        if not loaded[name] then
            loaded[name]=true
            load(base..'shared/'..name..'.lua')
        end
    end
    require('ZWZ_HordeOrders')
    -- Spy on the final engine path emitter, not on executor/order logic.
    wzDoPath=function(z,order) world.paths[#world.paths+1]={z=z,order=order} end
    load(base..'client/ZWZ_HordeExecutor.lua')
    function world:add(id,opts)
        opts=opts or {}
        local z={id=id,data=opts.data or {},remote=opts.remote,target=opts.target}
        z.getModData=function(self,...) assert(select('#',...)==0);return self.data end
        z.GetVariable=function() return '' end
        z.getOnlineID=function(self) return self.id end
        z.isRemoteZombie=function(self) return self.remote==true end
        z.isDead=function() return false end
        z.isExistInTheWorld=function() return true end
        z.getTarget=function(self) return self.target end
        z.getThumpTarget=function() return nil end
        z.getEatBodyTarget=function() return nil end
        z.getCurrentStateName=function() return 'ZombieIdle' end
        self.zombies[#self.zombies+1]=z
        return z
    end
    function world:tick(ms)
        self.now=self.now+(ms or 0)
        for _,fn in ipairs(Events.OnTick.handlers) do fn() end
    end
    function world:command(orders)
        for _,fn in ipairs(Events.OnServerCommand.handlers) do fn('ZondreHordes','orders',{o=orders}) end
    end
    return world
end

describe('native-compatible client executor',function()
    it('idle frames work when next is absent and send no empty reports',function()
        withoutNext(function()
            local w=boot()
            for _=1,120 do w:tick(16) end
            assert_eq(#w.messages,0)
        end)
    end)
    it('owned path orders are applied and released normally without next',function()
        withoutNext(function()
            local w=boot();local z=w:add(7)
            w:command({{i=7,k='p',x=1010,y=1000,z=0}})
            assert_true(zwzIsManaged(z));assert_eq(#w.paths,1)
            w:tick();w:command({{i=7,k='r'}})
            assert_false(zwzIsManaged(z));assert_eq(#w.messages,0)
        end)
    end)
    it('busy reports are deduplicated, drained and rate limited without next',function()
        withoutNext(function()
            local w=boot();w:add(7,{target={}});w:add(8,{target={}})
            w:command({{i=7,k='h'},{i=7,k='h'}});w:tick()
            assert_eq(#w.messages,1);assert_eq(#w.messages[1].args.ids,1)
            assert_eq(w.messages[1].args.ids[1],7)
            assert_eq(w.messages[1].module,'ZondreHordes');assert_eq(w.messages[1].command,'busy')
            w:command({{i=8,k='h'}});w:tick(499)
            assert_eq(#w.messages,1)
            w:tick(1);assert_eq(#w.messages,2);assert_eq(w.messages[2].args.ids[1],8)
            w:tick(500);assert_eq(#w.messages,2)
        end)
    end)
    it('managed zombies picking a target are released and reported',function()
        withoutNext(function()
            local w=boot();local z=w:add(7)
            w:command({{i=7,k='h'}});z.target={};w:tick()
            assert_false(zwzIsManaged(z));assert_eq(#w.messages,1)
            assert_eq(w.messages[1].args.ids[1],7)
        end)
    end)
    it('ownership handoff releases management without issuing a busy report',function()
        withoutNext(function()
            local w=boot();local z=w:add(7)
            w:command({{i=7,k='h'}});z.remote=true;w:tick()
            assert_false(zwzIsManaged(z));assert_eq(#w.messages,0)
            w:command({{i=7,k='p',x=1010,y=1000,z=0}})
            assert_eq(#w.paths,0)
        end)
    end)
    it('expired management is released without an empty report',function()
        withoutNext(function()
            local w=boot();local z=w:add(7)
            w:command({{i=7,k='h'}});w:tick(ZWZConfig.server.ManagedTtlMs)
            assert_false(zwzIsManaged(z));assert_eq(#w.messages,0)
        end)
    end)
    it('A-Life NPCs never receive paths or become managed',function()
        withoutNext(function()
            local w=boot();local npc=w:add(7,{data={ProjectALifeOwned=true}})
            w:command({{i=7,k='p',x=1010,y=1000,z=0}});w:tick()
            assert_false(zwzIsManaged(npc));assert_eq(#w.paths,0)
            assert_true(npc.data.ProjectALifeOwned)
            assert_eq(#w.messages,1)
        end)
    end)
    it('server list membership accepts mirrors without a legacy square using no second lookup',function()
        withoutNext(function()
            local w=boot();local z=w:add(7)
            isServer=function() return true end;isClient=function() return false end
            z.isExistInTheWorld=function() return false end
            z.getCurrentSquare=function() return {} end
            getCell=function() error('scanner must not re-read the cell list') end
            assert_true(wzIsValidZombie(z,true))
        end)
    end)
    it('server presence outside a scan accepts moving-square membership',function()
        withoutNext(function()
            local w=boot();local z=w:add(7)
            isServer=function() return true end;isClient=function() return false end
            z.isExistInTheWorld=function() return false end
            z.getCurrentSquare=function() return {getMovingObjects=function() return {
                contains=function(_,actor) return actor==z end,
            } end} end
            getCell=function() error('moving-square membership needs no cell lookup') end
            assert_true(wzIsValidZombie(z))
        end)
    end)
    it('server fallback needs live cell membership, not just a square',function()
        withoutNext(function()
            local w=boot();local z=w:add(7);local listed=true
            isServer=function() return true end;isClient=function() return false end
            z.getCurrentSquare=function() return {getMovingObjects=function() return nil end} end
            getCell=function() return {getZombieList=function() return {
                contains=function(_,actor) return listed and actor==z end,
            } end} end
            assert_true(wzIsValidZombie(z));listed=false
            local valid,reason=wzIsValidZombie(z)
            assert_false(valid);assert_eq(reason,'unloaded')
        end)
    end)
    it('server scan proof never bypasses unload, death or A-Life ownership',function()
        withoutNext(function()
            local w=boot();local z=w:add(7)
            isServer=function() return true end;isClient=function() return false end
            z.getCurrentSquare=function() return nil end
            local valid,reason=wzIsValidZombie(z,true)
            assert_false(valid);assert_eq(reason,'unloaded')
            z.getCurrentSquare=function() return {} end
            z.data.ProjectALifeOwned=true
            valid,reason=wzIsValidZombie(z,true)
            assert_false(valid);assert_eq(reason,'foreign')
            z.data.ProjectALifeOwned=nil;z.isDead=function() return true end
            valid,reason=wzIsValidZombie(z,true)
            assert_false(valid);assert_eq(reason,'dead')
        end)
    end)
    it('scan proof cannot make clients manage a remote or absent zombie',function()
        withoutNext(function()
            local w=boot();local z=w:add(7,{remote=true})
            local valid,reason=wzIsValidZombie(z,true)
            assert_false(valid);assert_eq(reason,'remote')
            z.remote=false;z.isExistInTheWorld=function() return false end
            valid,reason=wzIsValidZombie(z,true)
            assert_false(valid);assert_eq(reason,'unloaded')
            valid,reason=wzIsValidZombie(nil)
            assert_false(valid);assert_eq(reason,'missing')
        end)
    end)
end)
