-- kit/night_mode_sync.lua: bookends shim for bookshelf's
-- lib/bookshelf_night_mode_sync (NOT synced: the rest of it repairs the
-- panel's night flag at startup, which is bookshelf's to do). The colour
-- picker asks whether the frame is painted inverted, so a swatch shows as its
-- own colour at night. The screen's flag wins over the saved setting: it is
-- what the frame will do.
local M = {}
function M.active(screen)
    if screen == nil then
        local ok, device = pcall(require, "device")
        screen = ok and device and device.screen or nil
    end
    local panel = screen and screen.night_mode
    if type(panel) == "boolean" then return panel end
    return (G_reader_settings and G_reader_settings:isTrue("night_mode")) and true or false
end
return M
