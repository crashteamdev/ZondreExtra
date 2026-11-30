local H = dofile("mods/zondre-settlement/tests/harness.lua")
if not H.alifePresent() then return end
local function base(enabled)
    local t = H.boot({ mode = "server", client = false, sandbox = { SmartNPCEnabled = enabled ~= false, BadActors = 1 } })
    t.owner = t.player("owner", 104, 104); t.building(100, 100, 10, 8)
    t.cmd(t.owner, "claimBuilding", { x = 104, y = 104, z = 0 })
    t.s = t.ZS.Ledger.settlementOf(t.owner)
    t.ZS.Recruitment.adapters.hungry = function() return false end
    t.A.Perception.findThreat = function() return nil end
    t.AI = t.env.ZondreAI; t.AI.write = function() return true end; t.AI.read = function() return nil end
    function t.add(name)
        local uid, shell = t.npc({ x = 104, y = 104, name = name })
        t.ZS.Recruitment.candidate(t.owner, uid, true).regard = 30
        t.ZS.Recruitment.ask(t.owner, t.record(uid), shell)
        local m = t.ZS.Ledger.member(uid)
        m.role, m.bite, m.strike, m.directive, m.run = "idle", nil, nil, nil, nil
        m.needs = { rest = 80, food = 80, social = 80 }; return m, shell
    end
    t.m, t.shell = t.add("Bob"); t.other, t.otherShell = t.add("Anna")
    local bond = t.ZS.Bonds.get(t.s, t.m, t.other, true); bond.kind, bond.v = "friends", 60
    function t.offer(action)
        local choices, plans = {}, {}; t.ZS.Mind.offers(t.m, t.s, choices, plans)
        assert_true(plans[action] ~= nil, "offer " .. action); return plans[action]
    end
    function t.fork()
        t.m.role = "scavenger"
        t.m.run = { state = "offline", cat = "food", returnAtHours = t.ZS.hours() + 5,
            fork = { id = "fork", kind = "horde", vars = {}, openedHours = t.ZS.hours(), untilHours = t.ZS.hours() + 1 } }
        return t.m.run
    end
    return t
end
describe("Laya cognition", function()
    it("does not leak hidden rumor truth into personal context", function()
        local t = base(); local k = t.ZS.Knowledge
        local r = { id = "r", kind = "cache", cat = "food", dist = 200, dir = "N", real = true, spy = true }
        k.hear(t.m, r, "guest", "X"); local before = k.context(t.m)
        r.real = false; r.spy = false; k.hear(t.m, r, "guest", "X")
        assert_eq(k.context(t.m), before); assert_nil(k.get(t.m, "r").real)
    end)
    it("keeps personal observation stronger than retellings and bounds trust", function()
        local t = base(); local k = t.ZS.Knowledge
        k.hear(t.m, { id = "r", kind = "cache" }, "guest", "X")
        k.observe(t.m, "r", false); local trust = k.trust(t.m, "guest:X")
        k.observe(t.m, "r", false); assert_eq(k.trust(t.m, "guest:X"), trust)
        k.hear(t.m, { id = "r", kind = "cache" }, "run", "Y")
        assert_eq(k.get(t.m, "r").basis, "witness")
        k.share(t.m); assert_eq(k.get(t.other, "r").basis, "report")
        assert_eq(k.get(t.other, "r").verdict, false)
    end)
    it("does not broadcast reports to an away resident", function()
        local t = base(); t.otherShell.x = 500
        t.ZS.Knowledge.publish(t.s, { id = "r", kind = "cache" }, "guest", "X")
        assert_true(t.ZS.Knowledge.get(t.m, "r") ~= nil); assert_nil(t.ZS.Knowledge.get(t.other, "r"))
    end)
    it("keeps knowledge bounded and expires it", function()
        local t = base(); local k = t.ZS.Knowledge
        for i = 1, 30 do k.hear(t.m, { id = "r" .. i, kind = "cache", untilHours = t.ZS.hours() + 1 }, "guest", "X") end
        assert_eq(#k.prune(t.m), 12); t.advanceHours(2); assert_eq(#k.prune(t.m), 0)
    end)
    it("defers a road decision to the model and honours a human reply first", function()
        local t = base(); local run = t.fork()
        assert_true(t.ZS.Mind.requestFork(t.m)); assert_true(run.fork ~= nil)
        local job; for _, j in pairs(t.AI.slots) do job = j end
        assert_eq(job.key, "mind:" .. t.m.uid)
        assert_true(t.ZS.Stories.choose(t.m, "a", t.owner)); assert_nil(run.fork)
        assert_nil(t.ZS.Mind.pending[t.m.uid])
    end)
    it("falls back on model timeout without leaving a runner stuck", function()
        local t = base(); local run = t.fork(); t.ZS.Mind.requestFork(t.m)
        t.advanceMs(16000); for _ = 1, 8 do t.AI.tick(); t.advanceMs(500) end
        assert_nil(run.fork)
    end)
    it("applies a model choice to the existing road executor exactly once", function()
        local t = base(); local run = t.fork(); t.ZS.Mind.requestFork(t.m)
        local slot, job; for i, j in pairs(t.AI.slots) do slot, job = i, j end
        local keys,parts=t.ZS.keys(job.choices),{}
        for _,key in ipairs(keys) do parts[#parts+1]=key..'='..tostring(key=='a' and .95 or .05/(#keys-1)) end
        t.AI.read = function(i) return i == slot and job.id .. "\ta\t"..table.concat(parts,',').."\tEND" or nil end
        t.AI.cursor = slot - 1; t.advanceMs(500); t.AI.tick()
        assert_nil(run.fork); assert_eq(t.m.mindLastChoice.action, "a")
        local returnAt = run.returnAtHours; t.advanceMs(500); t.AI.tick()
        assert_eq(run.returnAtHours, returnAt)
    end)
    it("a successful fortification stage advances to patrol, not premature completion", function()
        local t = base()
        t.m.mindIntent = { id = "intent", kind = "prepare_home", step = "fortify", attempts = 0, untilHours = t.ZS.hours() + 48 }
        t.ZS.Mind.taskResult(t.m, { intentId = "intent" }, "completed")
        assert_eq(t.m.mindIntent.step, "patrol")
        t.ZS.Mind.taskResult(t.m, { intentId = "intent" }, "completed")
        assert_nil(t.m.mindIntent); assert_eq(t.m.mindLastIntent.result, "goal_reached")
    end)
    it("cancellation for player orders never executes an autonomous fallback", function()
        local t = base(); local run = t.fork(); t.ZS.Mind.requestFork(t.m)
        t.ZS.Mind.onOrder(t.m); assert_true(run.fork ~= nil)
    end)
    it("disabled smart mode preserves the legacy road choice", function()
        local t = base(false); local run = t.fork()
        assert_false(t.ZS.Mind.requestFork(t.m)); t.ZS.Stories.choose(t.m, nil, nil)
        assert_nil(run.fork)
    end)
    it("social support has no effect until a validated physical meeting", function()
        local t = base(); t.other.needs.social = 20
        assert_true(t.ZS.Mind.apply(t.m, t.offer("support")))
        assert_eq(t.other.needs.social, 20)
        local d = t.m.directive; assert_eq(d.kind, "smart_social")
        t.shell.x, t.shell.y = d.x, d.y; t.advanceMs(4100)
        t.cmd(t.owner, "done", { uid = t.m.uid, id = d.id })
        assert_eq(t.other.needs.social, 26); assert_nil(t.m.smartTask)
    end)
    it("a changed target generation rejects a social meeting", function()
        local t = base(); t.other.needs.social = 20; t.ZS.Mind.apply(t.m, t.offer("support"))
        t.record(t.other.uid).generation = t.record(t.other.uid).generation + 1
        assert_false(t.ZS.Mind.socialDone(t.m, t.m.directive)); assert_eq(t.other.needs.social, 20)
    end)
    it("personal intentions survive startup but yield to player orders", function()
        local t = base()
        t.m.mindIntent = { id = "intent", kind = "prepare_home", step = "fortify", attempts = 0, untilHours = t.ZS.hours() + 48 }
        t.ZS.Smart.start(); assert_true(t.m.mindIntent ~= nil)
        t.ZS.Mind.onOrder(t.m); assert_nil(t.m.mindIntent)
        assert_eq(t.m.mindLastIntent.result, "player_orders")
    end)
    it("a paused intention does not offer immediate continuation", function()
        local t = base()
        t.m.mindIntent = { id = "intent", kind = "prepare_home", step = "fortify", attempts = 0, untilHours = t.ZS.hours() + 48 }
        assert_true(t.ZS.Mind.apply(t.m, t.offer("pause_intent")))
        assert_nil(t.ZS.Mind.intentPlan(t.m, t.s, t.m.mindIntent))
    end)
    it("asking help shares a witnessed need without assigning the friend's role", function()
        local t = base(); t.m.needs.rest = 20
        assert_true(t.ZS.Mind.apply(t.m, t.offer("ask_help")))
        assert_true(t.ZS.Mind.socialDone(t.m, t.m.directive))
        local k = t.ZS.Knowledge.get(t.other, "aid:" .. t.m.uid)
        assert_eq(k.targetUid, t.m.uid); assert_eq(k.basis, "witness"); assert_eq(t.other.role, "idle")
    end)
    it("autonomous supply runs reject missing storage, dangerous and distant routes", function()
        local t = base()
        assert_false(t.ZS.Mind.safeRun(t.m, t.s, { x = 250, y = 104 }))
        t.s.depot = { x = 104, y = 104, z = 0 }
        assert_false(t.ZS.Mind.safeRun(t.m, t.s, { x = 2000, y = 104 }))
        t.ZS.Scavenge.risk = function() return 0.5 end
        assert_false(t.ZS.Mind.safeRun(t.m, t.s, { x = 250, y = 104 }))
    end)
    it("a failed personal task ends its intention rather than inventing success", function()
        local t = base(); t.m.mindIntent = { id = "i", kind = "care_friend", step = "treat" }
        t.ZS.Mind.taskResult(t.m, { intentId = "i" }, "failed")
        assert_nil(t.m.mindIntent); assert_eq(t.m.mindLastIntent.result, "failed")
    end)
    it("a warned cache can still be checked, but its dispatch claim prevents duplicates", function()
        local t = base(); t.s.depot = { x = 104, y = 104, z = 0 }
        t.ZS.Scavenge.risk = function() return 0.05 end
        local rumor = { id = "r", kind = "cache", x = 250, y = 104, cat = "food", untilHours = t.ZS.hours() + 48, real = false }
        t.s.rumors = { rumor }; t.ZS.Knowledge.hear(t.m, rumor, "guest", "X")
        assert_true(t.ZS.Mind.apply(t.m, t.offer("warn_rumor")))
        local p = t.offer("verify_rumor")
        rumor.mindClaim = t.other.uid
        assert_false(t.ZS.Mind.apply(t.m, p))
    end)
    it("a one-off supply executor preserves its personal intention and original idle return", function()
        local t = base(); t.s.depot = { x = 104, y = 104, z = 0 }
        t.ZS.Scavenge.risk = function() return 0.05 end
        t.m.mindIntent = { id = "i", kind = "care_friend", step = "acquire", attempts = 1,
            targetUid = t.other.uid, untilHours = t.ZS.hours() + 48 }
        assert_true(t.ZS.Mind.send(t.m, { dest = { x = 250, y = 104, z = 0 }, supply = "medical" }))
        assert_true(t.m.run.mindOwned); assert_eq(t.m.run.mindIntentId, "i")
        assert_eq(t.m.roleParams.repeatRuns, false); assert_eq(t.m.mindIntent.id, "i")
        t.ZS.Stories.restoreRole(t.m); assert_eq(t.m.role, "idle"); assert_eq(t.m.mindIntent.id, "i")
    end)
end)
