--[[
Zen OS hides other plugins' menus and word buttons. This puts Pacer where a Zen
OS user looks: in its Launcher, the way Zen OS adds its own companion plugins.
Every call is guarded: without Zen OS, or if it changes, nothing happens.
]]
local _ = require("gettext")

local Zen = {}

function Zen.plugin()
    local zen = rawget(_G, "__ZEN_UI_PLUGIN")
    return type(zen) == "table" and type(zen.config) == "table" and zen or nil
end

local function has(entries, test)
    for _i, e in ipairs(entries or {}) do
        if test(e) or has(e.children, test) then return true end
    end
    return false
end

-- Each button is added once, so one the reader removes stays removed.
function Zen.addButtons()
    if not Zen.plugin() then return end
    pcall(function()
        local Model = require("modules/menu/app_launcher/model")
        local cfg = Model.ensure()
        local added = type(cfg.pacer_buttons) == "table" and cfg.pacer_buttons or {}
        local changed = false
        local function add(key, entry, test)
            if added[key] then return end
            added[key], changed = true, true
            if has(cfg.entries, test) then return end
            entry.id = Model.next_id(cfg)
            table.insert(cfg.entries, entry)
        end
        add("pacer_start", { type = "action", label = _("Speed read"), icon = "speed", action = { pacer_start = true } },
            function(e) return type(e.action) == "table" and e.action.pacer_start ~= nil end)
        add("settings", { type = "plugin", label = _("Pacer settings"), icon = "settings_book_cog_outline",
                plugin = { key = "pacer", method = "__menu_submenu" } },
            function(e) return type(e.plugin) == "table" and e.plugin.key == "pacer" end)
        if changed then
            cfg.pacer_buttons = added
            Model.save(cfg)
        end
    end)
end

-- Zen OS's own "Show other items" switches, for a selection and for a single word
function Zen.wordMenu(value)
    local zen = Zen.plugin()
    if not zen then return false end
    local c = zen.config
    if value ~= nil then
        for _i, key in ipairs({ "highlight_lookup", "dict_quick_lookup" }) do
            if type(c[key]) == "table" then c[key].allow_unknown_items = value end
        end
        pcall(zen.saveConfig, zen)
    end
    return type(c.highlight_lookup) == "table" and c.highlight_lookup.allow_unknown_items == true
end

return Zen
