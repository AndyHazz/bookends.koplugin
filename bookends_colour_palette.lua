--[[
Bookends' colour picker: bookshelf's (kit/color_palette, vendored from
bookshelf's lib/bookshelf_color_palette by tools/sync_kit.sh), which grew out
of this file's own picker and has since been restyled to bookshelf's
STYLE.md: swatches as grey cards (the picked one black), the keys' focus
ring, refreshes of its own box, colour-safe painting on every screen type.

On a greyscale screen the same picker shows fifteen grey chips, white to
black, as they look, in place of the "% black" nudge (where it was hard to
tell in night mode whether the number was the darkness or the brightness).
A grey chip's hex is stored as {grey = N} by Colour.toStorageShape, the shape
the nudge stored, so presets read the same either way.

Bookends:showColourPicker(title, current_hex, default_hex, on_apply,
    on_default, on_revert, touchmenu_instance, null_tile_label, white_hex,
    on_close, opts)
  on_apply(hex)  every swatch tap (a live preview); Apply / a tap outside
                 just close
  on_default     Default (clears the field); on_revert: Cancel, X, Back
  on_close       once, however it closes, AFTER the menu behind is back (a
                 caller reopens its own dialog here, which must land on top)
  opts.special_tile  { label, selected, on_tap }: a labelled tile that is
                 not a colour (Transparent); tapping it runs on_tap and closes
]]

local Device = require("device")

local M = {}

-- The kit's picker hides and restores the menu itself, but runs its close
-- hook BEFORE restoring it; bookends' callers reopen a dialog in on_close,
-- which the restored menu would then cover. So the menu is handled here and
-- the kit is given none.
local host = { hideMenu = function() return function() end end }
require("kit/color_palette").attach(host)

function M.attach(Bookends)
    function Bookends:showColourPicker(title, current_hex, default_hex, on_apply, on_default, on_revert,
                                       touchmenu_instance, null_tile_label, white_hex, on_close, opts)
        opts = opts or {}
        local restoreMenu = self:hideMenu(touchmenu_instance)
        host:showColorPicker(title, current_hex, default_hex, on_apply, on_default, on_revert,
            nil, null_tile_label, white_hex, opts.special_tile, nil, {
                greys = not Device.screen:isColorEnabled(),
                on_closed = function()
                    restoreMenu()
                    if on_close then on_close() end
                end,
            })
    end
end

return M
