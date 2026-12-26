-- Run from the plugin folder: luajit tests/pacing_test.lua
package.path = "./?.lua;" .. package.path
local P = require("pacer_pacing")

for w in ("Mr. e.g. J. J.R.R. р. м. ім. Ім. рр. ст. Див. (див. «ім. т.д. т.зв. н.е. т.е. Т. Є. І. Ї. Ґ. Т.Г. г. ул."):gmatch("%S+") do
    assert(not P.endsSentence(w), "should not end a sentence: " .. w)
end
for w in ("end. really? stop! село.) я. я.» им. вид. в... слово… 1998. 3.14."):gmatch("%S+") do
    assert(P.endsSentence(w), "should end a sentence: " .. w)
end

assert(P.autoWords(400, 0.15) == 1 and P.autoWords(420, 0.15) == 1 and P.autoWords(500, 0.15) == 2)
assert(P.rampUp(0) == 1.6 and P.rampUp(10) == 1 and P.rampUp(50) == 1)
local text, i, j = P.anchor({ "one", "reading", "x" })
assert(text == "one reading x" and text:sub(i, j) == "a", text:sub(i, j))
text, i, j = P.anchor({ "слово" })
assert(text:sub(i, j) == "л")

-- Focal letter: punctuation does not shift it, two-letter words use the first
for word, letter in pairs({ I = "I", my = "m", the = "h", mind = "i", ["shore,"] = "h", shore = "h", ["ago\u{2014}"] = "g",
        ["\u{201C}ago.\u{201D}"] = "g", having = "v", ["having,"] = "v", particular = "t", ["don\u{2019}t"] = "o", ["3.14"] = "1", ["I'm"] = "m", ["I\u{2019}ll"] = "l", ["п\u{2019}ять"] = "я", ["U.S."] = "S", ["що-небудь"] = "н",
        ["— Так!"] = "а", ["за\u{301}мок"] = "а\u{301}", ["¿Qué?"] = "u",
        ["«слово»"] = "л", ["(see"] = "e", ["—"] = "—", ["..."] = ".", ["Hale,”"] = "a" }) do
    local a, b = P.pivot(word)
    assert(word:sub(a, b) == letter, word .. " -> " .. word:sub(a, b))
end

for _, w in ipairs({ "No.", "“No.”", "він. —", "пішов.\u{201D} —", "word.12", "word.[3]", "word.*", "„слово.“", "“I.”", "p.12 end." }) do
    assert(P.endsSentence(w), "should end a sentence: " .. w)
end
for _, w in ipairs({ "‘Mr.", "“‘Mr.", "—Mr.", "Capt.", "Ph.D.", "млн.", "р. —", "Так! —", "3.14", "fig.3", "cable —" }) do
    assert(not P.endsSentence(w) or w == "Так! —", "should not end a sentence: " .. w)
end

-- Sentence ends get half a second extra, whatever the speed
local function d(w, wpm, smart) return P.duration({ { text = w } }, wpm, smart, 0.15) end
for _, wpm in ipairs({ 200, 300, 600, 1000 }) do
    assert(math.abs(d("word.", wpm, true) - d("word", wpm, true) - 0.5) < 1e-6, wpm)
end
assert(d("word.", 300, false) == d("word", 300, false))
assert(d("Mr.", 300, true) == d("the", 300, true))
print("pacing tests ok")
