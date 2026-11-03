-- kit/chip_bar.lua: bookends shim for bookshelf's lib/bookshelf_chip_bar (NOT
-- synced: 2k+ lines of the shelf's menu bar). The kit calls it for two things
-- bookends never shows: a title with [icon=NAME] pictures (Kit.iconTitle, which
-- keeps the plain title when this returns nil) and a shelf's label on the
-- editor's "order" block. Both get plain text here.
local M = {}
function M.buildLabel() return nil end
function M.buildChipLabel(text, font_size, _max_w, ink, bold)
    local TextWidget = require("kit/colour_text")
    return TextWidget:new{ text = text or "", face = require("ui/font"):getFace("cfont", font_size),
        fgcolor = ink, bold = bold }
end
return M
