local C,K,T=GloomBoxWhiteChor,GloomBoxWhiteChor.client,TEST
assert(K.install())
local a={uid="cult-client",generation=4,profileId="gloombox_chor_novice",factionId=C.faction,lifecycle="active",revision=1}
T.records[a.uid]=a
local shell=T.body(1000,1000)
ProjectALife.Watchdog.bindings[a.uid]={generation=4,shell=shell}
local d={protocol=1,uid=a.uid,generation=4,phase="surrender",target={x=1000,y=1000,z=0},sequence=1,leaseMs=15000}
K.receive(C.module,"directive",d)
ProjectALife.DecisionLoop.think(a.uid,T.time)
assert(T.pose=="surrender" and not T.regularThink)
d.sequence=2; d.phase="walk"; d.target={x=1010,y=1000,z=0}
K.receive(C.module,"directive",d); ProjectALife.DecisionLoop.think(a.uid,T.time)
assert(T.goal.x==1010 and T.pose==nil)
d.sequence=1; d.phase="surrender"; K.receive(C.module,"directive",d)
assert(K.directives[a.uid].phase=="walk") -- stale packet rejected
T.time=T.time+16000; ProjectALife.DecisionLoop.think(a.uid,T.time)
assert(ProjectALife.DecisionLoop.states[a.uid].intent=="white_chor_hold")
d.sequence=3; d.generation=3; d.phase="surrender"; K.receive(C.module,"directive",d)
ProjectALife.DecisionLoop.think(a.uid,T.time); assert(T.pose~= "surrender")
T.owns=false; T.pose="unchanged"; ProjectALife.DecisionLoop.think(a.uid,T.time); assert(T.pose=="unchanged")
T.owns=true
local normal={uid="regular",factionId="alife_riverside",generation=1,lifecycle="active"}
T.records[normal.uid]=normal; ProjectALife.DecisionLoop.think(normal.uid,T.time); assert(T.regularThink==1)
assert(not C.validDirective({protocol=1}))
-- Rescue menu is driven by fresh server state, not arbitrary nearby zombies.
function getSpecificPlayer() return T.player end
local menu={addOption=function(_,label,n,fn,uid,generation) if fn then T.option={label=label,fn=fn,uid=uid,generation=generation} end; return {} end,addSubMenu=function() end}
d.generation=4; d.sequence=4; d.target.x=1000; d.rescuable=true; d.phase="hold"
K.receive(C.module,"directive",d); K.menu(0,menu,{},false)
assert(T.option and T.option.uid==a.uid and T.option.generation==4)
T.option=nil; K.menu(0,menu,{},true); assert(not T.option)
T.time=T.time+16000; K.menu(0,menu,{},false); assert(not T.option)
-- Envoy/reunion use the same authoritative UID + generation, with no coordinates.
d.rescuable=false; d.envoy=true; d.sequence=5
K.receive(C.module,"directive",d); K.menu(0,menu,{},false)
assert(T.option and T.option.label=="Попросить перенести обряд")
d.envoy=false; d.reunion=true; d.sequence=6; T.option=nil
K.receive(C.module,"directive",d); K.menu(0,menu,{},false)
assert(T.option and T.option.label=="Пусть решит сам")
d.pace="teleport"; assert(not C.validDirective(d)); d.pace=nil
d.generation=4; d.sequence=4; d.target.x=0/0; assert(not C.validDirective(d))

-- Losing a walk directive after a previous hold must stop the native action once.
local function think() ProjectALife.DecisionLoop.think(a.uid,T.time) end
for _,reason in ipairs({'remove','expiry'}) do
    local order={protocol=C.protocol,uid=a.uid,generation=a.generation,phase='hold',
        target={x=1010,y=1000,z=0},sequence=7,leaseMs=15000}
    K.receive(C.module,'directive',order); think()
    order.phase='walk'; order.sequence=8
    K.receive(C.module,'directive',order); think()
    assert(K.walks[a.uid] and K.walks[a.uid].action.status=='running')
    local stops,cancels=T.stops,T.cancelled
    K.receive(C.module,'remove',{uid=a.uid,generation=a.generation-1}); think()
    assert(K.directives[a.uid] and T.stops==stops and T.cancelled==cancels)
    T.owns=false
    if reason=='remove' then
        K.receive(C.module,'remove',{uid=a.uid,generation=a.generation})
    else
        T.time=T.time+order.leaseMs+61000; K.tick()
    end
    think()
    assert(not K.directives[a.uid] and T.stops==stops and T.cancelled==cancels)
    T.owns=true; think()
    assert(T.stops==stops+1 and T.cancelled==cancels+1,reason..' must stop the walk when the client has authority')
    think()
    assert(T.stops==stops+1 and T.cancelled==cancels+1,'Holding must not cancel the same walk twice')
end
