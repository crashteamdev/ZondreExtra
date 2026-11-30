-- Generic server-side, bounded async decision mailbox. No HTTP/credentials in Lua.
-- Adapter owns eligibility/context validation; this layer owns IDs, TTL and choice validation.
if type(isClient) == "function" and isClient() then return end

ZondreAI = ZondreAI or {}
local AI = ZondreAI
AI.slots = {}
AI.metrics = { submitted = 0, accepted = 0, rejected = 0, timeout = 0, io = 0,
    uncertain = 0, modelCompared = 0, modelDisagreed = 0, selectedDisagreed = 0, workFallbacks = 0 }
AI.seq, AI.cursor, AI.lastPoll, AI.retryAt, AI.failures = 0, 0, 0, 0, 0
AI.SLOTS, AI.TIMEOUT, AI.POLL = 8, 15000, 500
AI.MIN_PROBABILITY, AI.MIN_MARGIN = 0.60, 0.15
AI.EVENT_SLOTS = 128 -- overwritten ring, not an ever-growing game-side log
AI.MAX_ENTROPY, AI.MIN_RELATIVE_MARGIN = 0.95, 0.25

local function finite(n) return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge end
local function quote(s)
    return '"' .. string.gsub(tostring(s), '[%z\1-\31\\"]', function(c)
        return string.format("\\u%04x", string.byte(c))
    end) .. '"'
end

-- Only scalar values / string-key maps; no executable text, metatables or JSON parsing in game.
function AI.json(value)
    if type(value) == "string" then return quote(value) end
    if type(value) == "boolean" then return value and "true" or "false" end
    if finite(value) then return tostring(value) end
    if type(value) ~= "table" then error("invalid mailbox value") end
    local keys, parts = {}, {}
    for key in pairs(value) do
        if type(key) ~= "string" then error("invalid mailbox key") end
        keys[#keys + 1] = key
    end
    table.sort(keys)
    for _, key in ipairs(keys) do parts[#parts + 1] = quote(key) .. ":" .. AI.json(value[key]) end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function path(slot, side) return "ZondreAI/" .. side .. "-" .. tostring(slot) .. ".txt" end

function AI.write(slot, text)
    if type(getFileWriter) ~= "function" then return false end
    local writer
    local ok = pcall(function()
        writer = getFileWriter(path(slot, "request"), true, false)
        if writer == nil then error("no writer") end
        writer:write(text)
    end)
    if writer ~= nil then
        local closed = pcall(function() writer:close() end)
        ok = ok and closed
    end
    if not ok then AI.metrics.io = AI.metrics.io + 1 end
    return ok
end

function AI.read(slot)
    if type(getFileReader) ~= "function" then return nil end
    local reader, line
    local ok = pcall(function()
        reader = getFileReader(path(slot, "response"), false)
        if reader ~= nil then line = reader:readLine() end
    end)
    if reader ~= nil then pcall(function() reader:close() end) end
    if not ok then AI.metrics.io = AI.metrics.io + 1 end
    if not ok or type(line) ~= "string" or #line > 1024 then return nil end
    return line
end

-- Diagnostic IO must never affect a game action. No state text, names or credentials.
function AI.emit(event)
    if not AI.enabled or type(getFileWriter) ~= "function" then return false end
    AI.eventSeq = (AI.eventSeq or 0) + 1
    event.event_id = AI.session .. "-e-" .. AI.eventSeq
    event.at_ms = AI.now()
    local writer
    local ok = pcall(function()
        local text = AI.json(event)
        if #text > 4096 then error("diagnostic too large") end
        writer = getFileWriter(path((AI.eventSeq - 1) % AI.EVENT_SLOTS + 1, "event"), true, false)
        if not writer then error("no writer") end
        writer:write(text .. "\n")
    end)
    if writer then pcall(function() writer:close() end) end
    return ok
end

function AI.outcome(event)
    local result = event.result
    if result == "completed" or result == "failed" or result == "interrupted" then
        local key = "outcome_" .. result
        AI.metrics[key] = (AI.metrics[key] or 0) + 1
        if event.model_choice and event.model_choice ~= "unknown" and event.baseline and event.baseline ~= "none" then
            key = (event.model_choice == event.baseline and "model_agree_" or "model_disagree_") .. result
            AI.metrics[key] = (AI.metrics[key] or 0) + 1
        end
    end
    event.phase = "outcome"
    return AI.emit(event)
end

function AI.start(enabled, session, now, persistentMetrics)
    AI.enabled = enabled == true
    AI.session, AI.now = tostring(session), now
    AI.slots, AI.seq, AI.lastPoll, AI.retryAt, AI.failures = {}, 0, 0, 0, 0
    AI.eventSeq = 0
    if type(persistentMetrics) == "table" then
        for key in pairs(AI.metrics) do
            if not finite(persistentMetrics[key]) then persistentMetrics[key] = 0 end
        end
        AI.metrics = persistentMetrics
    end
    -- Disabled means zero file IO / requests, including during startup.
    if AI.enabled then for slot = 1, AI.SLOTS do AI.write(slot, "") end end
end

local function finish(slot, reason, decision)
    local job = AI.slots[slot]
    AI.slots[slot] = nil
    AI.write(slot, "")
    if job then
        AI.emit({ phase = "decision", id = job.id, kind = job.kind, accepted = false,
            reason = reason, model_choice = decision and decision.action or "unknown",
            baseline = job.baseline or "none", source = "none" })
        if job.onFailure then pcall(job.onFailure, reason, decision or { id = job.id, kind = job.kind }) end
    end
end

function AI.cancel(key)
    if not AI.enabled then return end
    for slot = 1, AI.SLOTS do
        if AI.slots[slot] and AI.slots[slot].key == key then finish(slot, "cancelled") end
    end
end

function AI.submit(kind, key, state, choices, valid, apply, onFailure, options)
    if not AI.enabled then return false end
    local now = AI.now()
    if now < AI.retryAt then return false, "backoff" end
    for slot = 1, AI.SLOTS do
        if AI.slots[slot] and AI.slots[slot].key == key then return false end
    end
    local slot
    for i = 1, AI.SLOTS do if AI.slots[i] == nil then slot = i; break end end
    if slot == nil then return false, "queue_busy" end
    AI.seq = AI.seq + 1
    local id = AI.session .. "-" .. tostring(AI.seq)
    options = options or {}
    local ok, text = pcall(AI.json, { schema = 2, id = id, kind = kind, state = state,
        choices = choices, baseline = options.baseline or "none", created_ms = now, expires_ms = now + AI.TIMEOUT })
    if not ok or #text > 8192 then return false, "invalid" end
    if not AI.write(slot, text .. "\n") then return false, "io" end
    AI.slots[slot] = { id = id, key = key, expires = now + AI.TIMEOUT, choices = choices,
        kind = kind, baseline = options.baseline, soft = options.soft == true,
        valid = valid, apply = apply, onFailure = onFailure }
    AI.metrics.submitted = AI.metrics.submitted + 1
    return true, nil, id
end

-- Strict finite distribution, exact whitelist, sum and argmax validation in Lua too.
function AI.decode(line, job)
    local id, action, encoded = string.match(line, "^([%w%-]+)\t([%w_]+)\t([^\t]+)\tEND$")
    if id then
        if id ~= job.id then return nil, "old" end
        local probabilities, count, total, entropy, top, second = {}, 0, 0, 0, 0, 0
        for pair in string.gmatch(encoded .. ",", "([^,]*),") do
            local key, raw = string.match(pair, "^([a-z][a-z0-9_]*)=([%d%.]+)$")
            local p = tonumber(raw)
            if not key or job.choices[key] == nil or probabilities[key] ~= nil or not finite(p) or p < 0 or p > 1 then
                return nil, "rejected"
            end
            probabilities[key], count, total = p, count + 1, total + p
            if p > 0 then entropy = entropy - p * math.log(p) end
            if p > top then second, top = top, p elseif p > second then second = p end
        end
        local expected = 0; for _ in pairs(job.choices) do expected = expected + 1 end
        if count ~= expected or count < 2 or math.abs(total - 1) > 0.01 or probabilities[action] == nil
                or probabilities[action] < top then return nil, "rejected" end
        entropy = entropy / math.log(count)
        local relative = top > 0 and (top - second) / top or 0
        return { id = id, kind = job.kind, action = action, probabilities = probabilities,
            entropy = entropy, relative_margin = relative, probability = top, margin = top - second,
            decisive = entropy <= AI.MAX_ENTROPY and relative >= AI.MIN_RELATIVE_MARGIN }
    end
    -- Rolling-upgrade compatibility; no hybrid policy without a full distribution.
    local probability, margin
    id, action, probability, margin = string.match(line,
        "^([%w%-]+)\t([%w_]+)\t([%d%.]+)\t([%d%.]+)\tEND$")
    if id ~= job.id then return nil, "old" end
    probability, margin = tonumber(probability), tonumber(margin)
    if job.choices[action] == nil or not finite(probability) or not finite(margin)
            or probability < 0 or probability > 1 or margin < 0 or margin > 1 then return nil, "rejected" end
    return { id = id, kind = job.kind, action = action, probability = probability, margin = margin, legacy = true,
        decisive = probability >= AI.MIN_PROBABILITY and margin >= AI.MIN_MARGIN }
end

local function poll(slot, job, now)
    if now >= job.expires then
        AI.metrics.timeout = AI.metrics.timeout + 1
        AI.failures = math.min(5, AI.failures + 1)
        AI.retryAt = now + math.min(120000, 5000 * 2 ^ AI.failures)
        return finish(slot, "timeout")
    end
    local line = AI.read(slot)
    if line == nil then return end
    local decision, why = AI.decode(line, job)
    if not decision then
        if why == "old" then return end
        AI.metrics.rejected = AI.metrics.rejected + 1; return finish(slot, "rejected")
    end
    -- Check freshness BEFORE uncertainty: a stale answer cannot trigger fallback work.
    local ok, allowed = pcall(job.valid)
    if not ok or allowed ~= true then
        AI.metrics.rejected = AI.metrics.rejected + 1
        return finish(slot, "stale", decision)
    end
    if job.baseline and job.baseline ~= "none" then
        AI.metrics.modelCompared = AI.metrics.modelCompared + 1
        if decision.action ~= job.baseline then AI.metrics.modelDisagreed = AI.metrics.modelDisagreed + 1 end
    end
    if not decision.decisive then AI.metrics.uncertain = AI.metrics.uncertain + 1 end
    if not decision.decisive and not job.soft then
        AI.metrics.rejected = AI.metrics.rejected + 1
        return finish(slot, "uncertain", decision)
    end
    AI.slots[slot] = nil
    AI.write(slot, "")
    AI.failures, AI.retryAt = 0, 0
    local applied, result, selected, source = pcall(job.apply, decision.action, decision)
    -- A trusted adapter may fall back to freshly eligible work not in the old shortlist.
    selected = type(selected) == "string" and #selected <= 32 and string.match(selected, "^[a-z][a-z0-9_]*$") and selected or decision.action
    source = type(source) == "string" and source or "laya"
    AI.emit({ phase = "decision", id = job.id, kind = job.kind, accepted = applied and result == true,
        action = selected, model_choice = decision.action, baseline = job.baseline or "none", source = source,
        entropy = decision.entropy or -1, relative_margin = decision.relative_margin or -1,
        decisive = decision.decisive, legacy = decision.legacy == true,
        reason = applied and (result == true and "applied" or "application_failed") or "application_error" })
    if applied and result == true then
        AI.metrics.accepted = AI.metrics.accepted + 1
        if job.baseline and job.baseline ~= "none" and selected ~= job.baseline then
            AI.metrics.selectedDisagreed = AI.metrics.selectedDisagreed + 1
        end
    else
        AI.metrics.rejected = AI.metrics.rejected + 1
        if job.onFailure then pcall(job.onFailure, "rejected", decision) end
    end
end

function AI.tick()
    if not AI.enabled then return end
    local now = AI.now()
    if now - AI.lastPoll < AI.POLL then return end
    AI.lastPoll = now
    -- Bounded eight slots, no work/IO for empty ones. Do not revisit jobs spawned by callbacks.
    local pending = {}; for slot = 1, AI.SLOTS do if AI.slots[slot] then pending[slot] = AI.slots[slot] end end
    for slot = 1, AI.SLOTS do
        local job = pending[slot]
        if job and AI.slots[slot] == job then poll(slot, job, now) end
    end
end

return AI
