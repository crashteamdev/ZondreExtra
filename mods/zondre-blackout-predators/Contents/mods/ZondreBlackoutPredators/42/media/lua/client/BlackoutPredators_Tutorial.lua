if isServer and isServer() and isClient and not isClient() then
    return
end

require "ISUI/ISPanelJoypad"
require "ISUI/ISRichTextPanel"
require "ISUI/ISButton"

BlackoutPredators = BlackoutPredators or {}

local BP = BlackoutPredators
local TUTORIAL_VERSION = 1
local TUTORIAL_SEEN_KEY = "BP_TutorialSeenVersion" -- legacy migration only
local TUTORIAL_STATE_FILE = "BlackoutPredators_TutorialSeen.txt"
local STARTUP_DELAY_MS = 1500
local MAX_LOCAL_PLAYERS = 4

local pendingPlayers = {}
local activeTutorial = nil
local tutorialTickRegistered = false
local anyPendingPlayer
local ensureTutorialTick

if BP.ActiveTutorialUI and BP.ActiveTutorialUI.closeWithoutSaving then
    pcall(function() BP.ActiveTutorialUI:closeWithoutSaving() end)
end
if BP._TutorialTickHandler and Events and Events.OnTick then
    pcall(function() Events.OnTick.Remove(BP._TutorialTickHandler) end)
end
if BP._TutorialKeyHandler and Events and Events.OnKeyPressed then
    pcall(function() Events.OnKeyPressed.Remove(BP._TutorialKeyHandler) end)
    BP._TutorialKeyHandler = nil
end

local pages = {
    {
        title = "UI_BlackoutPredators_Tutorial_Page1Title",
        body = "UI_BlackoutPredators_Tutorial_Page1Body",
    },
    {
        title = "UI_BlackoutPredators_Tutorial_Page2Title",
        body = "UI_BlackoutPredators_Tutorial_Page2Body",
    },
    {
        title = "UI_BlackoutPredators_Tutorial_Page3Title",
        body = "UI_BlackoutPredators_Tutorial_Page3Body",
    },
    {
        title = "UI_BlackoutPredators_Tutorial_Page4Title",
        body = "UI_BlackoutPredators_Tutorial_Page4Body",
    },
}

local function normalizePlayerNum(playerNum)
    local value = math.floor(tonumber(playerNum) or 0)
    return math.max(0, math.min(MAX_LOCAL_PLAYERS - 1, value))
end

local function getViewport(playerNum)
    local screenWidth = getCore():getScreenWidth()
    local screenHeight = getCore():getScreenHeight()
    local left = getPlayerScreenLeft and getPlayerScreenLeft(playerNum) or 0
    local top = getPlayerScreenTop and getPlayerScreenTop(playerNum) or 0
    local width = getPlayerScreenWidth and getPlayerScreenWidth(playerNum)
        or screenWidth
    local height = getPlayerScreenHeight and getPlayerScreenHeight(playerNum)
        or screenHeight

    if width == nil or width <= 0 then width = screenWidth end
    if height == nil or height <= 0 then height = screenHeight end
    return left, top, width, height
end

local tutorialSeenCache = nil

local function readClientTutorialSeen()
    if tutorialSeenCache ~= nil then
        return tutorialSeenCache
    end

    local seen = false
    local ok, reader = pcall(function()
        return getFileReader(TUTORIAL_STATE_FILE, false)
    end)

    if ok and reader then
        local readOk, line = pcall(function() return reader:readLine() end)
        pcall(function() reader:close() end)
        if readOk then
            seen = tostring(line or "") == "1"
                or tostring(line or ""):lower() == "true"
        end
    end

    tutorialSeenCache = seen
    return seen
end

local function writeClientTutorialSeen()
    local ok, writer = pcall(function()
        return getFileWriter(TUTORIAL_STATE_FILE, true, false)
    end)

    if not ok or not writer then
        print("[BlackoutPredators] Could not open tutorial state file for writing.")
        return false
    end

    local writeOk = pcall(function()
        writer:writeln("1")
        writer:close()
    end)

    if writeOk then
        tutorialSeenCache = true
        return true
    end

    pcall(function() writer:close() end)
    print("[BlackoutPredators] Could not save tutorial state file.")
    return false
end

local function hasSeenTutorial(player)
    if readClientTutorialSeen() then
        return true
    end

    if player then
        local data = player:getModData()
        if (tonumber(data[TUTORIAL_SEEN_KEY]) or 0) > 0 then
            writeClientTutorialSeen()
            return true
        end
    end

    return false
end

local function markTutorialSeen(player)
    writeClientTutorialSeen()

    if not player then return end
    local data = player:getModData()
    data[TUTORIAL_SEEN_KEY] = TUTORIAL_VERSION

    if player.transmitModData then
        pcall(function() player:transmitModData() end)
    end
end

BlackoutPredatorsTutorialUI = ISPanelJoypad:derive(
    "BlackoutPredatorsTutorialUI"
)

function BlackoutPredatorsTutorialUI:createChildren()
    ISPanelJoypad.createChildren(self)

    self.richText = ISRichTextPanel:new(0, 0, 100, 100)
    self.richText:initialise()
    self.richText:instantiate()
    self.richText.autosetheight = false
    self.richText.clip = true
    self.richText:noBackground()
    self.richText:setMargins(8, 8, 16, 8)
    self.richText:addScrollBars()
    self:addChild(self.richText)

    self.skipButton = ISButton:new(
        0,
        0,
        100,
        25,
        getText("UI_BlackoutPredators_Tutorial_Skip"),
        self,
        BlackoutPredatorsTutorialUI.onSkip
    )
    self.skipButton:initialise()
    self.skipButton:instantiate()
    self.skipButton:enableCancelColor()
    self:addChild(self.skipButton)

    self.previousButton = ISButton:new(
        0,
        0,
        100,
        25,
        getText("UI_BlackoutPredators_Tutorial_Previous"),
        self,
        BlackoutPredatorsTutorialUI.onPrevious
    )
    self.previousButton:initialise()
    self.previousButton:instantiate()
    self:addChild(self.previousButton)

    self.nextButton = ISButton:new(
        0,
        0,
        100,
        25,
        getText("UI_BlackoutPredators_Tutorial_Next"),
        self,
        BlackoutPredatorsTutorialUI.onNext
    )
    self.nextButton:initialise()
    self.nextButton:instantiate()
    self.nextButton:enableAcceptColor()
    self:addChild(self.nextButton)

    self:insertNewLineOfButtons(
        self.skipButton,
        self.previousButton,
        self.nextButton
    )
    self:relayout()
    self:updatePage()
end

function BlackoutPredatorsTutorialUI:relayout()
    local left, top, viewportWidth, viewportHeight = getViewport(self.playerNum)
    local rootChanged = self.x ~= left or self.y ~= top
        or self.width ~= viewportWidth or self.height ~= viewportHeight

    if rootChanged then
        self:setX(left)
        self:setY(top)
        self:setWidth(viewportWidth)
        self:setHeight(viewportHeight)
    end

    local maximumCardWidth = math.max(320, viewportWidth - 40)
    local maximumCardHeight = math.max(360, viewportHeight - 40)
    self.cardWidth = math.max(
        320,
        math.min(760, math.floor(viewportWidth * 0.78), maximumCardWidth)
    )
    self.cardHeight = math.max(
        360,
        math.min(600, math.floor(viewportHeight * 0.82), maximumCardHeight)
    )
    self.cardX = math.floor((viewportWidth - self.cardWidth) / 2)
    self.cardY = math.floor((viewportHeight - self.cardHeight) / 2)

    if not self.richText then return end

    local padding = 22
    local headerHeight = getTextManager():getFontHeight(UIFont.NewLarge) + 54
    local buttonHeight = getTextManager():getFontHeight(UIFont.NewSmall) + 12
    local footerHeight = buttonHeight + 38
    local contentY = self.cardY + headerHeight
    local contentHeight = self.cardHeight - headerHeight - footerHeight

    self.richText:setX(self.cardX + padding)
    self.richText:setY(contentY)
    self.richText:setWidth(self.cardWidth - padding * 2)
    self.richText:setHeight(contentHeight)
    self.headerHeight = headerHeight

    local gap = 10
    local available = self.cardWidth - padding * 2 - gap * 2
    local buttonWidth = math.max(82, math.min(150, math.floor(available / 3)))
    local buttonY = self.cardY + self.cardHeight - buttonHeight - 18
    self.skipButton:setX(self.cardX + padding)
    self.skipButton:setY(buttonY)
    self.skipButton:setWidth(buttonWidth)
    self.skipButton:setHeight(buttonHeight)

    self.nextButton:setX(self.cardX + self.cardWidth - padding - buttonWidth)
    self.nextButton:setY(buttonY)
    self.nextButton:setWidth(buttonWidth)
    self.nextButton:setHeight(buttonHeight)

    self.previousButton:setX(self.nextButton:getX() - gap - buttonWidth)
    self.previousButton:setY(buttonY)
    self.previousButton:setWidth(buttonWidth)
    self.previousButton:setHeight(buttonHeight)

    self.richText:paginate()
    self.richText:updateScrollbars()
end

function BlackoutPredatorsTutorialUI:updatePage()
    self.page = math.max(1, math.min(#pages, tonumber(self.page) or 1))
    local page = pages[self.page]
    self.richText.text = "<CENTRE><SIZE:large><RGB:0.78,0.78,0.78>"
        .. getText(page.title)
        .. "<LINE><LINE><LEFT><SIZE:medium><RGB:0.92,0.92,0.92>"
        .. getText(page.body)
    self.richText:setYScroll(0)
    self.richText:paginate()
    self.richText:updateScrollbars()

    self.previousButton:setEnable(self.page > 1)
    if self.page == #pages then
        self.nextButton:setTitle(getText("UI_BlackoutPredators_Tutorial_Finish"))
    else
        self.nextButton:setTitle(getText("UI_BlackoutPredators_Tutorial_Next"))
    end

    self:clearISButtons()
    self:setISButtonForA(self.nextButton)
    self:setISButtonForB(self.skipButton)
end

function BlackoutPredatorsTutorialUI:onPrevious()
    if self.page <= 1 then return end
    self.page = self.page - 1
    self:updatePage()
end

function BlackoutPredatorsTutorialUI:onNext()
    if self.page >= #pages then
        self:completeAndClose()
        return
    end
    self.page = self.page + 1
    self:updatePage()
end

function BlackoutPredatorsTutorialUI:onSkip()
    self:completeAndClose()
end

function BlackoutPredatorsTutorialUI:completeAndClose()
    if self.closing then return end
    markTutorialSeen(self.player)
    self:closeWithoutSaving()
end

function BlackoutPredatorsTutorialUI:closeWithoutSaving()
    if self.closing then return end
    self.closing = true
    self:setCapture(false)
    self:setVisible(false)
    self:removeFromUIManager()

    if getJoypadFocus and getJoypadFocus(self.playerNum) == self then
        setJoypadFocus(self.playerNum, self.previousJoypadFocus)
    end
    if self.joypadData and self.previousActiveWhilePaused ~= nil then
        self.joypadData.activeWhilePaused = self.previousActiveWhilePaused
    end

    if self.ownsPause and getGameSpeed and getGameSpeed() == 0 then
        setGameSpeed(self.previousGameSpeed)
    end

    if activeTutorial == self then activeTutorial = nil end
    BP.ActiveTutorialUI = nil
    pendingPlayers[self.playerNum] = nil
    if anyPendingPlayer and anyPendingPlayer() and ensureTutorialTick then
        ensureTutorialTick()
    end
end

function BlackoutPredatorsTutorialUI:onGainJoypadFocus(joypadData)
    ISPanelJoypad.onGainJoypadFocus(self, joypadData)
    self:setISButtonForA(self.nextButton)
    self:setISButtonForB(self.skipButton)
end

function BlackoutPredatorsTutorialUI:onKeyRelease(key)
    if key == Keyboard.KEY_ESCAPE then
        self:completeAndClose()
    elseif key == Keyboard.KEY_LEFT then
        self:onPrevious()
    elseif key == Keyboard.KEY_RIGHT or key == Keyboard.KEY_RETURN then
        self:onNext()
    end
end

function BlackoutPredatorsTutorialUI:isKeyConsumed(key)
    return key == Keyboard.KEY_ESCAPE
        or key == Keyboard.KEY_LEFT
        or key == Keyboard.KEY_RIGHT
        or key == Keyboard.KEY_RETURN
end

function BlackoutPredatorsTutorialUI:update()
    ISPanelJoypad.update(self)
    local joypadData = getJoypadData and getJoypadData(self.playerNum) or nil
    if joypadData and self.richText and getJoypadFocus(self.playerNum) == self then
        self.richText:doRightJoystickScrolling(joypadData, 20, 10)
    end
end

function BlackoutPredatorsTutorialUI:prerender()
    -- Keep the panel centered if split-screen geometry changes without a full
    -- resolution event (for example, a local player joins or leaves).
    local left, top, viewportWidth, viewportHeight = getViewport(self.playerNum)
    if self.x ~= left or self.y ~= top
        or self.width ~= viewportWidth or self.height ~= viewportHeight then
        self:relayout()
        self:updatePage()
    end

    self:drawRect(0, 0, self.width, self.height, 0.62, 0.01, 0.01, 0.01)
    self:drawRect(
        self.cardX,
        self.cardY,
        self.cardWidth,
        self.cardHeight,
        0.97,
        0.035,
        0.035,
        0.035
    )
    self:drawRectBorder(
        self.cardX,
        self.cardY,
        self.cardWidth,
        self.cardHeight,
        0.9,
        0.48,
        0.48,
        0.48
    )
    self:drawRect(self.cardX, self.cardY, self.cardWidth, 4, 1, 0.64, 0.64, 0.64)

    local title = getText("UI_BlackoutPredators_Tutorial_Title")
    local titleFont = UIFont.NewLarge
    if getTextManager():MeasureStringX(titleFont, title) > self.cardWidth - 44 then
        titleFont = UIFont.NewMedium
    end
    if getTextManager():MeasureStringX(titleFont, title) > self.cardWidth - 44 then
        titleFont = UIFont.NewSmall
    end
    local titleY = self.cardY + 15
    self:drawText(
        title,
        self.cardX + 22,
        titleY,
        0.94,
        0.94,
        0.94,
        1,
        titleFont
    )
    self:drawTextRight(
        getText("UI_BlackoutPredators_Tutorial_PageCounter", self.page, #pages),
        self.cardX + self.cardWidth - 22,
        titleY + getTextManager():getFontHeight(titleFont) + 3,
        0.72,
        0.72,
        0.72,
        1,
        UIFont.NewSmall
    )

    local progressWidth = self.cardWidth - 44
    local segmentGap = 5
    local segmentWidth = (progressWidth - segmentGap * (#pages - 1)) / #pages
    local progressY = self.cardY + self.headerHeight - 11
    for index = 1, #pages do
        local active = index <= self.page
        self:drawRect(
            self.cardX + 22 + (index - 1) * (segmentWidth + segmentGap),
            progressY,
            segmentWidth,
            3,
            active and 0.95 or 0.35,
            active and 0.68 or 0.25,
            active and 0.68 or 0.25,
            active and 0.68 or 0.25
        )
    end
end

function BlackoutPredatorsTutorialUI:new(playerNum, player)
    local left, top, width, height = getViewport(playerNum)
    local o = ISPanelJoypad.new(self, left, top, width, height)
    o.background = false
    o.borderColor = { r = 0, g = 0, b = 0, a = 0 }
    o.playerNum = playerNum
    o.player = player
    o.page = 1
    o.moveWithMouse = false
    o:setWantKeyEvents(true)
    o.previousGameSpeed = getGameSpeed and getGameSpeed() or 1
    o.ownsPause = false
    return o
end

local function openTutorial(playerNum, player, force)
    if activeTutorial then
        activeTutorial:bringToTop()
        return activeTutorial
    end
    if not player or player:isDead() or not player:getSquare() then return nil end
    if not force and hasSeenTutorial(player) then return nil end

    local ui = BlackoutPredatorsTutorialUI:new(playerNum, player)
    ui:initialise()
    ui:addToUIManager()
    ui:setAlwaysOnTop(true)
    ui:setCapture(true)
    ui:bringToTop()

    local joypadData = getJoypadData and getJoypadData(playerNum) or nil
    if joypadData then
        ui.joypadData = joypadData
        ui.previousJoypadFocus = getJoypadFocus(playerNum)
        ui.previousActiveWhilePaused = joypadData.activeWhilePaused
        joypadData.activeWhilePaused = true
        setJoypadFocus(playerNum, ui)
    end

    if not (isClient and isClient()) and ui.previousGameSpeed > 0 then
        setGameSpeed(0)
        ui.ownsPause = true
    end

    activeTutorial = ui
    BP.ActiveTutorialUI = ui
    return ui
end

anyPendingPlayer = function()
    for playerNum = 0, MAX_LOCAL_PLAYERS - 1 do
        if pendingPlayers[playerNum] then return true end
    end
    return false
end

local function stopTutorialTick()
    if not tutorialTickRegistered then return end
    Events.OnTick.Remove(BP._TutorialTickHandler)
    tutorialTickRegistered = false
end

local function onTutorialTick()
    if activeTutorial then
        stopTutorialTick()
        return
    end

    local now = getTimestampMs()
    for playerNum = 0, MAX_LOCAL_PLAYERS - 1 do
        local request = pendingPlayers[playerNum]
        if request and now >= request.notBefore then
            local player = getSpecificPlayer(playerNum)
            local playerData = getPlayerData and getPlayerData(playerNum) or true
            if player and playerData and not player:isDead() and player:getSquare() then
                if request.force or not hasSeenTutorial(player) then
                    pendingPlayers[playerNum] = nil
                    openTutorial(playerNum, player, request.force)
                    stopTutorialTick()
                    return
                end
                pendingPlayers[playerNum] = nil
            end
        end
    end

    if not anyPendingPlayer() then stopTutorialTick() end
end

ensureTutorialTick = function()
    if tutorialTickRegistered then return end
    tutorialTickRegistered = true
    Events.OnTick.Add(BP._TutorialTickHandler)
end

local function queueTutorial(playerNum, force, delayMs)
    playerNum = normalizePlayerNum(playerNum)
    local player = getSpecificPlayer(playerNum)
    if not force and player and hasSeenTutorial(player) then
        pendingPlayers[playerNum] = nil
        return false
    end

    local existing = pendingPlayers[playerNum]
    pendingPlayers[playerNum] = {
        force = force == true or (existing and existing.force == true),
        notBefore = getTimestampMs() + math.max(0, tonumber(delayMs) or 0),
    }
    ensureTutorialTick()
    return true
end

function BP.ShowTutorial(playerNum, force)
    playerNum = normalizePlayerNum(playerNum)
    local player = getSpecificPlayer(playerNum)
    if activeTutorial then
        activeTutorial:bringToTop()
        return true
    end
    if player and not player:isDead() and player:getSquare() then
        return openTutorial(playerNum, player, force == true) ~= nil
    end
    return queueTutorial(playerNum, force == true, 0)
end

local function onGameStart()
    if activeTutorial then activeTutorial:closeWithoutSaving() end
    pendingPlayers = {}
    queueTutorial(0, false, STARTUP_DELAY_MS)
end

local function onCreatePlayer(playerNum)
    queueTutorial(playerNum, false, STARTUP_DELAY_MS)
end

local function onPlayerDeath(player)
    if not player then return end
    local playerNum = normalizePlayerNum(player:getPlayerNum())
    pendingPlayers[playerNum] = nil
    if activeTutorial and activeTutorial.player == player then
        activeTutorial.previousJoypadFocus = nil
        activeTutorial:closeWithoutSaving()
    end
end

local function onResolutionChange()
    if not activeTutorial then return end
    activeTutorial:relayout()
    activeTutorial:updatePage()
end

local registrations = {
    { event = Events.OnGameStart, key = "_TutorialGameStartHandler", fn = onGameStart },
    { event = Events.OnCreatePlayer, key = "_TutorialCreatePlayerHandler", fn = onCreatePlayer },
    { event = Events.OnPlayerDeath, key = "_TutorialPlayerDeathHandler", fn = onPlayerDeath },
    { event = Events.OnResolutionChange, key = "_TutorialResolutionHandler", fn = onResolutionChange },
}

for _, registration in ipairs(registrations) do
    if registration.event then
        local previous = BP[registration.key]
        if previous then
            pcall(function() registration.event.Remove(previous) end)
        end
        BP[registration.key] = registration.fn
        registration.event.Add(registration.fn)
    end
end

BP._TutorialTickHandler = onTutorialTick
BP.TutorialVersion = TUTORIAL_VERSION