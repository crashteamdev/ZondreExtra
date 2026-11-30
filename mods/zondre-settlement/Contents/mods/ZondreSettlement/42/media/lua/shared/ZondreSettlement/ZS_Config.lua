-- Sandbox page "ZondreSettlement" (SandboxVars.ZondreSettlement.*). The defaults
-- below mirror sandbox-options.txt and are used when a value is missing.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement

ZS.defaults = {
    Enabled = true,
    SmartNPCEnabled = false,       -- server startup only; ALL settlements, no player/per-NPC switch

    -- size limits
    MaxMembers = 8,
    MaxTerritoryArea = 10000,
    MaxRects = 10,
    YardMargin = 6,

    -- recruitment
    RecruitDifficulty = 2,          -- 1 easy, 2 normal, 3 hard
    AllowRecruitFromGroups = true,  -- NPCs who travel with others may leave them (harder)
    AllowRecruitOutposts = false,   -- outpost garrisons
    AllowRecruitScripted = false,   -- encounters / admin-spawned NPCs
    AutoIdleOnArrival = true,       -- a follower arriving home switches to free time
    FollowersRide = true,           -- followers get into the leader's car with them
    GroupRecruitment = true,        -- a group's leader may bring the whole group (harder, riskier)

    -- bad actors
    BadActors = 2,                  -- 1 off, 2 rare, 3 normal, 4 common
    TraitorViolence = true,
    TraitorStrikesOnlyWhileOnline = true,
    TraitorRoadBetrayal = true,     -- a schemer following an owner may betray them far from the base
    FalseHints = true,              -- innocents can look guilty; schemers frame others
    TraitorCollusion = true,        -- two bad settlers may plot together
    RaidInsiders = true,            -- a bad settler may open the doors on raid night
    TraitorDeals = true,            -- a cornered traitor offers a gang den for their freedom
    ConfrontEvidence = 2,           -- clue points needed to confront someone (0: any time)

    -- scavenging
    ScavengeMinHours = 6,
    ScavengeMaxHours = 18,
    ScavengeRisk = 100,             -- percent
    LootMultiplier = 100,           -- percent
    RunEvents = true,               -- forks on the road: the owners (or the runner) decide
    RunRescues = true,              -- a run gone wrong may leave the runner trapped, waiting for help
    RescueZombies = 6,              -- zombies around a trapped runner when help comes near
    RunRumors = true,               -- rumors of stashes, gang dens and survivors to send runs to

    -- economy
    Economy = true,
    FoodPerMemberPerDay = 100,      -- hunger units (1 unit ~ 0.01 of a full belly)
    WaterPerMemberPerDay = 2,       -- litres
    EconomyWhileOwnersOffline = false,

    -- guests and raids
    Visitors = 3,                   -- 1 off, 2 rare, 3 normal, 4 often
    Raids = 3,                      -- 1 off, 2 rare, 3 normal, 4 often
    RaidMinDay = 5,
    SettlementRaidHeat = true,      -- fame counts as A-Life base heat

    -- inner life
    Relationships = true,           -- friendships, couples, feuds, ultimatums
    HiddenBites = true,             -- a wounded settler may hide a bite and turn
    PersonalRequests = true,
    LeaderChallenges = true,

    -- work
    Skills = true,                  -- skills from their past life that grow with the work
    Fatigue = true,                 -- work tires, the overworked drop their tools and sleep
    CleanerGraffiti = true,         -- cleaners scrub graffiti off the walls (with petrol)
    CleanerCorpseDelayHours = 1,    -- hours a body lies before a cleaner hauls it off (time to loot it)
    DumpMaxDistance = 40,           -- tiles the dump may lie from the territory

    -- farming
    RealFarming = true,
    FarmerHarvest = true,           -- farmers harvest ripe crops into the storage (when the game allows it)
    AbstractFarmYield = 100,        -- percent

    -- interface
    Tutorial = true,                -- first steps and one-time hints for new players (each can turn them off)

    -- debug
    ShowExactStats = false,
    DebugLog = false,
}

-- Internal tuning (not sandbox options).
ZS.tuning = {
    pollIntervalMs = 2000,         -- server member poll
    pollBudget = 20,                -- members looked at per poll
    deltaFlushMs = 500,
    claimReach = 40,                -- tiles a player may stand from a claim
    interactReach = 6,              -- tiles for invite / gift / confront
    deliverReach = 4,
    farmReach = 3,
    followRunTiles = 8,
    followTimeoutMs = 2500,
    guardLeaderTiles = 6,           -- a follower fights what comes this close to the leader
    followGuardReach = 25,          -- ... while the follower is this close to the leader
    followLeash = 12,               -- a follower does not chase further from the leader
    lostLeaderTiles = 150,          -- an unseen follower this far from the leader...
    lostLeaderHours = 0.5,          -- ...for this long gives up and walks home
    homeLegTiles = 30,              -- walking home from afar: one leg at a time
    homeMargin = 2,                 -- door/territory tolerance around rects
    candidatePruneHours = 24 * 7,
    askPenaltyWindowHours = 6,
    probationHours = 24,
    strikeWindowMs = 180000,
    journalSize = 60,
    remat = { maxPerDay = 3 },
    -- followers riding along (ZS_Ride)
    ride = {
        tickMs = 200,
        boardTiles = 20,            -- followers this close to the leader's stopped car get in
        stopKmh = 3,                -- "stopped": nobody gets in or out faster than this
        trackMinMs = 150,           -- speed is measured over at least this long...
        trackStaleMs = 2000,        -- ...and a measurement older than this is dropped
        leaveKmh = 6,               -- the car drives off while someone walks to it: left behind
        runTiles = 4,               -- further from the door than this: run to it
        reach = 1.0,                -- the executor walks this close to the door
        arriveTiles = 1.6,          -- the server takes them as at the door
        redirectTiles = 1.5,        -- the door moved this far: walk to where it is now
        boardTimeoutMs = 25000,
        lockedWaitMs = 20000,       -- waiting at a locked door before giving up
        retryMs = 8000,             -- after a failed boarding
        rejoinMs = 1500,            -- after getting out (the leader may get back in)
        enterDelayMs = 450,         -- door opens ... body gets in
        closeDelayMs = 750,         -- ... door shuts
        exitDelayMs = 300,          -- the leader is out ... first door opens
        exitStaggerMs = 550,        -- one passenger after another
        appearDelayMs = 350,        -- door opens ... body steps out
        spawnTries = 4,
        spawnRetryMs = 800,
        carryMs = 3000,             -- riders' record follows the car this often
        offlineGraceMs = 300000,    -- the leader logged off in the car: riders wait this long
        fxTiles = 60,               -- door sounds for players this close
        chatter = 0.35,             -- chance of a word on the way to the car
    },
}

local function sandbox()
    return SandboxVars ~= nil and SandboxVars.ZondreSettlement or nil
end

function ZS.get(key)
    local vars = sandbox()
    -- not `vars and vars[key] or nil`: that would turn a sandbox `false` into the default
    local value
    if vars ~= nil then value = vars[key] end
    if value == nil then value = ZS.defaults[key] end
    return value
end

function ZS.getNumber(key)
    return tonumber(ZS.get(key)) or tonumber(ZS.defaults[key]) or 0
end

function ZS.enabled()
    return ZS.get("Enabled") ~= false
end

-- 0 off, 1 rare, 2 normal, 3 common
function ZS.badActorLevel()
    return math.max(0, math.min(3, ZS.getNumber("BadActors") - 1))
end

return ZS
