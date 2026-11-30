BlackoutPredators = BlackoutPredators or {}

local BP = BlackoutPredators
local OPTION_ID = "blackoutpredators"
local DEFAULT_SOUND_VOLUME = 100
local DEFAULT_AMBIENT_SCREAM_DELAY_SECONDS = 60

local function showTutorialFromOptions()
    local player = getPlayer and getPlayer() or nil
    if player and BP.ShowTutorial then
        BP.ShowTutorial(player:getPlayerNum(), true)
    end
end

local function createClientModOptions()
    if BP.ClientModOptionsCreated == true then
        return BP.ClientModOptions
    end
    if not PZAPI or not PZAPI.ModOptions or not PZAPI.ModOptions.create then
        return nil
    end

    local options = PZAPI.ModOptions:getOptions(OPTION_ID)
    if not options then
        -- PZAPI stores translation keys and resolves them while building the
        -- MODS panel. Passing getText() here makes MainOptions translate the
        -- resulting text a second time; labels containing a percent sign then
        -- become invalid Java format strings.
        options = PZAPI.ModOptions:create(
            OPTION_ID,
            "UI_options_blackoutpredators_name"
        )
    end
    if not options then return nil end

    local soundVolume = options:getOption("soundEffectsVolume")
    if not soundVolume then
        options:addTitle("UI_options_blackoutpredators_title_audio")
        soundVolume = options:addSlider(
            "soundEffectsVolume",
            "UI_options_blackoutpredators_soundEffectsVolume",
            0,
            200,
            5,
            DEFAULT_SOUND_VOLUME,
            "UI_options_blackoutpredators_soundEffectsVolume_tooltip"
        )
    end

    local ambientScreamDelay = options:getOption("ambientScreamDelaySeconds")
    if not ambientScreamDelay then
        ambientScreamDelay = options:addSlider(
            "ambientScreamDelaySeconds",
            "UI_options_blackoutpredators_ambientScreamDelaySeconds",
            5,
            300,
            5,
            DEFAULT_AMBIENT_SCREAM_DELAY_SECONDS,
            "UI_options_blackoutpredators_ambientScreamDelaySeconds_tooltip"
        )
    end

    local showTutorial = options:getOption("showTutorial")
    if not showTutorial then
        options:addTitle("UI_options_blackoutpredators_title_tutorial")
        showTutorial = options:addButton(
            "showTutorial",
            "UI_options_blackoutpredators_showTutorial",
            "UI_options_blackoutpredators_showTutorial_tooltip",
            showTutorialFromOptions
        )
    end

    BP.ClientModOptions = {
        options = options,
        soundEffectsVolume = soundVolume,
        ambientScreamDelaySeconds = ambientScreamDelay,
        showTutorial = showTutorial,
    }
    BP.ClientModOptionsCreated = true
    return BP.ClientModOptions
end

function BP.GetSoundEffectsVolumeMultiplier()
    local clientOptions = BP.ClientModOptions or createClientModOptions()
    local option = clientOptions and clientOptions.soundEffectsVolume or nil
    local percent = option and tonumber(option:getValue())
        or DEFAULT_SOUND_VOLUME
    return math.max(0, math.min(200, percent)) / 100
end

function BP.GetAmbientScreamDelayMilliseconds()
    local clientOptions = BP.ClientModOptions or createClientModOptions()
    local option = clientOptions and clientOptions.ambientScreamDelaySeconds or nil
    local seconds = option and tonumber(option:getValue())
        or DEFAULT_AMBIENT_SCREAM_DELAY_SECONDS
    return math.floor(math.max(5, math.min(300, seconds)) * 1000)
end

-- Registration must happen while client Lua files are loaded. Waiting only for
-- OnGameStart is too late for the main Options screen to build its MODS page.
createClientModOptions()

-- Retrying is harmless and covers unusual reload orders where PZAPI was not
-- available during the first top-level call.
if Events and Events.OnGameStart then
    Events.OnGameStart.Add(createClientModOptions)
end
