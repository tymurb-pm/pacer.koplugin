--[[
Full-screen player. It owns the whole screen and always composes it from an
off-screen copy of the page, so a frame only has to repaint one small region.
]]
local ffi = require("ffi")
local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Notification = require("ui/widget/notification")
local PluginShare = require("pluginshare")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local Pacing = require("pacer_pacing")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local MODES = { "focus", "flow", "spotlight" }
local MODE_NAMES = { focus = _("Focus"), flow = _("Flow"), spotlight = _("Spotlight") }

-- Shipped with the plugin (SIL Open Font License): { regular, anchor letter }
local BUNDLED = {
    ["@fira"] = { "FiraSans-Regular.ttf", "FiraSans-Bold.ttf" },
    ["@firamedium"] = { "FiraSans-Medium.ttf", "FiraSans-Bold.ttf" },
    ["@andika"] = { "Andika-Regular.ttf", "Andika-Bold.ttf" },
}

local Player = InputContainer:extend{
    name = "PacerPlayer",
    covers_fullscreen = true,
    ui = nil, source = nil, settings = nil,
    token = nil, -- first word of the current chunk
    on_close = nil,
    rewind = false, -- start from the beginning of the sentence
}

function Player:init()
    self.w, self.h = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.w, h = self.h }
    self.playing = false
    self.words, self.play_time = 0, 0
    self.frames_since_clean = 0
    -- KOReader opens "<its font folder>/<name>", so climb out of that folder
    local up = self.plugin_path:sub(1, 1) == "/" and ("../"):rep(20) or "../"
    self.font_dir = up .. self.plugin_path:gsub("^%.?/", "") .. "/fonts/"
    self.tick = function() self:advance() end
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        local g = Device.input.group
        self.key_events.PageFwd = { { g.PgFwd } }
        self.key_events.PageBack = { { g.PgBack } }
        self.key_events.Exit = { { g.Back } }
    end
    UIManager:preventStandby()
    self:setChunk(self.token)
    self:grabPage()
end

---------------------------------------------------------------- page copy

function Player:grabPage()
    if not self.page_bb then
        self.page_bb = Blitbuffer.new(self.w, self.h, Screen.bb:getType())
    end
    self.page_bb:fill(Blitbuffer.COLOR_WHITE)
    self.ui.view:paintTo(self.page_bb, 0, 0)
    self.ui.view.dialog.dithered = nil
end

-- Turns the book's page under us if needed. Returns true when it turned.
function Player:syncPage()
    -- The hidden reader asks for a full-screen refresh of its own; drop it,
    -- we decide ourselves what gets refreshed.
    local funcs, refreshes = UIManager._refresh_func_stack, UIManager._refresh_stack
    local nf, nr = funcs and #funcs or 0, refreshes and #refreshes or 0
    local turned = self.source:show(self.chunk[1])
    if turned then
        for i = funcs and #funcs or 0, nf + 1, -1 do funcs[i] = nil end
        for i = refreshes and #refreshes or 0, nr + 1, -1 do refreshes[i] = nil end
        self.boxes = nil
        self.page_stale = true
    end
    return turned
end

function Player:refreshPageCopy()
    if self.page_stale then
        self.page_stale = false
        self:grabPage()
    end
end

---------------------------------------------------------------- chunks

function Player:minFrame()
    local s = self.settings
    return (s.mode == "focus" and s.focus_frame_ms or s.frame_ms) / 1000
end

function Player:chunkSize()
    if self.settings.words > 0 then return self.settings.words end
    return Pacing.autoWords(self.settings.wpm, self:minFrame())
end

function Player:setChunk(tok)
    local chunk = { tok }
    local size = self:chunkSize()
    local focus = self.settings.mode == "focus"
    local on_page = not focus and self.source:visible(tok)
    local max_chars = focus and 22 or 32 -- focus: wide pairs would need a smaller font
    local chars = Pacing.length(tok.text)
    while #chunk < size do
        local last = chunk[#chunk]
        if Pacing.endsSentence(last.text) then break end
        local nxt = self.source:next(last)
        if not nxt or nxt.para then break end
        if on_page and not self.source:visible(nxt) then break end
        chars = chars + 1 + Pacing.length(nxt.text)
        if chars > max_chars then break end
        table.insert(chunk, nxt)
    end
    self.chunk, self.token, self.boxes = chunk, tok, nil
end

function Player:chunkBoxes()
    if not self.boxes then
        self.boxes = {}
        local pad = Screen:scaleBySize(2)
        for _, b in ipairs(self.source:boxes(self.chunk[1], self.chunk[#self.chunk]) or {}) do
            local r = Geom:new{ x = math.floor(b.x) - pad, y = math.floor(b.y),
                                w = math.ceil(b.w) + 2 * pad, h = math.ceil(b.h) }
            r = r:intersect(self.dimen)
            if r.w > 0 and r.h > 0 then table.insert(self.boxes, r) end
        end
    end
    return self.boxes
end

---------------------------------------------------------------- painting

function Player:face(bold, size)
    local name = self.settings.font
    local bundled = BUNDLED[name]
    if bundled then
        local face = Font:getFace(self.font_dir .. bundled[bold and 2 or 1], size)
        if face then return face end
    end
    if name == "@book" then
        name = self.ui.font and self.ui.font.font_face
    end
    if name and name:sub(1, 1) ~= "@" then
        local ok, file, index = pcall(function()
            local cre = require("document/credocument"):engineInit()
            local f, i = cre.getFontFaceFilenameAndFaceIndex(name, bold or false)
            if not f then f, i = cre.getFontFaceFilenameAndFaceIndex(name) end
            return f, i
        end)
        local face = ok and file and Font:getFace(file, size, index)
        if face then return face end
    end
    local file = self.settings.font == "@serif" and "NotoSerif-" or "NotoSans-"
    return Font:getFace("noto/" .. file .. (bold and "Bold.ttf" or "Regular.ttf"), size)
end

function Player:band()
    local h = Screen:scaleBySize(self.settings.font_size * 2)
    return Geom:new{ x = 0, y = math.floor(self.h * 0.42 - h / 2), w = self.w, h = h }
end

-- Focus shows how far the chapter is on a line at the bottom. It only changes
-- together with a refresh that happens anyway, so it never flashes by itself.
function Player:updateProgress()
    local ok, part = pcall(function()
        local page, toc = self.ui:getCurrentPage(), self.ui.toc
        local first = toc:isChapterStart(page) and page or toc:getPreviousChapter(page) or 1
        local after = toc:getNextChapter(page) or self.ui.document:getPageCount() + 1
        return (page - first + 1) / (after - first)
    end)
    part = ok and math.max(0, math.min(1, part)) or nil
    local changed = part ~= self.progress
    self.progress = part
    return changed
end

function Player:progressRect()
    local margin, h = Screen:scaleBySize(16), Screen:scaleBySize(4)
    return Geom:new{ x = margin, y = self.h - margin - h, w = self.w - 2 * margin, h = h }
end

function Player:paintProgress(bb, x, y)
    if not self.progress then return end
    local r = self:progressRect()
    local thin = Screen:scaleBySize(1)
    bb:paintRect(x + r.x, y + r.y + r.h - thin, r.w, thin, Blitbuffer.COLOR_BLACK)
    bb:paintRect(x + r.x, y + r.y, math.floor(r.w * self.progress), r.h, Blitbuffer.COLOR_BLACK)
end

-- The guide lines never move: the focal letter is always placed between them.
function Player:paintFocus(bb, x, y)
    local band = self:band()
    local cy = y + band.y + math.floor(band.h / 2)
    local margin = Screen:scaleBySize(16)
    local anchor = math.floor(self.w / 2)
    local words = {}
    for n, tok in ipairs(self.chunk) do words[n] = tok.text end
    local text, i, j = Pacing.anchor(words)
    local parts = { { text:sub(1, i - 1) }, { text:sub(i, j), self.settings.pivot }, { text:sub(j + 1) } }
    if text:find("[\214-\219][\128-\191]") then -- Hebrew, Arabic: must be drawn as one run
        parts = { { "" }, { text }, { "" } }
    end
    -- Shrink until both sides of the focal letter fit
    local size, room = self.settings.font_size, anchor - margin
    while true do
        for _, p in ipairs(parts) do
            if p.widget then p.widget:free() end
            p.widget = TextWidget:new{ text = p[1], face = self:face(p[2], size), padding = 0 }
            p.w = p[1] ~= "" and p.widget:getSize().w or 0
        end
        local side = math.max(parts[1].w, parts[3].w) + parts[2].w / 2
        if side <= room or size <= 12 then break end
        size = math.max(12, math.floor(size * math.min(0.95, room / side)))
    end
    local tick_h, tick_w = Screen:scaleBySize(10), Screen:scaleBySize(2)
    local tx = x + anchor - math.floor(tick_w / 2)
    bb:paintRect(tx, y + band.y, tick_w, tick_h, Blitbuffer.COLOR_BLACK)
    bb:paintRect(tx, y + band.y + band.h - tick_h, tick_w, tick_h, Blitbuffer.COLOR_BLACK)

    local px = anchor - parts[1].w - math.floor(parts[2].w / 2)
    local pad = Screen:scaleBySize(4)
    local f = Geom:new{ x = px - pad, y = band.y, w = parts[1].w + parts[2].w + parts[3].w + 2 * pad, h = band.h }
        :intersect(self.dimen)
    self.focus_rect = f
    -- Regular and bold must share a baseline
    local ref = parts[1].widget
    local base_y = cy - math.floor(ref:getSize().h / 2) + ref:getBaseline()
    for _, p in ipairs(parts) do
        if p.w > 0 then p.widget:paintTo(bb, x + px, base_y - p.widget:getBaseline()) end
        px = px + p.w
        p.widget:free()
    end
    if self.settings.mono then self.toMono(bb, x + f.x, y + f.y, f.w, f.h) end
end

function Player:paintHighlight(bb, x, y)
    for _, r in ipairs(self:chunkBoxes()) do
        if self.settings.flow_style == "underline" then
            local t = Screen:scaleBySize(4)
            bb:paintRect(x + r.x, y + r.y + r.h - t, r.w, t, Blitbuffer.COLOR_BLACK)
        else
            bb:invertRect(x + r.x, y + r.y, r.w, r.h)
        end
    end
end

-- The fast e-ink waveforms (DU, A2) can only drive pixels to black or white.
-- Grey font edges would leave dirt behind, so moving words are made 1-bit.
local function toMono(bb, x, y, w, h)
    if bb:getType() == Blitbuffer.TYPE_BB8 then -- what a greyscale Kobo uses
        x, y, w, h = bb:getPhysicalRect(x, y, w, h)
        for py = y, y + h - 1 do
            local p = ffi.cast("uint8_t*", bb.data) + py * bb.stride + x
            for i = 0, w - 1 do p[i] = p[i] < 0x90 and 0 or 0xFF end
        end
        return
    end
    for py = y, y + h - 1 do
        for px = x, x + w - 1 do
            local dark = bb:getPixel(px, py):getColor8().a < 0x90
            bb:setPixel(px, py, dark and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
        end
    end
end
Player.toMono = toMono

-- One playback step: touch only the old and the new patch.
function Player:paintStep(bb, x, y, step)
    local mode = self.settings.mode
    if mode == "focus" then
        local b = self:band()
        bb:paintRect(x + b.x, y + b.y, b.w, b.h, Blitbuffer.COLOR_WHITE)
        self:paintFocus(bb, x, y)
        return
    end
    for _, r in ipairs(step.old) do
        if mode == "spotlight" then
            bb:paintRect(x + r.x, y + r.y, r.w, r.h, Blitbuffer.COLOR_WHITE)
        else
            bb:blitFrom(self.page_bb, x + r.x, y + r.y, r.x, r.y, r.w, r.h)
        end
    end
    if mode == "spotlight" then
        for _, r in ipairs(self:chunkBoxes()) do
            bb:blitFrom(self.page_bb, x + r.x, y + r.y, r.x, r.y, r.w, r.h)
        end
    else
        self:paintHighlight(bb, x, y)
    end
    if self.settings.mono then
        for _, r in ipairs(self:joined(step.old, self:chunkBoxes())) do
            toMono(bb, x + r.x, y + r.y, r.w, r.h)
        end
    end
end

function Player:paintTo(bb, x, y)
    local step = self.step
    self.step = nil
    if step and self.playing and not self.page_stale and UIManager:getTopmostVisibleWidget() == self then
        return self:paintStep(bb, x, y, step)
    end
    if self.playing and self.settings.mode == "focus" then
        bb:paintRect(x, y, self.w, self.h, Blitbuffer.COLOR_WHITE)
        self:paintFocus(bb, x, y)
        self:paintProgress(bb, x, y)
        return
    end
    self:refreshPageCopy()
    if self.playing and self.settings.mode == "spotlight" then
        bb:paintRect(x, y, self.w, self.h, Blitbuffer.COLOR_WHITE)
        for _, r in ipairs(self:chunkBoxes()) do
            bb:blitFrom(self.page_bb, x + r.x, y + r.y, r.x, r.y, r.w, r.h)
        end
        return
    end
    bb:blitFrom(self.page_bb, x, y, 0, 0, self.w, self.h)
    self:paintHighlight(bb, x, y)
    if self.bar then
        local size = self.bar:getSize()
        self.bar:paintTo(bb, x, y + self.h - size.h)
        self[1] = self.bar
    end
end

---------------------------------------------------------------- playback

function Player:play()
    if self.playing then return end
    self.playing = true
    self.since_start = 0
    self:setChunk(self.rewind and self:sentenceStart(self.token) or self.token)
    self.rewind = false
    self.bar, self[1] = nil, nil
    self.frames_since_clean = 0
    if self:syncPage() then self:setChunk(self.token) end
    self:updateProgress()
    UIManager:setDirty(self, "partial")
    -- A moment to find the first word
    self:schedule(self:duration() + 0.7)
end

function Player:duration()
    local s = Pacing.duration(self.chunk, self.settings.wpm, self.settings.smart, self:minFrame())
    return self.settings.gentle and s * Pacing.rampUp(self.since_start) or s
end

function Player:schedule(seconds)
    -- Renewed at every step: going to sleep makes the Autoturn plugin clear it
    PluginShare.pause_auto_suspend = true
    self.shown_at = time.now()
    self.deadline = self.shown_at + time.s(seconds)
    -- Fetch the next word now, while the reader is looking at this one
    UIManager:nextTick(function()
        if self.playing then self.source:next(self.chunk[#self.chunk]) end
    end)
    UIManager:scheduleIn(seconds, self.tick)
end

function Player:account()
    if self.shown_at then
        local shown = time.to_s(time.now() - self.shown_at)
        -- Words skipped by a swipe were not read: leave them out of the pace
        if shown >= 0.5 * time.to_s(self.deadline - self.shown_at) then
            self.play_time = self.play_time + shown
            self.words = self.words + #self.chunk
        end
        self.since_start = self.since_start + #self.chunk
        self.shown_at = nil
    end
end

-- A dialog (not a mere notification) popped up over us
function Player:covered()
    for w in UIManager:topdown_widgets_iter() do
        if w == self then return false end
        if not w.toast and not w.invisible then return true end
    end
end

function Player:advance()
    if not self.playing then return end
    if UIManager:getTopmostVisibleWidget() ~= self and self:covered() then return self:pause() end
    self:account()
    local last = self.chunk[#self.chunk]
    local nxt = self.source:next(last)
    if not nxt then
        self:pause()
        Notification:notify(_("End of the book"), Notification.SOURCE_ALWAYS_SHOW)
        return
    end
    local late = math.max(0, time.to_s(time.now() - self.deadline))
    local focus = self.settings.mode == "focus"
    local old = focus and { self.focus_rect or self:band() } or self:chunkBoxes()
    self:setChunk(nxt)
    local turned = self:syncPage()
    if turned then self:setChunk(nxt) end -- visibility changed
    self.frames_since_clean = self.frames_since_clean + 1

    local extra = 0
    if turned and not focus then
        UIManager:setDirty(self, "partial")
        self.frames_since_clean = 0
        extra = 0.6
    else
        local new = focus and {} or self:chunkBoxes()
        local mode = focus and "a2" or self.settings.refresh
        local pause = nxt.para or focus and Pacing.endsSentence(last.text)
        if pause and self.frames_since_clean >= 25 then
            -- Paragraph break (or sentence end in focus): a good moment to wipe the ghosting
            mode, extra = "ui", 0.25
            self.frames_since_clean = 0
            UIManager:setDirty(self, mode, self.settings.mode == "spotlight" and self.dimen
                or focus and self:band()
                or Geom.boundingBox(self:joined(old, new)) or self.dimen)
            if focus and self:updateProgress() then UIManager:setDirty(self, mode, self:progressRect()) end
        else
            -- Old and new patch are refreshed separately: at a line change one
            -- common box would redraw two full lines for nothing.
            -- Partial drawing is only safe if nothing else touched the screen: a
            -- notification that is open, or has just closed, needs a full one.
            local clean = UIManager:getTopmostVisibleWidget() == self and not UIManager._dirty[self]
            self.step = clean and { old = old } or nil
            if focus then -- the width of the new words is known after painting
                UIManager:setDirty(self, function()
                    return mode, Geom.boundingBox({ old[1], self.focus_rect or self:band() })
                end)
            end
            for _, region in ipairs(focus and {} or self:joined(old, new)) do
                UIManager:setDirty(self, mode, region)
            end
            if #old + #new == 0 then UIManager:setDirty(self, mode, self.dimen) end
        end
    end
    self:schedule(math.max(self:minFrame(), self:duration() + extra - math.min(late, 0.1)))
end

function Player:joined(a, b)
    local t = {}
    for _, r in ipairs(a) do table.insert(t, r) end
    for _, r in ipairs(b) do table.insert(t, r) end
    return t
end

function Player:pause()
    UIManager:unschedule(self.tick)
    self:account()
    self.playing = false
    PluginShare.pause_auto_suspend = false -- a paused reader may fall asleep
    self.rewind = true
    self:showBar()
end

---------------------------------------------------------------- paused UI

function Player:showBar()
    self:syncPage()
    local s = self.settings
    local function set(fn)
        return function()
            fn()
            self:setChunk(self.token)
            self:showBar()
        end
    end
    local title = _("Tap a word to start there")
    if self.play_time > 5 then
        title = T(_("Real pace so far: %1 wpm"), math.floor(self.words * 60 / self.play_time + 0.5))
    end
    local tall = Screen:scaleBySize(44)
    local words = s.words > 0 and tostring(s.words) or T(_("auto (%1)"), self:chunkSize())
    local buttons = {
        {
            { text = "\u{25C1} " .. _("Sentence"), height = tall, callback = function() self:jumpSentence(-1) end },
            { id = "read", text = _("Read"), font_size = 26, height = tall, callback = function() self:play() end },
            { text = _("Sentence") .. " \u{25B7}", height = tall, callback = function() self:jumpSentence(1) end },
        },
        {
            { text = "\u{2212}25", callback = set(function() self:changeWpm(-25) end) },
            { text = T(_("%1 wpm"), s.wpm), font_bold = false, callback = function() self:askWpm() end },
            { text = "+25", callback = set(function() self:changeWpm(25) end) },
        },
        {
            { text = T(_("Mode: %1"), MODE_NAMES[s.mode]), font_bold = false, callback = set(function() self:cycleMode() end) },
            { text = T(_("Words: %1"), words), font_bold = false, callback = set(function() s.words = (s.words + 1) % 7 end) },
            { text = _("Close"), callback = function() self:onExit() end },
        },
    }
    if title then
        table.insert(buttons, 1, { { id = "pace", text = title, enabled = false, font_bold = false } })
    end
    local rows = ButtonTable:new{ width = self.w - 2 * Size.border.window, buttons = buttons, show_parent = self }
    -- The main action is white on black; the pace is information, not a disabled button
    local main, pace = rows.button_by_id.read, rows.button_by_id.pace
    if main then main.frame.invert = true end
    if pace then pace.label_widget.fgcolor = Blitbuffer.COLOR_BLACK end
    self.bar = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        margin = 0, padding = 0,
        rows,
    }
    self[1] = nil -- takes taps once painted: until then its buttons have no position
    UIManager:setDirty(self, "ui")
end

function Player:cycleMode()
    for i, m in ipairs(MODES) do
        if m == self.settings.mode then
            self.settings.mode = MODES[i % #MODES + 1]
            return
        end
    end
    self.settings.mode = MODES[1]
end

function Player:changeWpm(delta)
    self.settings.wpm = math.max(50, math.min(1000, self.settings.wpm + delta))
end

function Player:askWpm()
    local SpinWidget = require("ui/widget/spinwidget")
    UIManager:show(SpinWidget:new{
        title_text = _("Words per minute"),
        value = self.settings.wpm, value_min = 50, value_max = 1000,
        value_step = 5, value_hold_step = 50, default_value = 250,
        callback = function(spin)
            self.settings.wpm = spin.value
            self:setChunk(self.token)
            self:showBar()
        end,
    })
end

function Player:startsSentence(tok)
    local p = self.source:prev(tok)
    return not p or tok.para or Pacing.endsSentence(p.text)
end

-- At most 30 words back, so a very long sentence is not read all over again
function Player:sentenceStart(tok)
    for _ = 1, 30 do
        if self:startsSentence(tok) then break end
        tok = self.source:prev(tok)
    end
    return tok
end

function Player:jumpSentence(dir)
    local src, tok = self.source, self.token
    self.rewind = false -- the reader picked the place
    for _ = 1, 400 do
        local n
        if dir > 0 then n = src:next(tok) else n = src:prev(tok) end
        if not n then break end
        tok = n
        if self:startsSentence(tok) then break end
    end
    if self.playing then
        UIManager:unschedule(self.tick)
        self:account()
        self:setChunk(tok)
        if self:syncPage() then self:setChunk(tok) end
        self:updateProgress()
        UIManager:setDirty(self, "ui")
        self:schedule(self:duration() + 0.5)
    else
        self:setChunk(tok)
        if self:syncPage() then self:setChunk(tok) end
        self:showBar()
    end
end

---------------------------------------------------------------- input

function Player:onTap(__, ges)
    if self.playing then
        self:pause()
    else
        if self.bar and ges.pos.y >= self.h - self.bar:getSize().h then return true end
        local tok = self.source:at(ges.pos)
        if tok then
            self.rewind = false -- start exactly at the tapped word
            self:setChunk(tok)
            self:showBar()
        end
    end
    return true
end

function Player:onSwipe(__, ges)
    local d = ges.direction
    if d == "north" or d == "south" then
        self:changeWpm(d == "north" and 25 or -25)
        if self.playing then
            Notification:notify(T(_("%1 wpm"), self.settings.wpm), Notification.SOURCE_ALWAYS_SHOW)
        else
            self:setChunk(self.token)
            self:showBar()
        end
    elseif d == "east" then
        self:jumpSentence(-1)
    elseif d == "west" then
        self:jumpSentence(1)
    end
    return true
end

function Player:onPageFwd()
    if self.playing then self:pause() else self:play() end
    return true
end

function Player:onPageBack()
    self:jumpSentence(-1)
    return true
end

function Player:onExit()
    if self.closed then return true end
    if self.playing then
        UIManager:unschedule(self.tick)
        self:account()
        self.playing = false
    end
    self:syncPage()
    UIManager:close(self, "full")
    return true
end

function Player:onSuspend()
    if self.playing then self:pause() end
end

-- Rotation or resize: positions are void, go back to the book
function Player:onSetRotationMode() self:onExit() end
function Player:onScreenResize() self:onExit() end
function Player:onSetDimensions() self:onExit() end

function Player:onCloseWidget()
    if self.closed then return end
    self.closed = true
    UIManager:unschedule(self.tick)
    self.playing = false
    PluginShare.pause_auto_suspend = false
    UIManager:allowStandby()
    if self.page_bb then
        self.page_bb:free()
        self.page_bb = nil
    end
    if self.on_close then self.on_close(self.token) end
end

return Player
