-- kit/anti_ghost.lua: bookends shim for bookshelf's lib/bookshelf_anti_ghost
-- (NOT synced). Bookshelf has an Anti-ghosting setting that can turn a popup's
-- closing refresh into a flash; bookends has none, so this is that setting's
-- Off: the quiet refresh the caller asked for.
local M = {}
function M.dirty(widget, quiet, region, UIManager)
    UIManager = UIManager or require("ui/uimanager")
    local dithered = type(widget) == "table" and widget.dithered or nil
    UIManager:setDirty(widget, quiet or "ui", region, dithered)
end
return M
