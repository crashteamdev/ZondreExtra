-- Zondre fork: settings of the horde growth / cohesion features.
-- Sandbox page "Zondre Hordes" (SandboxVars.ZondreHordes.*); the defaults
-- below mirror sandbox-options.txt and are used when a value is missing.

ZWZConfig = ZWZConfig or {}

ZWZConfig.defaults = {
    -- gradual growth
    Growth = true,
    SeedSize = 4,              -- members of a newly formed horde (0 = vanilla Rally Group Size)
    RecruitRadius = 12,        -- tiles; capped by Rally Travel Distance
    RecruitIntervalMs = 4000,  -- a leader recruits at most one loner per interval
    MaxHordeSize = 60,         -- leader + followers, applies to recruiting and merging (0 = no cap)
    GatherWaitMs = 15000,      -- a leader stays put at most this long while loners can still join

    -- cohesion
    Cohesion = true,
    CohesionRadius = 8,        -- tiles; followers farther than this are stragglers
    StragglerShare = 30,       -- percent of stragglers that makes the leader wait
    StragglerWaitMs = 20000,   -- the leader waits at most this long
    CatchUpIntervalMs = 3000,  -- a straggler gets a catch-up path at most this often
    HeadingJitter = 35,        -- degrees a wandering horde may turn per move
}

function zwzGet(key)
    local vars = SandboxVars and SandboxVars.ZondreHordes
    local value = vars and vars[key]
    if value == nil then value = ZWZConfig.defaults[key] end
    return value
end

function zwzGrowthEnabled()
    return zwzGet("Growth") == true
end

function zwzCohesionEnabled()
    return zwzGet("Cohesion") == true
end
