if isServer() then return end

-- Zondre fork: gradual horde growth.
--
-- Upstream groups every waiting zombie within Rally Travel Distance into a
-- horde at once. Here a new horde starts as a small seed (SeedSize) and then
-- each leader recruits at most one nearby loner per RecruitIntervalMs, so
-- hordes visibly build up while they move. MaxHordeSize caps recruiting and
-- merging.

require "ZWZ_Config"
require "RYUKU_WanderingZombies_Vector"
require "RYUKU_WanderingZombies_Utility"

local function hordeSize(zData)
    return 1 + ((zData.followers and zData.followers:size()) or 0)
end

local function hasRoom(zData, extra)
    local maxSize = zwzGet("MaxHordeSize")
    return maxSize <= 0 or hordeSize(zData) + (extra or 1) <= maxSize
end

local function recruitRadius()
    return math.min(zwzGet("RecruitRadius"), SandboxVars.ZombieConfig.RallyTravelDistance)
end

-- createHorde: a new horde stops growing once it reaches the seed size
function zwzSeedFull(startData)
    if not zwzGrowthEnabled() then return false end
    local seed = zwzGet("SeedSize")
    return seed > 0 and startData.isLeader and hordeSize(startData) >= seed
end

-- A waiting zombie close to a leader with room waits to be recruited by it:
-- it neither starts a competing horde (createHorde) nor wanders off (WZUpdate).
-- exceptLeader: the seed currently being built in createHorde.
function zwzNearRecruitingLeader(zombie, exceptLeader)
    if not zwzGrowthEnabled() then return false end

    local _, leaders = wzGetHordeLists()
    local pos = WZVector:new(zombie)
    local radius = recruitRadius()
    local link = leaders.first
    for _ = 1, leaders:size() do
        local leader, lData = link.ref.zed, link.ref.data
        if leader ~= exceptLeader and hasRoom(lData) and leader:getZ() == zombie:getZ() and
            pos:distanceTo(WZVector:new(leader)) <= radius
        then
            return true
        end
        link = link.next
    end
    return false
end

-- mergeHorde: merged hordes respect MaxHordeSize too
function zwzMergeAllowed(aData, bData)
    if not zwzGrowthEnabled() then return true end
    return hasRoom(aData, hordeSize(bData))
end

local function isRecruitable(leader, candidate, cData, leaderPos, radius)
    return cData.isWaiting and not cData.isLeader and cData.leader == nil and
        wzIsValidZombie(candidate) and
        not candidate:getTarget() and candidate:isOutside() and
        candidate:getZ() == leader:getZ() and
        wzIsSpeedAllowed(candidate) and wzIsMatchingSpeed(leader, candidate) and
        leaderPos:distanceTo(WZVector:new(candidate)) <= radius
end

local function findRecruit(leader, waiting, leaderPos, radius)
    local link = waiting.first
    for _ = 1, waiting:size() do
        if isRecruitable(leader, link.ref.zed, link.ref.data, leaderPos, radius) then return link end
        link = link.next
    end
    return nil
end

-- WZUpdate, before a leader picks a new target: a horde with room gathers the
-- loners around it before setting off, at most GatherWaitMs
function zwzLeaderGathering(leader, zData)
    if not zwzGrowthEnabled() or not hasRoom(zData) or not wzIsReadyMove(zData) then
        zData.zwzGatherSinceMs = nil
        return false
    end

    local waiting = wzGetHordeLists()
    if findRecruit(leader, waiting, WZVector:new(leader), recruitRadius()) == nil then
        zData.zwzGatherSinceMs = nil
        return false
    end

    local now = getTimeInMillis()
    if zData.zwzGatherSinceMs == nil then zData.zwzGatherSinceMs = now end
    return now - zData.zwzGatherSinceMs < zwzGet("GatherWaitMs")
end

-- called from wzHordeUpdate; one pass over the leaders within a 1 ms budget
function zwzHordeGrowthUpdate()
    local waiting, leaders = wzGetHordeLists()
    if leaders:size() == 0 or waiting:size() == 0 then return end

    local startMs = getTimeInMillis()
    local now = startMs
    local radius = recruitRadius()
    local interval = zwzGet("RecruitIntervalMs")

    local checked, total = 0, leaders:size()
    while checked < total and waiting:size() > 0 and getTimeInMillis() - startMs <= 1 do
        local leaderLink = leaders:next()
        local leader, lData = leaderLink.ref.zed, leaderLink.ref.data
        checked = checked + 1

        if (lData.zwzNextRecruitMs == nil or now >= lData.zwzNextRecruitMs) and
            hasRoom(lData) and wzIsValidZombie(leader)
        then
            local leaderPos = WZVector:new(leader)
            local recruitLink = findRecruit(leader, waiting, leaderPos, radius)
            if recruitLink ~= nil then
                local recruit, rData = recruitLink.ref.zed, recruitLink.ref.data
                wzRemoveWaiting(rData)
                wzAddFollower(leader, lData, recruit, rData)
                wzDoPath(recruit, (lData.targetPos or leaderPos):addRandNoZero(SandboxVars.ZombieConfig.RallyGroupRadius),
                    leader:getZ(), true)
                lData.zwzNextRecruitMs = now + interval
            end
        end
    end
end
