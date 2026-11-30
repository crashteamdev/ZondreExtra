--[[
    PZM_NetworkProtocol.lua
    Author: SiaCatty

    Shared network protocol identifiers.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.NetworkProtocol = PZTheMutants.NetworkProtocol or {}

local Protocol = PZTheMutants.NetworkProtocol

Protocol.MODULE = "PZTheMutants"

Protocol.Commands = Protocol.Commands or {}

Protocol.Commands.ASSIGN_MUTANT = "AssignMutant"

-- Server -> client
-- Carries a complete authoritative action/phase state. 
-- Both action start and phase changes use this command so duplicate or delayed packets can be handled as idempotent state updates by the client.
Protocol.Commands.ACTION_STATE = "ActionState"

-- Server -> client
-- Clears an action presentation after completion, cancellation, failure, or runtime removal. 
Protocol.Commands.ACTION_STOP = "ActionStop"

-- Client -> server
-- Requests the current authoritative action states after joining or whenever the client needs to rebuild its local presentation cache.
Protocol.Commands.REQUEST_ACTION_SNAPSHOT = "RequestActionSnapshot"

-- Client -> server
-- Reports that one local player intersected an authoritative action hit region.
Protocol.Commands.HIT_CLAIM = "HitClaim"

-- Server -> owning client
-- Replicates only presentation-level player-effect state.
Protocol.Commands.PLAYER_EFFECT_STATE = "PlayerEffectState"

-- Server -> owning client
-- Clears presentation for a player effect that expired or was removed.
Protocol.Commands.PLAYER_EFFECT_STOP = "PlayerEffectStop"
