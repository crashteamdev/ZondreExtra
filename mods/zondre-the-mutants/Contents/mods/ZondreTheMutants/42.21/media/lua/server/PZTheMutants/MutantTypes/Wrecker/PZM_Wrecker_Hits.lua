--[[
    PZM_Wrecker_Hits.lua
    Author: SiaCatty

    Server handling for victim-client Wrecker collision claims.
]]

require "PZTheMutants/PZM_HitClaims"
require "PZTheMutants/PZM_Logger"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker_Actions"
require "PZTheMutants/MutantTypes/Wrecker/PZM_Wrecker_Impact"

PZTheMutants.WreckerHits = PZTheMutants.WreckerHits or {}

local WreckerHits = PZTheMutants.WreckerHits
local WreckerActions = PZTheMutants.WreckerActions
local WreckerImpact = PZTheMutants.WreckerImpact
local HitClaims = PZTheMutants.HitClaims
local Logger = PZTheMutants.Logger

local LOG_SOURCE = "WreckerHits"

---@param action PZMMutantActionRuntime
---@param claim PZMHitClaim
---@return boolean
local function PZM_isSprintClaim(action, claim)
    return type(action.context) == "table"
        and type(action.context.sprintTransitionSequence) == "number"
        and claim.transitionSequence
            == action.context.sprintTransitionSequence
end

---@param name string
---@param fallback any
---@return any
local function PZM_getSandboxOptionValue(name, fallback)
    local options = getSandboxOptions()

    if options == nil then
        return fallback
    end

    local option = options:getOptionByName(name)

    if option == nil then
        return fallback
    end

    local value = option:getValue()

    if value == nil then
        return fallback
    end

    return value
end

---@param player IsoPlayer
---@param damage number
---@return number
local function PZM_applyCrashDamageModifiers(player, damage)
    if CharacterTrait ~= nil then
        if player:hasTrait(CharacterTrait.FAST_HEALER) then
            damage = damage * 0.8
        elseif player:hasTrait(CharacterTrait.SLOW_HEALER) then
            damage = damage * 1.2
        end
    end

    local injurySeverity = PZM_getSandboxOptionValue(
        "InjurySeverity",
        2
    )

    if injurySeverity == 1 then
        damage = damage * 0.5
    elseif injurySeverity == 3 then
        damage = damage * 1.5
    end

    -- Vanilla BaseVehicle.addRandomDamageFromCrash() applies the vehicle's playerDamageProtection here. 
    -- Wrecker impact has no vehicle occupant or vehicle script, so that vehicle-only modifier is intentionally omitted.
    return damage * 0.9
end

---@param bodyPart BodyPart
---@param realDamage number
---@return string|nil
local function PZM_applyCrashInjury(bodyPart, realDamage)
    if realDamage > 40 and ZombRand(12) == 0 then
        bodyPart:generateDeepWound()
        return "deep-wound"
    end

    if realDamage <= 50
        or ZombRand(10) ~= 0
        or PZM_getSandboxOptionValue("BoneFracture", true) ~= true then
        return nil
    end

    local bodyPartType = bodyPart:getType()

    -- Vanilla crash damage turns neck/groin fracture rolls into deep wounds.
    if bodyPartType == BodyPartType.Neck
        or bodyPartType == BodyPartType.Groin then
        bodyPart:generateDeepWound()
        return "deep-wound"
    end

    local fractureMin = ZombRandFloat(
        10.0,
        realDamage + 10.0
    )
    local fractureMax = ZombRandFloat(
        realDamage + 20.0,
        realDamage + 30.0
    )

    bodyPart:generateFracture(
        ZombRandFloat(fractureMin, fractureMax)
    )

    return "fracture"
end

---@param player IsoPlayer
---@return boolean
---@return string|nil
local function PZM_applyChargeDamage(player)
    local bodyDamage = player:getBodyDamage()

    if bodyDamage == nil
        or BodyPartType == nil then
        return false, "body-damage-unavailable"
    end

    -- Keep the existing Wrecker collision semantics for invulnerable players.
    -- Vanilla vehicle crashes separately skip God Mode occupants as well.
    if player:isInvincible()
        or player:isGodMod() then
        return true, nil
    end

    local firstBodyPartIndex = BodyPartType.ToIndex(
        BodyPartType.Hand_L
    )
    local bodyPartCount = BodyPartType.ToIndex(
        BodyPartType.MAX
    )

    if type(firstBodyPartIndex) ~= "number"
        or type(bodyPartCount) ~= "number"
        or firstBodyPartIndex < 0
        or bodyPartCount <= firstBodyPartIndex then
        return false, "body-part-table-unavailable"
    end

    local crashDamage = WreckerActions.Config.CHARGE_CRASH_DAMAGE
    local damagedBodyPartNum = 1

    -- Exact vanilla BaseVehicle.addRandomDamageFromCrash() thresholds.
    if crashDamage > 40 then
        damagedBodyPartNum = ZombRand(1, 3)
    end

    if crashDamage > 70 then
        damagedBodyPartNum = ZombRand(2, 4)
    end

    local totalDamage = 0
    local injuryCount = 0

    for _ = 1, damagedBodyPartNum do
        local bodyPartIndex = ZombRand(
            firstBodyPartIndex,
            bodyPartCount
        )
        local bodyPartType = BodyPartType.FromIndex(
            bodyPartIndex
        )
        local bodyPart = bodyDamage:getBodyPart(bodyPartType)

        if bodyPart ~= nil then
            local realDamage = math.max(
                ZombRandFloat(
                    crashDamage - 15.0,
                    crashDamage
                ),
                5.0
            )

            realDamage = PZM_applyCrashDamageModifiers(
                player,
                realDamage
            )

            bodyPart:AddDamage(realDamage)
            totalDamage = totalDamage + realDamage

            local injury = PZM_applyCrashInjury(
                bodyPart,
                realDamage
            )

            if injury ~= nil then
                injuryCount = injuryCount + 1
            end

            Logger.debug(
                LOG_SOURCE,
                "Applied Wrecker crash injury: player=%s bodyPart=%s damage=%.2f injury=%s",
                tostring(player:getUsername()),
                tostring(BodyPartType.ToString(bodyPartType)),
                realDamage,
                tostring(injury)
            )
        end
    end

    bodyDamage:Update()
    sendDamage(player)

    Logger.debug(
        LOG_SOURCE,
        "Applied Wrecker crash damage: player=%s severity=%s bodyParts=%s totalPartDamage=%.2f injuries=%s",
        tostring(player:getUsername()),
        tostring(crashDamage),
        tostring(damagedBodyPartNum),
        totalDamage,
        tostring(injuryCount)
    )

    return true, nil
end

---@param runtime PZMMutantRuntime
---@param action PZMMutantActionRuntime
---@param player IsoPlayer
---@param claim PZMHitClaim
---@return boolean
---@return string|nil
function WreckerHits.handleClaim(runtime, action, player, claim)
    if not PZM_isSprintClaim(action, claim) then
        return false, "sprint-transition-does-not-match"
    end

    if claim.claimKind == HitClaims.ClaimKind.WORLD_COLLISION then
        if action.phaseId ~= WreckerActions.PhaseId.SPRINT then
            return false, "charge-sprint-not-active"
        end

        local face, faceError = WreckerImpact.resolveClaimFace(
            runtime,
            claim
        )

        if face == nil then
            return false, faceError
        end

        local requested, requestError =
            WreckerActions.requestCrash(
                runtime,
                "client-world-collision"
            )

        if not requested then
            return false, requestError
        end

        local destroyCallSucceeded,
            destroyed,
            destroyError,
            destroyedCount = pcall(
                WreckerImpact.destroyClaimedFace,
                runtime,
                face
            )

        if not destroyCallSucceeded then
            local unhandledError = destroyed

            destroyed = false
            destroyedCount = 0
            destroyError = "unhandled-destruction-error:"
                .. tostring(unhandledError)
        end

        if not destroyed then
            -- The collision itself remains valid and Crash Recovery must not be rolled back.
            -- Destruction is fail-stop: the server leaves the first non-progressing layer and everything behind it alone.
            Logger.warn(
                LOG_SOURCE,
                "Wrecker face destruction stopped: runtimeId=%s direction=%s completedPasses=%s reason=%s",
                tostring(runtime.runtimeId),
                tostring(claim.impactDir),
                tostring(destroyedCount),
                tostring(destroyError)
            )
        end

        Logger.debug(
            LOG_SOURCE,
            "Accepted Wrecker world collision: runtimeId=%s reporter=%s direction=%s destructionPasses=%s",
            tostring(runtime.runtimeId),
            tostring(player:getUsername()),
            tostring(claim.impactDir),
            tostring(destroyedCount)
        )

        return true, nil
    end

    if claim.claimKind ~= HitClaims.ClaimKind.HIT then
        return false, "unsupported-claim-kind"
    end

    -- A victim claim may arrive after the server has already left Sprint.
    -- Accept it only during either recovery and only for the exact Sprint transition sequence that the victim observed.
    if action.phaseId ~= WreckerActions.PhaseId.SPRINT
        and action.phaseId ~= WreckerActions.PhaseId.RECOVERY
        and action.phaseId
            ~= WreckerActions.PhaseId.CRASH_RECOVERY then
        return false, "charge-hit-window-expired"
    end

    return PZM_applyChargeDamage(player)
end
