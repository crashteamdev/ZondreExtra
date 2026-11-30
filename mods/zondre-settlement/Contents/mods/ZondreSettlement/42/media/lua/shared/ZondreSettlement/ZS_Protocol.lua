-- Command payload sanitizers. Everything a client sends is clamped and typed
-- here before the server looks at it.

require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Territory"

local ZS = ZondreSettlement
local P = {}
ZS.Protocol = P

P.ROLES = { follow = true, idle = true, rest = true, guard = true, patrol = true, scavenger = true, farmer = true,
    quarantine = true, watch = true, medic = true, cook = true, builder = true, cleaner = true, radio = true }
P.SUPPLIES = { any = true, food = true, water = true, medical = true, ammo = true, weapons = true,
    tools = true, materials = true }
P.POINTS = { depot = true, hearth = true, post = true, storage = true, unpost = true, unstorage = true,
    quarantine = true }

-- minimum milliseconds between two commands of one player
P.intervals = {
    giveEquipment = 500, contextDone = 250,
    hello = 2000, claimBuilding = 1000, claimRect = 1000, unclaim = 500, setPoint = 250, farmPlot = 500,
    addOwner = 1000, removeOwner = 1000, recruitAsk = 1500, setRole = 250, dismiss = 1000, gift = 500,
    askMood = 1500, confront = 3000, deliver = 1000, farmAct = 500, detail = 500, probe = 2000,
    abandon = 3000, done = 100, trade = 1000, sendAway = 1000,
    mediate = 2000, examine = 3000, declineRequest = 1000, challengeTalk = 3000, challengeDeputy = 3000,
    forkChoice = 1000, sendRumor = 1500, sendRescue = 1500,
    dealAnswer = 1500, recruitGroup = 3000, leaveSettlement = 3000, locate = 1000, runRepeat = 500,
    resizeArea = 500, setArea = 500, dumpZone = 500, clearDump = 500,
}
P.defaultInterval = 250

local function num(value, low, high)
    value = tonumber(value)
    if value == nil or value ~= value then return nil end
    if low ~= nil and value < low then return nil end
    if high ~= nil and value > high then return nil end
    return value
end

local function coord(value) return num(value, -100000, 100000) end
local function level(value) return math.floor(num(value, -32, 32) or 0) end

local function str(value, maxLength)
    if type(value) ~= "string" then return nil end
    if #value == 0 or #value > (maxLength or 64) then return nil end
    return value
end

function P.point(args)
    local x, y = coord(args.x), coord(args.y)
    if x == nil or y == nil then return nil end
    return { x = x, y = y, z = level(args.z) }
end

function P.rect(args)
    local x1, y1, x2, y2 = coord(args.x1), coord(args.y1), coord(args.x2), coord(args.y2)
    if x1 == nil or y1 == nil or x2 == nil or y2 == nil then return nil end
    return ZS.Territory.normalize({ x1 = x1, y1 = y1, x2 = x2, y2 = y2 })
end

function P.uid(args)
    return str(args.uid, 64)
end

-- the second settler of a pair (mediate)
function P.other(args)
    return str(args.other, 64)
end

-- an answer to a fork on the road: "a" or "b"
function P.choice(args)
    if args.choice == "a" or args.choice == "b" then return args.choice end
    return nil
end

function P.on(args)
    if args.on == true or args.on == false then return args.on end
    return nil
end

function P.accept(args)
    if args.accept == true or args.accept == false then return args.accept end
    return nil
end

function P.rumor(args)
    return str(args.rumor, 16)
end

function P.index(args)
    local value = num(args.idx, 1, 16)
    return value and math.floor(value) or nil
end

function P.sid(args)
    return str(args.sid, 32)
end

function P.role(args)
    local role = str(args.role, 16)
    if role == nil or P.ROLES[role] ~= true then return nil end
    local params = {}
    local raw = type(args.params) == "table" and args.params or {}
    if raw.supply ~= nil and P.SUPPLIES[raw.supply] == true then params.supply = raw.supply end
    if raw.post ~= nil then params.post = math.floor(num(raw.post, 1, 32) or 1) end
    if type(raw.dest) == "table" then params.dest = P.point(raw.dest) end
    if raw.repeatRuns ~= nil then params.repeatRuns = raw.repeatRuns == true end
    return role, params
end

function P.pointKind(args)
    local kind = str(args.kind, 16)
    if kind == nil or P.POINTS[kind] ~= true then return nil end
    return kind
end

function P.name(args)
    local name = str(args.name, 48)
    if name == nil then return nil end
    if string.find(name, "[%c]") then return nil end
    return name
end

function P.lang(args)
    if args.lang == "RU" then return "RU" end
    return "EN"
end

function P.itemId(args)
    return num(args.itemId, -2147483648, 2147483647)
end

-- a list of whole item ids (a stack handed over at once); nil if any is bad
function P.itemIds(args, limit)
    local list = args.itemIds
    if type(list) ~= "table" then return nil end
    local result = {}
    for i = 1, (limit or 200) + 1 do
        local value = list[i]
        if value == nil then break end
        if i > (limit or 200) then return nil end
        value = num(value, -2147483648, 2147483647)
        if value == nil or value % 1 ~= 0 then return nil end
        result[i] = value
    end
    if #result == 0 then return nil end
    return result
end

function P.farmKind(args)
    if args.kind == "water" or args.kind == "harvest" then return args.kind end
    return nil
end

return P
