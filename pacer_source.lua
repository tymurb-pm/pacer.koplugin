--[[
Word sources. A token is one readable word with its punctuation:
  { text=, para=bool (starts a paragraph), xp/xp_end or page/box }
Tokens are produced lazily and linked (nxt/prv), so a start is instant
even in a very long book. `false` in nxt/prv means "looked up, none".
]]
local Event = require("ui/event")
local util = { utf8len = function(s) local _, n = s:gsub("[^\128-\191]", "") return n end }

local Source = {}

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function endsWithDash(s)
    return s:find("/$") or s:find("\u{2014}$") or s:find("\u{2013}$") or s:find("\u{2026}$")
end

-- Lowest usable screen row: text under the status bar cannot be read.
local function bottom(ui)
    local view = ui.view
    local h = require("device").screen:getHeight()
    if view.footer_visible and view.footer then h = h - view.footer:getHeight() end
    return h
end

---------------------------------------------------------------- EPUB & co
local Rolling = {}
Rolling.__index = Rolling

function Rolling:text(a, b)
    return (self.doc:getTextFromXPointers(a, b) or ""):gsub("\u{A0}", " "):gsub("\u{AD}", "")
end

-- Text from a up to the word starting at b. crengine only reports the
-- paragraph break once the range reaches into the next block, so read one
-- character too many and drop it.
function Rolling:gap(a, b)
    local beyond = self.doc:getNextVisibleChar(b)
    if not beyond or beyond == b then return (self:text(a, b)) end
    return (self:text(a, beyond):gsub("[%z\1-\127\194-\244][\128-\191]*$", ""))
end

-- Moves from any piece of a word ("t" in "don't") to where the word starts.
function Rolling:snap(xp)
    for _ = 1, 12 do
        local p = self.doc:getPrevVisibleWordStart(xp)
        if not p or p == xp then break end
        local raw = self:gap(p, xp)
        if raw:find("%s") or endsWithDash(raw) then break end
        xp = p
    end
    return xp
end

-- Builds the token starting at xp. lead = text sitting between the previous
-- word and this one (it may hold an opening quote and paragraph breaks).
function Rolling:build(xp, lead)
    if lead == nil then
        local before = self.doc:getPrevVisibleWordStart(xp)
        lead = before and before ~= xp and self:gap(before, xp) or "\n"
        lead = lead:match("%s.*$") or ""
    end
    local tok = { xp = xp, para = lead:find("\n") ~= nil }
    -- Whatever opens the word: a quote or bracket, or at the start of a
    -- paragraph also a spaced dialogue dash ("— Так!").
    local opener = lead:match("\n([^\n]*)$")
    local prefix = opener and opener:gsub("^%s+", "")
        or lead:match("(\194\171%s*%S*)$") or lead:match("(%S*)$") or "" -- French « mot
    if #prefix > 12 then prefix = prefix:match("(%S*)$") end
    local cursor, body = xp, ""
    for _ = 1, 12 do -- crengine splits "don't" or "3.14": glue pieces back
        local word_end = self.doc:getNextVisibleWordEnd(cursor)
        local nxt = self.doc:getNextVisibleWordStart(cursor)
        tok.xp_end = word_end or tok.xp_end
        if not nxt or nxt == cursor then
            -- Very last word: collect the punctuation closing the book
            local stop = word_end
            for _ = 1, 40 do
                local c = stop and self.doc:getNextVisibleChar(stop)
                if not c or c == stop then break end
                stop = c
            end
            body = body .. (stop and self:text(cursor, stop) or "")
            tok.nxt_xp = false
            break
        end
        local raw = self:gap(cursor, nxt)
        local core, rest = raw:match("^(%S*)(%s.*)$")
        if core then
            body = body .. core
            -- Spaced punctuation (French "mot !", " — ") belongs to this word
            -- unless it opens the next one.
            local mid = trim(rest:match("^([^\n]*)\n") or rest:match("^(.*%s)%S*$") or "")
            mid = trim((mid:gsub("\194\171$", "")))
            if mid ~= "" and #mid <= 12 then body = body .. " " .. mid end
            tok.nxt_xp, tok.nxt_lead = nxt, rest
            break
        end
        body = body .. raw
        if endsWithDash(raw) or not word_end then
            tok.nxt_xp, tok.nxt_lead = nxt, ""
            break
        end
        cursor = nxt
        tok.nxt_xp, tok.nxt_lead = nxt, ""
    end
    tok.text = trim(prefix .. body)
    tok.before = util.utf8len(prefix)
    if tok.xp_end then
        local bare = trim(self:text(xp, tok.xp_end))
        tok.after = math.max(0, util.utf8len(trim(body)) - util.utf8len(bare))
    end
    return tok
end

function Rolling:next(tok)
    if tok.nxt == nil then
        tok.nxt = tok.nxt_xp and self:build(tok.nxt_xp, tok.nxt_lead) or false
        if tok.nxt then tok.nxt.prv = tok end
    end
    return tok.nxt
end

function Rolling:prev(tok)
    if tok.prv == nil then
        tok.prv = false
        local p = self.doc:getPrevVisibleWordStart(tok.xp)
        if p and p ~= tok.xp then
            local t = self:build(self:snap(p))
            -- Long unbroken text (URLs, Chinese) is cut into pieces: walk
            -- forward until the piece that touches this token.
            while t.nxt_xp and self.doc:compareXPointers(t.nxt_xp, tok.xp) == 1 do
                t = self:next(t)
            end
            t.nxt = tok
            tok.prv = t
        end
    end
    return tok.prv
end

function Rolling:first()
    local xp = self.doc:getXPointer()
    if not xp then return end
    -- The page's XPointer may sit in the middle of a word split across pages.
    local start = self.doc:getNextVisibleWordStart(xp)
    local prv = start and self.doc:getPrevVisibleWordStart(start)
    if not start then -- already on the last word of the book
        local stop = self.doc:getNextVisibleWordEnd(xp)
        prv = stop and self.doc:getPrevVisibleWordStart(stop)
    end
    if prv and self.doc:isXPointerInCurrentPage(prv) then start = prv end
    return start and self:build(self:snap(start))
end

-- anchor: where KOReader itself stood when Pacer closed. While that is
-- unchanged the reader has not turned a page, so the bookmark still counts even
-- if a new font size has moved it to another page.
function Rolling:fromBookmark(mark, anchor)
    if type(mark) ~= "string" or not self.doc:isXPointerInDocument(mark) then return end
    if self.doc:isXPointerInCurrentPage(mark) or anchor and anchor == self.ui.rolling.xpointer then
        return self:build(mark)
    end
end

function Rolling:bookmark(tok) return tok.xp end

function Rolling:at(pos)
    local word = self.doc:getWordFromPosition(pos, true)
    if not (word and word.pos0) then return end
    local tok = self:fromSelection(word)
    -- crengine returns the nearest word even for a tap in the margin
    local slack = require("device").screen:scaleBySize(20)
    for _, b in ipairs(tok and self:boxes(tok, tok) or {}) do
        if pos.x >= b.x - slack and pos.x <= b.x + b.w + slack
                and pos.y >= b.y - slack and pos.y <= b.y + b.h + slack then return tok end
    end
end

function Rolling:fromSelection(sel)
    if type(sel.pos0) ~= "string" then return end
    -- Snap to a word start: a selection may begin on a quote.
    local back = self.doc:getPrevVisibleWordStart(sel.pos0)
    local start = back and self.doc:getNextVisibleWordStart(back) or sel.pos0
    if self.doc:compareXPointers(start, sel.pos0) == 1 then -- start is before
        start = self.doc:getNextVisibleWordStart(sel.pos0) or start
    end
    return self:build(self:snap(start))
end

function Rolling:visible(tok)
    if not self.doc:isXPointerInCurrentPage(tok.xp) then return false end
    if self.ui.view.view_mode == "scroll" then
        local box = self.doc:getScreenBoxesFromPositions(tok.xp, tok.xp_end, true)[1]
        return box ~= nil and box.y >= 0 and box.y + box.h <= bottom(self.ui)
    end
    return true
end

function Rolling:show(tok)
    if self:visible(tok) then return false end
    self.ui:handleEvent(Event:new("GotoXPointer", tok.xp))
    return true
end

function Rolling:boxes(first, last)
    -- Widen the range so opening quotes and closing punctuation are included
    local a, b = first.xp, last.xp_end or first.xp_end
    for _ = 1, first.before or 0 do a = self.doc:getPrevVisibleChar(a) or a end
    for _ = 1, last.after or 0 do b = self.doc:getNextVisibleChar(b) or b end
    return self.doc:getScreenBoxesFromPositions(a, b, true)
end

---------------------------------------------------------------- PDF & DjVu
local Paging = {}
Paging.__index = Paging

function Paging:load(page)
    if self.pages[page] then return self.pages[page] end
    local list = {}
    -- Not getTextBoxes(): it ignores the text of pages with a single line
    local ok, lines = pcall(self.doc.getPageTextBoxes, self.doc, page)
    local prev_line
    for _, line in ipairs(ok and lines or {}) do
        for i, w in ipairs(line) do
            local text = trim(w.word or "")
            local last = list[#list]
            if text ~= "" and i > 1 and last and math.abs(w.x0 - line[i - 1].x1) < (w.y1 - w.y0) * 0.08
                    and (last.text:find("\226\128[\144\145\152-\159]$") or text:find("^\226\128[\153\157]")) then
                -- KOReader splits words at curly quotes: "Don’|t"
                last.text = last.text .. text
                last.box.w = w.x1 - last.box.x
            elseif text ~= "" then
                local h = w.y1 - w.y0
                local para = i == 1 and (not prev_line or w.y0 - prev_line.y1 > h * 0.9 or w.y0 < prev_line.y0)
                table.insert(list, { text = text, page = page, i = #list + 1, para = para and true or false,
                    box = { x = w.x0, y = w.y0, w = w.x1 - w.x0, h = h } })
            end
        end
        if line[1] then prev_line = line[1] end
    end
    self.pages[page] = list
    return list
end

function Paging:next(tok)
    local list = self:load(tok.page)
    if list[tok.i + 1] then return list[tok.i + 1] end
    local started = os.clock()
    for page = tok.page + 1, self.doc:getPageCount() do
        -- Do not freeze on a long scanned book without any text
        if page > tok.page + 30 and os.clock() - started > 8 then break end
        local l = self:load(page)
        if l[1] then
            self.pages[tok.page - 1] = nil
            return l[1]
        end
    end
    return false
end

function Paging:prev(tok)
    if tok.i > 1 then return self:load(tok.page)[tok.i - 1] end
    local started = os.clock()
    for page = tok.page - 1, 1, -1 do
        if page < tok.page - 30 and os.clock() - started > 8 then break end
        local l = self:load(page)
        if l[1] then return l[#l] end
    end
    return false
end

-- Pages currently on screen: continuous scrolling can show several.
function Paging:shown()
    local view, pages = self.ui.view, {}
    if view.page_scroll then
        for _, state in ipairs(view.page_states or {}) do table.insert(pages, state.page) end
    end
    if #pages == 0 then pages[1] = self.ui:getCurrentPage() end
    return pages
end

function Paging:isShown(page)
    for _, p in ipairs(self:shown()) do
        if p == page then return true end
    end
    return false
end

function Paging:first()
    for _, page in ipairs(self:shown()) do
        for _, tok in ipairs(self:load(page)) do -- start from what is on screen
            if self:rect(tok) then return tok end
        end
    end
    local page = self.ui:getCurrentPage()
    return self:load(page)[1] or self:next({ page = page, i = 0 }) or nil
end

function Paging:fromBookmark(mark)
    if type(mark) == "table" and mark.page and self:isShown(mark.page) then
        return self:load(mark.page)[mark.i]
    end
end

function Paging:bookmark(tok) return { page = tok.page, i = tok.i } end

function Paging:rect(tok)
    if not self:isShown(tok.page) then return end
    local r = self.ui.view:pageToScreenTransform(tok.page, tok.box)
    if r and r.y >= -r.h * 0.3 and r.y + r.h * 0.7 <= bottom(self.ui) then return r end
end

function Paging:at(pos)
    for _, page in ipairs(self:shown()) do
        for _, tok in ipairs(self:load(page)) do
            local r = self:rect(tok)
            if r and pos.x >= r.x and pos.x <= r.x + r.w and pos.y >= r.y and pos.y <= r.y + r.h then
                return tok
            end
        end
    end
end

function Paging:fromSelection(sel)
    local p = sel.pos0
    if type(p) ~= "table" or not p.page then return end
    for _, tok in ipairs(self:load(p.page)) do
        local b = tok.box
        if p.x >= b.x - 1 and p.x <= b.x + b.w + 1 and p.y >= b.y - 1 and p.y <= b.y + b.h + 1 then
            return tok
        end
    end
end

function Paging:visible(tok) return self:rect(tok) ~= nil end

function Paging:show(tok)
    if self:visible(tok) then return false end
    if not self:isShown(tok.page) then
        self.ui:handleEvent(Event:new("GotoPage", tok.page))
    end
    for _ = 1, 8 do -- further down the page than the screen shows
        if self:visible(tok) or not self:isShown(tok.page) then break end
        self.ui:handleEvent(Event:new("GotoViewRel", 1))
    end
    if not self:isShown(tok.page) then
        self.ui:handleEvent(Event:new("GotoPage", tok.page))
    end
    return true
end

function Paging:boxes(first, last)
    local res, tok = {}, first
    while tok do
        local r = self:rect(tok)
        if r then
            local prev = res[#res]
            if prev and math.abs(prev.y - r.y) < r.h / 2 and r.x >= prev.x then -- same line
                local bottom = math.max(prev.y + prev.h, r.y + r.h)
                prev.w, prev.y = r.x + r.w - prev.x, math.min(prev.y, r.y)
                prev.h = bottom - prev.y
            else
                table.insert(res, r)
            end
        end
        if tok == last then break end
        tok = self:next(tok)
    end
    return res
end

function Source.new(ui)
    if ui.rolling then
        return setmetatable({ ui = ui, doc = ui.document }, Rolling)
    end
    return setmetatable({ ui = ui, doc = ui.document, pages = {} }, Paging)
end

return Source
