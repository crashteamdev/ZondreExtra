local H=dofile('mods/zondre-settlement/tests/harness.lua')
if not H.alifePresent() then return end
local function identify(inv)
 inv.getItemWithID=function(b,id) for _,v in ipairs(b.items) do if v:getID()==id then return v end end end
 inv.getFirstTypeRecurse=function(b,kind) for _,v in ipairs(b.items) do if v:getFullType()==kind then return v end end end
 return inv
end
local function weapon(kind,ammo)
 local w=H.item(kind or 'Base.Pistol',{category='Weapon'})
 w.md={}
 w.condition,w.ammo,w.parts=8,ammo or 0,{}
 w.IsWeapon=function() return true end; w.isEquipped=function() return w.equipped==true end
 w.getCondition=function() return w.condition end; w.setCondition=function(_,v) w.condition=v end
 w.getCurrentAmmoCount=function() return w.ammo end; w.setCurrentAmmoCount=function(_,v) w.ammo=v end
 w.getMaxAmmo=function() return 15 end; w.isAimedFirearm=function() return true end
 w.setID=function(_,v) w.id=v end
 w.getAllWeaponParts=function() return H.javaList and H.javaList(w.parts) or nil end
 return w
end
local function base(on)
 local t=H.boot({mode='server',client=false,sandbox={SmartNPCEnabled=on~=false,BadActors=1}})
 t.owner=t.player('Owner',104,104); t.building(100,100,10,8)
 t.cmd(t.owner,'claimBuilding',{x=104,y=104,z=0}); t.s=t.ZS.Ledger.settlementOf(t.owner)
 t.ZS.Recruitment.adapters.hungry=function() return false end
 local uid,shell=t.npc({x=104,y=104,name='Bob'})
 t.ZS.Recruitment.candidate(t.owner,uid,true).regard=30
 t.ZS.Recruitment.ask(t.owner,t.record(uid),shell)
 t.m=t.ZS.Ledger.member(uid); t.shell=shell; t.m.arriving=false
 t.m.role='follow'; t.m.leader=t.ZS.ownerKey(t.owner); t.m.directive,t.m.bite,t.m.strike,t.m.run=nil,nil,nil,nil
 t.m.needs={rest=80,food=80,social=80}
 t.A.Perception.findThreat=function() return t.threat,nil,'zombie' end
 t.inv=identify(H.container({})); t.owner.getInventory=function() return t.inv end
 identify(shell.inventory)
 t.AI=t.env.ZondreAI; t.AI.write=function() return true end; t.AI.read=function() return nil end
 t.ZS.Companion.adapters.scout=function() return {x=106,y=104,z=0} end
 t.C,t.E=t.ZS.Companion,t.ZS.Equipment
 t.ZS.Ledger.touchMember(uid)
 function t.answer(action)
  t.C.consider(t.m,true)
  local i,job; for k,j in pairs(t.AI.slots) do if j.key=='context:'..t.m.uid then i,job=k,j end end
  assert_true(job~=nil,'submitted nearby request'); assert_true(job.choices[action]~=nil,'offered '..action)
  local keys,parts=t.ZS.keys(job.choices),{}
  for _,key in ipairs(keys) do parts[#parts+1]=key..'='..tostring(key==action and .95 or .05/(#keys-1)) end
  t.AI.read=function(slot) return slot==i and job.id..'\t'..action..'\t'..table.concat(parts,',')..'\tEND' or nil end
  t.AI.cursor=i-1; t.advanceMs(500); t.AI.tick()
 end
 return t
end
describe('nearby contextual cognition',function()
 it('uses Laya for followers without replacing follow orders',function()
  local t=base(); t.answer('space')
  assert_eq(t.m.role,'follow'); assert_eq(t.m.leader,'Owner'); assert_eq(t.m.contextPlan.action,'space')
  assert_eq(t.m.contextPlan.decision.kind,'settlement_context')
 end)
 it('links contextual completion and restart interruption to the same model decision',function()
  local t=base(); local events={}; t.AI.emit=function(e) events[#events+1]=e end
  t.answer('space'); local id=t.m.contextPlan.decision.id
  assert_true(t.C.done(t.m,t.m.contextPlan.id,'complete'))
  assert_eq(events[#events].phase,'outcome'); assert_eq(events[#events].id,id)
  assert_eq(events[#events].result,'completed')
  t.C.due[t.m.uid]=nil; t.answer('space'); t.ZS.Smart.start()
  assert_nil(t.m.contextPlan); assert_eq(events[#events].result,'interrupted')
  assert_eq(t.AI.metrics.outcome_completed,1); assert_eq(t.AI.metrics.outcome_interrupted,1)
 end)
 it('uses Laya for a free resident outside home near an owner',function()
  local t=base(); t.m.role='idle'; t.owner.x,t.shell.x=130,130
  t.answer('close'); assert_eq(t.m.role,'idle'); assert_eq(t.m.contextPlan.action,'close')
 end)
 it('does not let proximity steal guard, rest or scavenger orders',function()
  local t=base()
  for _,role in ipairs({'guard','rest','scavenger','quarantine'}) do t.m.role=role; assert_false(t.C.eligible(t.m)) end
 end)
 it('disabled smart mode has no contextual inference',function()
  local t=base(false); assert_false(t.C.consider(t.m,true)); assert_eq(t.AI.metrics.submitted,0)
 end)
 it('does not infer across floors or about a stranger',function()
  local t=base(); t.owner.z=1; assert_nil(t.C.observe(t.m))
  t.owner.z=0; t.m.leader='not-owner'; assert_nil(t.C.observe(t.m))
 end)
 it('danger removes detours, but allows contextual withdrawal for a wounded follower',function()
  local t=base(); t.threat=t.shell; t.m.shellState={health=50,maximumHealth=100}
  local c=t.C.observe(t.m); local choices=t.C.choices(t.m,c)
  assert_nil(choices.scout); assert_nil(choices.scavenge); assert_nil(choices.help_player); assert_true(choices.retreat~=nil)
 end)
 it('moving owner suppresses autonomous room search and pauses',function()
  local t=base(); t.owner.isRunning=function() return true end
  local choices=t.C.choices(t.m,t.C.observe(t.m)); assert_nil(choices.scout); assert_nil(choices.rest)
 end)
 it('cancels an accepted detour when danger appears and keeps follow',function()
  local t=base(); t.answer('scout'); t.threat=t.shell; t.C.consider(t.m,false)
  assert_nil(t.m.contextPlan); assert_eq(t.m.role,'follow')
 end)
 it('rejects an old reply after generation or leader movement changes',function()
  local t=base(); local c=t.C.observe(t.m); local _,plans=t.C.choices(t.m,c)
  t.owner.x=109; assert_false(t.C.apply(t.m,c,plans.close)); assert_nil(t.m.contextPlan)
  t.owner.x=104; t.record(t.m.uid).generation=2; assert_false(t.C.apply(t.m,c,plans.close))
 end)
 it('player orders immediately cancel contextual reasoning and accepted actions',function()
  local t=base(); t.answer('space'); t.ZS.Members.setRole(t.m,'guard',{})
  assert_nil(t.m.contextPlan); assert_nil(t.C.pending[t.m.uid]); assert_eq(t.m.role,'guard')
 end)
 it('context plans expire and are not resurrected on restart',function()
  local t=base(); t.answer('cover'); t.advanceMs(13000); t.C.consider(t.m,false)
  assert_nil(t.m.contextPlan); t.m.contextPlan={id='stale'}; t.ZS.Smart.start(); assert_nil(t.m.contextPlan)
 end)
 it('room inspection needs physical arrival and elapsed time',function()
  local t=base(); t.answer('scout'); local id=t.m.contextPlan.id
  assert_false(t.C.done(t.m,id,'complete')); t.shell.x=106; t.advanceMs(2000)
  assert_true(t.C.done(t.m,id,'complete')); assert_eq(#t.m.contextVisits,1)
  assert_false(t.C.done(t.m,id,'complete'))
 end)
 it('native retreat gets the current perceived threat, not a model supplied target',function()
  local t=base(); t.threat=t.shell; t.m.shellState={health=50,maximumHealth=100}; t.answer('retreat')
  local view=t.ZS.Ledger.publicMember(t.m); t.ZS.State.members=t.ZS.State.members or {}
  t.ZS.Ledger.rebuildState()
  local called=false
  local state=t.ZS.CompanionExecutor.response(t.record(t.m.uid),t.shell,{now=t.ZS.nowMs(),threat=t.threat,threatKind='zombie',
   startRetreat=function(_,_,target) called=true; assert_eq(target,t.threat); return {kind='retreat'} end})
  assert_true(called); assert_eq(state.kind,'retreat')
 end)
 it('self care and actual supplies gate helping choices',function()
  local t=base(); t.owner.getBodyDamage=function() return {getOverallBodyHealth=function() return 50 end} end
  local c=t.C.observe(t.m); assert_nil(t.C.choices(t.m,c).help_player)
  t.shell.inventory:AddItem(H.item('Base.Bandage')); c=t.C.observe(t.m)
  assert_true(t.C.choices(t.m,c).help_player~=nil)
  t.m.shellState={health=50,maximumHealth=100}; assert_nil(t.C.choices(t.m,t.C.observe(t.m)).help_player)
 end)
 it('the last follower available to cover cannot leave on a detour with a group',function()
  local t=base(); local c=t.C.observe(t.m); c.otherFollowers=2; c.guardAvailable=0
  local choices=t.C.choices(t.m,c); assert_nil(choices.scout); assert_nil(choices.scavenge)
  c.guardAvailable=1; assert_true(t.C.choices(t.m,c).scout~=nil)
 end)
 it('a failed local search backs off and reports the actual failure',function()
  local t=base(); t.answer('scavenge'); t.C.done(t.m,t.m.contextPlan.id,'failed')
  assert_eq(t.m.contextLast.result,'failed'); assert_nil(t.C.choices(t.m,t.C.observe(t.m)).scavenge)
 end)
 it('does not apply a model reply to a removed member',function()
  local t=base(); local c=t.C.observe(t.m); local _,plans=t.C.choices(t.m,c)
  t.ZS.Ledger.removeMember(t.m.uid,'left'); assert_false(t.C.apply(t.m,c,plans.cover))
 end)
end)
describe('real equipment transfer',function()
 it('transfers the same loaded weapon, selects it and keeps condition and ammunition',function()
  local t=base(); local w=weapon('Base.Pistol',7); t.inv:AddItem(w)
  assert_true(t.E.give(t.owner,t.m.uid,w.id,1))
  assert_nil(t.inv:getItemWithID(w.id)); assert_eq(t.shell.inventory:getItemWithID(w.id),w)
  assert_eq(w.condition,8); assert_eq(w.ammo,7); assert_eq(t.A.Weapons.current(t.shell),w)
  assert_eq(t.shell:getModData().ProjectALifeInfiniteAmmo,false)
 end)
 it('replaying a transfer cannot duplicate an item',function()
  local t=base(); local w=weapon(); t.inv:AddItem(w)
  assert_true(t.E.give(t.owner,t.m.uid,w.id,1)); assert_false(t.E.give(t.owner,t.m.uid,w.id,1))
  assert_eq(#t.shell.inventory.items,1)
 end)
 it('rejects wrong owner, different floor, stale generation, equipped and broken weapons',function()
  local t=base(); local w=weapon(); t.inv:AddItem(w); local stranger=t.player('stranger',104,104)
  assert_false(t.E.give(stranger,t.m.uid,w.id,1)); t.owner.z=1; assert_false(t.E.give(t.owner,t.m.uid,w.id,1))
  t.owner.z=0; assert_false(t.E.give(t.owner,t.m.uid,w.id,2))
  w.equipped=true; assert_false(t.E.give(t.owner,t.m.uid,w.id,1)); w.equipped=false
  w.condition=0; assert_false(t.E.give(t.owner,t.m.uid,w.id,1)); assert_eq(t.inv:getItemWithID(w.id),w)
 end)
 it('failed destination insertion restores the original item',function()
  local t=base(); local w=weapon(); t.inv:AddItem(w)
  t.shell.inventory.AddItem=function() error('full') end
  assert_false(t.E.give(t.owner,t.m.uid,w.id,1)); assert_eq(t.inv:getItemWithID(w.id),w)
 end)
 it('ammunition moves as an actual inventory item, without adding fictional reserve',function()
  local t=base(); local ammo=H.item('Base.Bullets9mm',{category='Ammo'}); ammo.md={}; ammo.isEquipped=function() return false end
  t.inv:AddItem(ammo); assert_true(t.E.give(t.owner,t.m.uid,ammo.id,1))
  assert_eq(t.shell.inventory:getItemWithID(ammo.id),ammo); assert_nil(t.inv:getItemWithID(ammo.id))
 end)
 it('hands a real dressing to the owner, without magically restoring health',function()
  local t=base(); local b=H.item('Base.Bandage'); b.md={}; t.shell.inventory:AddItem(b)
  assert_true(t.E.offerDressing(t.m,t.owner)); assert_eq(t.inv:getItemWithID(b.id),b)
  assert_nil(t.shell.inventory:getItemWithID(b.id)); assert_false(t.E.offerDressing(t.m,t.owner))
 end)
 it('client item receipt applies once and rejects stale generation',function()
  local t=base(); local w=weapon('Base.Pistol',5); t.inv:AddItem(w); t.E.give(t.owner,t.m.uid,w.id,1)
  local delta=t.m.equipment.deltas[1]; local inv=identify(H.container({})); local other=t.shell
  other.inventory=inv
  t.ZS.EquipmentState.adapters.create=function(kind) return weapon(kind) end
  assert_false(t.ZS.EquipmentState.apply(t.record(t.m.uid),other,delta)); assert_eq(#inv.items,0)
  t.advanceMs(1100)
  assert_true(t.ZS.EquipmentState.apply(t.record(t.m.uid),other,delta))
  assert_eq(inv.items[1]:getID(),w.id); assert_eq(inv.items[1].ammo,5)
  assert_false(t.ZS.EquipmentState.apply(t.record(t.m.uid),other,delta)); assert_eq(#inv.items,1)
  local stale=t.ZS.copy(delta); stale.receipt=2; stale.generation=2
  assert_false(t.ZS.EquipmentState.apply(t.record(t.m.uid),other,stale))
 end)
 it('rematerialization reselects an existing donated weapon without creating items or infinite ammo',function()
  local t=base(); local w=weapon('Base.Pistol',6); t.inv:AddItem(w); t.E.give(t.owner,t.m.uid,w.id,1)
  t.record(t.m.uid).generation=2; t.shell:getModData().ProjectALifeFirearmsAuthored=false
  t.shell:getModData().ProjectALifeInfiniteAmmo=true
  t.ZS.EquipmentState.observe(t.record(t.m.uid),t.shell,t.ZS.Ledger.publicMember(t.m))
  assert_eq(#t.shell.inventory.items,1); assert_eq(t.A.Weapons.current(t.shell),w)
  assert_eq(t.shell:getModData().ProjectALifeInfiniteAmmo,false); assert_eq(w.ammo,6)
 end)
 it('rejects an equipment handover during a perceived fight without removing the item',function()
  local t=base(); local w=weapon(); t.inv:AddItem(w); t.threat=t.shell
  assert_false(t.E.give(t.owner,t.m.uid,w.id,1)); assert_eq(t.inv:getItemWithID(w.id),w)
 end)
 it('late native delivery with the same ID is reconciled without restoring spent ammunition',function()
  local t=base(); local w=weapon('Base.Pistol',5); t.inv:AddItem(w); t.E.give(t.owner,t.m.uid,w.id,1)
  local inv=identify(H.container({})); t.shell.inventory=inv; t.ZS.EquipmentState.adapters.create=function(k) return weapon(k) end
  t.advanceMs(1100); t.ZS.EquipmentState.apply(t.record(t.m.uid),t.shell,t.m.equipment.deltas[1])
  inv.items[1].ammo=3; inv:AddItem(w)
  t.ZS.EquipmentState.dedupe(t.record(t.m.uid),t.shell)
  assert_eq(#inv.items,1); assert_eq(inv.items[1].ammo,3)
 end)
 it('a stack of rounds goes in one handover with one receipt and one thanks',function()
  local t=base(); local ids={}
  for i=1,30 do
   local r=H.item('Base.Bullets9mm',{category='Ammo'}); r.md={}; r.isEquipped=function() return false end
   t.inv:AddItem(r); ids[i]=r.id
  end
  local before=t.m.equipment and t.m.equipment.revision or 0
  assert_true(t.E.give(t.owner,t.m.uid,ids,1))
  assert_eq(#t.shell.inventory.items,30); assert_eq(#t.inv.items,0)
  assert_eq(t.m.equipment.revision,before+1)
  local delta=t.m.equipment.deltas[#t.m.equipment.deltas]; assert_eq(#delta.items,30)
  -- an id repeated or not in the inventory is skipped, the rest still goes
  local r=H.item('Base.Bullets9mm',{category='Ammo'}); r.md={}; t.inv:AddItem(r)
  assert_true(t.E.give(t.owner,t.m.uid,{r.id,r.id,424242},1)); assert_eq(#t.shell.inventory.items,31)
  assert_false(t.E.give(t.owner,t.m.uid,{424242},1))
  local big={}; for i=1,t.E.batchLimit+1 do big[i]=i end
  assert_false(t.E.give(t.owner,t.m.uid,big,1))
 end)
 it('the client replica places every round of a stack delta exactly once',function()
  local t=base(); local ids={}
  for i=1,5 do local r=H.item('Base.Bullets9mm',{category='Ammo'}); r.md={}; t.inv:AddItem(r); ids[i]=r.id end
  t.E.give(t.owner,t.m.uid,ids,1)
  local delta=t.m.equipment.deltas[#t.m.equipment.deltas]
  local inv=identify(H.container({})); t.shell.inventory=inv
  t.ZS.EquipmentState.adapters.create=function(kind) local r=H.item(kind,{category='Ammo'}); r.setID=function(_,v) r.id=v end; return r end
  -- two rounds already arrived natively: only the other three are created
  local a=H.item('Base.Bullets9mm',{category='Ammo'}); a.id=ids[1]; inv:AddItem(a)
  local b=H.item('Base.Bullets9mm',{category='Ammo'}); b.id=ids[2]; inv:AddItem(b)
  t.advanceMs(1100)
  assert_true(t.ZS.EquipmentState.apply(t.record(t.m.uid),t.shell,delta)); assert_eq(#inv.items,5)
  assert_false(t.ZS.EquipmentState.apply(t.record(t.m.uid),t.shell,delta)); assert_eq(#inv.items,5)
 end)
 it('the giveEquipment command takes a list of ids',function()
  local t=base(); local ids={}
  for i=1,3 do local r=H.item('Base.ShotgunShells',{category='Ammo'}); r.md={}; t.inv:AddItem(r); ids[i]=r.id end
  t.cmd(t.owner,'giveEquipment',{uid=t.m.uid,generation=1,itemIds=ids})
  assert_eq(#t.shell.inventory.items,3)
  t.advanceMs(1000)
  local w=weapon(); t.inv:AddItem(w)
  t.cmd(t.owner,'giveEquipment',{uid=t.m.uid,generation=1,itemId=w.id})
  assert_eq(t.shell.inventory:getItemWithID(w.id),w)
 end)
 it('another caliber gets a free reserve slot rather than fictional matching rounds',function()
  local t=base(); local old=weapon('Base.Shotgun',4)
  old.getAmmoType=function() return 'Base.ShotgunShells' end
  old:getModData().ProjectALifeWeaponSlot='primary'; t.shell.inventory:AddItem(old)
  t.shell:getModData().ProjectALifePrimaryAmmoUnits=20
  local w=weapon('Base.Pistol',0); w.getAmmoType=function() return 'Base.Bullets9mm' end; t.inv:AddItem(w)
  assert_true(t.E.give(t.owner,t.m.uid,w.id,1)); assert_eq(t.A.Weapons.slot(w),'secondary')
  assert_eq(t.shell:getModData().ProjectALifePrimaryAmmoUnits,20); assert_eq(w.ammo,0)
 end)
end)
