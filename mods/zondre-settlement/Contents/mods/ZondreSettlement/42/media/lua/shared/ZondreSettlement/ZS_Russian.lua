-- Russian free text for A-Life's Talk. A-Life understands typed English only: its
-- normalizer drops every letter outside a-z, so Russian becomes an empty string.
-- Before that happens (ZS_Hooks wraps TalkIntents.normalize) a Russian phrase is
-- turned into the English one A-Life's intents know: "privet, kak dela?" becomes
-- "how are you". The first rule that matches wins, so the specific ones come first.
--
-- No Cyrillic may live in a .lua file: the game's Lua compiler keeps only the low
-- byte of every non-ASCII character. So the typed text is read character by
-- character (code points), turned into Latin letters (Russian.translit) and the
-- rules are written in that transliteration: "privet" is the Russian greeting.
--
-- A rule: { "alternatives", "english" }. Alternatives are separated by "|"; each
-- is a sequence of word beginnings that must appear in this order ("kak dela"
-- matches "kak tvoi dela"); a word written "=da" must match whole.

require "ZondreSettlement/ZS_Core"

local ZS = ZondreSettlement
local Russian = ZS.Russian or {}
ZS.Russian = Russian

-- code point -> Latin, upper and lower case alike (a..ja are U+0430..U+044F)
local LATIN = {}
local LETTERS = { "a", "b", "v", "g", "d", "e", "zh", "z", "i", "j", "k", "l", "m", "n", "o", "p", "r", "s", "t",
    "u", "f", "h", "c", "ch", "sh", "sch", "", "y", "", "e", "ju", "ja" }
for index, letter in ipairs(LETTERS) do
    LATIN[0x42F + index] = letter
    LATIN[0x40F + index] = letter
end
LATIN[0x451], LATIN[0x401] = "e", "e"

-- The characters of a string as code points. In Kahlua a string is Java text and
-- string.byte gives the character's code; in Lua 5.1 it is UTF-8 bytes, decoded here.
function Russian.codes(text)
    local result = {}
    if type(text) ~= "string" then return result end
    local i, n = 1, #text
    while i <= n do
        local c = string.byte(text, i)
        if c >= 0xC0 and c < 0xE0 and i < n then
            local c2 = string.byte(text, i + 1)
            if c2 >= 0x80 and c2 < 0xC0 then
                c = (c - 0xC0) * 64 + (c2 - 0x80)
                i = i + 1
            end
        elseif c >= 0xE0 and c < 0xF0 and i + 1 < n then
            local c2, c3 = string.byte(text, i + 1, i + 2)
            if c2 >= 0x80 and c2 < 0xC0 and c3 >= 0x80 and c3 < 0xC0 then
                c = (c - 0xE0) * 4096 + (c2 - 0x80) * 64 + (c3 - 0x80)
                i = i + 2
            end
        end
        result[#result + 1] = c
        i = i + 1
    end
    return result
end

function Russian.hasCyrillic(text)
    for _, code in ipairs(Russian.codes(text)) do
        if code >= 0x400 and code <= 0x4FF then return true end
    end
    return false
end

-- lower-case Latin: Cyrillic transliterated, ASCII letters, digits and "-" kept,
-- everything else a space
function Russian.translit(text)
    local parts = {}
    for _, code in ipairs(Russian.codes(text)) do
        local latin = LATIN[code]
        if latin == nil then
            if code >= 65 and code <= 90 then
                latin = string.char(code + 32)
            elseif (code >= 97 and code <= 122) or (code >= 48 and code <= 57) or code == 45 then
                latin = string.char(code)
            else
                latin = " "
            end
        end
        parts[#parts + 1] = latin
    end
    return table.concat(parts)
end

function Russian.words(text)
    local result = {}
    for word in string.gmatch(Russian.translit(text), "%S+") do
        word = string.gsub(word, "^%-+", "")
        word = string.gsub(word, "%-+$", "")
        if word ~= "" then result[#result + 1] = word end
    end
    return result
end

local function startsWith(word, prefix)
    return string.sub(word, 1, #prefix) == prefix
end

-- does the sequence of word beginnings appear in order?
local function matches(words, alternative)
    local index = 1
    for part in string.gmatch(alternative, "%S+") do
        local exact = string.sub(part, 1, 1) == "="
        if exact then part = string.sub(part, 2) end
        local found = false
        while index <= #words do
            local word = words[index]
            index = index + 1
            if (exact and word == part) or (not exact and startsWith(word, part)) then found = true; break end
        end
        if not found then return false end
    end
    return true
end

Russian.rules = {
    -- the settlement's own lines (ZS_Hooks intents)
    { "vse vmeste|vsej gruppoj|vsju gruppu|vsju svoju gruppu|vsja vasha gruppa|vseh svoih|svoih ljudej", "your whole group" },
    { "mozhno s vami|mozhno k vam|vozmi menja|vozmite menja|prisoedinitsja k vam|k vashej gruppe|primete menja", "can i join your group" },
    { "kak tebe u nas|kak derzhishsja|kak ty derzhishsja|kak tebe zdes", "how are you holding up" },
    { "prisoedinjajsja|prisoedinjajtes|vstupaj|vstupajte|pereezzhaj|pereezzhajte|zhivi s nami|zhivite s nami|k nam v poselenie|k nam na bazu|v nashe poselenie|v nash lager|u nas est mesto", "join our settlement" },
    -- orders and confrontations
    { "pojdem so mnoj|pojdemte so mnoj|idem so mnoj|poshli so mnoj|ajda so mnoj", "come with me" },
    { "za mnoj|sleduj|sledujte", "follow me" },
    { "zhdi zdes|zhdite zdes|podozhdi|podozhdite|stoj zdes|ostavajsja zdes", "wait here" },
    { "ruki vverh|ruki za golovu", "hands up" },
    { "bros oruzhie|bros stvol|bros pushku|brosaj oruzhie|brosaj stvol", "drop your weapon" },
    { "opusti oruzhie|opusti stvol|opusti pushku|uberi oruzhie|uberi stvol", "lower your weapon" },
    { "ne streljaj|ne streljajte", "do not shoot" },
    { "ne ubivaj|ne ubivajte|otpusti menja|otpustite menja|poschadi", "please do not kill me" },
    { "sdajus", "i surrender" },
    { "goni vse|davaj vse chto|vyvorachivaj|otdavaj vse|koshelek ili", "give me your stuff" },
    { "ubju|pristrelju|prikonchu|zavalju", "i will kill you" },
    { "uhodi|ujdi|otvali|provalivaj|ostav menja|otstan", "go away" },
    { "=stoj|=zamri|ne dvigajsja|ni s mesta", "freeze" },
    { "ja drug|ja ne vrag|ja s mirom|ja ne prichinju|ja ne opasen|my s mirom", "i am friendly" },
    { "uspokojsja|uspokojtes|spokojno|rasslabsja|tishe", "calm down" },
    { "davaj pogovorim|davajte pogovorim|dogovorimsja|dogovoritsja", "lets talk" },
    { "idiot|durak|pridurok|urod|zatknis|kozel", "you idiot" },
    -- about me
    { "menja ukusili|ja ukushen|menja ukusil", "i am bitten" },
    { "ja ranen|mne nuzhen vrach|istekaju krovju|mne bolno", "i am hurt" },
    { "ja goloden|ja golodna|hochu est|umiraju s golodu|ja ustal|ja ustala", "i am hungry" },
    { "mne strashno|ja bojus", "i am scared" },
    -- about them
    { "kak tebja zovut|kak zovut|tvoe imja|kak zvat|predstavsja", "what is your name" },
    { "menja zovut", "my name is" },
    { "kto ty|ty kto|vy kto|kto vy", "who are you" },
    { "kto glavnyj|kto u vas glavnyj|kto komanduet|kto vash lider|kto tut glavnyj", "who is in charge" },
    { "s kem ty|s kem vy|iz kakoj gruppy", "who are you with" },
    { "skolko vas", "how many of you are there" },
    { "gde vash lager|gde tvoj lager|gde ty zhivesh|gde vy zhivete|gde vasha baza", "where is your camp" },
    { "kuda idesh|kuda idete|kuda napravljaeshsja|kuda put derzhish", "where are you going" },
    { "otkuda ty|otkuda vy|ty mestnyj|vy mestnye", "where are you from" },
    { "kem ty byl|kem rabotal|chem zanimalsja do", "what did you do before all this" },
    { "semja|semju|rodnye|rodnyh", "do you have family" },
    { "kak ty vyzhil|kak vyzhil|kak ty vyzhila|kak vy vyzhili", "how did you survive" },
    { "ty v porjadke|ty cel|ty ranen|ty ranena|vy v porjadke", "are you okay" },
    { "tebja ukusili|ty ukushen|tebja pokusali", "are you bitten" },
    { "kak dela|kak ty|kak pozhivaesh|kak vy|kak zhizn", "how are you" },
    -- the world
    { "logovo|gde prjachutsja|ih ubezhische|gde oni prjachutsja", "where is their hideout" },
    { "bandit|maroder|naletchik|rejder", "are there raiders" },
    { "orda|ordu|ordy", "seen a horde" },
    { "zombi rjadom|mertvecy rjadom|mnogo mertvecov|zombi tut", "are there zombies around" },
    { "opasno", "is it dangerous around here" },
    { "drugie vyzhivshie|esche ljudi|kto-nibud esche|drugie ljudi|videl ljudej", "are there other survivors" },
    { "novosti|chto slyshno|chto novogo", "any news" },
    { "radio|po racii|chastot", "have you heard the radio" },
    { "chto sluchilos|chto proizoshlo|chto tvoritsja", "what happened" },
    { "lekarstvo ot|vakcin|est li lekarstvo", "is there a cure" },
    { "voennye|armija|armiju|voennyh", "where is the army" },
    { "bezopasnoe mesto|gde perenochevat|gde ukrytsja", "where can i sleep safe" },
    { "gde my|gde ja|chto za gorod", "where am i" },
    { "kotoryj chas|skolko vremeni", "what time is it" },
    { "kakoj segodnja den|kakoe chislo", "what day is it" },
    { "sovet|posovetuesh|kak vyzhit", "any advice" },
    -- trade and needs
    { "torgov|obmen|menjatsja|pomenjaemsja|mahnemsja", "want to trade" },
    { "chto tebe nuzhno|tebe chto-nibud nuzhno|chto vam nuzhno|v chem nuzhdaeshsja", "what do you need" },
    { "pomoch tebe|tebe pomoch|mogu pomoch|vam pomoch", "can i help you" },
    { "pomogi|pomogite|nuzhna pomosch", "can you help me" },
    { "patron", "got any ammo" },
    { "lekarstv|bint|aptechk|tablet", "do you have medicine" },
    { "vody|voda|popit", "do you have water" },
    { "edy|eda|poest|pozhrat|perekusit", "do you have food" },
    { "oruzhi|stvol|pushk", "do you have a weapon for me" },
    { "sigaret|zakurit|pokurit", "got a smoke" },
    { "vypit|vypivk|pivo|vodk", "got any booze" },
    -- talk
    { "anekdot|shutk|poshuti|rassmeshi", "tell me a joke" },
    { "rasskazhi o sebe|rasskazhi istoriju|rasskazhi pro sebja|tvoja istorija", "tell me about yourself" },
    { "spoj", "sing a song" },
    { "kak bylo ranshe|do vsego etogo|zhizn do", "what was life like before" },
    { "spasibo|blagodarju|spasib", "thank you" },
    { "prosti|prostite|izvini|izvinite", "sorry" },
    { "privet|zdravstvuj|zdravstvujte|zdorovo|dobryj den|dobryj vecher|dobroe utro|haj", "hello" },
    { "=poka|do vstrechi|proschaj|do svidanija|byvaj", "goodbye" },
    { "mozhet byt|ne znaju|navernoe|posmotrim", "maybe" },
    { "=da|=aga|konechno|soglasen|soglasna|=davaj|=idet|=lady", "yes" },
    { "=net|=ne-a|ni za chto|=nea", "no" },
    { "ponjal|ponjala|jasno|horosho|ladno|=ok|=okej", "got it" },
    { "povtori|chto ty skazal|ne rasslyshal", "say again" },
    { "haha|ahah|hehe|=lol", "haha" },
}

-- the English phrase for a Russian one, or nil when nothing fits
function Russian.translate(text)
    if not Russian.hasCyrillic(text) then return nil end
    local words = Russian.words(text)
    if #words == 0 then return nil end
    for _, rule in ipairs(Russian.rules) do
        for alternative in string.gmatch(rule[1], "[^|]+") do
            if matches(words, alternative) then return rule[2] end
        end
    end
    return nil
end

return Russian
