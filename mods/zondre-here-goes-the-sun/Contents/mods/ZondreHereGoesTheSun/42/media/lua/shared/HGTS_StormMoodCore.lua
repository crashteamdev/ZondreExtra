-- Zondre: Storm Mood rewritten for 42.21. The original pinned DESATURATION and
-- DAYLIGHT_STRENGTH through the admin override at fixed absolute values (0.6-1.0
-- grey, 0.85 daylight): daylight strength is 0 at night in 42.21, so storms at
-- night lit the world up; the admin values were also saved into the world and
-- transmitClientChangeAdminVars() is a no-op on a dedicated server.
--
-- Now the effect rides the engine's "modded" channel of ClimateFloat, recomputed
-- on every climate tick from the fresh vanilla values:
--   * strength follows rain intensity (drizzle ~ nothing, downpour = full),
--   * grey and darkening are sandbox percentages, relative to vanilla,
--   * after StormMoodMaxHours of storm mood the colours come back until the
--     weather has been clear for a while (long rains stop being colourless).
-- Runs where climate is simulated: singleplayer and the server. MP clients get
-- the result through the regular climate sync.

local StormMoodCore = {}

-- Rain intensity where the mood starts / reaches full strength.
StormMoodCore.RAIN_START = 0.15
StormMoodCore.RAIN_FULL = 0.75
-- Weight change per game hour (0 -> 1 in about 40 game minutes).
StormMoodCore.FADE_PER_HOUR = 1.5
-- Mood hours drained per clear game hour while waiting for colours to return.
StormMoodCore.RECOVER_PER_HOUR = 2.0
-- Ignore bigger time jumps (sleeping, admin time changes).
StormMoodCore.MAX_STEP_HOURS = 1.0

StormMoodCore.DEFAULTS = { desaturation = 40, darkening = 10, maxHours = 6 }

StormMoodCore.S = StormMoodCore.S or {
    weight = 0,         -- current mood strength 0..1
    moodHours = 0,      -- storm hours spent with the mood on
    relieved = false,   -- colours returned during a long rain
    lastHours = nil,
    active = false,     -- we own the modded channel right now
}

local function clamp(x, lo, hi)
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end

local function number(v, default)
    if type(v) == "number" then return v end
    return default
end

function StormMoodCore.settings()
    local sv = SandboxVars and SandboxVars.HereGoesTheSun or {}
    local d = StormMoodCore.DEFAULTS
    return {
        enabled = sv.EnableStormMood ~= false,
        desaturation = clamp(number(sv.StormMoodDesaturation, d.desaturation), 0, 100) / 100,
        darkening = clamp(number(sv.StormMoodDarkening, d.darkening), 0, 50) / 100,
        maxHours = clamp(number(sv.StormMoodMaxHours, d.maxHours), 0, 72),
    }
end

function StormMoodCore.rainStrength(cm)
    if cm.isSnowing and cm:isSnowing() then return 0 end
    if cm.getSnowIntensity and (cm:getSnowIntensity() or 0) > 0.01 then return 0 end
    local p = cm:getPrecipitationIntensity() or 0
    local span = StormMoodCore.RAIN_FULL - StormMoodCore.RAIN_START
    return clamp((p - StormMoodCore.RAIN_START) / span, 0, 1)
end

local function approach(value, target, step)
    if value < target then return math.min(target, value + step) end
    return math.max(target, value - step)
end

local function floats(cm)
    local CM = ClimateManager or {}
    return cm:getClimateFloat(CM.FLOAT_DESATURATION or 0),
        cm:getClimateFloat(CM.FLOAT_DAYLIGHT_STRENGTH or 11)
end

local function setModded(cf, value)
    if not cf then return end
    cf:setModdedValue(value)
    cf:setModdedInterpolate(1)
    cf:setEnableModded(true)
end

local function releaseModded(cf)
    if not cf then return end
    cf:setEnableModded(false)
    cf:setModdedInterpolate(0)
end

function StormMoodCore.release(cm)
    local S = StormMoodCore.S
    if not S.active then return end
    local desat, daylight = floats(cm)
    releaseModded(desat)
    releaseModded(daylight)
    S.active = false
    print("[HGTS] storm mood off")
end

-- Desaturation/daylight for the current weight, from vanilla values.
function StormMoodCore.blend(cfg, weight, baseDesat, baseDaylight)
    local desat = baseDesat + math.max(0, cfg.desaturation - baseDesat) * weight
    local daylight = baseDaylight * (1 - cfg.darkening * weight)
    return desat, daylight
end

-- Called on every climate tick (once per game minute), after the vanilla values
-- were recomputed and before they are finalised.
function StormMoodCore.Tick(cm)
    if not cm then return end
    local S = StormMoodCore.S
    local cfg = StormMoodCore.settings()

    local now = getGameTime():getWorldAgeHours()
    local dt = 0
    if S.lastHours ~= nil then
        dt = clamp(now - S.lastHours, 0, StormMoodCore.MAX_STEP_HOURS)
    end
    S.lastHours = now

    local rain = cfg.enabled and StormMoodCore.rainStrength(cm) or 0
    if rain > 0 then
        if not S.relieved then S.moodHours = S.moodHours + dt * S.weight end
    else
        S.moodHours = math.max(0, S.moodHours - dt * StormMoodCore.RECOVER_PER_HOUR)
    end
    if cfg.maxHours > 0 and S.moodHours >= cfg.maxHours then
        if not S.relieved then print("[HGTS] long storm: colours return") end
        S.relieved = true
    elseif S.relieved and (cfg.maxHours == 0 or S.moodHours <= 0) then
        S.relieved = false
    end

    local target = S.relieved and 0 or rain
    S.weight = approach(S.weight, target, StormMoodCore.FADE_PER_HOUR * dt)

    if S.weight <= 0.001 then
        S.weight = 0
        StormMoodCore.release(cm)
        return
    end

    local desat, daylight = floats(cm)
    local baseDesat = desat and desat:getInternalValue() or 0
    local baseDaylight = daylight and daylight:getInternalValue() or 0
    local newDesat, newDaylight = StormMoodCore.blend(cfg, S.weight, baseDesat, baseDaylight)
    setModded(desat, newDesat)
    setModded(daylight, newDaylight)
    if not S.active then print("[HGTS] storm mood on") end
    S.active = true
end

function StormMoodCore.install()
    if StormMoodCore.installed then return end
    if isClient and isClient() then return end
    StormMoodCore.installed = true
    Events.OnClimateTick.Add(function(cm)
        local ok, err = pcall(StormMoodCore.Tick, cm or getClimateManager())
        if not ok and not StormMoodCore.reportedError then
            StormMoodCore.reportedError = true
            print("[HGTS] storm mood error: " .. tostring(err))
        end
    end)
end

return StormMoodCore
