-- kit/cover_progress.lua: bookends shim for bookshelf's
-- lib/bookshelf_cover_progress (NOT synced). The slider asks it for the
-- reader's picked progress-bar colours (nil: the slider's own black and grey)
-- and paints its knob through the colour-safe rounded rect, which is kit/color's.
local Color = require("kit/color")
local M = {}
function M.pickedBarColors() return nil end
M.paintRoundedRect = Color.paintRoundedRect
return M
