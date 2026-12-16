-- kit/widget.lua: bookends shim for bookshelf's lib/bookshelf_widget (NOT
-- synced: the shelf itself). The kit reaches it only for the editor page's
-- "pills" block, which bookends has no pills for. Bookends uses the block for
-- a choice with more options than one line holds, which the kit has a control
-- for (Kit.segmentedWrap, bookshelf STYLE.md, Controls) but no page block:
--   { type = "pills", items = { active = key, on_pick = function(key) end,
--                               { key =, label = }, ... } }
-- Any other list gives an empty group, so a stray one can't crash a page.
local M = {}
function M._buildPillGroup(_self, items, width, _max_h, font_size)
    if not (items and items.on_pick and #items > 0) then
        return require("ui/widget/verticalgroup"):new{}, {}
    end
    local Space = require("kit/space")
    return require("kit/popup_kit").segmentedWrap{
        items = items, active = items.active, on_pick = items.on_pick, max_w = width,
        -- The one-line segmented block's face and padding.
        face = require("kit/fonts"):getFace("cfont", math.max(10, (font_size or 20) - 2)),
        pad_h = Space.px(12), pad_v = Space.px(8),
    }
end
return M
