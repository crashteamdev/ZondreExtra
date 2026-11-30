-- Our entries in A-Life's Talk window: localized labels for the choices added by
-- ZS_Hooks ("Come live at our settlement", "How are you holding up?"). ZS_Hooks lives in
-- server/ (loaded later on clients), so this runs again at game start.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement

local LABELS = {
    ZS_RECRUIT = { "UI_ZS_TalkRecruit", "Come live at our settlement." },
    ZS_ASK_MOOD = { "UI_ZS_TalkMood", "How are you holding up?" },
    ZS_RECRUIT_GROUP = { "UI_ZS_TalkRecruitGroup", "All of you - come live with us." },
}

local function localize()
    local intents = ProjectALife and ProjectALife.TalkIntents
    if intents == nil or type(intents.choices) ~= "table" then return end
    for _, choice in ipairs(intents.choices) do
        local label = LABELS[choice.id]
        if label ~= nil then choice.text = ZS.text(label[1], label[2]) end
    end
end

localize()
if type(Events) == "table" and Events.OnGameStart ~= nil then Events.OnGameStart.Add(localize) end
