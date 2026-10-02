if isServer() and not isClient() then return end

require "ISUI/ISCollapsableWindow"
require "ISUI/ISScrollingListBox"
require "ISUI/ISButton"
require "ISUI/ISLabel"
require "ISUI/ISTextEntryBox"

-- ============================================================================
-- НАСТРОЙКИ УВЕДОМЛЕНИЯ / ПАТЧНОУТА (Изменяйте этот блок)
-- ============================================================================
local DEFAULT_NOTICE_CONFIG = {
    -- Заголовок окна
    Title = "VERY IMPORTANT: Wandering Hordes update",

    -- Цвет акцента (Заголовки, кнопки ссылок): R, G, B (значения от 0.0 до 1.0)
    AccentColor = { r = 0.90, g = 0.20, b = 0.20 }, -- Красный цвет (для предупреждений)

    -- Базовые размеры окна (Ширина, Высота)
    Width = 600,
    Height = 380,

    -- Список страниц (Каждая страница — отдельный список строк)
    Pages = {
        -- --------------------------------------------------------------------
        -- СТРАНИЦА 1
        -- --------------------------------------------------------------------
        {
            { header = "If you see this window, Wandering Hordes doesn't work" },
            { header = "Why:" },
            { line = "In the update, all functional code was moved to WanderingHordesCore and removed from the presets, leaving only the sandbox settings." },
            { header = "How to fix it:" },
            { line = "Go to the mod list and re-enable the mod. Wandering Hordes [Core] must be enabled." },
        },

    }
}

-- ============================================================================
-- ЛОГИКА UI И МАСШТАБИРОВАНИЯ (Не изменяйте код ниже без необходимости)
-- ============================================================================
local tmgr = getTextManager()
local FONT = UIFont.Small
local fontHgt = tmgr:getFontHeight(FONT)
local SCALE = fontHgt / 19

local function S(px)
    return math.floor(px * SCALE + 0.5)
end

ModNotice_Window = ISCollapsableWindow:derive("ModNotice_Window")

function ModNotice_Window:new(x, y, config)
    local cfg = config or DEFAULT_NOTICE_CONFIG
    local winW = S(cfg.Width or 480)
    local winH = S(cfg.Height or 380)
    local o = ISCollapsableWindow.new(self, x, y, winW, winH)
    o.moveWithMouse = true
    o.resizable = false
    o.config = cfg
    o.pages = cfg.Pages or {}
    o.currentPage = 1
    o.totalPages = math.max(1, #o.pages)
    return o
end

function ModNotice_Window:createChildren()
    ISCollapsableWindow.createChildren(self)

    local titleH = fontHgt + S(1)
    local y = titleH + S(10)
    local winW = self:getWidth()
    local winH = self:getHeight()

    local pagH = fontHgt + S(5)
    local bottomH = pagH + S(10)
    local listH = winH - titleH - S(10) - bottomH - S(10)

    self.noteList = ISScrollingListBox:new(S(10), y, winW - S(20), listH)
    self.noteList:initialise()
    self.noteList:instantiate()
    self.noteList.itemheight = fontHgt + S(4)
    self.noteList.selected = 0
    self.noteList.font = FONT
    self.noteList.drawBorder = true
    self.noteList.doDrawItem = ModNotice_Window.drawNoteLine
    self.noteList:setOnMouseDownFunction(self, ModNotice_Window.onRowClicked)
    self:addChild(self.noteList)
    y = y + listH + S(10)

    local prevText = "< Back"
    local nextText = "Next >"
    local closeText = "Close"
    local prevW = math.max(S(70), tmgr:MeasureStringX(FONT, prevText) + S(16))
    local nextW = math.max(S(70), tmgr:MeasureStringX(FONT, nextText) + S(16))
    local closeW = math.max(S(90), tmgr:MeasureStringX(FONT, closeText) + S(16))

    self.btnPrev = ISButton:new(S(10), y, prevW, pagH, prevText, self, ModNotice_Window.onPrevPage)
    self.btnPrev:initialise()
    self.btnPrev:instantiate()
    self:addChild(self.btnPrev)

    self.pageEntry = ISTextEntryBox:new(tostring(self.currentPage), S(10) + prevW + S(6), y, S(40), pagH)
    self.pageEntry:initialise()
    self.pageEntry:instantiate()
    self.pageEntry:setOnlyNumbers(true)
    self.pageEntry.onCommandEntered = function(_) self:onPageInput() end
    self:addChild(self.pageEntry)

    self.pageLabel = ISLabel:new(S(10) + prevW + S(52), y + S(4), S(16), "/ " .. self.totalPages, 0.6, 0.6, 0.6, 1, FONT, true)
    self.pageLabel:initialise()
    self:addChild(self.pageLabel)

    self.btnNext = ISButton:new(winW - S(10) - nextW - S(6) - closeW, y, nextW, pagH, nextText, self, ModNotice_Window.onNextPage)
    self.btnNext:initialise()
    self.btnNext:instantiate()
    self:addChild(self.btnNext)

    self.btnClose = ISButton:new(winW - S(10) - closeW, y, closeW, pagH, closeText, self, ModNotice_Window.onClose)
    self.btnClose:initialise()
    self.btnClose:instantiate()
    self:addChild(self.btnClose)

    self:showPage()
end

function ModNotice_Window:showPage()
    self.noteList:clear()
    local maxW = self:getWidth() - S(20) - S(20) - S(30)
    local pageData = self.pages[self.currentPage] or {}

    self.noteList:addItem("", { header = false, text = "" })

    for _, entry in ipairs(pageData) do
        if entry.spacer then
            self.noteList:addItem("", { header = false, text = "" })
        elseif entry.header then
            local text = string.format("--- %s ---", entry.header)
            self.noteList:addItem(text, { header = true, text = text })
        elseif entry.line then
            local wrapped = self:wrapLine(entry.line, maxW)
            for _, wl in ipairs(wrapped) do
                self.noteList:addItem(wl, { header = false, text = wl })
            end
            if entry.copyUrl then
                self.noteList:addItem("__copybtn__", { copyBtnRow = true, copyUrl = entry.copyUrl })
                self.noteList:addItem("", { header = false, text = "" })
            end
        end
    end

    self.noteList:addItem("", { header = false, text = "" })

    if self.pageEntry then self.pageEntry:setText(tostring(self.currentPage)) end
    if self.pageLabel then self.pageLabel:setName("/ " .. self.totalPages) end
    if self.btnPrev then self.btnPrev.enable = self.currentPage > 1 end
    if self.btnNext then self.btnNext.enable = self.currentPage < self.totalPages end
end

function ModNotice_Window:wrapLine(line, maxW)
    if line == "" then return { "" } end
    if tmgr:MeasureStringX(FONT, line) <= maxW then return { line } end
    local wrapped = tmgr:WrapText(FONT, line, maxW, 10, "")
    local result = {}
    for segment in string.gmatch(wrapped, "[^\n]+") do
        table.insert(result, segment)
    end
    return #result > 0 and result or { line }
end

function ModNotice_Window:drawNoteLine(y, item, alt)
    local data = item.item or {}
    local w = self:getWidth()
    local accent = self.parent.config.AccentColor or { r = 0.9, g = 0.2, b = 0.2 }

    if data.copyBtnRow then
        local copied = data.copiedUntil and getTimestampMs() < data.copiedUntil
        local label = copied and "Ссылка скопирована!" or "Скопировать ссылку"
        local textW = tmgr:MeasureStringX(FONT, label)
        local btnW = textW + S(20)
        local btnX = S(10)
        local btnY = y + S(1)
        data.btnW = btnW
        if copied then
            self:drawRect(btnX, btnY, btnW, fontHgt + S(2), 1, accent.r, accent.g, accent.b)
            self:drawText(label, btnX + S(10), y + S(2), 0, 0, 0, 1, FONT)
        else
            self:drawRectBorder(btnX, btnY, btnW, fontHgt + S(2), 1, accent.r, accent.g, accent.b)
            self:drawText(label, btnX + S(10), y + S(2), accent.r, accent.g, accent.b, 1, FONT)
        end
        return y + fontHgt + S(4)
    end

    self:drawRect(0, y, w, fontHgt + S(3), 1, 0.0, 0.0, 0.0)
    if data.header then
        self:drawText(data.text, S(10), y + S(2), accent.r, accent.g, accent.b, 1, FONT)
    elseif data.text ~= "" then
        self:drawText(data.text, S(10), y + S(2), 0.9, 0.9, 0.9, 1, FONT)
    end
    return y + fontHgt + S(4)
end

function ModNotice_Window.onRowClicked(target, data)
    if not data or not data.copyBtnRow or not data.copyUrl then return end
    local mouseX = target:getMouseX() - target.noteList:getX()
    local btnW = data.btnW or S(120)
    if mouseX and mouseX >= S(10) and mouseX <= S(10) + btnW then
        Clipboard.setClipboard(data.copyUrl)
        data.copiedUntil = getTimestampMs() + 5000
    end
end

function ModNotice_Window:onPrevPage()
    if self.currentPage > 1 then
        self.currentPage = self.currentPage - 1
        self:showPage()
    end
end

function ModNotice_Window:onNextPage()
    if self.currentPage < self.totalPages then
        self.currentPage = self.currentPage + 1
        self:showPage()
    end
end

function ModNotice_Window:onPageInput()
    local page = tonumber(self.pageEntry:getText()) or 1
    page = math.max(1, math.min(page, self.totalPages))
    self.currentPage = page
    self:showPage()
end

function ModNotice_Window:onClose()
    self:close()
end

function ModNotice_Window:close()
    self:setVisible(false)
    self:removeFromUIManager()
    ModNotice_Instance = nil
end

function ModNotice_Window:setVisible(bVisible)
    ISCollapsableWindow.setVisible(self, bVisible)
    -- Пауза в одиночной игре
    if (not isClient() and not isServer()) and getSpecificPlayer(0) then
        setGameSpeed(bVisible and 0 or 1)
    end
end

function ModNotice_Window:prerender()
    ISCollapsableWindow.prerender(self)
    local titleH = fontHgt + S(1)
    local accent = self.config.AccentColor or { r = 0.9, g = 0.2, b = 0.2 }
    self:drawRect(0, titleH, self.width, S(2), 1, accent.r, accent.g, accent.b)
end

-- ============================================================================
-- ГЛОБАЛЬНАЯ ФУНКЦИЯ ВЫЗОВА
-- ============================================================================

--- Вызывает окно уведомления.
--- @param customConfig table|nil Необязательно. Если передать таблицу настроек, окно отрисуется по ней.
function ShowModNotice(customConfig)
    if ModNotice_Instance then
        ModNotice_Instance:close()
    end

    local cfg = customConfig or DEFAULT_NOTICE_CONFIG
    local screenW = getPlayerScreenWidth(0)
    local screenH = getPlayerScreenHeight(0)
    local win = ModNotice_Window:new(0, 0, cfg)

    local w = math.min(S(cfg.Width or 480), screenW - 40)
    local h = math.min(S(cfg.Height or 380), screenH - 40)
    win.x = math.floor((screenW - w) / 2)
    win.y = math.floor((screenH - h) / 2)

    win:setWidth(w)
    win:setHeight(h)
    win:initialise()
    win:instantiate()
    win:addToUIManager()
    win:setTitle(cfg.Title or "Уведомление")

    ModNotice_Instance = win
    win:setVisible(true)
end