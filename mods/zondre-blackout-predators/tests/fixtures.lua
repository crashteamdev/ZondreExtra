ProbeResults={}
require=function(k) if string.sub(k,1,4)=="BPE/" then return BPE end end
Events=setmetatable({},{__index=function(t,k)
    local e={handlers={}}
    e.Add=function(fn) table.insert(e.handlers,fn) end
    e.Remove=function() end
    rawset(t,k,e) return e
end})
ProbeWorld={hours=96,players={},modOrder={"PZTheMutants","blackoutpredators"}}
getClimateManager=nil
List=function(a) return {size=function() return #a end,get=function(_,i) return a[i+1] end} end
isServer=function() return true end
isClient=function() return false end
getGameTime=function() return {
    getWorldAgeHours=function() return ProbeWorld.hours end,
    getHour=function() return math.floor(ProbeWorld.hours%24) end,
    getTimeOfDay=function() return ProbeWorld.hours%24 end
} end
getTimestampMs=function() return 100000 end
getOnlinePlayers=function() return List(ProbeWorld.players) end
getActivatedMods=function() return List(ProbeWorld.modOrder) end
SandboxVars={BlackoutPredators={},BPE={}}
ZombRand=function(a,b) if b then return a end return 0 end
ModData={getOrCreate=function() return {} end}
ArrayList={new=function() return List({}) end}
instanceof=function(o,k) return o and o.kind==k end
local outfits={"BP_Volatile","Generic01","PZTheMutants_Husk","PZTheMutants_Leaper",
    "PZTheMutants_Puker","PZTheMutants_Skitter","PZTheMutants_Weeper","PZTheMutants_Wrecker"}
getAllOutfits=function() return List(outfits) end
getModFileReader=function(id,path)
    if id~="blackoutpredators" then return nil end
    local read=false
    return {readLine=function()
        if read then return nil end read=true
        return "<outfitManager><m_MaleOutfits><m_Name>BP_Volatile</m_Name></m_MaleOutfits><m_FemaleOutfits><m_Name>BP_Volatile</m_Name></m_FemaleOutfits></outfitManager>"
    end,close=function() end}
end
ProbeZombie=function(md,pid)
    local z={data=md or {},pid=pid or 0,vars={},dressCalls=0,kind="IsoZombie"}
    z.getModData=function(...)
        -- Java zero-argument instance getter: self only, not self + nil.
        assert(select('#', ...) == 1, 'getModData: expected 0 arguments')
        local self = ...
        return self.data
    end
    z.isDead=function() return false end
    z.isFemale=function() return false end
    z.isReanimatedPlayer=function() return false end
    z.isReanimatedForGrappleOnly=function(self) return self.grapple==true end
    z.getX=function() return 100 end z.getY=function() return 100 end z.getZ=function() return 0 end
    z.getOnlineID=function() return 42 end
    z.getPersistentOutfitID=function(self) return self.pid end
    z.getOutfitName=function(self) return self.outfit or "Generic01" end
    z.getVariableBoolean=function(self,k) return self.vars[k]==true end
    z.getVariableString=function(self,k) return tostring(self.vars[k] or "") end
    z.isRemoteZombie=function() return false end
    z.isUseless=function(self) return self.parked==true end
    z.setUseless=function(self,v) self.parked=v end
    z.setTarget=function(self,v) self.target=v end
    z.clearAggroList=function(self) self.aggroCleared=true end
    z.GetVariable=function(self,k) return self.vars[k] or "" end
    z.touchCount=0
    for _, method in ipairs({"setVariable", "clearVariable", "setHealth",
        "setDefaultState", "setPath2", "pathToLocationF", "pathToLocation",
        "removeFromWorld", "removeFromSquare", "setKnockedDown",
        "setStaggerBack", "setBumpType", "setBumpDone"}) do
        z[method]=function(self) self.touchCount=self.touchCount+1 end
    end
    z.setVariable=function(self,k,v) self.touchCount=self.touchCount+1 self.vars[k]=v end
    z.clearVariable=function(self,k) self.touchCount=self.touchCount+1 self.vars[k]=nil end
    z.setUseless=function(self,v) self.touchCount=self.touchCount+1 self.parked=v end
    z.setTarget=function(self,v) self.touchCount=self.touchCount+1 self.target=v end
    z.clearAggroList=function(self) self.touchCount=self.touchCount+1 self.aggroCleared=true end
    z.getItemVisuals=function() return List({}) end
    z.getCurrentSquare=function() return {getX=function() return 100 end,getY=function() return 100 end,getZ=function() return 0 end} end
    z.getSquare=z.getCurrentSquare
    z.dressInPersistentOutfit=function(self,name)
        self.dressCalls=self.dressCalls+1 self.outfit=name
        for i,n in ipairs(outfits) do if n==name then self.pid=(i-1)*65536+1 end end
    end
    return z
end
