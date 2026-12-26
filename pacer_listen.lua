--[[
Listening: the Audiobook Read-Along plugin (github.com/stradichenko/audiobook.koplugin)
speaks and turns the pages, Pacer shows each word as it is spoken. Nothing in
that plugin is modified on disk; it is only hooked while listening.
]]
local Blitbuffer = require("ffi/blitbuffer")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local PluginShare = require("pluginshare")
local Pacing = require("pacer_pacing")
local Player = require("pacer_player")
local _ = require("gettext")
local T = require("ffi/util").template

local Listen = Player:extend{
    name = "PacerListen",
    _plugin_chrome = true, -- tells the narrator this is not a menu to pause for
    audio = nil,
    on_read = nil,
}

---------------------------------------------------------------- the screen

function Listen:init()
    -- Always one word in Focus style, whatever the reading mode is
    self.settings = setmetatable({ mode = "focus", words = 1 }, { __index = self.settings })
    self.flush = function() self.queued = false; self:draw() end
    self.poll = function() self:follow() end
    self.idle = 0
    Player.init(self)
    self.playing = true
    self.last = time.now()
    self:updateProgress()
    self:follow()
end

function Listen:grabPage() end -- the page is never shown here

function Listen:paintTo(bb, x, y)
    local step = self.step
    self.step = nil
    if step and UIManager:getTopmostVisibleWidget() == self then
        return self:paintStep(bb, x, y, step)
    end
    bb:paintRect(x, y, self.w, self.h, Blitbuffer.COLOR_WHITE)
    self:paintFocus(bb, x, y)
    if not self.bar then self:paintProgress(bb, x, y) end
    if self.bar then
        self.bar:paintTo(bb, x, y + self.h - self.bar:getSize().h)
        self[1] = self.bar
    end
end

-- Called for every spoken word. Words shorter than the screen can draw are
-- skipped rather than queued, so the display never falls behind the voice.
function Listen:say(word)
    self.spoken = word
    if self.queued then return end
    local wait = self:minFrame() - time.to_s(time.now() - self.last)
    if wait <= 0 then return self:draw() end
    self.queued = true
    UIManager:scheduleIn(wait, self.flush)
end

function Listen:draw()
    if self.closed or not self.spoken then return end
    local old, ended = self.focus_rect or self:band(), Pacing.endsSentence(self.token.text)
    self.token = self.spoken
    self.chunk = { self.token }
    self.last = time.now()
    self.frames_since_clean = self.frames_since_clean + 1
    if ended and self.frames_since_clean >= 25 then
        self.frames_since_clean = 0
        UIManager:setDirty(self, "ui", self:band())
        if self:updateProgress() then UIManager:setDirty(self, "ui", self:progressRect()) end
        return
    end
    local clean = UIManager:getTopmostVisibleWidget() == self and not UIManager._dirty[self]
    self.step = clean and { old = { old } } or nil
    UIManager:setDirty(self, function()
        return "a2", Geom.boundingBox({ old, self.focus_rect or self:band() })
    end)
end

-- The narrator can also be paused from the headphones, or stop by itself.
function Listen:follow()
    if self.closed then return end
    local sc = self.audio.sync_controller
    self.idle = sc:isStopped() and self.idle + 1 or 0
    if self.idle >= 4 then return self:onExit() end
    if self.playing and sc:isPaused() then
        self.playing = false
        self:showBar()
    elseif not self.playing and sc:isPlaying() then
        self.playing = true
        self.bar, self[1] = nil, nil
        UIManager:setDirty(self, "ui")
    end
    PluginShare.pause_auto_suspend = self.playing -- nobody touches the screen while listening
    UIManager:scheduleIn(0.5, self.poll)
end

---------------------------------------------------------------- controls

function Listen:play()
    self.audio:resumeReadAlong()
    self.playing = true
    self.bar, self[1] = nil, nil
    UIManager:setDirty(self, "ui")
end

function Listen:pause()
    self.audio:pauseReadAlong()
    self.playing = false
    self:showBar()
end

function Listen:jumpSentence(dir)
    local sc = self.audio.sync_controller
    if dir > 0 then sc:nextSentence() else sc:prevSentence() end
end

function Listen:rate() return self.audio:getSetting("speech_rate", 1.0) end

function Listen:changeRate(delta)
    local rate = math.floor((self:rate() + delta) * 10 + 0.5) / 10
    self.audio.sync_controller:setSpeechRate(math.max(0.5, math.min(2, rate)))
end

function Listen:showBar()
    local function speed(delta)
        return function() self:changeRate(delta); self:showBar() end
    end
    local tall = Device.screen:scaleBySize(44)
    self:mountBar{
        {
            { text = "\u{25C1} " .. _("Sentence"), height = tall, callback = function() self:jumpSentence(-1) end },
            { id = "read", text = _("Listen"), font_size = 26, height = tall, callback = function() self:play() end },
            { text = _("Sentence") .. " \u{25B7}", height = tall, callback = function() self:jumpSentence(1) end },
        },
        {
            { text = _("Slower"), callback = speed(-0.1) },
            { id = "pace", text = T(_("Voice speed: %1×"), string.format("%.1f", self:rate())), enabled = false, font_bold = false },
            { text = _("Faster"), callback = speed(0.1) },
        },
        {
            { text = _("Read silently"), callback = function() self:onExit(); self.on_read() end },
            { text = _("Close"), callback = function() self:onExit() end },
        },
    }
end

function Listen:onTap()
    if self.playing then self:pause() end
    return true
end

function Listen:onSwipe(__, ges)
    local d = ges.direction
    if d == "west" or d == "east" then
        self:jumpSentence(d == "west" and 1 or -1)
    elseif d == "north" or d == "south" then
        self:changeRate(d == "north" and 0.1 or -0.1)
        if self.bar then self:showBar() end
    end
    return true
end

function Listen:onExit()
    if self.closed then return true end
    UIManager:close(self, "full")
    return true
end

-- Bluetooth does not survive sleep: stop instead of resuming into silence
function Listen:onSuspend() self:onExit() end

function Listen:onCloseWidget()
    if self.closed then return end
    UIManager:unschedule(self.flush)
    UIManager:unschedule(self.poll)
    local sc = self.audio.sync_controller
    Listen.unhook(sc)
    self.heard = sc.parsed_data and sc.parsed_data.words
    self.audio:stopReadAlong()
    Player.onCloseWidget(self)
end

---------------------------------------------------------------- the narrator

function Listen.narrator(ui)
    local audio = ui.audiobook
    return audio and audio._init_ok and audio.sync_controller and audio or nil
end

function Listen.unhook(sc)
    -- Back to the class methods
    sc.highlightCurrentWord, sc.highlightCurrentSentence, sc.showPlaybackBar = nil, nil, nil
end

-- Speaks from token `tok`; `open(word)` must return the screen, and is called
-- at the first spoken word so that messages before it stay visible.
function Listen.speak(audio, tok, open)
    local sc = audio.sync_controller
    local asked, view = time.now(), nil
    -- Its own bar would sit unseen below Pacer, and change the page margins
    if sc.playback_bar then sc:hidePlaybackBar() end
    sc.showPlaybackBar = function() end
    sc.highlightCurrentSentence = function(this, sentence)
        if sentence then this.current_sentence_index = sentence.index end
    end
    sc.highlightCurrentWord = function(this, word)
        if not word then return end
        if not view and time.to_s(time.now() - asked) > 120 then
            -- Given up on long ago; this is the narrator's own read-along
            Listen.unhook(this)
            this:showPlaybackBar()
            return this:highlightCurrentWord(word)
        end
        this.current_word_index = word.index
        if view then view:say(word) else view = open(word) end
    end
    audio:startReadAlongFromWord(tok.text:match("%S+"), { pos0 = tok.xp })
end

local function bare(s)
    return (s:gsub("\226\128[\128-\191]", ""):gsub("\194[\171\187]", ""):gsub("[%p%s]", ""))
end

-- Finds the word that was heard last among the words of the current page.
function Listen.locate(source, words, word)
    if not (words and word and word.index) then return end
    local tok = source:first()
    for _i = 1, 800 do
        if not tok then return end
        local t, same = tok, true
        for n = 0, 2 do
            local w = words[word.index + n]
            if not w or not t then break end
            if bare(w.text) ~= bare(t.text) then same = false; break end
            t = source:next(t)
        end
        if same then return tok end
        tok = source:next(tok)
    end
end

---------------------------------------------------------------- Bluetooth

local ATTACH = [[
grep -q '^sdio_bt_pwr ' /proc/modules || insmod /drivers/mx6sll-ntx/wifi/sdio_bt_pwr.ko
if [ ! -e /sys/class/bluetooth/hci0 ]; then
  killall rtk_hciattach 2>/dev/null
  /sbin/rtk_hciattach -s 115200 ttymxc1 rtk_h5 >/tmp/pacer-hciattach.log 2>&1 &
  i=0
  while [ $i -lt 80 ] && [ ! -e /sys/class/bluetooth/hci0 ]; do usleep 100000; i=$((i+1)); done
fi]]
local DETACH = "killall rtk_hciattach 2>/dev/null; rmmod sdio_bt_pwr 2>/dev/null"

-- The Libra 2's Realtek chip only appears once rtk_hciattach has run, which the
-- narrator does not do (its issue #14). Its reconnect at every book opening is
-- dropped as well: it would freeze the screen whenever the headphones are off.
function Listen.fixBluetooth(audio)
    local bt = audio and audio.bt_manager
    if not bt or bt.pacer_fixed or Device.model ~= "Kobo_io" then return end
    local f = io.open("/sbin/rtk_hciattach", "r")
    if not f then return end
    f:close()
    bt.pacer_fixed = true
    local on, off = bt.powerOn, bt.powerOff
    bt.powerOn = function(this, ...)
        os.execute(ATTACH)
        this.pacer_on = true
        return on(this, ...)
    end
    bt.powerOff = function(this, ...)
        local ok = off(this, ...)
        os.execute(DETACH)
        return ok
    end
    bt.restoreSavedDevice = function() return true end
end

-- A powered radio keeps a Kobo from sleeping, so what Pacer turned on it turns off.
function Listen.bluetoothOff(audio)
    local bt = audio and audio.bt_manager
    if bt and bt.pacer_on then
        bt.pacer_on = nil
        bt:powerOff()
    end
end

-- Runs `done` once headphones are connected. Only Kobo needs help here.
function Listen.connect(audio, done)
    local bt = audio.bt_manager
    if not bt or not Device:isKobo() then return done() end
    if bt:isPowered() and bt:anyAudioDeviceConnected() then return done() end
    local info = InfoMessage:new{ text = _("Connecting Bluetooth headphones… This can take half a minute.") }
    UIManager:show(info)
    UIManager:scheduleIn(0.3, function()
        local function pick() audio.bt_ui.btScanAndShow(audio) end
        if not bt:isPowered() then
            bt.pacer_on = true
            if not bt:powerOn() then
                Listen.bluetoothOff(audio)
                UIManager:close(info)
                UIManager:show(InfoMessage:new{ text = _("Bluetooth could not be turned on. Restart the device and try again.") })
                return
            end
        end
        local addr = audio:getSetting("bt_device_addr", nil)
        local ok, err
        if addr then ok, err = bt:connect(addr) end
        UIManager:close(info)
        if ok then
            local engine = audio.tts_engine -- look for the headphones again
            engine._cached_player, engine._no_real_audio_output = nil, false
            engine.player_cmd = engine:findAudioPlayer()
            return done()
        end
        if not addr then return pick() end
        UIManager:show(ConfirmBox:new{
            text = T(_("Could not connect to %1.\n%2\n\nSwitch the headphones on and try again, or choose another pair."),
                audio:getSetting("bt_device_name", addr), err or ""),
            ok_text = _("Choose"),
            ok_callback = pick,
            cancel_callback = function() Listen.bluetoothOff(audio) end,
        })
    end)
end

return Listen
