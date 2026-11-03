-- kit/widget.lua: bookends shim for bookshelf's lib/bookshelf_widget (NOT
-- synced: the shelf itself). The kit reaches it only for the editor page's
-- "pills" block, which bookends does not use; an empty group keeps a stray
-- one from crashing a page.
local M = {}
function M._buildPillGroup()
    return require("ui/widget/verticalgroup"):new{}, {}
end
return M
