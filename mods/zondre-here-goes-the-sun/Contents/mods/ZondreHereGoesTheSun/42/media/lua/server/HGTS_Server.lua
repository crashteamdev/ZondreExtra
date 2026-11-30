local HGTS = require("HGTS_Core")

local function HGTS_ServerApply()
    HGTS.applyForCurrentWeather()
end

Events.OnGameStart.Add(HGTS_ServerApply)
Events.OnLoad.Add(HGTS_ServerApply)
-- Zondre: OnGameStart/OnLoad never fire on a dedicated server, and in MP only
-- the server's sky colours count (clients receive them), so pick on start and
-- re-pick every new day there as well.
Events.OnServerStarted.Add(HGTS_ServerApply)
Events.EveryHours.Add(HGTS.applyIfNewDay)

if Events.OnWeatherPeriodStart then
    Events.OnWeatherPeriodStart.Add(HGTS_ServerApply)
end
