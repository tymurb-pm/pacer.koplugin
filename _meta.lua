local _ = require("gettext")
return {
    -- Newer KOReader ignores this and logs a warning. Keep it: without it, older
    -- versions (seen in v2024.03.1) cannot re-enable the plugin once disabled.
    name = "pacer",
    fullname = _("Pacer"),
    description = _("Paced speed reading: Focus (words in one spot), Flow (moving highlight) and Spotlight (only the current words visible)."),
    version = "1.2.5-narration-beta",
}
