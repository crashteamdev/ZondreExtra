-- Original addon; depends on A-Life, never copies or edits its files.
GloomBoxWhiteChor = GloomBoxWhiteChor or {}
local C = GloomBoxWhiteChor
C.version = "0.5.16"
C.protocol = 1
C.module = "GloomBoxWhiteChor"
C.faction = "gloombox_white_chor"
C.roles = { gloombox_chor_novice = "novice", gloombox_chor_preacher = "preacher",
    gloombox_chor_cleanser = "cleanser", gloombox_chor_guard="guard",
    gloombox_chor_guard_shotgun="guard", gloombox_chor_guard_rifle="guard" }
C.names = { novice = "Послушник Белого хора", preacher = "Проповедник Белого хора",
    cleanser = "Очищающий Белого хора", guard="Хранитель Белого хора" }
C.lines = {
    procession = { "Белое не просит пощады. Следуйте за хором.",
        "Не бойтесь рук, которые тянутся из тьмы.", "Мы идём туда, где заканчивается страх." },
    novice = { "Я здесь. Я больше не стану сопротивляться.",
        "Примите меня в хор.", "Пусть грязный мир оставит меня." },
    preacher = { "Откройте ладони. Пусть они увидят, что вы не держитесь за этот мир.",
        "Не мешай обряду, путник. Отойди от белых одежд.", "Хор ждёт тех, кто приходит сам." },
    gather = { "Сюда! Все сюда! Услышьте мой голос!", "Подойдите ближе! Хор ждёт вас!",
        "Я здесь, в белом! Идите на мой голос!" },
    warning = { "ОТОЙДИТЕ! ЧЕРЕЗ ШЕСТЬ СЕКУНД Я ОЧИЩУ ЭТО МЕСТО!" },
    exit = { "Хор стал тише. Но наша дорога ещё не окончена.", "Белая дорога зовёт дальше." },
}
function C.copy(t)
    if type(t) ~= "table" then return t end
    local result = {}; for k, v in pairs(t) do result[k] = C.copy(v) end; return result
end
function C.position(body)
    return { x = body:getX(), y = body:getY(), z = body:getZ() }
end
function C.distance(a, b)
    if a == nil or b == nil or math.abs((a.z or 0) - (b.z or 0)) > 0.5 then return math.huge end
    return math.sqrt((a.x-b.x)^2 + (a.y-b.y)^2)
end
function C.role(actor)
    return actor and actor.factionId == C.faction and C.roles[actor.profileId] or nil
end
-- Quest items may be inside a carried bag. Return its owner for the server transfer.
function C.findCarriedItem(inventory,matches,depth,seen)
    depth=depth or 0
    if not inventory or depth>3 or not inventory.getItems then return end
    seen=seen or {}
    if seen[inventory] then return end
    seen[inventory]=true
    local items=inventory:getItems()
    for i=0,items:size()-1 do
        local item=items:get(i)
        if matches(item) then return item,inventory end
        if item.getInventory then
            local found,owner=C.findCarriedItem(item:getInventory(),matches,depth+1,seen)
            if found then return found,owner end
        end
    end
end
function C.finite(n)
    return type(n) == "number" and n == n and math.abs(n) < 1000000
end
function C.validDirective(d)
    return type(d) == "table" and d.protocol == C.protocol and type(d.uid) == "string"
        and #d.uid <= 64 and C.finite(d.generation) and d.generation >= 0
        and ({ walk=true, hold=true, surrender=true, gather=true, watch=true, guard=true })[d.phase] == true
        and (d.pace==nil or d.pace=="walk" or d.pace=="run")
        and type(d.target) == "table" and C.finite(d.target.x) and C.finite(d.target.y)
        and C.finite(d.target.z) and d.target.z == 0
        and C.finite(d.sequence) and C.finite(d.leaseMs) and d.leaseMs >= 0 and d.leaseMs <= 15000
        and (d.phase~='guard' or C.validDefense(d.defense))
end
function C.validDefense(d)
    if type(d)~='table' or type(d.anchor)~='table' or not C.finite(d.anchor.x)
        or not C.finite(d.anchor.y) or d.anchor.z~=0 then return false end
    if d.kind=='none' then return true end
    if d.kind=='actor' then return type(d.uid)=='string' and #d.uid<=64 and C.finite(d.generation) end
    if d.kind=='player' then return type(d.name)=='string' and #d.name<=128 end
    return d.kind=='zombie' and C.finite(d.onlineId) and d.onlineId>=0
end
return C
