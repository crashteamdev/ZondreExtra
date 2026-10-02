require "OptionScreens/ServerSettingsScreen"
require "ISUI/ISLabel"

--------------------------------------------------------------------------------
-- ГЛОБАЛЬНЫЙ РЕЕСТР (ОБЩИЙ ДЛЯ ВСЕХ МОДОВ)
--------------------------------------------------------------------------------
_G.CustomSandboxSections = _G.CustomSandboxSections or {}

--------------------------------------------------------------------------------
-- НАСТРОЙКИ ТЕКУЩЕГО МОДА
-- Укажите параметры только этого конкретного мода:
--------------------------------------------------------------------------------
local myModSections = {
    -- Example:
    -- ["StartWithSkills.GardenSpawn"] = "ThemedKits",
    ["WanderingHordes.EnableWanderingHorde"] = "WanderingHordes_BasicSettings",
    ["WanderingHordes.MigrationFinalDay"] = "WanderingHordes_MigrationSystem",
    ["WanderingHordes.MigrationMinSpawnChance"] = "WanderingHordes_SpawnChances",
    ["WanderingHordes.Hour0spawnrate"] = "WanderingHordes_TDZB",
}

-- Регистрируем опции текущего мода в общем реестре
for optionName, sectionKey in pairs(myModSections) do
    _G.CustomSandboxSections[optionName] = sectionKey
end

--------------------------------------------------------------------------------
-- ОБЩАЯ ЛОГИКА ОТОБРАЖЕНИЯ (СОВМЕСТИМАЯ СО ВСЕМИ МОДАМИ)
--------------------------------------------------------------------------------
local sandboxState = _G.CustomSandboxUIState or {}
_G.CustomSandboxUIState = sandboxState

local function annotateSandboxPages(pages)
    for _, page in ipairs(pages or {}) do
        for _, setting in ipairs(page.settings or {}) do
            local section = _G.CustomSandboxSections[setting.name]
            if section then
                setting.title = section
            end
        end
    end
    return pages
end

local function installSandboxTableHook()
    if not ServerSettingsScreen or type(ServerSettingsScreen.getSandboxSettingsTable) ~= "function" then
        return false
    end

    if not sandboxState.hookInstalled then
        local original = ServerSettingsScreen.getSandboxSettingsTable
        ServerSettingsScreen.getSandboxSettingsTable = function(...)
            local pages = original(...)
            return annotateSandboxPages(pages)
        end
        sandboxState.hookInstalled = true
    end
    return true
end

local function addServerPanelSection(panel, optionName, section)
    local anchor = panel.labels and panel.labels[optionName]
    if not anchor then
        return false
    end

    local spacing = tonumber(UI_BORDER_SPACING) or 10
    local fontHeight = getTextManager():getFontFromEnum(UIFont.Large):getLineHeight()
    local titleHeight = fontHeight + 6
    local shift = titleHeight + 22
    local anchorY = anchor:getY()

    for _, name in ipairs(panel.settingNames or {}) do
        local label = panel.labels[name]
        local control = panel.controls[name]
        if label and label:getY() >= anchorY then
            label:setY(label:getY() + shift)
        end
        if control and control:getY() >= anchorY then
            control:setY(control:getY() + shift)
        end
    end

    local title = ISLabel:new(
        0,
        anchorY + spacing * 2,
        titleHeight,
        getText("Sandbox_Title_" .. section),
        1,
        1,
        1,
        1,
        UIFont.Large
    )
    panel.titles = panel.titles or {}
    table.insert(panel.titles, title)
    panel:addChild(title)
    title:setX((panel:getWidth() - title:getWidth()) / 2)
    return true
end

local function patchServerPanel(panel)
    if not panel then return false end
    panel.installedSections = panel.installedSections or {}

    local added = false
    for _, optionName in ipairs(panel.settingNames or {}) do
        local section = _G.CustomSandboxSections[optionName]
        if section and not panel.installedSections[optionName] then
            if addServerPanelSection(panel, optionName, section) then
                panel.installedSections[optionName] = true
                added = true
            end
        end
    end

    if not added then
        return false
    end

    local spacing = tonumber(UI_BORDER_SPACING) or 10
    local scrollHeight = 0
    for _, optionName in ipairs(panel.settingNames or {}) do
        local label = panel.labels[optionName]
        local control = panel.controls[optionName]
        if label then
            scrollHeight = math.max(scrollHeight, label:getBottom())
        end
        if control then
            scrollHeight = math.max(scrollHeight, control:getBottom())
        end
    end
    panel:setScrollHeight(scrollHeight + spacing)
    return true
end

local function patchServerSettingsPanels()
    local screen = ServerSettingsScreen and ServerSettingsScreen.instance
    local editor = screen and screen.pageEdit
    local items = editor and editor.listbox and editor.listbox.items
    if not items then
        return false
    end

    local changed = false
    for _, listItem in ipairs(items) do
        local item = listItem.item
        if item and patchServerPanel(item.panel) then
            changed = true
        end
    end
    if changed and editor.currentPanel then
        editor:onPanelChange()
    end
    return changed
end

local function configureSandboxUI()
    installSandboxTableHook()
    patchServerSettingsPanels()
end

if not sandboxState.eventAdded then
    if Events.OnMainMenuEnter then
        Events.OnMainMenuEnter.Add(configureSandboxUI)
    end
    sandboxState.eventAdded = true
end

configureSandboxUI()