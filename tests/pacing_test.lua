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
print("pacing tests ok")
