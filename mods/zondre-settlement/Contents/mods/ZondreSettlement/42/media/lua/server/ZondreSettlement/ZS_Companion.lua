-- Server-only contextual reasoning. Laya never supplies coordinates or combat code.
if type(isClient)=='function' and isClient() then return end
require 'ZondreSettlement/ZS_Core'
local Z=ZondreSettlement
local C={pending={},due={},cursor=0,INTERVAL=30000,NEAR=18,LEASH=8,TTL=12000,adapters={}}
Z.Companion=C
local safeActs={scout=true,scavenge=true,heal=true,rest=true,help_member=true,help_player=true}
local function actor(m) return ProjectALife.ActorRegistry.peek(m.uid) end
local function pos(o) local x,y,z=Z.position(o); if x then return {x=x,y=y,z=math.floor(z or 0)} end end
local function near(a,b,r) return a and b and a.z==b.z and Z.dist2(a.x,a.y,b.x,b.y)<=r*r end
function C.clear(m,why)
 C.pending[m.uid]=nil; ZondreAI.cancel('context:'..m.uid)
 if m.contextPlan then
  local d=m.contextPlan.decision
  if d then ZondreAI.outcome({id=d.id,kind=d.kind,action=d.action,
   model_choice=d.model_choice,baseline=d.baseline,source=d.source,
   result=why=='completed' and 'completed' or (why=='failed' or why=='no_supplies') and 'failed' or 'interrupted',
   reason=why or 'cancelled'}) end
  m.contextLast={action=m.contextPlan.action,result=why or 'cancelled'}
  if why=='failed' or why=='no_supplies' then m.contextBackoff={action=m.contextPlan.action,untilMs=Z.nowMs()+90000} end
 end
 m.contextPlan=nil; Z.Ledger.touchMember(m.uid)
end
function C.start()
 C.pending,C.due={},{}
 for _,m in pairs(Z.Ledger.data().members) do if m.contextPlan then C.clear(m,'restart') end end
end
function C.eligible(m)
 return Z.Smart and Z.Smart.enabled and Z.enabled() and Z.Ledger.member(m.uid)==m and m.status=='active' and not m.run and not m.strike
  and not m.directive and not m.smartTask and not m.bite and (m.role=='idle' or m.role=='follow')
end
function C.bandage(shell)
 if not shell then return nil end
 local inv=Z.ask(shell,'getInventory')
 return inv and (Z.ask(inv,'getFirstTypeRecurse','Base.Bandage') or Z.ask(inv,'getFirstTypeRecurse','Base.RippedSheets'))
end
function C.observe(m)
 if C.adapters.observe then return C.adapters.observe(m) end
 if not C.eligible(m) then return nil end
 local r,shell=actor(m),Z.shellFor(m.uid); local here=pos(shell)
 if not r or r.lifecycle~='active' or not here or not Z.shellAlive(shell) then return nil end
 local home=Z.Ledger.settlement(m.sid); if not home then return nil end
 local owner,best
 for _,p in ipairs(Z.onlinePlayers()) do
  local pp=pos(p)
  if Z.Ledger.isOwner(home,p) and not Z.ask(p,'isDead') and near(here,pp,C.NEAR)
   and (m.role~='follow' or Z.ownerKey(p)==m.leader) then
   local d=Z.dist2(here.x,here.y,pp.x,pp.y)
   if not best or d<best then owner,best=p,d end
  end
 end
 if not owner then return nil end
 local ok,threat,_,kind=pcall(ProjectALife.Perception.findThreat,r,shell,'patrol')
 if not ok then return nil end
 local op=pos(owner); local damage=Z.ask(owner,'getBodyDamage')
 local playerHealth=damage and tonumber(Z.ask(damage,'getOverallBodyHealth')) or 100
 local c={owner=Z.ownerKey(owner),ownerPos=op,origin=here,generation=r.generation,role=m.role,
  threat=threat~=nil,threatKind=kind or 'unknown',health=Z.Work.healthShare(m),
  rest=tonumber((m.needs or {}).rest) or 80,playerHealth=playerHealth/100,hasBandage=C.bandage(shell)~=nil,
  atHome=Z.Territory.contains(home.rects,here.x,here.y,0),moving=Z.ask(owner,'isRunning')==true or Z.ask(owner,'isSprinting')==true}
 local health=ProjectALife.Health; local data=Z.ask(shell,'getModData')
 c.nativeWound=health and health.enabled==true and type(data)=='table' and health.wounded(data)==true or false
 local tp=threat and pos(threat); c.threatPos=tp
 c.otherFollowers,c.guardAvailable=0,0
 for _,other in ipairs(Z.Ledger.membersOf(m.sid)) do
  if other.uid~=m.uid and other.status=='active' and other.role=='follow' and other.leader==c.owner
   and not other.strike and not other.run and near(op,pos(Z.shellFor(other.uid)),C.NEAR) then
   c.otherFollowers=c.otherFollowers+1
   if not other.directive and Z.Work.healthShare(other)>=0.65 and not (other.contextPlan and safeActs[other.contextPlan.action]) then
    c.guardAvailable=c.guardAvailable+1
   end
  end
  if other.uid~=m.uid and other.status=='active' and not other.run and not other.strike
   and other.role~='quarantine' and near(here,pos(Z.shellFor(other.uid)),6) and Z.Work.healthShare(other)<0.8 then
   local bond=Z.Bonds.kindOf(m,other)
   local preference=Z.Bonds.close(bond) and 2 or bond=='rivals' and 0 or 1
   if not c.peer or preference>(c.peerPreference or -1) then
    c.peer=other.uid; c.peerHealth=Z.Work.healthShare(other); c.peerBond=bond or 'acquaintance'; c.peerPreference=preference
   end
  end
 end
 return c
end
function C.scout(c,m)
 if C.adapters.scout then return C.adapters.scout(c,m) end
 local get=type(getCell)=='function' and getCell(); if not get then return nil end
 for dx=-5,5 do for dy=-5,5 do
  if dx*dx+dy*dy<=25 then
   local x,y=math.floor(c.ownerPos.x)+dx,math.floor(c.ownerPos.y)+dy
   local sq=get:getGridSquare(x,y,c.ownerPos.z)
   local room=sq and Z.ask(sq,'getRoom')
   local point={x=x+0.5,y=y+0.5,z=c.ownerPos.z}
   local seen=false
   for _,v in ipairs(m.contextVisits or {}) do if Z.dist2(v.x,v.y,point.x,point.y)<9 and Z.hours()<(v.untilHours or 0) then seen=true end end
   if room and not seen and sq:hasFloor() and sq:isFree(false) and near(c.origin,point,C.LEASH) then return point end
  end
 end end
end
function C.choices(m,c)
 local choices={keep='Keep existing orders and ordinary A-Life safety; no detour.'}
 local plans={keep={action='keep'}}
 local function offer(a,text,extra)
  if m.contextBackoff and m.contextBackoff.action==a and Z.nowMs()<m.contextBackoff.untilMs then return end
  choices[a]=text; plans[a]=extra or {}; plans[a].action=a
 end
 offer('close','Stay close to the nearby owner; protect yourself with native A-Life combat.')
 offer('space','Give the owner space, especially in cramped rooms; stay in the same group.')
 offer('cover','Take a nearby protective position and let native A-Life handle threats; do not pursue far away.')
 if c.threat and c.health<0.75 then offer('retreat','Withdraw from the perceived threat, preserving your life and staying near the group.') end
 if not c.threat and not c.moving then
  if c.health<0.8 and c.hasBandage and c.nativeWound then offer('heal','Take a short safe pause to use native wound dressing with real supplies.') end
  if c.rest<40 then offer('rest','Pause briefly for recovery; resume if the owner moves away or danger appears.') end
  if c.hasBandage and c.health>=0.75 and c.peer and (m.role~='follow' or (c.guardAvailable or 0)>0) then
   offer('help_member','Bring a real dressing to a nearby wounded resident; do not commandeer their role.',{targetUid=c.peer})
  end
  if c.hasBandage and c.health>=0.75 and c.playerHealth<0.85 then
   offer('help_player','Offer a real dressing to the wounded owner and suggest a short treatment stop; do not magically heal.')
  end
  local canDetour=m.role~='follow' or (c.otherFollowers or 0)==0 or (c.guardAvailable or 0)>0
  if c.health>=0.8 and c.rest>=50 and c.playerHealth>=0.85 and canDetour then
   local point=C.scout(c,m)
   if point then offer('scout','Briefly inspect a nearby room, then resume previous orders. No door smashing or long trip.',{point=point}) end
   offer('scavenge','Make one small local supply search with native A-Life reservations and player-base exclusions. Return to previous orders.')
  end
 end
 return choices,plans
end
function C.valid(m,c)
 if not C.eligible(m) then return false end
 local fresh=C.observe(m)
 return fresh and fresh.owner==c.owner and fresh.generation==c.generation and fresh.role==c.role
  and fresh.threat==c.threat and near(fresh.ownerPos,c.ownerPos,3) and near(fresh.origin,c.origin,5)
end
function C.apply(m,c,plan,decision)
 if not C.valid(m,c) then return false end
 local _,fresh=C.choices(m,C.observe(m)); local offered=fresh[plan.action]
 if not offered or offered.targetUid~=plan.targetUid then return false end
 if plan.action=='keep' then C.clear(m,'ordinary'); return true end
 local now=Z.nowMs()
 m.contextPlan={id=Z.Ledger.nextId('context'),action=plan.action,generation=c.generation,role=c.role,
  owner=c.owner,anchor=Z.copy(c.ownerPos),point=Z.copy(offered.point),targetUid=offered.targetUid,
  issuedMs=now,untilMs=now+C.TTL,decision=Z.copy(decision)}
 m.contextLast={action=plan.action,result='selected'}
 if decision then ZondreAI.emit({phase='work',id=decision.id,kind=decision.kind,accepted=true,
  action=decision.action,model_choice=decision.model_choice,baseline=decision.baseline,source=decision.source}) end
 if plan.action=='heal' then Z.Sync.say(Z.shellFor(m.uid),'context_heal')
 elseif plan.action=='rest' then Z.Sync.say(Z.shellFor(m.uid),'context_rest') end
 Z.Ledger.touchMember(m.uid); return true
end
function C.consider(m,allow,board)
 if not C.eligible(m) then if m.contextPlan or C.pending[m.uid] then C.clear(m,'orders_changed') end; return false end
 local c=C.observe(m)
 if m.contextPlan then
  local p=m.contextPlan
  if not c or p.generation~=c.generation or p.owner~=c.owner or p.role~=m.role or Z.nowMs()>=p.untilMs
   or (safeActs[p.action] and (c.threat or c.moving or not near(c.ownerPos,p.anchor,3))) then C.clear(m,'situation_changed')
  else return true end
 end
 if not c then if C.pending[m.uid] then C.clear(m,'owner_unavailable') end; return false end
 if c.atHome and m.role=='idle' and not c.threat then return false end -- Home planner includes contextual offers.
 if C.pending[m.uid] then return true end
 if allow==false or Z.nowMs()<(C.due[m.uid] or 0) then return m.role=='follow' or not c.atHome end
 -- Urgent home work wins. Contextual passes never steal an accepted task or directive.
 if c.atHome and m.role~='follow' and board and board.offers[1] and board.offers[1].priority>=60 then return false end
 local choices,plans=C.choices(m,c); local token={}; C.pending[m.uid]=token; C.due[m.uid]=Z.nowMs()+C.INTERVAL
 local state=C.context(m,c)..Z.Mind.context(m)
 local submitted=ZondreAI.submit('settlement_context','context:'..m.uid,state,choices,function() return C.valid(m,c)==true end,
  function(action,info)
   if C.pending[m.uid]~=token then return false end
   C.pending[m.uid]=nil
   local decision=Z.Smart.decision(info,action,nil,'laya')
   return plans[action] and C.apply(m,c,plans[action],decision)==true
  end,function(why)
   if C.pending[m.uid]~=token then return end
   C.pending[m.uid]=nil; m.contextLast={action='keep',result=why}; Z.Ledger.touchMember(m.uid)
  end)
 if not submitted then C.pending[m.uid]=nil end
 return submitted or m.role=='follow' or not c.atHome
end
function C.context(m,c)
 local tr=m.traits or {}
 return 'Nearby owner context. Existing role='..m.role..'; own health='..Z.round(c.health*100)..'; energy='..Z.round(c.rest)
  ..'; owner observed health='..Z.round(c.playerHealth*100)..'; perceived threat='..tostring(c.threat)..'; threat kind='..c.threatKind
  ..'; owner moving='..tostring(c.moving)..'; real dressing available='..tostring(c.hasBandage)
  ..'; courage='..Z.round(tr.courage or 50)..'; sociability='..Z.round(tr.sociability or 50)..'; loyalty='..Z.round(m.loyalty or 50)
  ..'; regard for owner='..tostring((m.regard or {})[c.owner] or 0)
  ..'; injured nearby peer='..tostring(c.peer~=nil)..'; peer relationship='..tostring(c.peerBond or 'none')
  ..'; observed peer health='..tostring(c.peerHealth and Z.round(c.peerHealth*100) or 'unknown')
  ..'; other followers able to cover='..tostring(c.guardAvailable or 0)
  ..'; previous nearby action='..tostring(m.contextLast and m.contextLast.action or 'none')
  ..'; previous result='..tostring(m.contextLast and m.contextLast.result or 'none')..'.'
end
function C.done(m,id,result)
 local p=m.contextPlan
 if not p or p.id~=id then return false end
 local c=C.observe(m)
 if not c or c.generation~=p.generation or Z.nowMs()>=p.untilMs then C.clear(m,'stale'); return false end
 if safeActs[p.action] and (c.threat or c.moving or not near(c.ownerPos,p.anchor,3)) then C.clear(m,'situation_changed'); return false end
 if p.action=='scout' and (not near(c.origin,p.point,2) or Z.nowMs()-p.issuedMs<1500) then return false end
 if p.action=='help_member' or p.action=='help_player' then
  if Z.nowMs()-p.issuedMs<4000 then return false end
  local target=p.action=='help_member' and Z.shellFor(p.targetUid) or Z.playerByKey(p.owner)
  if not near(c.origin,pos(target),3) or not Z.Equipment.offerDressing(m,target) then C.clear(m,'no_supplies'); return false end
 end
 if p.action=='scout' and result=='complete' then
  m.contextVisits=m.contextVisits or {}; local row=Z.copy(p.point); row.untilHours=Z.hours()+24
  m.contextVisits[#m.contextVisits+1]=row; while #m.contextVisits>8 do table.remove(m.contextVisits,1) end
 end
 C.clear(m,result=='complete' and 'completed' or 'failed'); return true
end
function C.prune()
 for uid in pairs(C.due) do if not Z.Ledger.member(uid) then
  C.due[uid],C.pending[uid]=nil,nil; ZondreAI.cancel('context:'..uid)
 end end
end
return C
