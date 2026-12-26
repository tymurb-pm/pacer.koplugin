local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")
local T = require("ffi/util").template
local Zen = require("pacer_zen")

local DEFAULTS = {
    mode = "focus",         -- focus | flow | spotlight
    wpm = 250,
    words = 0,              -- words per step, 0 = as many as the screen needs
    refresh = "fast",       -- fast (DU) | a2
    frame_ms = 280,         -- shortest step the screen is asked to draw (flow, spotlight)
    focus_frame_ms = 150,   -- same for focus, which always uses the quicker A2 update
    mono = true,            -- 1-bit moving words, matches the DU/A2 waveforms
    flow_style = "invert",  -- invert | underline
    font_size = 40,
    font = "@fira",         -- @fira | @firamedium | @andika | @sans | @serif | @book | an installed font name
    pivot = true,
    smart = true,
    gentle = true,          -- start slower, full speed after 10 words
}

-- What the reader picks; "Advanced" changes the same settings one by one
local SCREEN = {
    sharper = { focus_frame_ms = 200, frame_ms = 350, refresh = "fast", mono = true },
    balanced = { focus_frame_ms = DEFAULTS.focus_frame_ms, frame_ms = DEFAULTS.frame_ms, refresh = DEFAULTS.refresh, mono = DEFAULTS.mono },
    faster = { focus_frame_ms = 120, frame_ms = 150, refresh = "a2", mono = true },
}

local RANGES = { wpm = { 50, 1000 }, words = { 0, 6 }, font_size = { 20, 90 }, frame_ms = { 100, 600 }, focus_frame_ms = { 80, 600 } }

local Pacer = WidgetContainer:extend{
    name = "pacer",
    -- Also loaded in the library, only so the action can be assigned from there
    is_doc_only = false,
}

function Pacer:init()
    self.settings = G_reader_settings:readSetting("pacer", {})
    if type(self.settings) ~= "table" then
        self.settings = {}
        G_reader_settings:saveSetting("pacer", self.settings)
    end
    for k, v in pairs(DEFAULTS) do -- also repairs damaged settings
        if type(self.settings[k]) ~= type(v) then self.settings[k] = v end
    end
    for k, range in pairs(RANGES) do
        self.settings[k] = math.max(range[1], math.min(range[2], math.floor(self.settings[k])))
    end
    Dispatcher:registerAction("pacer_start", { category = "none", event = "PacerStart", title = _("Pacer: speed read"), reader = true })
    Dispatcher:registerAction("pacer_listen", { category = "none", event = "PacerListen", title = _("Pacer: listen"), reader = true })
    -- Once every plugin is loaded
    UIManager:nextTick(function()
        if self.ui.audiobook then require("pacer_listen").fixBluetooth(self.ui.audiobook) end
        Zen.addButtons()
    end)
    if not self.ui.document then return end
    self.ui.menu:registerToMainMenu(self)
    if self.ui.highlight then
        self.ui.highlight:addToHighlightDialog("13_pacer", function(this)
            return {
                text = _("Speed read from here"),
                callback = function()
                    local sel = this.selected_text
                    this:onClose()
                    self:start(sel)
                end,
            }
        end)
    end
end

function Pacer:start(selection)
    if self.player or not self.ui.document then return end
    local source, tok, resumed = self:place(selection)
    if not tok then return end
    self.player = require("pacer_player"):new{
        ui = self.ui, source = source, settings = self.settings, token = tok,
        rewind = resumed,
        plugin_path = self.path,
        on_listen = self:narrator() and function() self:listen() end or nil,
        on_close = function(last)
            self.player = nil
            self:remember(source, last)
        end,
    }
    UIManager:show(self.player)
    -- A selected word is the place to start; otherwise let the reader choose it
    if selection then self.player:play() else self.player:showBar() end
end

function Pacer:remember(source, tok)
    self.ui.doc_settings:saveSetting("pacer_position", source:bookmark(tok))
    self.ui.doc_settings:saveSetting("pacer_anchor", self.ui.rolling and self.ui.rolling.xpointer or nil)
end

-- Where to begin: the selection, where Pacer last was, or the top of the page
function Pacer:place(selection)
    if self.ui.paging and self.ui.document.configurable.text_wrap == 1 then
        UIManager:show(InfoMessage:new{ text = _("Pacer does not work with PDF reflow. Turn Reflow off for this document first.") })
        return
    end
    local source = require("pacer_source").new(self.ui)
    local tok
    if selection then tok = source:fromSelection(selection) end
    local resumed = false
    if not tok then
        local mark = self.ui.doc_settings:readSetting("pacer_position")
        tok = mark and source:fromBookmark(mark, self.ui.doc_settings:readSetting("pacer_anchor"))
        resumed = tok and true or false
        tok = tok or source:first()
    end
    if not tok then
        UIManager:show(InfoMessage:new{ text = _("No text found on this page. Scanned PDFs without a text layer are not supported.") })
        return
    end
    return source, tok, resumed
end

function Pacer:narrator()
    return self.ui.audiobook and require("pacer_listen").narrator(self.ui)
end

function Pacer:listen()
    if self.player or not self.ui.document then return end
    local audio = self:narrator()
    if not audio then
        UIManager:show(InfoMessage:new{ text = _("Listening needs the free plugin Audiobook Read-Along:\n\ngithub.com/stradichenko/audiobook.koplugin\n\nInstall it next to Pacer and restart KOReader.") })
        return
    end
    local Listen = require("pacer_listen")
    Listen.connect(audio, function()
        if self.player or not self.ui.document then return end
        local source, tok = self:place()
        if not tok then return end
        Listen.speak(audio, tok, function(word)
            local view
            view = Listen:new{
                ui = self.ui, source = source, settings = self.settings, token = word,
                plugin_path = self.path, audio = audio,
                on_read = function() self:start() end,
                on_close = function(last)
                    self.player = nil
                    local at = Listen.locate(require("pacer_source").new(self.ui), view.heard, last)
                    if at then self:remember(source, at) end
                end,
            }
            self.player = view
            UIManager:show(view, "ui")
            return view
        end)
    end)
end

function Pacer:onPacerListen()
    self:listen()
    return true
end

function Pacer:onSuspend()
    if self.ui.audiobook then require("pacer_listen").bluetoothOff(self.ui.audiobook) end
end

function Pacer:onPacerStart()
    self:start()
    return true
end

function Pacer:onCloseDocument()
    if self.player then UIManager:close(self.player) end
    self:onSuspend() -- Bluetooth off
end

function Pacer:addToMainMenu(menu_items)
    local s = self.settings
    local function radio(text, key, value, help)
        return {
            text = text, radio = true, help_text = help,
            checked_func = function() return s[key] == value end,
            callback = function() s[key] = value end,
        }
    end
    local function toggle(text, key, help)
        return {
            text = text, help_text = help,
            checked_func = function() return s[key] end,
            callback = function() s[key] = not s[key] end,
        }
    end
    local function spin(text, key, min, max, step, default)
        return {
            text_func = function() return T(text, s[key]) end,
            keep_menu_open = true,
            callback = function(menu)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = T(text, ""), value = s[key],
                    value_min = min, value_max = max, value_step = step, default_value = default,
                    callback = function(w)
                        s[key] = w.value
                        if menu then menu:updateItems() end
                    end,
                })
            end,
        }
    end
    local function screen(text, name, help)
        return {
            text = text, radio = true, help_text = help,
            checked_func = function()
                for k, v in pairs(SCREEN[name]) do
                    if s[k] ~= v then return false end
                end
                return true
            end,
            callback = function()
                for k, v in pairs(SCREEN[name]) do s[k] = v end
            end,
        }
    end
    menu_items.pacer = {
        text = _("Pacer (speed reading)"),
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Start reading"), callback = function() self:start() end },
            { text = _("Listen"), callback = function() self:listen() end },
            {
                text = _("Voice and headphones"),
                enabled_func = function() return self.ui.audiobook ~= nil end,
                separator = true,
                sub_item_table_func = function()
                    local items = {}
                    self.ui.audiobook:addToMainMenu(items)
                    return items.audiobook.sub_item_table
                end,
            },
            radio(_("Focus: words in one spot"), "mode", "focus"),
            radio(_("Flow: highlight moves over the page"), "mode", "flow"),
            { text = _("Spotlight: only current words visible"), radio = true, separator = true,
              checked_func = function() return s.mode == "spotlight" end,
              callback = function() s.mode = "spotlight" end },
            spin(_("Speed: %1 wpm"), "wpm", 50, 1000, 5, DEFAULTS.wpm),
            spin(_("Words per step (0 = auto): %1"), "words", 0, 6, 1, DEFAULTS.words),
            spin(_("Focus font size: %1"), "font_size", 20, 90, 2, DEFAULTS.font_size),
            {
                text_func = function()
                    local names = { ["@fira"] = "Fira Sans", ["@firamedium"] = "Fira Sans Medium", ["@andika"] = "Andika", ["@sans"] = "Noto Sans", ["@serif"] = "Noto Serif", ["@book"] = _("same as the book") }
                    return T(_("Focus font: %1"), names[s.font] or s.font)
                end,
                sub_item_table_func = function()
                    local items = {
                        radio("Fira Sans", "font", "@fira", _("Clearest focal letter.")),
                        radio("Fira Sans Medium", "font", "@firamedium", _("Thicker strokes, but the focal letter stands out less.")),
                        radio("Andika", "font", "@andika", _("Similar letters are easier to tell apart.")),
                        radio("Noto Sans", "font", "@sans"),
                        radio("Noto Serif", "font", "@serif"),
                        radio(_("Same as the book"), "font", "@book", _("EPUB only; PDFs fall back to Noto Sans.")),
                    }
                    items[#items].separator = true
                    local ok, faces = pcall(function()
                        return require("document/credocument"):engineInit().getFontFaces()
                    end)
                    for _i, name in ipairs(ok and faces or {}) do
                        table.insert(items, radio(name, "font", name))
                    end
                    return items
                end,
            },
            toggle(_("Focus: bold focal letter"), "pivot", _("The letter between the two guide lines.")),
            { text = _("Flow: underline instead of black box"),
              checked_func = function() return s.flow_style == "underline" end,
              callback = function() s.flow_style = s.flow_style == "underline" and "invert" or "underline" end },
            toggle(_("Pause at punctuation and long words"), "smart"),
            toggle(_("Start gently"), "gentle", _("Begin slower and reach full speed over the first 10 words.")),
            screen(_("Screen: sharper"), "sharper", _("Clearest words. Above about 315 wpm, Focus starts to show several words at a time.")),
            screen(_("Screen: balanced"), "balanced", _("Focus shows one word at a time up to about 420 wpm.")),
            screen(_("Screen: faster"), "faster", _("Focus shows one word at a time up to about 520 wpm, but words may look fainter and leave more traces.")),
            {
                text = _("Advanced"),
                sub_item_table = {
                    { text = _("Flow/Spotlight: faster updates (A2, more ghosting)"),
                      checked_func = function() return s.refresh == "a2" end,
                      callback = function()
                          s.refresh = s.refresh == "a2" and "fast" or "a2"
                          s.frame_ms = s.refresh == "a2" and 150 or DEFAULTS.frame_ms
                      end },
                    toggle(_("Crisp black/white words while moving"), "mono", _("Fast e-ink updates cannot draw grey. Turn off for smoother letters with more ghosting.")),
                    spin(_("Focus: shortest step: %1 ms"), "focus_frame_ms", 80, 600, 10, DEFAULTS.focus_frame_ms),
                    spin(_("Flow/Spotlight: shortest step: %1 ms"), "frame_ms", 100, 600, 10, DEFAULTS.frame_ms),
                },
            },
        },
    }
    if Zen.plugin() then
        table.insert(menu_items.pacer.sub_item_table, {
            text = _("Zen OS: show Pacer when a word is selected"),
            help_text = _("Turns on Zen OS's \"Show other items\", so buttons of other plugins appear there too."),
            checked_func = function() return Zen.wordMenu() end,
            callback = function() Zen.wordMenu(not Zen.wordMenu()) end,
        })
    end
end

return Pacer
