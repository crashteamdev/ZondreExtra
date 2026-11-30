-- Here Goes the Sun (Zondre fork): storm mood, daily palettes, god rays.
-- The fake ClimateFloat follows ClimateManager$ClimateFloat.calculate() of 42.21
-- (modded channel; admin override ignored on MP clients).

local lua = "mods/zondre-here-goes-the-sun/Contents/mods/ZondreHereGoesTheSun/42/media/lua/"

local function load(path)
    local chunk = assert(loadfile(lua .. path))
    return chunk()
end

local W -- fake world
local realPrint = print

local function climateFloat(internal)
    local cf = { internal = internal, final = internal, modded = false, moddedValue = 0, interp = 0 }
    function cf:getInternalValue() return self.internal end
    function cf:getFinalValue() return self.final end
    function cf:setModdedValue(v) self.moddedValue = math.max(0, math.min(1, v)) end
    function cf:setModdedInterpolate(v) self.interp = math.max(0, math.min(1, v)) end
    function cf:setEnableModded(b) self.modded = b end
    function cf:calculate()
        if self.modded and self.interp > 0 then
            self.internal = self.internal + (self.moddedValue - self.internal) * self.interp
        end
        self.final = self.internal
    end
    return cf
end

local function fresh(opts)
    opts = opts or {}
    W = { hours = 100, handlers = {}, draws = {}, colors = {}, width = 1280, height = 800,
          precip = 0, snow = 0, client = opts.client == true }
    Events = setmetatable({}, { __index = function(t, name)
        local ev = { Add = function(fn)
            W.handlers[name] = W.handlers[name] or {}
            table.insert(W.handlers[name], fn)
        end }
        rawset(t, name, ev)
        return ev
    end })
    SandboxVars = { HereGoesTheSun = opts.sandbox or {} }
    isClient = function() return W.client end
    isServer = function() return not W.client end
    print = os.getenv("VERBOSE") == "1" and realPrint or function() end
    ClimateManager = { FLOAT_DESATURATION = 0, FLOAT_DAYLIGHT_STRENGTH = 11 }
    W.desat, W.daylight = climateFloat(0), climateFloat(1)
    W.cm = {
        getClimateFloat = function(_, id)
            if id == 0 then return W.desat end
            if id == 11 then return W.daylight end
        end,
        getPrecipitationIntensity = function() return W.precip end,
        getSnowIntensity = function() return W.snow end,
        isSnowing = function() return W.snow > 0 end,
        getCloudIntensity = function() return 0 end,
        getFogIntensity = function() return 0 end,
        getAmbient = function() return 1 end,
        getSeason = function() return { getDawn = function() return 6 end, getDusk = function() return 20 end } end,
        setSeasonColorDusk = function(_, temp, season) table.insert(W.colors, "dusk") end,
        setSeasonColorDawn = function(_, temp, season) table.insert(W.colors, "dawn") end,
    }
    getClimateManager = function() return W.cm end
    getGameTime = function()
        return {
            getWorldAgeHours = function() return W.hours end,
            getHour = function() return math.floor(W.hours % 24) end,
            getMinutes = function() return math.floor((W.hours % 1) * 60) end,
            getDay = function() return math.floor(W.hours / 24) % 30 end,
        }
    end
    -- Other suites replace the global require; PZ resolves it by module name.
    W.modules = {}
    require = function(name) return W.modules[name] end
end

local function fire(name, ...)
    for _, fn in ipairs(W.handlers[name] or {}) do fn(...) end
end

-- One climate tick, like ClimateManager.update(): vanilla values, Lua event, calculate.
local function climateTick(desat, daylight)
    W.desat.internal = desat
    W.daylight.internal = daylight
    fire("OnClimateTick", W.cm)
    W.desat:calculate()
    W.daylight:calculate()
end

local function runMinutes(n, desat, daylight)
    for _ = 1, n do
        W.hours = W.hours + 1 / 60
        climateTick(desat, daylight)
    end
end

local function near(actual, expected, message)
    if math.abs(actual - expected) > 0.002 then
        error((message or "value") .. ": expected " .. expected .. ", got " .. actual, 2)
    end
end

local function stormMood(opts)
    fresh(opts)
    local core = load("shared/HGTS_StormMoodCore.lua")
    core.S.weight, core.S.moodHours, core.S.relieved, core.S.lastHours, core.S.active = 0, 0, false, nil, false
    W.modules.HGTS_StormMoodCore = core
    load("shared/HGTS_StormMood.lua")
    return core
end

describe("storm mood", function()
    it("does nothing without rain", function()
        stormMood()
        runMinutes(120, 0.1, 0.9)
        near(W.desat.final, 0.1, "desat")
        near(W.daylight.final, 0.9, "daylight")
        assert_false(W.desat.modded, "modded channel stays off")
    end)

    it("fades in for a downpour up to the configured grey and dimming", function()
        stormMood()
        W.precip = 1
        runMinutes(10, 0.1, 1.0)
        assert_true(W.desat.final > 0.1 and W.desat.final < 0.4, "still fading in: " .. W.desat.final)
        runMinutes(60, 0.1, 1.0)
        near(W.desat.final, 0.4, "default 40% colour loss")
        near(W.daylight.final, 0.9, "default 10% dimming")
    end)

    it("is mild in a drizzle", function()
        stormMood()
        W.precip = 0.2
        runMinutes(120, 0.1, 1.0)
        local weight = (0.2 - 0.15) / 0.6
        near(W.desat.final, 0.1 + 0.3 * weight, "desat")
        assert_true(W.desat.final < 0.15, "drizzle barely greys")
    end)

    it("keeps nights dark (original pinned daylight at 0.85)", function()
        stormMood()
        W.precip = 1
        runMinutes(90, 0.1, 1.0)
        runMinutes(30, 0.1, 0.0)
        near(W.daylight.final, 0.0, "night daylight")
    end)

    it("never makes the world more colourful than vanilla fog", function()
        stormMood({ sandbox = { StormMoodDesaturation = 30 } })
        W.precip = 1
        runMinutes(120, 0.7, 0.6)
        near(W.desat.final, 0.7, "fog desaturation kept")
    end)

    it("follows the sandbox percentages", function()
        stormMood({ sandbox = { StormMoodDesaturation = 100, StormMoodDarkening = 50 } })
        W.precip = 1
        runMinutes(120, 0.0, 0.8)
        near(W.desat.final, 1.0, "black and white")
        near(W.daylight.final, 0.4, "half daylight")
    end)

    it("gives the colours back during a long rain and returns after it clears", function()
        local core = stormMood({ sandbox = { StormMoodMaxHours = 2 } })
        W.precip = 1
        runMinutes(150, 0.1, 1.0)
        assert_true(core.S.relieved, "relieved after 2 storm hours")
        runMinutes(6 * 60, 0.1, 1.0)
        near(W.desat.final, 0.1, "colours back while it still rains")
        assert_false(W.desat.modded, "modded channel released")
        W.precip = 0
        runMinutes(70, 0.1, 1.0)
        assert_false(core.S.relieved, "clear weather resets the limit")
        W.precip = 1
        runMinutes(60, 0.1, 1.0)
        near(W.desat.final, 0.4, "next storm has its mood again")
    end)

    it("has no limit with max hours 0", function()
        stormMood({ sandbox = { StormMoodMaxHours = 0 } })
        W.precip = 1
        runMinutes(10 * 60, 0.1, 1.0)
        near(W.desat.final, 0.4, "still grey after 10 hours")
    end)

    it("fades out and releases when switched off mid-storm", function()
        stormMood()
        W.precip = 1
        runMinutes(90, 0.1, 1.0)
        SandboxVars.HereGoesTheSun.EnableStormMood = false
        runMinutes(90, 0.1, 1.0)
        near(W.desat.final, 0.1, "vanilla grey")
        assert_false(W.desat.modded, "released")
    end)

    it("ignores snow", function()
        stormMood()
        W.precip, W.snow = 1, 1
        runMinutes(120, 0.1, 1.0)
        near(W.desat.final, 0.1, "snow keeps vanilla colours")
    end)

    it("caps time jumps (sleep) to one hour of fading", function()
        local core = stormMood()
        W.precip = 1
        runMinutes(1, 0.1, 1.0)
        W.hours = W.hours + 8
        climateTick(0.1, 1.0)
        assert_true(core.S.moodHours <= 1.01, "mood hours capped: " .. core.S.moodHours)
    end)

    it("does not run on multiplayer clients", function()
        stormMood({ client = true })
        assert_nil(W.handlers.OnClimateTick, "no climate tick handler on MP clients")
    end)
end)

describe("daily palettes", function()
    it("re-picks once per world day on the server, also on server start", function()
        fresh()
        local core = load("shared/HGTS_Core.lua")
        W.modules.HGTS_Core = core
        load("server/HGTS_Server.lua")
        assert_true(W.handlers.OnServerStarted ~= nil, "OnServerStarted registered")
        fire("OnServerStarted")
        local first = #W.colors
        assert_gt(first, 0, "colours applied on start")
        W.hours = W.hours + 1
        fire("EveryHours")
        assert_eq(#W.colors, first, "same day: no re-pick")
        W.hours = W.hours + 24
        fire("EveryHours")
        assert_eq(#W.colors, first * 2, "new day: re-picked")
    end)
end)

describe("god rays", function()
    local function godRays(width, height)
        fresh()
        W.width, W.height = width, height
        getSandboxOptions = function() return { getOptionByName = function() return nil end } end
        getTexture = function(path) return path end
        getSpecificPlayer = function()
            return { isOutside = function() return true end, getPlayerNum = function() return 0 end }
        end
        getGameSpeed = function() return 1 end
        getCore = function()
            return {
                getScreenWidth = function() return W.width end,
                getScreenHeight = function() return W.height end,
                getZoom = function() return 1 end,
            }
        end
        PZMath = {
            clampFloat = function(v, lo, hi) return math.max(lo, math.min(hi, v)) end,
            lerp = function(a, b, t) return a + (b - a) * t end,
        }
        UIManager = { DrawTexture = function(tex, x, y, w, h, a)
            table.insert(W.draws, { tex = tex, x = x, y = y, w = w, h = h, a = a })
        end }
        W.hours = 104 -- 08:00 of day 4, dawn at 6: east rays
        load("client/HGTS_GodRays.lua")
    end

    it("covers the current screen, not the size seen when the file loaded", function()
        godRays(640, 480)
        W.width, W.height = 1280, 800
        for _ = 1, 2000 do fire("OnPreUIDraw") end
        local last = W.draws[#W.draws]
        assert_true(last ~= nil, "rays drawn")
        assert_eq(last.tex, "media/sunshine/SunshineEast.png")
        assert_eq(last.w, 1280, "width")
        assert_eq(last.h, 800, "height")
    end)

    it("does not rely on OnResolutionChange", function()
        godRays(1920, 1080)
        assert_nil(W.handlers.OnResolutionChange, "no resolution handler")
    end)
end)
