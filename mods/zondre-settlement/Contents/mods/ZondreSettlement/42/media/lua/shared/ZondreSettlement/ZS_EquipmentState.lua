-- Small, generation-bound item replication. Only server-owned State supplies deltas.
require 'ZondreSettlement/ZS_Core'
require 'ProjectALife/Combat/ALifeWeapons'
local Z=ZondreSettlement
local E={seen={},generations={},adapters={}}
Z.EquipmentState=E
E.batchLimit=200 -- items in one handover (loose rounds are one item each)
function E.kind(item)
 if not item then return nil end
 if Z.ask(item,'IsWeapon')==true then return 'weapon' end
 local category=Z.ask(item,'getDisplayCategory') or Z.ask(item,'getCategory')
 if category=='Ammo' or category=='AmmoBox' or (ProjectALife.Weapons.ammoValue(item) or 0)>0 then return 'ammo' end
 if Z.ask(item,'getFullType')=='Base.Bandage' or Z.ask(item,'getFullType')=='Base.RippedSheets' then return 'dressing' end
end
function E.describe(item)
 local d={id=Z.ask(item,'getID'),type=Z.ask(item,'getFullType'),kind=E.kind(item),
  slot=ProjectALife.Weapons.slot(item),
  condition=Z.ask(item,'getCondition'),ammo=Z.ask(item,'getCurrentAmmoCount'),
  containsClip=Z.ask(item,'isContainsClip'),roundChambered=Z.ask(item,'isRoundChambered'),jammed=Z.ask(item,'isJammed')}
 local parts=Z.ask(item,'getAllWeaponParts')
 if parts then d.parts={}; for i=0,math.min(parts:size(),8)-1 do
  local part=parts:get(i); d.parts[#d.parts+1]={type=Z.ask(part,'getFullType'),condition=Z.ask(part,'getCondition')}
 end end
 return d
end
local function set(item,method,value)
 if value==nil then return true end
 local ok,fn=pcall(function() return item[method] end)
 if not ok or type(fn)~='function' then return false end
 return pcall(fn,item,value)
end
local function remember(key,receipt,id,kind)
 local seen=E.seen[key] or {receipts={},highest=0,items={},itemOrder={}}
 seen.receipts[receipt]=true; seen.highest=math.max(seen.highest,receipt)
 if not seen.items[id] then seen.itemOrder[#seen.itemOrder+1]=id end
 seen.items[id]=kind
 while #seen.itemOrder>512 do seen.items[table.remove(seen.itemOrder,1)]=nil end
 for old in pairs(seen.receipts) do if old<seen.highest-32 then seen.receipts[old]=nil end end
 E.seen[key]=seen
end
function E.slotFor(shell,item)
 if (tonumber(Z.ask(item,'getMaxAmmo')) or 0)<=0 then return 'primary' end
 local key=ProjectALife.Weapons.roundKey(item); local used={}
 local inv=Z.ask(shell,'getInventory'); local list=inv and Z.ask(inv,'getItems')
 if not list then return nil end
 for i=0,math.min(list:size(),512)-1 do
  local other=list:get(i); local slot=ProjectALife.Weapons.slot(other)
  if other~=item and E.kind(other)=='weapon' and (tonumber(Z.ask(other,'getMaxAmmo')) or 0)>0
   and (slot=='primary' or slot=='secondary') then
   local otherKey=ProjectALife.Weapons.roundKey(other)
   if used[slot]==nil then used[slot]=otherKey elseif used[slot]~=otherKey then used[slot]='mixed' end
  end
 end
 local data=Z.ask(shell,'getModData') or {}
 for _,slot in ipairs({'primary','secondary'}) do
  local reserve=data[slot=='primary' and 'ProjectALifePrimaryAmmoUnits' or 'ProjectALifeSecondaryAmmoUnits'] or 0
  if (key~=nil and used[slot]==key) or (used[slot]==nil and reserve==0) then return slot end
 end
 return nil -- Never turn another caliber's abstract reserve into free rounds.
end
function E.select(shell,item,requestedSlot)
 local data=Z.ask(shell,'getModData'); if type(data)~='table' then return false end
 local kind=E.kind(item)
 if kind=='weapon' then
  if Z.ask(item,'isAimedFirearm')==true or (tonumber(Z.ask(item,'getMaxAmmo')) or 0)>0 then
   data.ProjectALifeFirearmsAuthored=true
   pcall(function() shell:SetVariable('ALifeFirearmsAuthored','true') end)
  end
  data.ProjectALifeInfiniteAmmo=false
  pcall(function() shell:SetVariable('ALifeInfiniteAmmo','false') end)
  local slot=requestedSlot or ProjectALife.Weapons.slot(item) or E.slotFor(shell,item)
  if slot~='primary' and slot~='secondary' and slot~='melee' then return false end
  local md=Z.ask(item,'getModData'); if type(md)=='table' then md.ProjectALifeWeaponSlot=slot; md.ProjectALifeBreakOnDrop=false end
  return ProjectALife.Weapons.select(shell,item,slot)==true
 elseif kind=='ammo' then
  data.ProjectALifeInfiniteAmmo=false
  pcall(function() shell:SetVariable('ALifeInfiniteAmmo','false') end)
  if ProjectALife.Weapons.ensureReady then pcall(ProjectALife.Weapons.ensureReady,shell) end
 end
 return true
end
-- one described item of a delta; true once it is in the inventory (or gone, for remove)
local function applyItem(shell,inv,d,operation,readyAfterMs)
 if type(d)~='table' or type(d.type)~='string' or #d.type>128 or type(d.id)~='number' then return false end
 local item=Z.ask(inv,'getItemWithID',d.id)
 if operation=='remove' then
  if item then local ok=pcall(function() inv:Remove(item) end); if not ok then return false end end
  return true
 end
 if item and Z.ask(item,'getFullType')~=d.type then return false end
 local created=false
 if not item then
  if type(readyAfterMs)=='number' and Z.nowMs()<readyAfterMs then return false end -- Native full-item packet gets first chance.
  item=E.adapters.create and E.adapters.create(d.type) or (type(instanceItem)=='function' and instanceItem(d.type))
  if not item or E.kind(item)~=d.kind then return false end
  if not set(item,'setID',d.id) then return false end
  if not set(item,'setCondition',d.condition) or not set(item,'setCurrentAmmoCount',d.ammo)
   or not set(item,'setContainsClip',d.containsClip) or not set(item,'setRoundChambered',d.roundChambered)
   or not set(item,'setJammed',d.jammed) then return false end
  for _,part in ipairs(d.parts or {}) do
   local attachment=E.adapters.create and E.adapters.create(part.type) or (type(instanceItem)=='function' and instanceItem(part.type))
   if not attachment or not set(attachment,'setCondition',part.condition) then return false end
   local ok=pcall(function() item:attachWeaponPart(attachment,true) end); if not ok then return false end
  end
  local ok,added=pcall(function() return inv:AddItem(item) end)
  if not ok or added==nil then return false end
  created=true
  local md=Z.ask(item,'getModData'); if type(md)=='table' then md.ZSNetworkReplica=true end
 end
 local md=Z.ask(item,'getModData'); if type(md)=='table' then md.ProjectALifeScavenged=true end
 if not E.select(shell,item,d.slot) then if created then pcall(function() inv:Remove(item) end) end; return false end
 if ProjectALife.DeathInventory then pcall(ProjectALife.DeathInventory.add,shell,item) end
 return true
end
function E.apply(actor,shell,delta)
 if type(delta)~='table' or delta.generation~=actor.generation or type(delta.untilMs)~='number' or Z.nowMs()>=delta.untilMs then return false end
 local key=actor.uid..':'..actor.generation; local receipt=tonumber(delta.receipt)
 local seen=E.seen[key]
 if not receipt or receipt%1~=0 or (seen and (seen.receipts[receipt] or receipt<seen.highest-32)) then return false end
 local list=type(delta.items)=='table' and delta.items or {delta.item}
 if #list==0 or #list>256 then return false end
 local inv=Z.ask(shell,'getInventory'); if not inv then return false end
 -- every item or none counts: a retry finds the ones already placed by their ID
 for _,d in ipairs(list) do
  if not applyItem(shell,inv,d,delta.operation,delta.readyAfterMs) then return false end
 end
 for _,d in ipairs(list) do remember(key,receipt,d.id,d.type) end
 return true
end
function E.dedupe(actor,shell)
 local seen=E.seen[actor.uid..':'..actor.generation]; if not seen then return end
 local inv=Z.ask(shell,'getInventory'); local list=inv and Z.ask(inv,'getItems'); if not list then return end
 local found,remove={},{ }
 for i=0,math.min(list:size(),512)-1 do
  local item=list:get(i); local id=Z.ask(item,'getID')
  if id~=nil and seen.items[id] and seen.items[id]==Z.ask(item,'getFullType') then
   local old=found[id]
   if old then
    local oldData,newData=Z.ask(old,'getModData'),Z.ask(item,'getModData')
    local keep,drop=old,item
    if type(oldData)=='table' and oldData.ZSNetworkReplica and not (type(newData)=='table' and newData.ZSNetworkReplica) then keep,drop=item,old end
    local a,b=tonumber(Z.ask(keep,'getCurrentAmmoCount')),tonumber(Z.ask(drop,'getCurrentAmmoCount'))
    if a and b then set(keep,'setCurrentAmmoCount',math.min(a,b)) end
    a,b=tonumber(Z.ask(keep,'getCondition')),tonumber(Z.ask(drop,'getCondition'))
    if a and b then set(keep,'setCondition',math.min(a,b)) end
    remove[#remove+1]=drop; found[id]=keep
   else found[id]=item end
  end
 end
 for _,item in ipairs(remove) do
  local current=ProjectALife.Weapons.current(shell)
  inv:Remove(item)
  if current==item then E.select(shell,found[Z.ask(item,'getID')]) end
 end
end
function E.forget(uid)
 local prefix=uid..':'
 for k in pairs(E.seen) do if string.sub(k,1,#prefix)==prefix then E.seen[k]=nil end end
 E.generations[uid]=nil
end
function E.observe(actor,shell,view)
 local fresh=E.generations[actor.uid]~=actor.generation
 if fresh then E.forget(actor.uid); E.generations[actor.uid]=actor.generation end
 local policy=view.equipment or {}; local data=Z.ask(shell,'getModData')
 if type(data)=='table' then
  if policy.allowFirearms then data.ProjectALifeFirearmsAuthored=true; pcall(function() shell:SetVariable('ALifeFirearmsAuthored','true') end) end
  if policy.finiteAmmo then data.ProjectALifeInfiniteAmmo=false; pcall(function() shell:SetVariable('ALifeInfiniteAmmo','false') end) end
 end
 local selected=ProjectALife.Weapons.current(shell)
 if fresh and policy.preferredType and Z.ask(selected,'getFullType')~=policy.preferredType then
  local inv=Z.ask(shell,'getInventory'); local items=inv and Z.ask(inv,'getItems')
  if items then for i=0,math.min(items:size(),128)-1 do
   local item=items:get(i)
   local magazines=ProjectALife.MagazineState
   local ready=(tonumber(Z.ask(item,'getMaxAmmo')) or 0)<=0
    or (magazines and magazines.current and magazines.current(item)>0)
    or (magazines and magazines.canReload and magazines.canReload(shell,item))
   if Z.ask(item,'getFullType')==policy.preferredType and ready then E.select(shell,item); break end
  end end
 end
 for _,d in ipairs((view.equipment or {}).deltas or {}) do E.apply(actor,shell,d) end
 E.dedupe(actor,shell)
end
return E
