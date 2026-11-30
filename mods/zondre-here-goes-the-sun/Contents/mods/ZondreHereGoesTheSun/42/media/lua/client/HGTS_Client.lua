local HGTS = require("HGTS_Core")
-- Zondre: the storm mood runner moved to shared/HGTS_StormMood.lua.

local function HGTS_ClientApply()
    HGTS.applyForCurrentWeather()
end

-- Zondre: day change by world age (shared with the server), not day of month.
Events.EveryHours.Add(HGTS.applyIfNewDay)
Events.OnGameStart.Add(HGTS_ClientApply)
Events.OnLoad.Add(HGTS_ClientApply)
