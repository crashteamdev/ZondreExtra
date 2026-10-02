-- Zondre fork: settings of the horde growth / cohesion features.
-- Sandbox page "Zondre Hordes" (SandboxVars.ZondreHordes.*); the defaults
-- below mirror sandbox-options.txt and are used when a value is missing.

ZWZConfig = ZWZConfig or {}

ZWZConfig.defaults = {
    -- the server forms and leads hordes, owning clients execute (false = client-side hordes)
    ServerHordes = true,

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

-- Internal tuning of the server-side horde brain (not sandbox options).
ZWZConfig.server = ZWZConfig.server or {
    ScanPerTick = 150,          -- zombies looked at per server tick
    EntryTtlMs = 5000,          -- a zombie not seen by the scan for this long is forgotten
    FlushIntervalMs = 200,      -- orders are batched and sent this often
    KeepAliveMs = 10000,        -- managed zombies are re-confirmed to their owner this often
    ManagedTtlMs = 30000,       -- a client lets go of a zombie the server stopped talking about
    BusyMs = 60000,             -- a zombie with a target / alerted stays out of hordes this long
    ArriveRadius = 3,           -- tiles; a leader this close to its target has arrived
    StuckMs = 6000,             -- a leader that did not move for this long is ready again
    BudgetMs = 2,               -- horde work per server tick
    UpkeepIntervalMs = 250,     -- each horde is looked after this often
    GridIntervalMs = 1000,      -- the loner grid and the seed queue are rebuilt this often
    MovingWindowMs = 3000,      -- a zombie that moved within this window is walking
    MaxOrdersPerMessage = 200,  -- orders per server command
    StatsIntervalMs = 60000,    -- server log line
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

-- Hordes are led by the server brain (or the SP brain) instead of each client.
function zwzServerHordes()
    return SandboxVars ~= nil and SandboxVars.WanderingZombies ~= nil and
        SandboxVars.WanderingZombies.Hordes == true and zwzGet("ServerHordes") == true
end

function zwzCohesionEnabled()
    return zwzGet("Cohesion") == true
end
