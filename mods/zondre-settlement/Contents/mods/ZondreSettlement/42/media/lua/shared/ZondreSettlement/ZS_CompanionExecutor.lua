-- Runs only where A-Life owns the NPC brain; inference remains server-only.
require 'ZondreSettlement/ZS_Core'
require 'ZondreSettlement/ZS_State'
require 'ZondreSettlement/ZS_Net'
local Z=ZondreSettlement
local E={sessions={},reported={},safe={scout=true,scavenge=true,rest=true,heal=true,help_member=true,help_player=true}}
Z.CompanionExecutor=E
local function point(o) local x,y,z=Z.position(o); if x then return {x=x,y=y,z=math.floor(z or 0)} end end
local function close(a,b,r) return a and b and type(a.x)=='number' and type(a.y)=='number'
 and type(b.x)=='number' and type(b.y)=='number' and a.z==b.z and Z.dist2(a.x,a.y,b.x,b.y)<=r*r end
function E.valid(actor,shell,view,ctx)
 local p=view.contextPlan
 if not view.smart or not p or p.generation~=actor.generation or p.role~=view.role or view.directive
  or view.status~='active' or Z.State.striking(view) or Z.nowMs()>=p.untilMs then return nil end
 local owner=Z.playerByKey(p.owner); local op,here=point(owner),point(shell)
 if not owner or Z.ask(owner,'isDead') or not close(here,op,18) then return nil end
 if E.safe[p.action] and (ctx.threat or Z.ask(owner,'isRunning')==true or Z.ask(owner,'isSprinting')==true
  or not close(op,p.anchor,3)) then return nil end
 return p,owner,here,op
end
function E.finish(actor,p,result)
 if E.reported[actor.uid]==p.id then return end
 E.reported[actor.uid]=p.id
 Z.Net.toServer('contextDone',{uid=actor.uid,id=p.id,result=result})
end
function E.cancel(uid,generation)
 local s=E.sessions[uid]
 if s and s.plan and ProjectALife.Scavenging then ProjectALife.Scavenging.cancel(s.plan,'context_changed') end
 E.sessions[uid]=nil; E.reported[uid]=nil
end
local function idle(actor,ctx,why,ms)
 if ctx.setActivity then ctx.setActivity(actor,'idle',why) end
 return {kind='idle',intent=why,cooldownUntilMs=(ctx.now or Z.nowMs())+(ms or 500)}
end
function E.evaluate(actor,shell,ctx,view)
 local p,owner,here,op=E.valid(actor,shell,view,ctx)
 if not p then E.cancel(actor.uid,actor.generation); return nil end
 local s=E.sessions[actor.uid]
 if not s or s.id~=p.id then E.cancel(actor.uid,actor.generation); s={id=p.id,started=ctx.now or Z.nowMs()}; E.sessions[actor.uid]=s end
 if p.action=='close' or p.action=='space' or p.action=='cover' or p.action=='retreat' then
  local d=p.action=='close' and 1.2 or p.action=='space' and 4 or p.action=='retreat' and 5 or 2.5
  local dx,dy=here.x-op.x,here.y-op.y; local length=math.sqrt(dx*dx+dy*dy)
  if length<0.1 then local angle=(Z.hash(actor.uid)%360)*math.pi/180; dx,dy,length=math.cos(angle),math.sin(angle),1 end
  if p.action=='close' and length<=d+0.6 then return idle(actor,ctx,'context_close') end
  local angle=(Z.hash(actor.uid)%11-5)*0.08
  local ux,uy=dx/length,dy/length
  local target={x=op.x+(ux*math.cos(angle)-uy*math.sin(angle))*d,
   y=op.y+(ux*math.sin(angle)+uy*math.cos(angle))*d,z=op.z}
  if close(here,target,0.8) then return idle(actor,ctx,'context_'..p.action) end
  return ctx.startMovement and ctx.startMovement(actor,shell,target,'context_'..p.action,{pace='walk',doorsOnly=true,timeoutMs=6000})
 elseif p.action=='scavenge' then
  local scav=ProjectALife.Scavenging
  if not scav then E.finish(actor,p,'failed'); return nil end
  if not s.plan then
   local plan=scav.start(actor,shell,{radius=5,supplyRun=true})
   if not plan or not close({x=plan.target.x,y=plan.target.y,z=math.floor(plan.target.z or 0)},op,8) then
    if plan then scav.cancel(plan,'context_leash') end
    E.finish(actor,p,'failed'); return idle(actor,ctx,'context_search_empty')
   end
   s.plan=plan
  end
  if s.plan.status~='moving' then E.finish(actor,p,s.plan.status=='complete' and 'complete' or 'failed'); return idle(actor,ctx,'context_search_done') end
  return {kind='scavenging',intent='context_scavenge',plan=s.plan}
 elseif p.action=='scout' then
  if close(here,p.point,1.5) and (ctx.now or Z.nowMs())-s.started>=1500 then E.finish(actor,p,'complete'); return idle(actor,ctx,'context_room_checked') end
  return ctx.startMovement and ctx.startMovement(actor,shell,p.point,'context_scout',{pace='walk',doorsOnly=true,timeoutMs=6000})
 elseif p.action=='heal' then
  if not s.healing then
   local healing=ProjectALife.ModuleRegistry.get('healing')
   local state=healing and healing.evaluate(actor,shell,ctx)
   if not state then E.finish(actor,p,'failed'); return nil end
   s.healing=true; s.untilMs=state.cooldownUntilMs; return state
  end
  if (ctx.now or Z.nowMs())>=(s.untilMs or 0) then E.finish(actor,p,'complete') end
  return idle(actor,ctx,'context_dressing')
 elseif p.action=='help_member' or p.action=='help_player' then
  local target=p.action=='help_member' and Z.shellFor(p.targetUid) or owner
  local tp=point(target)
  if not close(tp,op,8) then E.finish(actor,p,'failed'); return nil end
  if not close(here,tp,2.2) then
   s.arrived=nil; return ctx.startMovement and ctx.startMovement(actor,shell,tp,'context_help',{doorsOnly=true,timeoutMs=6000})
  end
  s.arrived=s.arrived or (ctx.now or Z.nowMs())
  if (ctx.now or Z.nowMs())-s.arrived>=4000 then E.finish(actor,p,'complete') end
  return idle(actor,ctx,'context_offer_dressing')
 elseif p.action=='rest' then
  if (ctx.now or Z.nowMs())-s.started>=8000 then E.finish(actor,p,'complete') end
  return idle(actor,ctx,'context_rest')
 end
 return nil
end
function E.response(actor,shell,ctx)
 local view=Z.State.member(actor.uid)
 if not view then return nil end
 local p=E.valid(actor,shell,view,ctx)
 if p and p.action=='retreat' and ctx.threat and ctx.startRetreat then
  return ctx.startRetreat(actor,shell,ctx.threat,ctx.threatKind,ctx.now,'context_self_preservation')
 end
 return nil -- Native A-Life still owns engagement, fire, aim and emergency survival.
end
function E.register()
 local registry=ProjectALife and ProjectALife.ModuleRegistry
 if registry and not registry.get('zsContextResponse') then
  registry.register({id='zsContextResponse',kind='reaction',dispatch='response',priority=20,evaluate=E.response})
 end
end
return E
