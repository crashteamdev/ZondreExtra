-- Minimal dependency-free test runner for Lua 5.1 (Kahlua-compatible subset).
--
-- Usage (from the repository root):
--   lua5.1 tools/testlib/runner.lua path/to/test_a.lua path/to/test_b.lua ...
--
-- Test files use the globals describe/it and the assert helpers below.

local tests = {}
local prefix = nil

function describe(name, fn)
    local previous = prefix
    prefix = previous and (previous .. " / " .. name) or name
    fn()
    prefix = previous
end

function it(name, fn)
    table.insert(tests, {
        name = prefix and (prefix .. " / " .. name) or name,
        fn = fn
    })
end

local function describeValue(value)
    if type(value) == "string" then return string.format("%q", value) end
    return tostring(value)
end

function assert_eq(actual, expected, message)
    if actual ~= expected then
        error((message and (message .. ": ") or "") ..
            "expected " .. describeValue(expected) .. ", got " .. describeValue(actual), 2)
    end
end

function assert_true(value, message)
    if value ~= true then
        error((message or "expected true") .. " (got " .. describeValue(value) .. ")", 2)
    end
end

function assert_false(value, message)
    if value then
        error((message or "expected falsy value") .. " (got " .. describeValue(value) .. ")", 2)
    end
end

function assert_nil(value, message)
    if value ~= nil then
        error((message or "expected nil") .. " (got " .. describeValue(value) .. ")", 2)
    end
end

function assert_gt(actual, bound, message)
    if not (actual > bound) then
        error((message and (message .. ": ") or "") ..
            "expected > " .. describeValue(bound) .. ", got " .. describeValue(actual), 2)
    end
end

local files = { ... }
if #files == 0 then
    io.stderr:write("usage: runner.lua <test files...>\n")
    os.exit(2)
end

for _, file in ipairs(files) do
    prefix = file:match("([^/]+)%.lua$") or file
    dofile(file)
    prefix = nil
end

local passed, failed = 0, 0
for _, test in ipairs(tests) do
    local ok, err = xpcall(test.fn, debug.traceback)
    if ok then
        passed = passed + 1
        io.write("  ok    ", test.name, "\n")
    else
        failed = failed + 1
        io.write("  FAIL  ", test.name, "\n        ", tostring(err):gsub("\n", "\n        "), "\n")
    end
end

io.write(string.format("\n%d passed, %d failed\n", passed, failed))
os.exit(failed > 0 and 1 or 0)
