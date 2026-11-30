-- NPC speech and journal lines. English lives here; every other language comes
-- from Translate/<LANG>/UI.json (UI_ZSL_<key>: the variants joined by "||";
-- UI_ZSL_<book>_<key> for the labels of a book such as cat or dir). The game's
-- Lua compiler keeps only the low byte of every non-ASCII character of a .lua
-- file, so no Cyrillic may live in Lua sources. Lines are rendered where the
-- reader is: journal entries and speech travel as {key, vars} to the client.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Lines = { EN = {} }
ZS.Lines = Lines

local EN = Lines.EN
EN.equipment_thanks = { "I'll put this to use. Thank you." }
EN.context_dressing = { "Here, take a dressing. Let's patch you up before moving on." }
EN.context_heal = { "I need a moment to dress this wound." }
EN.context_rest = { "Let me catch my breath for a moment." }
EN.mind_support = { "You don't have to handle everything alone, {other}." }
EN.mind_reconcile = { "Let's try to work things out, {other}." }
EN.mind_request = { "I'm struggling. Could you help when you're free?" }
EN.mind_warning = { "Treat that report cautiously. We should check before relying on it." }
EN.j_mind_warning = { "{name} advised caution about a report; it is unverified or was disproven." }
EN.m_mind_supported = { "a friend offered support" }
EN.m_mind_talked = { "a peaceful conversation" }

local SEPARATOR = "||"

local function translated(id)
    if type(getText) ~= "function" then return nil end
    local ok, value = pcall(getText, id)
    if not ok or type(value) ~= "string" or value == "" or value == id then return nil end
    return value
end

local function split(text)
    local result, start = {}, 1
    while true do
        local i, j = string.find(text, SEPARATOR, start, true)
        if i == nil then break end
        result[#result + 1] = string.sub(text, start, i - 1)
        start = j + 1
    end
    result[#result + 1] = string.sub(text, start)
    return result
end

local function isBook(entries)
    for key in pairs(entries) do
        if type(key) ~= "number" then return true end
    end
    return false
end

-- A language read from the translation files on first use: Lines.RU.recruit_accept
-- is a list of variants, Lines.RU.cat a book of labels (only what is translated;
-- the rest falls back to English).
function Lines.translatedBook(lang)
    local book = {}
    return setmetatable(book, { __index = function(_, key)
        local english = EN[key]
        if type(english) ~= "table" then return nil end
        local found
        if isBook(english) then
            for name in pairs(english) do
                local text = translated("UI_ZSL_" .. tostring(key) .. "_" .. tostring(name))
                if text ~= nil then
                    found = found or {}
                    found[name] = text
                end
            end
        else
            local text = translated("UI_ZSL_" .. tostring(key))
            if text ~= nil then found = split(text) end
        end
        if found ~= nil then rawset(book, key, found) end
        return found
    end })
end

Lines.RU = Lines.translatedBook("RU")

-- recruitment --------------------------------------------------------------------
EN.recruit_accept = {
    "Alright. A roof and people I can trust... I'm in.",
    "You know what? Yeah. I'm tired of doing this alone.",
    "Okay. Show me the way, I'll pull my weight.",
    "If you've got walls and a plan, count me in.",
}
-- a selfish yes sometimes slips out a tell
EN.recruit_accept_tell = {
    "Sure, sure... you keep a lot of supplies back there?",
    "Sounds good. Who watches the stash at night, by the way?",
    "Alright. I bet you've got quite a pile of gear, huh?",
}
EN.recruit_accept_shelter = {
    "Honestly? I just need somewhere safe for a while. Okay.",
    "I won't lie, I'm in bad shape. If you'll have me, I'll come.",
}
EN.recruit_cond_trust = {
    "I don't know you. Help me out first, then we'll talk.",
    "Trust is earned out here. Show me I can count on you.",
}
EN.recruit_cond_gift_food = {
    "I haven't eaten in days. Bring me something to eat and I'll think about it.",
    "Food first. Get me something to eat and I'm listening.",
}
EN.recruit_cond_gift_meds = {
    "Look at me, I'm hurt. Patch me up and maybe I'll come along.",
    "Got any bandages? Help me with this wound and we'll see.",
}
EN.recruit_cond_time = {
    "Let me think it over. Ask me again tomorrow.",
    "Not today. Come back tomorrow, maybe I'll be ready.",
}
EN.recruit_refuse_leader = { "These people count on me. I'm not leaving them.", "I lead this group. No." }
EN.recruit_refuse_group = { "I've got my own people. Thanks, but no.", "My crew would never let me go." }
EN.recruit_refuse_distrust = { "Not a chance. I don't trust you.", "After what I've heard about you? No." }
EN.recruit_refuse_pestered = { "I said no. Stop asking.", "Asking again won't change my answer." }
EN.recruit_refuse_loner = { "I do better on my own.", "Groups get people killed. I'll pass." }
EN.recruit_refuse_crowded = { "Sounds like you've got enough mouths to feed already." }
EN.recruit_refuse_not_now = { "No. Not now.", "I don't think so." }
EN.recruit_refuse_hostile = { "Get lost before I do something about you." }
EN.recruit_no_base = { "Join what? You don't even have a place to live.", "Where would we even go? You've got no base." }
EN.recruit_full = { "Your place sounds full already." }
EN.recruit_already = { "I'm already with you, remember?" }
EN.recruit_busy = { "Not now!" }

-- member talk --------------------------------------------------------------------
EN.role_follow = { "Right behind you.", "Lead the way." }
-- getting into the leader's car (ZS_Ride)
EN.ride_coming = { "Coming!", "Wait for me!", "Right, I'm getting in." }
EN.ride_no_room = { "No room for me. I'll walk.", "It's full. I'll follow on foot." }
EN.ride_locked = { "It's locked! Open the door.", "Hey, unlock it!" }
EN.ride_left_behind = { "Hey! Wait for me!", "Don't leave me here!" }
EN.role_idle = { "I'll take it easy at home.", "Heading home." }
EN.role_rest = { "I could use the rest.", "I'll lie down for a while." }
EN.role_guard = { "I'll keep watch.", "Nobody gets past me." }
EN.role_patrol = { "I'll walk the fence.", "I'll keep an eye on the perimeter." }
EN.role_scavenger = { "I'll see what I can find out there.", "Heading out. Back with supplies." }
EN.role_farmer = { "I'll look after the crops.", "Plants won't water themselves." }
EN.dismiss = { "Fine. I'll go my own way.", "So that's it, huh. Goodbye." }
EN.leave = { "I can't live like this anymore. I'm leaving.", "This place is falling apart. I'm out." }
EN.mood_good = { "Honestly? Best I've felt since it all started.", "Good. It's good to have a home." }
EN.mood_ok = { "Getting by. Could be worse.", "I'm alright." }
EN.mood_bad = { "Not great. Something has to change.", "Honestly? I'm not sure how much longer I can take this." }
EN.mood_hungry = { "I'm starving. When did we last eat properly?" }
EN.mood_thirsty = { "We're out of water. That's going to get ugly fast." }
EN.mood_evasive = { "Me? I'm fine. Why do you ask?", "Everything's fine. Don't worry about me.", "Just... thinking. It's nothing." }
EN.gift_thanks = { "Thanks. I won't forget that.", "That's... really kind of you." }
EN.condition_met = { "You kept your word. Ask me again.", "Alright, you've earned some trust." }
EN.confront_innocent = { "You think I'm a thief? After everything?", "Unbelievable. I've done nothing wrong." }
EN.confront_confess = { "...You're right. I came here to rob you. But I don't want to anymore.", "I'm sorry. I had a plan, but you people... I can't do it." }
EN.confront_flee = { "You don't know what you're talking about! I'm out of here!" }
EN.confront_attack = { "You should've kept your mouth shut." }
EN.confront_framed = { "Me? Ask {name} where that story came from.", "It wasn't me. {name} has been talking about me. Ask yourself why." }
EN.confront_misread = { "I was getting water. I couldn't sleep, that's all.", "That? I was looking for painkillers. My tooth, remember?" }
EN.confront_deal = { "Wait. Let me walk and I'll tell you where my crew hides. Deal?", "Alright, alright. I know where they hole up. Let me go and it's yours." }
EN.deal_kept = { "Near {town}. That's where they are. We're done.", "{town}. Don't say I never gave you anything." }
EN.deal_kept_nothing = { "...They've moved on. I don't know where. Sorry." }
EN.run_depart = { "Heading out for supplies." }
EN.run_return = { "I'm back. Brought what I could." }
EN.strike = { "Nothing personal." }

-- journal (rendered on the client) ---------------------------------------------------
EN.j_founded = { "{player} founded the settlement." }
EN.j_joined = { "{name} joined the settlement." }
EN.j_walked_home = { "{name} made it back to the settlement on their own." }
EN.j_follow_lost = { "{name} lost track of you and is heading back to the settlement." }
EN.j_dismissed = { "{name} was sent away." }
EN.j_left = { "{name} left the settlement." }
EN.j_died = { "{name} is dead." }
EN.j_lost = { "{name} never came back from the supply run." }
EN.j_back_lost = { "{name} came back! Wounded, empty-handed, but alive." }
EN.j_run_depart = { "{name} went out for {cat}." }
EN.j_run_return = { "{name} came back with {count} item(s) of {cat}." }
EN.j_run_back = { "{name} is back from the supply run." }
EN.j_run_wounded = { "{name} came back hurt." }
EN.j_meal_short = { "There wasn't enough food for everyone." }
EN.j_water_short = { "We ran out of drinking water." }
EN.j_hint_night = { "Someone was up near the storage at {time}." }
EN.j_hint_seen = { "{witness} saw {name} going through the storage at night." }
EN.j_hint_sleep = { "{name} asked where you sleep." }
EN.j_hint_guards = { "{name} asked a lot about the guard rotation." }
EN.j_hint_knife = { "{name} keeps a knife close, even at dinner." }
EN.j_theft = { "Supplies are missing from the storage. {name} is gone." }
EN.j_attack = { "{name} turned on us!" }
EN.j_road_deserted = { "{name} slipped away while you were on the road together." }
EN.j_redeemed = { "{name} seems to have really settled in." }
EN.j_confessed = { "{name} confessed to planning a theft - and asked to stay." }
EN.j_harvest_ready = { "Crops are ready to harvest." }
EN.j_farm_yield = { "The farm produced {count} item(s) of food." }
EN.j_starving = { "{name} is starving." }

-- guests at the gate ------------------------------------------------------------------
EN.recruit_refuse_trader = { "Me? Settle down? I've got a route to run, friend.", "I trade, I don't stay. No offence." }
EN.visit_refugee = {
    "Hello? Please... I heard there are people here. Can I stay? I'll work.",
    "Don't shoot! I just need somewhere safe. Word is you take people in.",
    "I've been walking for days. Is there room for one more?",
}
EN.visit_wounded = {
    "Help... they're after me. Please, let me in!",
    "I'm hit... They chased me for miles. Don't leave me out here!",
}
EN.visit_trader = {
    "Easy, easy. Trader. I've got goods if you've got something to swap.",
    "Heard this place is doing alright. Want to do some business?",
}
-- a spy who says a little too much
EN.visit_spy = {
    "Hi. Nice walls. How many of you are there, by the way?",
    "Looking for a place to stay. Big place you've got. Lots of guards?",
}
EN.visit_leave = { "Guess I'm not welcome here. Moving on.", "Alright. I'll be on my way." }
EN.visit_sent_away = { "Fine. I'll go.", "Hope you never need help yourself." }
EN.trade_done = { "Pleasure doing business.", "Fair trade. Take care." }
EN.trade_short = { "You don't have enough for that.", "That's not enough, friend." }

EN.j_visit_refugee = { "{name} came to the gate from the {dir} asking to be taken in." }
EN.j_visit_wounded = { "{name}, wounded, staggered to the gate from the {dir}. Someone is after them." }
EN.j_visit_trader = { "A trader, {name}, is waiting at the gate ({dir})." }
EN.j_trade = { "Traded with {name}: {m} x {want} for {n} x {give}." }
EN.j_pursuers = { "Armed people are coming from the {dir} - they followed {name}!" }
EN.j_pursuers_beaten = { "The people hunting {name} are dead." }
EN.j_pursuers_lost = { "Whoever was chasing {name} lost the trail." }
EN.j_pursuers_passed = { "Shots in the distance. Whoever chased the wounded stranger caught up with them." }

-- fame ---------------------------------------------------------------------------------
EN.j_fame_local = { "People nearby have started talking about our settlement." }
EN.j_fame_known = { "Word about the settlement has spread. Strangers know where we are." }
EN.j_fame_famous = { "Everyone in the county has heard of us now - friends and enemies alike." }
EN.fame_unknown = { "nobody knows about us" }
EN.fame_local = { "known nearby" }
EN.fame_known = { "well known" }
EN.fame_famous = { "famous" }

-- raids ---------------------------------------------------------------------------------
EN.j_raid_watchers = { "{witness} spotted strangers watching the settlement from the {dir}." }
EN.j_raid_watchers_anon = { "Someone has been watching us from the {dir}." }
EN.j_raid_called_off = { "The watchers are dead. Whoever sent them seems to have changed their plans." }
EN.j_raid_enraged = { "The watchers are dead - and their friends are coming for revenge. Tonight." }
EN.j_raid_start = { "RAID! Armed people are coming from the {dir}!" }
EN.j_raid_repelled = { "We beat the raiders off. Settlers lost: {dead}." }
EN.j_raid_withdrew = { "The raiders pulled back." }
EN.j_raid_lost = { "The raiders broke through. They will take what they can carry." }
EN.j_raid_far_repelled = { "Raiders hit the settlement while you were away. The settlers held them off." }
EN.j_raid_far_lost = { "Raiders hit the settlement while you were away. The settlers could not hold." }
EN.j_raid_wounded = { "{name} was hurt defending the settlement." }
EN.j_raid_looted = { "The raiders took {count} item(s) from the storage." }
EN.j_died_raid = { "{name} died defending the settlement." }

-- spies -----------------------------------------------------------------------------------
EN.j_hint_spy_walls = { "{witness} saw {name} walking along the fence, studying it." }
EN.j_hint_spy_count = { "{witness} noticed {name} counting the guards." }
EN.j_hint_spy_radio = { "{witness} heard {name} whispering into a radio at night." }
EN.j_hint_whisper = { "{witness} saw {name} and {other} whispering by the fire. They went quiet as soon as anyone came near." }
EN.j_hint_door = { "{witness} caught {name} trying the {dir} door at night." }
EN.j_hint_framer = { "{witness} says it was {name} who started the talk about them." }
EN.j_hint_named = { "{witness} named {name} as their partner." }
EN.j_alibi = { "{other} swears {name} was with them all night." }
EN.j_partner_ran = { "{name} ran off as soon as they heard." }
EN.j_raid_doors = { "The {dir} side: {count} door(s) unlocked and open. Someone let them in!" }
EN.j_raid_insider_left = { "{name} left with the raiders. They were with them all along." }
EN.j_raid_exposed = { "{name} talked: raiders are coming from the {dir}, and they were to open the doors for them." }
EN.j_deal_offer = { "Cornered, {name} offers a deal: their crew's hideout for their freedom." }
EN.j_deal_accepted = { "{name} told where their crew hides and walked away." }
EN.j_deal_accepted_nothing = { "{name} walked away. Whatever they knew, it was worth nothing." }
EN.j_deal_refused = { "No deal for {name}." }
EN.j_spy_gone = { "{name} is gone. Someone out there now knows everything about us." }
EN.j_spy_confessed = { "{name} admitted they were sent by raiders to scout us - and that they will not go back." }

-- what settlers remember (panel) ---------------------------------------------------------
EN.m_comrade_died = { "{name} died" }
EN.m_someone_left = { "{name} left" }
EN.m_newcomer = { "a new face: {name}" }
EN.m_good_meal = { "a proper meal" }
EN.m_hungry_meal = { "not enough food" }
EN.m_gift = { "a gift" }
EN.m_saved = { "you saved them" }
EN.m_harmed = { "you hurt them" }
EN.m_accused = { "accused of theft" }
EN.m_run_success = { "a good supply run" }
EN.m_run_hurt = { "hurt on a run" }
EN.m_betrayed = { "{name} robbed us" }
EN.m_traitor_caught = { "a schemer came clean" }
EN.m_famous = { "people talk about us" }
EN.m_watchers = { "strangers watching us" }
EN.m_raid_repelled = { "we fought them off" }
EN.m_raid_lost = { "the raid broke us" }
EN.m_turned_away = { "someone in need was turned away" }
EN.m_trade = { "a good trade" }

-- between settlers (ZS_Bonds) ------------------------------------------------------------
EN.quarrel = { "Stay out of my way.", "I'm sick of you, you hear me?", "Say that again. Go on." }
EN.fight = { "That's it!", "You asked for this!" }
EN.ultimatum = { "Either {other} goes, or I do. Make up your mind.", "I won't live under one roof with {other}. Them or me." }
EN.leave_with = { "Where {other} goes, I go.", "I'm not staying here without {other}." }
EN.made_peace = { "Fine. For your sake, I'll try with {other}.", "Alright, alright. Maybe I was too hard on {other}." }
EN.mediate_failed = { "Don't even start. You don't know what {other} is like.", "Save your breath." }

EN.j_bond_friends = { "{a} and {b} have become good friends." }
EN.j_bond_couple = { "{a} and {b} are together now. Everyone saw it coming." }
EN.j_bond_rivals = { "{a} and {b} can't stand each other." }
EN.j_bond_breakup = { "{a} and {b} are not together any more." }
EN.j_bond_reconciled = { "{a} and {b} seem to have buried the hatchet." }
EN.j_quarrel = { "{a} and {b} had a shouting match." }
EN.j_fight = { "{a} hit {b}. The others pulled them apart." }
EN.j_ultimatum = { "{name}: \"Either {other} goes or I do.\" They give us a day." }
EN.j_ultimatum_met = { "{other} is gone. {name} got their way." }
EN.j_ultimatum_left = { "{name} kept their word and left: they would not stay with {other}." }
EN.j_mediated = { "You talked {a} and {b} into making peace." }
EN.j_mediate_failed = { "You tried to make peace between {a} and {b}. It did not help." }
EN.j_left_with = { "{name} left too, together with {other}." }

-- bites (ZS_Infection) -------------------------------------------------------------------
EN.bite_confess = { "I have to tell you something. I got bitten. I'm sorry.", "It's a bite. I didn't want to believe it." }
EN.bite_caught = { "...Yeah. It's a bite. I was going to tell you.", "Don't look at me like that. I know." }
EN.examined = { "Happy now? I'm fine.", "Alright, look. Nothing there." }
EN.bite_farewell = { "I won't put you all at risk. Goodbye.", "Don't follow me. Remember me as I was." }
EN.role_quarantine = { "I understand. I'll keep my distance.", "Fine. Lock me away, then." }

EN.j_bite_sign_cough = { "{witness} heard {name} coughing all night." }
EN.j_bite_sign_fever = { "{witness} says {name} is burning up but claims it's nothing." }
EN.j_bite_sign_bandage = { "{witness} noticed a fresh bandage on {name}'s arm. {name} wouldn't say what happened." }
EN.j_bite_sign_pale = { "{witness}: \"{name} looks grey. Something's wrong.\"" }
EN.j_bite_sign_avoid = { "{name} keeps away from everyone and flinches when {witness} comes close." }
EN.j_bite_confessed = { "{name} admitted they were bitten." }
EN.j_bite_found = { "{by} examined {name} and found a bite." }
EN.j_bite_walked_away = { "{name} walked off alone so as not to turn among us." }
EN.j_turned = { "{name} turned. Right here, among us." }
EN.j_turned_isolated = { "{name} turned in quarantine. Nobody else got hurt." }
EN.j_turned_unseen = { "{name} is gone. Nobody saw where they went." }
EN.j_bite_mercy = { "{name} was put down before they could turn." }

-- personal requests (ZS_Requests) -----------------------------------------------------------
EN.request_item = { "Any chance you could find me some {cat}? It'd mean a lot.", "I'd give anything for some {cat} right now." }
EN.request_talk = { "Can we talk later? Just the two of us.", "Got a minute tonight? I need to talk to someone." }
EN.request_fetch = { "My {thing} is still in our old place, about {dist} tiles to the {dir}. Could you get it?" }
EN.request_kin = { "{who} was hiding out there, about {dist} tiles to the {dir}. Please, look for them." }
EN.request_thanks = { "You remembered. Thank you, really.", "I won't forget this." }
EN.request_talk_done = { "Thanks for listening. I needed that.", "It helps, talking. Thank you." }
EN.request_declined = { "Right. Forget I asked.", "Sure. Not important anyway." }

EN.j_request_item = { "{name} would love some {cat}." }
EN.j_request_talk = { "{name} wants to talk to you." }
EN.j_request_fetch = { "{name} asks you to bring their {thing} from their old house, ~{dist} tiles to the {dir}." }
EN.j_request_kin = { "{name} asks you to find {rel}: last seen ~{dist} tiles to the {dir}." }
EN.j_request_done = { "You did what {name} asked. They won't forget it." }
EN.j_request_expired = { "{name} stopped waiting for you to keep your word." }
EN.j_request_found = { "{by} found {name}'s {thing}. Now to bring it back." }
EN.j_request_kin_found = { "Someone is out there: {kin}, {name}'s family! Talk to them." }
EN.j_request_kin_done = { "{kin} is with us now. {name} can't stop smiling." }
EN.j_request_kin_note = { "Nobody was there, only a note for {name}. They are still alive somewhere." }
EN.j_request_kin_lost = { "{name} has given up hope of seeing their family again." }
EN.j_request_kin_died = { "{kin}, {name}'s family, is dead." }

-- someone who wants to lead (ZS_Challenge) --------------------------------------------------
EN.challenge_open = { "Maybe it's time somebody else made the calls around here.", "We deserve a say in how this place is run." }
EN.challenge_refuse = { "Says who? I'll decide that myself.", "No. Not this time." }
EN.challenge_backed = { "Alright. Maybe I got carried away.", "Fine. We'll do it your way. For now." }
EN.challenge_deputy = { "That's all I wanted. To be heard.", "Good. I won't let you down." }
EN.challenge_walkout = { "We're done here. Anyone with sense, follow me.", "We'll make our own place." }

EN.j_challenge_grumble = { "{name} is grumbling that the wrong people make the decisions here." }
EN.j_challenge_support = { "{name} is siding with {leader}." }
EN.j_challenge_open = { "{name} openly says they should lead. Supporters: {n}." }
EN.j_challenge_fizzled = { "Nobody followed {name}. They let it go." }
EN.j_challenge_walkout = { "{name} walked out to found their own place. People who went with them: {n}." }
EN.j_challenge_backed = { "You talked it out with {name}. They backed down." }
EN.j_challenge_talk_failed = { "The talk with {name} went badly. It is coming to a head." }
EN.j_challenge_deputy = { "{name} now has a say in how the settlement is run." }
EN.j_challenge_split = { "{name} was sent away, and {n} of their supporters left with them." }

-- what settlers remember, continued -----------------------------------------------------------
EN.m_new_friend = { "a friend in {name}" }
EN.m_new_love = { "in love with {name}" }
EN.m_friend_died = { "lost a friend: {name}" }
EN.m_partner_died = { "lost {name}" }
EN.m_friend_left = { "{name} is gone" }
EN.m_quarrel = { "a quarrel with {name}" }
EN.m_beaten = { "beaten by {name}" }
EN.m_ultimatum_won = { "{name} is gone at last" }
EN.m_made_peace = { "made peace with {name}" }
EN.m_bitten_news = { "{name} was bitten" }
EN.m_saw_turn = { "saw {name} turn" }
EN.m_quarantined = { "locked away for nothing" }
EN.m_examined = { "treated like a suspect" }
EN.m_request_done = { "you kept your word" }
EN.m_kin_found = { "family found: {name}" }
EN.m_request_ignored = { "you forgot about them" }
EN.m_request_declined = { "you said no" }
EN.m_unrest = { "unrest in the settlement" }
EN.m_respected = { "has a say now" }

-- runs as stories (ZS_Stories) ----------------------------------------------------------------
EN.rescued = { "You came for me... I thought I was dead out here.", "I owe you my life. Let's get out of here." }
EN.trapped_call = { "Over here! Hurry, they're everywhere!", "Help! I can't hold them much longer!" }
EN.saved_hello = { "Thank you... I didn't think anyone would come.", "Is it true? You have a place, with walls?" }
EN.report_good = { "Good run. Brought back plenty, let me tell you how it went.", "We did alright out there." }
EN.report_rough = { "That was rough. I'll tell you everything, just let me sit down.", "Barely made it back." }
EN.report_quiet = { "Quiet out there. Not much to tell.", "Back. Nothing special." }

EN.j_fork_survivor = { "Word from {name}: they found a survivor hiding out there. Bring them home? (Settlement > Supply runs)" }
EN.j_fork_cache = { "Word from {name}: a locked building ({place}). Break in? It will be loud. (Settlement > Supply runs)" }
EN.j_fork_horde = { "Word from {name}: a horde is between them and home. Wait it out or push through? (Settlement > Supply runs)" }
EN.j_fork_bandits = { "Word from {name}: a gang wants a toll for the road. Pay or fight? (Settlement > Supply runs)" }
EN.j_fork_trader = { "Word from {name}: a trader offers {want} for half of what they carry. (Settlement > Supply runs)" }
EN.j_trapped = { "{name} is trapped out there, ~{dist} tiles to the {dir}! They can hold out about {h} h." }
EN.j_trapped_back = { "{name} made it back alone. Nobody came for them." }
EN.j_trapped_died = { "Nobody came for {name}. They did not make it." }
EN.j_rescued = { "{by} got {name} out of there." }
EN.j_rescue_sent = { "{name} went to bring {other} back." }
EN.j_rescue_done = { "{name} found {other} and is bringing them home." }
EN.j_rescue_failed = { "{name} could not get through to {other}." }
EN.j_rumor_cache = { "{name} heard of an untouched stash ({cat}) ~{dist} tiles to the {dir}, near {town}." }
EN.j_rumor_den = { "{name} heard where a gang holes up: ~{dist} tiles to the {dir}, near {town}." }
EN.j_rumor_survivor = { "{name} says someone is signalling for help ~{dist} tiles to the {dir}, near {town}." }
EN.j_rumor_cache_found = { "{by} found the stash: {n} item(s), {cat}." }
EN.j_rumor_cache_empty = { "{by} found the stash, but someone got there first." }
EN.j_rumor_den_found = { "{by} found the gang's den near {town}. Careful." }
EN.j_rumor_den_empty = { "{by} found nobody near {town}. The den was a lie." }
EN.j_rumor_survivor_found = { "{by} found who was signalling: {other} is waiting there." }
EN.j_rumor_survivor_empty = { "{by} found only an old note where the signals came from." }
EN.j_guest_brought = { "{name} brought a survivor home: {other} is waiting at the gate." }
EN.j_guest_moved_on = { "The survivor {name} brought home did not wait and moved on." }

-- the report back home, line by line (third person: "{name}'s report")
EN.rp_went = { "Went ~{dist} tiles to the {dir}, near {town}." }
EN.rp_self_call = { "Nobody answered, so they decided themselves." }
EN.rp_survivor_a = { "Found a survivor in hiding and brought them along, sharing food on the way." }
EN.rp_survivor_b = { "Found a survivor in hiding and left them there." }
EN.rp_cache_a = { "Broke into a locked {place}: a good haul." }
EN.rp_cache_a_hurt = { "Broke into a locked {place}; the noise drew the dead and they got hurt." }
EN.rp_cache_b = { "Left a locked {place} alone: too loud to break in." }
EN.rp_horde_a = { "Waited out a horde. Lost half a day." }
EN.rp_horde_b = { "Pushed through a horde and got away clean." }
EN.rp_horde_b_hurt = { "Pushed through a horde and got hurt." }
EN.rp_horde_b_trapped = { "Pushed into a horde and got cut off." }
EN.rp_bandits_a = { "Paid a gang's toll: half of the haul." }
EN.rp_bandits_b_won = { "Fought off a gang and took their guns." }
EN.rp_bandits_b_lost = { "Fought a gang and lost: hurt, most of the haul gone." }
EN.rp_bandits_b_trapped = { "Fought a gang, lost and had to hide." }
EN.rp_trader_a = { "Traded half of the haul with a stranger for {want}." }
EN.rp_trader_b = { "Met a trader, made no deal." }
EN.rp_rumor_den = { "Found the gang den near {town} and cleaned it out." }
EN.rp_rumor_den_false = { "No den near {town}. Whoever told us that lied." }
EN.rp_rumor_cache = { "The rumor was true: the stash ({cat}) was there." }
EN.rp_rumor_cache_false = { "The stash from the rumor was already picked clean." }
EN.rp_rumor_survivor_false = { "Nobody where the signals came from. Just an old note." }
EN.rp_rescue_none = { "Went to bring {other} back, but nobody was there any more." }
EN.rp_rescue_done = { "Found {other} and brought them home." }
EN.rp_rescue_failed = { "Could not get through to {other}." }
EN.rp_rescued_by = { "Trapped out there until {other} came and got them out." }
EN.rp_trapped_alone = { "Trapped out there; nobody came. Made it back alone." }
EN.rp_loot = { "Brought back {count} item(s), mostly {cat}." }
EN.rp_loot_live = { "Carried what they found straight to the depot." }
EN.rp_loot_none = { "Came back empty-handed." }
EN.rp_hurt = { "Came back hurt." }
EN.rp_heard_cache = { "Heard of a stash ({cat}) ~{dist} tiles to the {dir}, near {town}." }
EN.rp_heard_den = { "Heard where a gang holes up: ~{dist} tiles to the {dir}, near {town}." }
EN.rp_heard_survivor = { "Heard someone signalling for help ~{dist} tiles to the {dir}, near {town}." }

-- a fork in a few words (menu, panel)
EN.q_survivor = { "a survivor in hiding: bring them home?" }
EN.q_cache = { "a locked building ({place}): break in?" }
EN.q_horde = { "a horde on the way home" }
EN.q_bandits = { "a gang wants a toll" }
EN.q_trader = { "a trader: {want} for half of the haul" }
-- the two answers
EN.a_survivor_a = { "Bring them home" }
EN.a_survivor_b = { "Leave them" }
EN.a_cache_a = { "Break in" }
EN.a_cache_b = { "Leave it" }
EN.a_horde_a = { "Wait it out" }
EN.a_horde_b = { "Push through" }
EN.a_bandits_a = { "Pay the toll" }
EN.a_bandits_b = { "Fight" }
EN.a_trader_a = { "Trade" }
EN.a_trader_b = { "No deal" }
-- a rumor in a few words
EN.u_cache = { "a stash ({cat}), ~{dist} tiles to the {dir}, near {town}" }
EN.u_den = { "a gang den, ~{dist} tiles to the {dir}, near {town}" }
EN.u_survivor = { "someone signalling for help, ~{dist} tiles to the {dir}, near {town}" }
EN.u_trapped = { "{name}: trapped ~{dist} tiles to the {dir} ({n} h left)" }

EN.place = { pharmacy = "pharmacy", gunstore = "gun store", hardware = "hardware store", grocery = "grocery store" }

-- a request in a few words (panel, menu)
EN.r_item = { "find them {cat}" }
EN.r_talk = { "talk to them in private (ask how they are)" }
EN.r_fetch = { "bring their {thing} (~{dist} tiles to the {dir})" }
EN.r_fetch_found = { "you found the {thing}: bring it to them" }
EN.r_kin = { "find {rel} (~{dist} tiles to the {dir})" }
EN.r_kin_waiting = { "{kin} is waiting out there: talk to them" }

-- labels used in request vars
EN.thing = { locket = "locket", photo = "family photo", ring = "wedding ring", diary = "diary", letters = "letters" }
EN.kin = { "my sister", "my brother", "my daughter", "my son" }
EN.kin3 = { "their sister", "their brother", "their daughter", "their son" }

-- compass points used in journal vars ({dir})
EN.dir = { n = "north", ne = "northeast", e = "east", se = "southeast", s = "south", sw = "southwest",
    w = "west", nw = "northwest" }

-- deeper work: skills, new roles, fatigue, harvest, whole groups (ZS_Work, ZS_Farming, ZS_Recruitment)
EN.role_watch = { "I'll sleep in the day and keep watch at night.", "Night shift. Somebody has to." }
EN.role_medic = { "Bring me anyone who's hurt.", "I'll look after the wounded." }
EN.role_cook = { "I'll take the kitchen.", "Nobody eats raw beans on my watch." }
EN.role_builder = { "I'll board up the windows.", "Give me planks and I'll make this place tight." }
EN.role_cleaner = { "I'll keep the place clean.", "Somebody has to clear away the dead. Fine, me." }
EN.role_radio = { "I'll listen to the air.", "Somebody out there is still talking. I'll find them." }
EN.exhausted = { "I can't... I need to lie down.", "I'm dead on my feet. I'm going to sleep." }
EN.rested = { "Alright, I'm back on my feet.", "That's better. Back to work." }
EN.watch_alarm = { "They're coming! From the {dir}!", "Wake up! Raiders, {dir} side!" }

EN.recruit_group_alone = { "It's just me. There's no group to bring.", "Group? It's only me now." }
EN.recruit_group_ask_leader = { "That's not my call. Talk to {name}.", "Ask {name}. We go where {name} goes." }
EN.recruit_group_accept = { "All of us? Alright. We'll pull our weight.", "We've been looking for a place like this. We're in." }
EN.recruit_group_cond_trust = { "I can't bring my people to strangers. Show us we can trust you.",
    "Help us out first. Then we'll talk about moving in." }
EN.recruit_group_cond_time = { "That's a big decision for all of us. Ask me again tomorrow.",
    "Let me talk it over with the others. Come back later." }
EN.recruit_group_refuse_group_full = { "There's no room for all of us there.", "You can't feed all of us. No." }
EN.recruit_group_refuse_distrust = { "I don't trust you with my people.", "No. I'm not walking them into a trap." }
EN.recruit_group_refuse_group_not_now = { "We're doing fine on our own. Thanks, but no.",
    "Not now. We've got our own plans." }
EN.recruit_group_refuse_hostile = { "Get lost before this gets ugly." }

EN.j_skill_capable = { "{name} is getting the hang of {skill}." }
EN.j_skill_skilled = { "{name} is good at {skill} now." }
EN.j_skill_expert = { "{name} is a master of {skill}." }
EN.j_exhausted = { "{name} is worn out and went to sleep. Work waits until they rest." }
EN.j_medic_treated = { "{name} treated {patient}." }
EN.j_medic_no_supplies = { "{name} has nothing to treat the wounded with. Bring bandages and medicine." }
EN.j_cook_no_stove = { "{name} has no stove to cook on." }
EN.j_builder_no_planks = { "{name} needs planks in the storage to board up the windows." }
EN.j_builder_boarded = { "{name} boarded up a window." }
EN.j_cleaner_no_bleach = { "{name} has nothing to wash the blood off with. Bring bleach or cleaning liquid." }
EN.j_cleaner_no_tool = { "{name} needs a mop, a broom, a sponge or a rag in the storage." }
EN.j_cleaner_no_bags = { "{name} needs garbage bags in the storage to clear the trash." }
EN.j_cleaner_no_dump = { "Bodies are lying around and {name} has nowhere to take them. Mark a dump outside the settlement." }
EN.j_cleaner_day = { "The cleaning yesterday: {bodies} bodies carried off, {stains} spots washed, {trash} pieces of trash cleared." }
EN.j_radio_none = { "{name} has no radio to listen to." }
EN.j_radio_chatter = { "{name} caught raiders talking on the air: they are watching us." }
EN.j_watch_alarm = { "{name} raised the alarm: raiders coming from the {dir}!" }
EN.j_harvested = { "{name} brought in the harvest: {count} item(s)." }
EN.j_group_joined = { "{name} brought their whole group: {count} more joined us." }

EN.m_overworked = { "worked to exhaustion" }
EN.m_treated = { "{name} patched them up" }
EN.m_cooked_meal = { "a hot meal" }
EN.m_joined_together = { "came here with their own" }

EN.j_owner_left = { "{name} left the settlement." }

EN.skill = { guard = "keeping watch", medic = "medicine", cook = "cooking", build = "building", radio = "the radio",
    farm = "farming", scav = "scavenging", clean = "cleaning" }

-- category labels used in journal vars
EN.cat = { food = "food", water = "water", medical = "medicine", ammo = "ammo", weapons = "weapons",
    tools = "tools", materials = "materials", any = "anything useful",
    smokes = "cigarettes", drink = "a drink", reading = "something to read", sweets = "something sweet" }

local function pool(lang, key)
    local book = Lines[lang] or Lines.EN
    local entries = book[key]
    if entries == nil and lang ~= "EN" then entries = Lines.EN[key] end
    return entries
end

function Lines.render(text, vars)
    if type(vars) ~= "table" then return text end
    return (string.gsub(text, "{(%w+)}", function(name)
        local value = vars[name]
        if value == nil then return "{" .. name .. "}" end
        return tostring(value)
    end))
end

-- request / journal vars that name a thing in the reader's language
local LABELS = { cat = "cat", give = "cat", want = "cat", dir = "dir", thing = "thing", who = "kin", rel = "kin3",
    place = "place", skill = "skill" }

function Lines.label(lang, book, key)
    local labels = (Lines[lang] or Lines.EN)[book] or Lines.EN[book] or {}
    local value = labels[key]
    if value == nil then value = labels[tonumber(key) or 0] end
    if value == nil then return tostring(key) end
    return value
end

function Lines.localize(lang, vars)
    if type(vars) ~= "table" then return vars end
    local result
    for name, book in pairs(LABELS) do
        if vars[name] ~= nil then
            result = result or ZS.copy(vars)
            result[name] = Lines.label(lang, book, vars[name])
        end
    end
    return result or vars
end

-- seed: nil for a random pick, a number for a stable pick
function Lines.pick(lang, key, vars, seed)
    local entries = pool(lang, key)
    if type(entries) ~= "table" or #entries == 0 then return nil end
    vars = Lines.localize(lang, vars)
    local index
    if seed ~= nil then
        index = (math.floor(tonumber(seed) or 0) % #entries) + 1
    else
        index = ZS.randInt(1, #entries)
    end
    return Lines.render(entries[index], vars)
end

function Lines.direction(lang, dir)
    local book = Lines[lang] or Lines.EN
    local labels = book.dir or Lines.EN.dir
    return labels[dir] or tostring(dir)
end

function Lines.category(lang, cat)
    local book = Lines[lang] or Lines.EN
    local labels = book.cat or Lines.EN.cat
    return labels[cat] or tostring(cat)
end

return Lines
