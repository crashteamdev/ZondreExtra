local component = "mods/white-chor/"
local luaRoot = component .. "Contents/mods/WhiteChor/42/media/lua/"

it("loads WhiteChor with the standalone world's records and sandbox settings", function()
    local env = setmetatable({}, { __index = _G })
    env._G = env
    setfenv(assert(loadfile(component .. "tests/lua/setup-tests.lua")), env)()

    -- The fixture supplies the A-Life authorities. Resolve the choir's own
    -- imports from the same shared/server directories that ship in the bundle.
    local loaded = {
        ["ProjectALife/Records/ALifeCustomFactionAuthority"] = true,
        ["ProjectALife/Records/ALifeCustomProfileAuthority"] = true,
    }
    function env.require(name)
        if loaded[name] then return end
        local chunk = loadfile(luaRoot .. "shared/" .. name .. ".lua")
            or assert(loadfile(luaRoot .. "server/" .. name .. ".lua"))
        loaded[name] = true
        setfenv(chunk, env)()
    end

    local saved = { sequence = 37, nextHour = 128, history = { "procession" } }
    env.TEST.data.GloomBoxWhiteChor_v1 = saved
    env.SandboxVars = { GloomBoxWhiteChor = { PurificationBlasts = false, MaxShelters = 3 } }
    env.require("GloomBox/WhiteChorServer")

    local choir = env.GloomBoxWhiteChor
    assert_eq(choir.server.store(), saved)
    assert_eq(saved.sequence, 37)
    assert_eq(saved.history[1], "procession")
    assert_true(choir.server.applySandbox())
    assert_false(choir.server.settings.blasts)
    assert_eq(choir.society.settings.maxShelters, 3)
    setfenv(assert(loadfile(component .. "tests/lua/startup-order-tests.lua")), env)()
end)
