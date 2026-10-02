if isServer() then return end

-- Zondre fork: horde cohesion.
--
-- Upstream sends a horde leader to a fresh random point every move, so hordes
-- zigzag and followers string out behind. Here:
--   * a wandering leader keeps a heading and only turns by up to HeadingJitter
--     degrees per move, so the horde travels somewhere instead of milling about;
--   * a leader whose followers fell behind (more than StragglerShare percent
--     farther than CohesionRadius) waits for them, at most StragglerWaitMs;
--   * a follower that fell behind walks back to its leader (catch-up path).

require "ZWZ_Config"
require "RYUKU_WanderingZombies_Vector"
require "RYUKU_WanderingZombies_Utility"

-- WZUpdate wander branch for leaders: next target along the horde's heading.
-- Returns nil when cohesion is off, so the caller keeps the upstream target.
function zwzHordeWanderTarget(zombiePos, zData, maxTravel)
    if not zwzCohesionEnabled() then return nil end

    local jitter = math.max(0, math.floor(zwzGet("HeadingJitter")))
    local heading = zData.zwzHeading
    if heading == nil then
        heading = ZombRand(0, 360)
    else
        heading = heading + ZombRand(-jitter, jitter + 1)
    end
    heading = heading % 360
    zData.zwzHeading = heading

    local dist = ZombRand(math.floor(maxTravel / 2), maxTravel + 1)
    local rad = math.rad(heading)
    return WZVector:copy({
        x = zombiePos.x + math.cos(rad) * dist,
        y = zombiePos.y + math.sin(rad) * dist,
    })
end

-- WZUpdate, before a leader picks a new target: true = stay and wait
function zwzLeaderWaitsForStragglers(zData, zombiePos)
    if not zwzCohesionEnabled() or not zData.isLeader or zData.followers == nil then return false end
    if not wzIsReadyMove(zData) then return false end

    local followers = zData.followers
    local total = followers:size()
    if total == 0 then return false end

    local radius = zwzGet("CohesionRadius")
    local far = 0
    local link = followers.first
    for _ = 1, total do
        if WZVector:new(link.ref.zed):distanceTo(zombiePos) > radius then far = far + 1 end
        link = link.next
    end

    if far * 100 <= total * zwzGet("StragglerShare") then
        zData.zwzWaitSinceMs = nil
        return false
    end

    local now = getTimeInMillis()
    if zData.zwzWaitSinceMs == nil then zData.zwzWaitSinceMs = now end
    if now - zData.zwzWaitSinceMs >= zwzGet("StragglerWaitMs") then
        -- waited long enough, move on and let the rest catch up or drop out
        zData.zwzWaitSinceMs = nil
        return false
    end

    return true
end

-- WZUpdate follower branch: a follower that fell behind walks back to its leader
function zwzFollowerCatchUp(zombie, zData, zombiePos)
    if not zwzCohesionEnabled() or zData.leader == nil then return end
    if zombie:isMoving() or zombie:hasPath() then return end

    local now = getTimeInMillis()
    if zData.zwzNextCatchUpMs ~= nil and now < zData.zwzNextCatchUpMs then return end

    local leaderPos = WZVector:new(zData.leader)
    if zombiePos:distanceTo(leaderPos) <= zwzGet("CohesionRadius") then return end

    zData.zwzNextCatchUpMs = now + zwzGet("CatchUpIntervalMs")
    wzDoPath(zombie, leaderPos:addRandNoZero(SandboxVars.ZombieConfig.RallyGroupRadius), zData.leader:getZ(), true)
end
