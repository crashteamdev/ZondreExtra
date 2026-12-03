print=function() end
require=function() end
TEST={time=100000,hour=100,data={},messages={},zombies={},vehicles={},houses={},objects={},records={},retired={}}
local T=TEST
function T.list(v) return {size=function() return #v end,get=function(_,i) return v[i+1] end} end
function isClient() return T.client==true end
function isServer() return T.client~=true end
function getTimestampMs() return T.time end
function getGameTime() return {getWorldAgeHours=function() return T.hour end} end
function ZombRand(a,b) return b and a or 0 end
function ZombRandFloat(a,b) return (a+b)/2 end
function instanceof(o,t) return o.class==t end
ModData={getOrCreate=function(k) T.data[k]=T.data[k] or {}; return T.data[k] end}
Events={OnTick={Add=function() end},OnClientCommand={Add=function() end},OnServerCommand={Add=function() end}}
T.naturalFloor={hasModData=function() return false end,getSpriteName=function() return 'blends_natural_01_0' end}
T.square={isOutside=function() return not T.inside end,hasFloor=function() return true end,
    getBuilding=function() return nil end,
    getFloor=function() return T.floor or T.naturalFloor end,
    getPlayerBuiltFloor=function() return T.floor or T.naturalFloor end,getObjects=function() return T.list(T.objects) end}
function getCell() return {getGridSquare=function() return not T.unloaded and T.square or nil end,
    getZombieList=function() return T.list(T.zombies) end,
    getVehicles=function() return {toArray=function() return T.vehicles end} end} end
SafeHouse={getSafehouseList=function() return T.list(T.houses) end}
function T.body(x,y)
    return {md={},getX=function() return x end,getY=function() return y end,getZ=function() return 0 end,
        getModData=function(self) return self.md end,isDead=function() return false end,
        isGhostMode=function() return false end,getUsername=function() return "tester" end}
end
local bodyFactory=T.body
function T.body(x,y)
    local body=bodyFactory(x,y); body.getSquare=function() return T.square end
    return body
end
T.player=T.body(1000,1000)
function getOnlinePlayers() return T.list(T.noPlayers and {} or {T.player}) end
function sendServerCommand(...) T.messages[#T.messages+1]={...} end
function sendClientCommand(...) T.hello={...} end
-- Context submenus record their labels into the parent mock under 'Parent/Child'.
ISContextMenu={getNew=function(_,parent)
    return {addOption=function(_,label,...) local option=parent:addOption(label,...); return option end,
        addSubMenu=function() end}
end}
function getZomboidRadio() return {SendTransmission=function() T.radio=true end} end
function addSound() T.noise=(T.noise or 0)+1 end
function playServerSound() end
function instanceItem(item)
    local w={item=item}
    for _,key in ipairs({"ExplosionRange","ExplosionPower","FireRange","FireStartingChance","FireStartingEnergy",
        "SmokeRange","NoiseRange","ExplosionDuration","ExplosionTimer","SensorRange","RemoteControlID","CanBeRemote"}) do
        local field=key; w["set"..key]=function(self,value) self[field]=value end
    end
    function w:isInstantExplosion() return self.ExplosionTimer==0 and self.SensorRange==0 and self.CanBeRemote==false end
    T.weapon=w; return w
end
IsoTrap={new=function(weapon) return {place=function() T.blasts=(T.blasts or 0)+1 end} end}
ProjectALife={BehaviorSettings={combat={standardHealth=50}},BehaviorProfiles={overlayNames={"flee","panic","careful","talk"}},
    Health={onDamage=function() T.originalHit=true; return "hit-result" end},
    Reputation={playerKey=function(p) return p==T.player and "tester" or nil end},
    KillAttribution={resolve=function() return "player","tester",10,20,T.player end},
    Runtime={started=true},CustomFactionAuthority={},CustomProfileAuthority={},Watchdog={bindings={}},
    ActorRegistry={peek=function(uid) return T.records[uid] end,each=function(callback)
        for _,a in pairs(T.records) do callback(a) end end,setActivity=function() end},
    Executor={killDelegated=function(_,uid) T.killed=uid end,authorityFor=function() return T.owns~=false end},
    SpawnService={retire=function(uid) T.retired[#T.retired+1]=uid end},
    DebugService={spawnEncounter=function() return true end,watchGroup=function() return true end},
    Speech={say=function(_,line) T.line=line end},
    Movement={stop=function() T.stops=(T.stops or 0)+1 end,
        begin=function(_,_,target) T.goal=target; return {status="running"} end},
    Animations={clear=function() T.pose=nil end,apply=function(_,id) T.pose=id end},
    ActionLedger={cancelActor=function() T.cancelled=(T.cancelled or 0)+1 end},
    DecisionLoop={states={},think=function() T.regularThink=(T.regularThink or 0)+1 end}}
function ProjectALife.CustomFactionAuthority.upsert(_,text)
    local f=assert(ProjectALife.CustomFactions.parse(text)); assert(#f==1)
    return true
end
function ProjectALife.CustomProfileAuthority.upsert(id,text)
    assert(ProjectALife.CustomProfiles.validate(text,id,false)); return true
end
