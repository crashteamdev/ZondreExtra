-- Shared by stock Lua 5.1 and the actual PZ Kahlua runtime.
local SOURCE = "mods/zondre-settlement/Contents/mods/ZondreSettlement/42/media/lua/server/ZondreAI/ZA_Bridge.lua"
local function boot(enabled)
    local t = { now = 1000000, files = {}, writes = 0, reads = 0 }
    ZondreAI = nil
    isClient = function() return false end
    getFileWriter = function(path)
        t.writes = t.writes + 1
        return { write = function(_, text) t.files[path] = text end, close = function() end }
    end
    getFileReader = function(path)
        t.reads = t.reads + 1
        return { readLine = function() return t.files[path] end, close = function() end }
    end
    if type(loadTestFile) == "function" then loadTestFile(SOURCE, "") else dofile(SOURCE) end
    t.AI = ZondreAI
    t.AI.start(enabled ~= false, "1-1000000", function() return t.now end)
    function t.submit(valid, options)
        return t.AI.submit("settlement", "uid", "state", { rest = "Rest", continue = "Continue" },
            valid or function() return true end, function(action, info) t.action, t.decision = action, info; return true end,
            function(reason) t.reason = reason end, options)
    end
    function t.distribution(action, encoded, slot)
        slot = slot or 1
        t.files["ZondreAI/response-" .. slot .. ".txt"] = t.AI.slots[slot].id .. "\t" .. action .. "\t" .. encoded .. "\tEND"
        t.now = t.now + 500; t.AI.tick()
    end
    function t.reply(action, probability, margin, id)
        t.files["ZondreAI/response-1.txt"] = (id or t.AI.slots[1].id) .. "\t" .. (action or "rest")
            .. "\t" .. (probability or "0.8") .. "\t" .. (margin or "0.6") .. "\tEND"
        t.AI.cursor = 0
        t.now = t.now + 500
        t.AI.tick()
    end
    return t
end

describe("generic Laya decision mailbox", function()
    it("disabled mode performs zero IO and submits nothing", function()
        local t = boot(false)
        assert_false(t.submit())
        t.AI.tick(); t.AI.cancel("uid")
        assert_eq(t.writes, 0); assert_eq(t.reads, 0)
    end)
    it("encodes escaped JSON without relying on missing Kahlua next", function()
        local t = boot()
        assert_eq(t.AI.json({ s = 'quote"\\\n', n = 1 }), '{"n":1,"s":"quote\\u0022\\u005c\\u000a"}')
    end)
    it("applies a valid allowed answer once and clears the mailbox", function()
        local t = boot(); assert_true(t.submit())
        t.reply()
        assert_eq(t.action, "rest"); assert_nil(t.AI.slots[1]); assert_eq(t.AI.metrics.accepted, 1)
        assert_eq(t.files["ZondreAI/request-1.txt"], "")
    end)
    it("rejects actions not in the supplied whitelist", function()
        local t = boot(); t.submit(); t.reply("attack")
        assert_nil(t.action); assert_eq(t.reason, "rejected")
    end)
    it("rejects low-confidence or close-runner-up answers", function()
        local t = boot(); t.submit(); t.reply("rest", "0.5", "0.4")
        assert_nil(t.action)
        t = boot(); t.submit(); t.reply("rest", "0.8", "0.01")
        assert_nil(t.action)
    end)
    it("rechecks world state before committing a response", function()
        local t = boot(); t.submit(function() return false end); t.reply()
        assert_nil(t.action); assert_eq(t.reason, "stale")
    end)
    it("ignores old session or reused slot replies", function()
        local t = boot(); t.submit(); t.reply("rest", "0.8", "0.6", "old-1")
        assert_nil(t.action); assert_true(t.AI.slots[1] ~= nil)
    end)
    it("times out safely and backs off instead of hammering Laya", function()
        local t = boot(); t.submit(); t.now = t.now + 15000; t.AI.tick()
        assert_eq(t.reason, "timeout"); assert_false(t.submit()); assert_nil(t.action)
    end)
    it("cancellation invalidates late replies", function()
        local t = boot(); t.submit(); local id = t.AI.slots[1].id
        t.AI.cancel("uid"); t.reply("rest", "0.8", "0.6", id)
        assert_nil(t.action); assert_eq(t.reason, "cancelled")
    end)
    it("bounds slots and permits only one outstanding request per actor", function()
        local t = boot(); t.submit(); assert_false(t.submit())
        for i = 2, 8 do
            assert_true(t.AI.submit("settlement", "uid" .. i, "s", { rest = "Rest", continue = "Continue" },
                function() return true end, function() return true end))
        end
        assert_false(t.AI.submit("settlement", "overflow", "s", {}, function() return true end, function() end))
    end)
    it("IO failure leaves the caller on ordinary A-Life", function()
        local t = boot(); getFileWriter = function() error("unavailable") end
        assert_false(t.submit()); assert_nil(t.AI.slots[1])
    end)
    it("network clients cannot load the bridge or touch the filesystem", function()
        local t = boot(false); ZondreAI = nil; isClient = function() return true end
        if type(loadTestFile) == "function" then loadTestFile(SOURCE, "") else dofile(SOURCE) end
        assert_nil(ZondreAI); assert_eq(t.writes, 0)
    end)
    it("passes a complete validated distribution and normalized entropy to the adapter", function()
        local t = boot(); t.submit()
        t.distribution("rest", "rest=0.8,continue=0.2")
        assert_eq(t.action, "rest"); assert_eq(t.decision.probabilities.continue, 0.2)
        assert_true(t.decision.entropy < 0.75); assert_true(t.decision.decisive)
    end)
    it("two almost equal choices are uncertain, even at 0.60 winner probability", function()
        local t = boot(); t.submit(); t.distribution("rest", "rest=0.6,continue=0.4")
        assert_nil(t.action); assert_eq(t.reason, "uncertain")
    end)
    it("a clear relative winner among eight choices need not reach probability 0.60", function()
        local t = boot(); local choices={}; local encoded={}
        for i=1,8 do choices['a'..i]='Alternative'; encoded[i]='a'..i..'='..tostring(i==1 and .35 or .65/7) end
        t.AI.submit('settlement_story','many','state',choices,function() return true end,
            function(a, d) t.action=a; t.decision=d; return true end)
        t.distribution('a1',table.concat(encoded,','))
        assert_eq(t.action,'a1'); assert_true(t.decision.decisive)
    end)
    it("soft adapters receive uncertainty but never bypass the freshness check", function()
        local t=boot(); t.submit(nil,{soft=true}); t.distribution('rest','rest=0.51,continue=0.49')
        assert_eq(t.action,'rest'); assert_false(t.decision.decisive)
        t=boot(); t.submit(function() return false end,{soft=true})
        t.distribution('rest','rest=0.51,continue=0.49')
        assert_nil(t.action); assert_eq(t.reason,'stale')
    end)
    it("rejects duplicate, missing, extra, nonfinite, nonnormalized and nonwinning distributions", function()
        for _,encoded in ipairs({'rest=0.8,rest=0.2','rest=1','rest=0.8,attack=0.2',
            'rest=NaN,continue=0.2','rest=0.8,continue=0.4','rest=0.2,continue=0.8',
            'rest=-0.1,continue=1.1','rest=0.8,continue=0.2,'}) do
            local t=boot(); t.submit(nil,{soft=true}); t.distribution('rest',encoded)
            assert_nil(t.action)
        end
    end)
    it("polls every occupied slot in one cycle without reading empty ones", function()
        local t=boot(); t.submit()
        t.AI.submit('settlement','second','s',{rest='Rest',continue='Continue'},function() return true end,
            function() t.second=true; return true end)
        t.files['ZondreAI/response-1.txt']=t.AI.slots[1].id..'\trest\trest=0.8,continue=0.2\tEND'
        t.files['ZondreAI/response-2.txt']=t.AI.slots[2].id..'\trest\trest=0.8,continue=0.2\tEND'
        t.now=t.now+500; t.AI.tick()
        assert_eq(t.reads,2); assert_true(t.second); assert_eq(t.AI.metrics.accepted,2)
    end)
    it("does not poll a replacement request submitted by a callback in the same cycle", function()
        local t=boot(); t.AI.submit('settlement','one','s',{rest='Rest',continue='Continue'},function() return true end,
            function() t.submit(); return true end)
        t.distribution('rest','rest=0.8,continue=0.2')
        assert_eq(t.reads,1); assert_true(t.AI.slots[1]~=nil); assert_nil(t.action)
    end)
    it("bounds diagnostic files and preserves supplied counters across starts", function()
        local t=boot(); local counters={accepted=42}; t.AI.start(true,'another',function() return t.now end,counters)
        for i=1,129 do t.AI.emit({phase='decision',id='job-1',kind='settlement',accepted=true}) end
        local count=0; for name in pairs(t.files) do if string.find(name,'event%-') then count=count+1 end end
        assert_eq(count,128); assert_eq(t.AI.metrics.accepted,42)
        assert_true(string.find(t.files['ZondreAI/event-1.txt'],'another%-e%-129')~=nil)
    end)
    it("diagnostic write failure does not cancel a successful action", function()
        local t=boot(); t.submit(); getFileWriter=function(path)
            if string.find(path,'event%-') then error('disk unavailable') end
            return {write=function() end,close=function() end}
        end
        t.distribution('rest','rest=0.8,continue=0.2'); assert_eq(t.action,'rest')
        assert_eq(t.AI.metrics.accepted,1)
    end)
end)
