if type(isClient)=='function' and isClient() then return end
require "ProjectALife/Combat/ALifeWeapons"
require 'ZondreSettlement/ZS_EquipmentState'
local Z=ZondreSettlement
local E={adapters={}}
Z.Equipment=E
function E.checkpoint(m,shell)
 local capture=ProjectALife.ShellState and ProjectALife.ShellState.capture
 if capture then
  local state=capture(shell)
  if state then m.shellState=Z.copy(state); Z.Members.updateRecord(m.uid,function(r) r.memory.shellState=Z.copy(state) end) end
 end
end
E.batchLimit=Z.EquipmentState.batchLimit
-- one receipt per handover; a handful of rounds is still a single delta
function E.record(m,shell,items,operation)
 if type(items)~='table' then items={items} end
 local r=ProjectALife.ActorRegistry.peek(m.uid)
 local e=m.equipment or {revision=0,deltas={}}
 e.revision=e.revision+1; e.deltas=e.deltas or {}
 local described={}
 for _,item in ipairs(items) do
  local kind=Z.EquipmentState.kind(item)
  if operation~='remove' and (kind=='weapon' or kind=='ammo') then e.finiteAmmo=true end
  if operation~='remove' and kind=='weapon' then
   e.preferredType=Z.ask(item,'getFullType')
   if Z.ask(item,'isAimedFirearm')==true or (tonumber(Z.ask(item,'getMaxAmmo')) or 0)>0 then e.allowFirearms=true end
  end
  described[#described+1]=Z.EquipmentState.describe(item)
 end
 local delta={receipt=e.revision,generation=r.generation,readyAfterMs=Z.nowMs()+1000,
  untilMs=Z.nowMs()+15000,item=described[1],operation=operation or 'add'}
 if #described>1 then delta.items=described end
 -- a replica is only applied within untilMs, an expired delta is dead weight in the state
 for i=#e.deltas,1,-1 do if (tonumber(e.deltas[i].untilMs) or 0)<=Z.nowMs() then table.remove(e.deltas,i) end end
 e.deltas[#e.deltas+1]=delta
 while #e.deltas>8 do table.remove(e.deltas,1) end
 m.equipment=e; E.checkpoint(m,shell); Z.Ledger.touchMember(m.uid)
end
-- Remove/add the SAME real item, with rollback before any replication/effect.
function E.move(item,target)
 local source=Z.ask(item,'getContainer'); if not source or not target or source==target then return false end
 local removed=false
 local ok,added=pcall(function()
  source:Remove(item); removed=true; return target:AddItem(item)
 end)
 if not ok or added==nil then
  if removed then pcall(function() target:Remove(item) end); pcall(function() source:AddItem(item) end) end
  return false
 end
 if Z.isMPServer() then
  if type(sendRemoveItemFromContainer)=='function' then pcall(sendRemoveItemFromContainer,source,item) end
  if type(sendAddItemToContainer)=='function' then pcall(sendAddItemToContainer,target,item) end
 end
 return true
end
-- the settler can take things right now: (member, shell) or (nil, reason)
local function receiver(player,uid,generation)
 local m=Z.Ledger.member(uid); local r=ProjectALife.ActorRegistry.peek(uid)
 if not m or not Z.Ledger.isOwner(Z.Ledger.settlement(m.sid),player) then return nil,'not_owner' end
 if m.status~='active' or m.strike or not r or r.lifecycle~='active' or r.generation~=generation then return nil,'unavailable' end
 local shell=Z.shellFor(uid); if not shell or not Z.shellAlive(shell) then return nil,'unavailable' end
 local talk=ProjectALife.Talk
 local runBusy=m.run and m.run.state~='idle' and m.run.state~='cooldown'
 if r.activity=='combat' or r.activity=='retreat' or r.activity=='scavenging' or runBusy or m.directive
  or (talk and type(talk.inCombat)=='function' and talk.inCombat(r)) then return nil,'equipment_busy' end
 local ok,threat=pcall(ProjectALife.Perception.findThreat,r,shell,'patrol')
 if not ok or threat then return nil,'equipment_busy' end
 local px,py,pz=Z.position(player); local sx,sy,sz=Z.position(shell)
 if not px or not sx or math.floor(pz or 0)~=math.floor(sz or 0) or Z.dist2(px,py,sx,sy)>Z.tuning.interactReach^2 then return nil,'too_far' end
 return m,shell
end
-- one item from the main inventory to the settler: item or (nil, reason)
local function handOne(shell,inv,target,itemId)
 local item=Z.ask(inv,'getItemWithID',itemId)
 if not item or Z.ask(item,'getContainer')~=inv or Z.ask(item,'isEquipped')==true then return nil,'no_item' end
 local kind=Z.EquipmentState.kind(item)
 if kind~='weapon' and kind~='ammo' then return nil,'invalid' end
 if kind=='weapon' and (tonumber(Z.ask(item,'getCondition')) or 0)<=0 then return nil,'broken_weapon' end
 local slot=kind=='weapon' and Z.EquipmentState.slotFor(shell,item) or nil
 if kind=='weapon' and not slot then return nil,'equipment_ammo_slots' end
 local previous=ProjectALife.Weapons.current(shell)
 if not E.move(item,target) then return nil,'equipment_failed' end
 local md=Z.ask(item,'getModData'); if type(md)=='table' then md.ProjectALifeScavenged=true end
 if not Z.EquipmentState.select(shell,item,slot) then
  E.move(item,inv)
  if previous then pcall(ProjectALife.Weapons.select,shell,previous,ProjectALife.Weapons.slot(previous)) end
  return nil,'equipment_failed'
 end
 if ProjectALife.DeathInventory then pcall(ProjectALife.DeathInventory.add,shell,item) end
 return item
end
-- itemIds: one id or a list (a stack of rounds); what cannot go is left with the player
function E.give(player,uid,itemIds,generation)
 local ids=type(itemIds)=='table' and itemIds or {itemIds}
 if #ids==0 or #ids>E.batchLimit then return false,'invalid' end
 local m,shell=receiver(player,uid,generation)
 if not m then return false,shell end
 local inv=player:getInventory()
 local target=Z.ask(shell,'getInventory'); if not inv or not target then return false,'unavailable' end
 local given,failed,seen={},nil,{}
 for _,id in ipairs(ids) do
  if not seen[id] then
   seen[id]=true
   local item,why=handOne(shell,inv,target,id)
   if item then given[#given+1]=item else failed=failed or why end
  end
 end
 if #given==0 then return false,failed or 'no_item' end
 E.record(m,shell,given)
 Z.Sync.say(shell,'equipment_thanks',nil,{face=player})
 return true,'equipment_given'
end
function E.offerDressing(m,target)
 local shell=Z.shellFor(m.uid); local item=Z.Companion.bandage(shell)
 if not item or not target or Z.ask(target,'isDead') then return false end
 local recipient=Z.uidOfShell(target); local other=recipient and Z.Ledger.member(recipient)
 if recipient and not other then return false end
 if other and (other.sid~=m.sid or other.status~='active' or other.strike or Z.Work.healthShare(other)>=0.85) then return false end
 local inv=Z.ask(target,'getInventory'); if not E.move(item,inv) then return false end
 local md=Z.ask(item,'getModData'); if type(md)=='table' then md.ProjectALifeScavenged=true end
 if other then E.record(other,target,item) end
 E.record(m,shell,item,'remove')
 Z.Sync.say(shell,'context_dressing')
 return true
end
return E
