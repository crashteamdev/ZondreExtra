-- Ways into the settlement window besides the right-click menu:
--   * a key (";" by default, in the game's key bindings under "Zondre Settlement");
--   * a small house button on the left of the screen, with a badge counting what
--     waits for the player (unread journal, answers, people trapped, an alarm).
-- The player can hide the button in the Guide tab. All vanilla calls are guarded.

require "ISUI/ISButton"
require "ZondreSettlement/ZS_Core"
require "ZondreSettlement/ZS_Config"
require "ZondreSettlement/ZS_State"
require "ZondreSettlement/ZS_ClientCache"

local ZS = ZondreSettlement
local State = ZS.State
local Client = ZS.Client
local Hud = ZS.Hud or { button = nil, metrics = { toggles = 0 } }
ZS.Hud = Hud

Hud.KEY = "ZS_OpenPanel"
Hud.ICON = "media/ui/ZondreSettlement/ZS_Hud.png"
Hud.SIZE = 36

local function t(key, fallback, vars) return ZS.text("UI_ZS_" .. key, fallback, vars) end

-- key binding ---------------------------------------------------------------------------------

function Hud.defaultKey()
    local key
    pcall(function() key = Keyboard.KEY_SEMICOLON end)
    return key or 39
end

-- adds our binding to the game's list once (the Options > Key bindings screen)
function Hud.registerKey()
    if Hud.keyRegistered then return true end
    local ok = pcall(function()
        if type(keyBinding) ~= "table" then error("no keyBinding") end
        for _, row in ipairs(keyBinding) do
            if row.value == Hud.KEY then return end
        end
        table.insert(keyBinding, { value = "[ZondreSettlement]" })
        table.insert(keyBinding, { value = Hud.KEY, key = Hud.defaultKey() })
    end)
    Hud.keyRegistered = ok
    return ok
end

function Hud.key()
    local key
    pcall(function() key = getCore():getKey(Hud.KEY) end)
    if key == nil or key <= 0 then key = Hud.defaultKey() end
    return key
end

function Hud.onKey(key)
    if key ~= Hud.key() or not ZS.enabled() then return false end
    if Client.localPlayer() == nil then return false end
    if ZS.Panel ~= nil then
        Hud.metrics.toggles = Hud.metrics.toggles + 1
        ZS.Panel.toggle()
        return true
    end
    return false
end

-- what waits for the player -------------------------------------------------------------------

function Hud.attention(sid)
    if sid == nil then return 0 end
    local count = Client.unreadOf(sid)
    for _, uid in ipairs(ZS.keys(State.members)) do
        local view = State.members[uid]
        if view.sid == sid and view.run ~= nil and (view.run.fork ~= nil or view.run.state == "trapped") then
            count = count + 1
        end
    end
    local territory = State.territory(sid)
    if territory ~= nil and territory.alert ~= nil then count = count + 1 end
    return count
end

function Hud.visible()
    return ZS.enabled() and Client.prefs().hideButton ~= true
end

-- the button ----------------------------------------------------------------------------------

if ISButton ~= nil then
    local Button = ISButton:derive("ZSHudButton")
    Hud.Button = Button

    function Button:render()
        ISButton.render(self)
        local player = Client.localPlayer()
        local sid = player ~= nil and State.settlementOf(player) or nil
        local territory = sid ~= nil and State.territory(sid) or nil
        local count = Hud.attention(sid)
        if count > 0 then
            local label = count > 99 and "99+" or tostring(count)
            local w = math.max(14, getTextManager():MeasureStringX(UIFont.Small, label) + 6)
            local red = territory ~= nil and territory.alert == "raid"
            self:drawRect(self.width - w + 2, -4, w, 14, 0.95, red and 0.9 or 0.85, red and 0.1 or 0.55, 0.1)
            self:drawTextCentre(label, self.width - w / 2 + 2, -4, 1, 1, 1, 1, UIFont.Small)
        end
    end
end

function Hud.place()
    local x, y = 10, 360
    pcall(function()
        local equipped = ISEquippedItem ~= nil and ISEquippedItem.instance or nil
        if equipped ~= nil then
            x = equipped:getX() + math.max(0, (equipped:getWidth() - Hud.SIZE) / 2)
            y = equipped:getY() + equipped:getHeight() + 8
        end
    end)
    return x, y
end

function Hud.create()
    if Hud.Button == nil or Hud.button ~= nil then return Hud.button end
    local ok = pcall(function()
        local x, y = Hud.place()
        local button = Hud.Button:new(x, y, Hud.SIZE, Hud.SIZE, "", nil, function()
            Hud.metrics.toggles = Hud.metrics.toggles + 1
            if ZS.Panel ~= nil then ZS.Panel.toggle() end
        end)
        button:initialise()
        button.borderColor = { r = 1, g = 1, b = 1, a = 0.3 }
        button.backgroundColor = { r = 0, g = 0, b = 0, a = 0.4 }
        local icon = getTexture(Hud.ICON)
        if icon ~= nil then button:setImage(icon) else button.title = "ZS" end
        button:setTooltip(t("HudTooltip", "Settlement ({key})", { key = ZS.Guide and ZS.Guide.keyName() or ";" }))
        button:addToUIManager()
        Hud.button = button
    end)
    if not ok then ZS.log("hud button failed") end
    Hud.refresh()
    return Hud.button
end

function Hud.refresh()
    if Hud.button == nil then return end
    pcall(function() Hud.button:setVisible(Hud.visible()) end)
end

function Hud.setButton(on)
    Client.prefs().hideButton = not on or nil
    if on and Hud.button == nil then Hud.create() end
    Hud.refresh()
    Client.changed("hud")
end

Hud.registerKey()

if type(Events) == "table" then
    if Events.OnKeyPressed ~= nil then Events.OnKeyPressed.Add(function(key) pcall(Hud.onKey, key) end) end
    if Events.OnGameStart ~= nil then Events.OnGameStart.Add(function() pcall(Hud.create) end) end
end

return Hud
