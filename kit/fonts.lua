-- kit/fonts.lua: bookends shim for bookshelf's lib/bookshelf_fonts (NOT synced).
-- Bookshelf has a UI font setting of its own; bookends' popups use KOReader's
-- UI font, so getFace is KOReader's, and a bold request is handed back for
-- the widget to embolden (as bookshelf does when a face has no bold file).
local Font = require("ui/font")
local M = {}
function M:getFace(face_name, size, opts)
    return Font:getFace(face_name, size), (opts and opts.bold) or nil
end
return M
