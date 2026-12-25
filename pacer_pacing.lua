-- Chunking and timing. No KOReader dependencies, so it can be unit-tested.
local Pacing = {}

local ABBR = {}
for w in ([[
    mr mrs ms dr prof st vs etc e.g i.e no fig vol jr sr
    р м с п г в т д н е к о ч рр гг вв ст ім вул просп пл обл бул пров буд кв
    див напр рис табл стор стр розд гл кн ред проф акад доц канд тов гр св ін др
    т.зв тис тыс руб коп грн ул см ср укр рос англ нім лат грец
]]):gmatch("%S+") do ABBR[w] = true end
-- Left out because they are also everyday words that end sentences: им, пор, вид.

-- string.lower() only knows ASCII; this adds Cyrillic capitals.
local function lower(s)
    return (s:lower():gsub("\208([\129-\175])", function(c)
        local b = c:byte()
        if b < 144 then return "\209" .. string.char(b + 16) end
        if b < 160 then return "\208" .. string.char(b + 32) end
        return "\209" .. string.char(b - 32)
    end):gsub("\u{490}", "\u{491}"))
end

-- "J", "Т.Г", "т.д": single letters separated by dots. A lone letter must be
-- a capital, or "Це я." would not end a sentence.
local function isInitials(word)
    if word:find("%d") then return false end
    local n = 0
    for piece in (word .. "."):gmatch("([^.]*)%.") do
        if not piece:find("^[%a\194-\244][\128-\191]*$") then return false end
        n = n + 1
    end
    return n > 1 or lower(word) ~= word
end

local function stripClosers(s)
    local prev
    repeat
        prev = s
        s = s:gsub("[%s\"'%)%]]+$", ""):gsub("\u{201D}$", ""):gsub("\u{2019}$", ""):gsub("\u{BB}$", "")
    until s == prev
    return s
end

function Pacing.endsSentence(text)
    local s = stripClosers(text)
    if s:find("[!?]$") or s:find("\u{2026}$") then return true end
    if not s:find("%.$") then return false end
    if s:find("%.%.$") then return true end
    local word = s:gsub("%.$", ""):gsub("^[%(%[\"']+", ""):gsub("^\u{AB}", ""):gsub("^\u{201C}", ""):gsub("^\u{201E}", "")
    if ABBR[lower(word)] or isInitials(word) then return false end
    return true
end

function Pacing.endsClause(text)
    local s = stripClosers(text)
    return s:find("[,;:]$") ~= nil or s:find("\u{2014}$") ~= nil or s:find("\u{2013}$") ~= nil
end

function Pacing.length(text)
    local _, n = text:gsub("[^\128-\191]", "")
    return n
end

-- Relative time one word deserves; 1 = an average word. Sentence ends are
-- handled in duration(): their pause is a fixed time, whatever the speed.
function Pacing.weight(text, smart)
    if not smart then return 1 end
    local n = Pacing.length(text)
    local w = 1
    if n <= 3 then w = 0.85 elseif n >= 13 then w = 1.5 elseif n >= 9 then w = 1.25 end
    if text:find("%d") then w = w + 0.25 end
    if not Pacing.endsSentence(text) and Pacing.endsClause(text) then w = w + 0.45 end
    return w
end

-- How many words must share a frame for the screen to keep up with the WPM.
function Pacing.autoWords(wpm, min_frame)
    return math.max(1, math.min(6, math.ceil(wpm / 60 * min_frame - 0.05)))
end

-- Extra seconds after a sentence, for the reader to take it in.
Pacing.SENTENCE_PAUSE = 0.5

-- Seconds for a list of tokens, never shorter than the screen can draw.
function Pacing.duration(tokens, wpm, smart, min_frame)
    local w, pause = 0, 0
    for _, tok in ipairs(tokens) do
        w = w + Pacing.weight(tok.text, smart)
        if smart and Pacing.endsSentence(tok.text) then
            pause = pause + math.max(Pacing.SENTENCE_PAUSE, 60 / wpm)
        end
    end
    return math.max(min_frame, w * 60 / wpm) + pause
end

-- Gentle start: how much longer to show a word when n were read since "Read".
function Pacing.rampUp(n)
    return 1 + 0.6 * math.max(0, 1 - n / 10)
end

-- Byte range (start, stop) of the letter the eye should land on: a little
-- left of the middle, where words are recognised best.
function Pacing.pivot(text)
    -- Quotes, dashes and other punctuation around the word are not part of it:
    -- "shore," is centred like "shore". (Every general punctuation character
    -- from U+2000 starts with byte 226; « and » are 194 171 / 194 187.)
    local first, last = 1, #text
    while first < last do
        local head = text:sub(first)
        local skip = head:match("^\226[\128-\191][\128-\191]") or head:match("^\194[\171\187]") or head:match("^[%p%s]")
        if not skip then break end
        first = first + #skip
    end
    if first > #text then first = 1 end
    local dash = text:find("\u{2014}", first, true) -- "ago—never": centre the first part
    if dash then last = dash - 1 end
    while last > first do
        local tail = text:sub(first, last)
        local skip = tail:match("\226[\128-\191][\128-\191]$") or tail:match("\194[\171\187]$") or tail:match("[%p%s]$")
        if not skip then break end
        last = last - #skip
    end
    local n = Pacing.length(text:sub(first, last))
    local k = n <= 2 and 0 or n <= 5 and 1 or n <= 9 and 2 or n <= 13 and 3 or 4
    local i = first
    while k > 0 and i <= #text do
        i = i + 1
        while i <= #text and text:byte(i) >= 128 and text:byte(i) < 192 do i = i + 1 end
        k = k - 1
    end
    local j = i
    while j < #text and text:byte(j + 1) >= 128 and text:byte(j + 1) < 192 do j = j + 1 end
    return i, j
end

-- Joins the words shown together and returns the text plus the byte range of
-- its focal letter: the pivot of the word sitting in the middle.
function Pacing.anchor(words)
    local text = table.concat(words, " ")
    local pos = 1
    for n, word in ipairs(words) do
        local stop = pos + #word - 1
        if stop >= #text / 2 or n == #words then
            local i, j = Pacing.pivot(word)
            return text, pos + i - 1, pos + j - 1
        end
        pos = stop + 2
    end
end

return Pacing
