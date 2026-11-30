local H = dofile("mods/zondre-settlement/tests/harness.lua")
if not H.alifePresent() then
    describe("smart settlement adapter", function()
        it("skipped: alife/ reference sources are not checked out", function() end)
    end)
    return
end

local function base(enabled)
    local t = H.boot({ mode = "server", client = false, sandbox = { SmartNPCEnabled = enabled } })
    t.AI = t.env.ZondreAI
    t.AI.write = function() return true end
    t.AI.read = function() return nil end
    local owner = t.player("owner", 104, 104)
    t.building(100, 100, 10, 8)
    t.cmd(owner, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.home = t.ZS.Ledger.settlementOf(owner)
    t.home.buildings = { beds = 4, meds = 3, stoves = 1, radios = 1, windows = 4, boarded = 0, planks = 8 }
    t.home.farmPlots = { { x1 = 102, y1 = 102, x2 = 103, y2 = 103 } }
    t.home.raid = nil
    local storage = H.container({})
    t.ZS.Storage.adapters.loaded = function() return true end
    t.ZS.Storage.adapters.containers = function() return { storage } end
    t.A.Perception.findThreat = function() return t.threat end
    local uid, shell = t.npc({ x = 104, y = 104, name = "Bob" })
    t.ZS.Recruitment.candidate(owner, uid, true).regard = 30
    t.ZS.Recruitment.adapters.hungry = function() return false end
    t.ZS.Recruitment.ask(owner, t.record(uid), shell)
    t.member = t.ZS.Ledger.member(uid)
    t.member.status, t.member.lastPos, t.member.bite, t.member.strike = "active", { x = 104, y = 104, z = 0 }, nil, nil
    t.member.needs = { rest = 80, food = 80 }
    t.member.role, t.member.directive = "idle", nil
    t.ZS.Ledger.touchMember(uid)
    function t.answer(action)
        if action == "rest" then t.member.needs.rest = 20; t.ZS.SmartBoard.invalidate(t.home.sid) end
        t.ZS.Smart.consider(t.member)
        local job = t.AI.slots[1]
        assert_true(job ~= nil, "request submitted")
        assert_true(job.choices[action] ~= nil, "requested test action is offered")
        local parts, keys = {}, t.ZS.keys(job.choices)
        for _,key in ipairs(keys) do parts[#parts+1]=key..'='..tostring(key==action and .95 or .05/(#keys-1)) end
        t.AI.read = function() return job.id .. "\t" .. action .. "\t"..table.concat(parts,',').."\tEND" end
        t.AI.cursor = 0
        t.advanceMs(500); t.AI.tick()
    end
    return t, owner
end

describe("smart settlement adapter", function()
    it("is a single startup setting, not a player or per-NPC switch", function()
        local t, owner = base(false)
        t.env.SandboxVars.ZondreSettlement.SmartNPCEnabled = true
        t.ZS.Smart.consider(t.member)
        assert_false(t.ZS.Smart.enabled); assert_nil(t.AI.slots[1])
        assert_nil(t.ZS.Net.serverHandlers.setSmart)
        assert_false(t.ZS.Net.dispatchServer(owner, "setSmart", { enabled = true }))
        t.ZS.Smart.onOrder(t.member)
        assert_nil(t.ZS.Smart.due[t.member.uid])
    end)
    it("turns a model choice into a real temporary job and public role", function()
        local t = base(true); t.answer("farmer")
        assert_eq(t.member.role, "farmer")
        assert_eq(t.record(t.member.uid).memory.stance, "garrison")
        assert_eq(t.record(t.member.uid).memory.stanceRole, "farm")
        assert_eq(t.ZS.State.member(t.member.uid).smartJob, "farmer")
        t.advanceMs(t.member.smartTask.untilMs - t.ZS.nowMs() + 1); t.ZS.Smart.consider(t.member)
        assert_eq(t.member.role, "idle"); assert_nil(t.member.smartLease)
        assert_eq(t.record(t.member.uid).memory.stance, "camp")
    end)
    it("the same startup setting applies to another owner's whole settlement", function()
        local t = base(true)
        local second = t.player("second", 304, 304)
        t.building(300, 300, 10, 8)
        t.cmd(second, "claimBuilding", { x = 304, y = 304, z = 0 })
        local home = t.ZS.Ledger.settlementOf(second)
        assert_true(home ~= nil)
        local uid, shell = t.npc({ x = 304, y = 304, name = "Sam" })
        t.ZS.Recruitment.candidate(second, uid, true).regard = 30
        t.ZS.Recruitment.ask(second, t.record(uid), shell)
        local other = t.ZS.Ledger.member(uid)
        other.role, other.bite, other.strike, other.directive = "idle", nil, nil, nil
        other.lastPos = { x = 304, y = 304, z = 0 }
        t.ZS.Smart.due[uid] = nil
        t.ZS.Smart.consider(t.member); t.ZS.Smart.consider(other)
        assert_true(t.AI.slots[1] ~= nil); assert_true(t.AI.slots[2] ~= nil)
        assert_true(t.ZS.Ledger.publicMember(other).smart)
    end)
    it("a player order cancels pending inference and is never overwritten", function()
        local t, owner = base(true); t.ZS.Smart.consider(t.member)
        local id = t.AI.slots[1].id
        t.cmd(owner, "setRole", { uid = t.member.uid, role = "follow" })
        assert_eq(t.member.role, "follow"); assert_nil(t.AI.slots[1])
        t.AI.read = function() return id .. "\trest\t0.9\t0.8\tEND" end
        t.advanceMs(500); t.AI.tick(); assert_eq(t.member.role, "follow")
    end)
    it("a player order cancels an active smart job without restoring idle", function()
        local t, owner = base(true); t.answer("rest")
        t.cmd(owner, "setRole", { uid = t.member.uid, role = "patrol" })
        assert_nil(t.member.smartLease); assert_eq(t.member.role, "patrol")
        t.advanceMs(t.ZS.Smart.LEASE); t.ZS.Smart.consider(t.member)
        assert_eq(t.member.role, "patrol")
    end)
    it("does not change manually assigned jobs, rest, quarantine or runs", function()
        for _, role in ipairs({ "farmer", "rest", "quarantine", "scavenger", "guard" }) do
            local t = base(true); t.member.role = role; t.ZS.Smart.consider(t.member)
            assert_nil(t.AI.slots[1]); assert_eq(t.member.role, role)
        end
    end)
    it('allows nearby reasoning during follow without starting a home job or replacing follow', function()
        local t=base(true); t.member.role='follow'; t.ZS.Smart.consider(t.member)
        assert_true(t.AI.slots[1]~=nil); assert_eq(t.AI.slots[1].key,'context:'..t.member.uid)
        assert_eq(t.member.role,'follow'); assert_nil(t.member.smartTask)
    end)
    it("does not request decisions during a threat or raid", function()
        local t = base(true); t.threat = {}; t.ZS.Smart.consider(t.member); assert_nil(t.AI.slots[1])
        t.threat = nil; t.home.raid = {}; t.ZS.Smart.consider(t.member); assert_nil(t.AI.slots[1])
    end)
    it("rejects answers after new danger or rematerialization", function()
        for _, change in ipairs({ "threat", "generation" }) do
            local t = base(true); t.ZS.Smart.consider(t.member)
            local job = t.AI.slots[1]
            if change == "threat" then t.threat = {}
            else t.ZS.Members.updateRecord(t.member.uid, function(r) r.generation = r.generation + 1 end) end
            t.AI.read = function() return job.id .. "\trest\t0.9\t0.8\tEND" end
            t.AI.cursor = 0; t.advanceMs(500); t.AI.tick()
            assert_eq(t.member.role, "idle"); assert_nil(t.member.smartLease)
        end
    end)
    it("rechecks resources and removes jobs unavailable at commit time", function()
        local t = base(true); t.ZS.Smart.consider(t.member)
        local job = t.AI.slots[1]; t.home.farmPlots = {}
        t.AI.read = function() return job.id .. "\tfarmer\t0.9\t0.8\tEND" end
        t.AI.cursor = 0; t.advanceMs(500); t.AI.tick(); assert_eq(t.member.role, "idle")
    end)
    it("a disabled startup restores saved smart jobs in an existing world", function()
        local t = base(true); t.answer("rest")
        t.env.SandboxVars.ZondreSettlement.SmartNPCEnabled = false
        t.ZS.Smart.start()
        assert_false(t.ZS.Smart.enabled); assert_eq(t.member.role, "idle"); assert_nil(t.member.smartLease)
        assert_nil(t.member.smartTask)
    end)
    it("does not restore a stale lease over another system's role", function()
        local t = base(true); t.answer("rest"); t.member.role = "quarantine"
        t.ZS.Smart.clear(t.member, true); assert_eq(t.member.role, "quarantine")
    end)
    it("leaves exhausted residents' work choices bounded to continue/rest", function()
        local t = base(true); t.member.needs.rest = 20
        local choices = t.ZS.Smart.choices(t.member, t.home)
        assert_nil(choices.patrol); assert_nil(choices.farmer); assert_true(choices.rest ~= nil)
    end)
    it('does not send precomputed priority or personal fit to Laya',function()
        local t=base(true); local choices=t.ZS.Smart.choices(t.member,t.home)
        for _,text in pairs(choices) do
            assert_nil(string.find(text,'settlement priority',1,true)); assert_nil(string.find(text,'personal fit',1,true))
        end
        local request; t.AI.write=function(_,text) request=text; return true end
        t.ZS.Smart.consider(t.member)
        assert_true(string.find(request,'Skill guard=',1,true)~=nil)
        assert_true(string.find(request,'medical supplies=',1,true)~=nil)
    end)
    it('uncertain home decisions immediately use a fresh board task instead of idling',function()
        local t=base(true); t.ZS.Smart.consider(t.member); local job=t.AI.slots[1]
        local keys=t.ZS.keys(job.choices); local encoded={}
        for _,key in ipairs(keys) do encoded[#encoded+1]=key..'='..tostring(1/#keys) end
        t.AI.read=function() return job.id..'\tcontinue\t'..table.concat(encoded,',')..'\tEND' end
        t.advanceMs(500); t.AI.tick()
        assert_true(t.member.smartTask~=nil); assert_eq(t.member.smartTask.decision.source,'board_uncertain')
        assert_eq(t.member.smartTask.decision.id,job.id); assert_eq(t.member.role,job.baseline)
    end)
    it('uncertainty with no eligible board work clears thinking and retries promptly',function()
        local t=base(true); t.ZS.SmartBoard.offersFor=function() return {} end
        t.ZS.Smart.consider(t.member); local job=t.AI.slots[1]; assert_true(job~=nil)
        local keys=t.ZS.keys(job.choices); local parts={}
        for _,key in ipairs(keys) do parts[#parts+1]=key..'='..tostring(1/#keys) end
        t.AI.read=function() return job.id..'\tcontinue\t'..table.concat(parts,',')..'\tEND' end
        t.advanceMs(500); t.AI.tick()
        assert_nil(t.ZS.Smart.pending[t.member.uid]); assert_eq(t.member.smartStatus.state,'idle')
        assert_eq(t.ZS.Smart.due[t.member.uid],t.ZS.nowMs()+5000); assert_nil(t.member.smartTask)
    end)
    it('a failed cognitive application cannot leave a resident thinking without a request',function()
        for _,failure in ipairs({'false','exception'}) do
            local t=base(true); t.ZS.Mind.offers=function(_,_,choices,plans)
                choices.personal='Consider a safe personal intention'; plans.personal={cognitive=true,kind='test'}
            end
            t.ZS.Mind.apply=function() if failure=='exception' then error('executor failed') end; return false end
            t.answer('personal'); assert_eq(t.member.smartStatus.state,'idle')
            assert_nil(t.ZS.Smart.pending[t.member.uid]); assert_eq(t.ZS.Smart.due[t.member.uid],t.ZS.nowMs()+5000)
        end
    end)
    it('timeouts and submission outages use the deterministic safe work fallback',function()
        for _,reason in ipairs({'timeout','backoff','io','queue_busy'}) do
            local t=base(true); t.member.needs.rest=20
            if reason=='backoff' then t.AI.retryAt=t.ZS.nowMs()+120000
            elseif reason=='io' then t.AI.write=function() return false end
            elseif reason=='queue_busy' then t.AI.submit=function() return false,'queue_busy' end end
            t.ZS.Smart.consider(t.member)
            if reason=='timeout' then t.advanceMs(16000); t.AI.tick() end
            assert_eq(t.member.role,'rest'); assert_eq(t.member.smartTask.decision.source,'board_'..reason)
        end
    end)
    it('a timeout never starts work after new danger, an order or generation change',function()
        for _,change in ipairs({'threat','order','generation'}) do
            local t=base(true); t.ZS.Smart.consider(t.member)
            if change=='threat' then t.threat={}
            elseif change=='order' then t.member.role='guard'
            else t.ZS.Members.updateRecord(t.member.uid,function(r) r.generation=r.generation+1 end) end
            t.advanceMs(16000); t.AI.tick(); assert_nil(t.member.smartTask)
        end
    end)
    it('cancelled decisions do not trigger fallback and permit early replanning',function()
        local t=base(true); t.ZS.Smart.consider(t.member); t.AI.cancel('settlement:'..t.member.uid)
        assert_nil(t.member.smartTask); assert_eq(t.ZS.Smart.due[t.member.uid],t.ZS.nowMs()+2000)
    end)
    it('weak stale replies do not trigger fallback or a full minute cooldown',function()
        local t=base(true); t.ZS.Smart.consider(t.member); local job=t.AI.slots[1]
        local parts,keys={},t.ZS.keys(job.choices)
        for _,key in ipairs(keys) do parts[#parts+1]=key..'='..tostring(1/#keys) end
        t.threat={}; t.AI.read=function() return job.id..'\tcontinue\t'..table.concat(parts,',')..'\tEND' end
        t.advanceMs(500); t.AI.tick(); assert_nil(t.member.smartTask)
        assert_eq(t.ZS.Smart.due[t.member.uid],t.ZS.nowMs()+2000)
    end)
    it('hybrid ranking uses probabilities only among comparable eligible work offers',function()
        local t=base(true); local plans={farmer={fitScore=85},patrol={fitScore=80},
            social={cognitive=true,fitScore=999},near={contextChoice=true,fitScore=999}}
        assert_eq(t.ZS.Smart.selectWork(plans),'farmer')
        assert_eq(t.ZS.Smart.selectWork(plans,{farmer=.05,patrol=.9,social=.04,near=.01}),'patrol')
        assert_eq(t.ZS.Smart.selectWork(plans,{farmer=.5,patrol=.5}),'farmer')
    end)
    it('records hybrid provenance and links the actual outcome to the same request ID',function()
        local t=base(true); local events={}; t.AI.emit=function(row) events[#events+1]=row end
        t.answer('farmer'); local d=t.member.smartTask.decision
        assert_eq(d.source,'hybrid'); assert_eq(d.model_choice,'farmer')
        t.ZS.Smart.finish(t.member,'failed','no_progress')
        local last=t.member.smartMemory[#t.member.smartMemory]
        assert_eq(last.decision.id,d.id); assert_eq(last.decision.source,'hybrid')
        assert_eq(events[#events].phase,'outcome'); assert_eq(events[#events].id,d.id)
        assert_eq(t.ZS.Ledger.data().smartMetrics.outcome_failed,1)
    end)
    it('persistent inference counters survive restarting the planner',function()
        local t=base(true); t.answer('rest'); local accepted=t.AI.metrics.accepted
        t.ZS.Smart.start(); assert_eq(t.AI.metrics.accepted,accepted)
        assert_eq(t.member.smartMemory[#t.member.smartMemory].decision.source,'hybrid')
    end)
end)
