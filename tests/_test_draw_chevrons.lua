-- DialogHelpers.drawChevrons: a ButtonTable's lone chevrons are painted from
-- the kit's pixels, in the label's own colour (Button inverts it to flash a
-- tap), and no other button is touched.
--
-- Usage: luajit tests/_test_draw_chevrons.lua
package.path = "./?.lua;" .. package.path
local painted
local function c8(a) return { a = a, getColor8 = function(s) return s end } end
package.loaded["ui/uimanager"] = {}
package.loaded["bookends_i18n"] = { gettext = function(s) return s end }
package.loaded["ffi/blitbuffer"] = { Color8 = c8 }
package.loaded["kit/color"] = { paintRect = function(_bb, x, y, _w, _h, c) painted[#painted + 1] = { x, y, c.a } end }
-- The kit's own proportions, read from its source: a constant a re-sync drops
-- must fail here, not when the line editor opens.
local kit_src = assert(io.open("kit/chip_button.lua")):read("*a")
local function share(name) return tonumber(kit_src:match("\nChipButton%." .. name .. " = ([%d.]+)")) end
package.loaded["kit/chip_button"] = {
    SIGN_SHARE = share("SIGN_SHARE"), CHEVRON_SHARE = share("CHEVRON_SHARE"),
    CHEVRONS = { ["<"] = { "left", 1 } },
    chevronPixels = function(dir, count, len) assert(dir == "left" and count == 1 and len > 0)
        return { { 0, 0, 1 }, { -1, 2, 0.5 } } end,
}
local function button(text)
    local size = { w = 20, h = 40, copy = function(s) return { w = s.w, h = s.h } end }
    return { text = text, getSize = function() return { w = 200, h = 80 } end,
             label_widget = { fgcolor = c8(0), getSize = function() return size end } }
end
local pass, fail = 0, 0
local function eq(a, b, msg)
    if a == b then pass = pass + 1 else fail = fail + 1; print("FAIL  " .. msg .. ": " .. tostring(a) .. " ~= " .. tostring(b)) end
end
local chev, word = button("<"), button("Position")
require("bookends_dialog_helpers").drawChevrons({ buttons_layout = { { chev, word } } })
eq(word.label_widget.paintTo, nil, "a word is left alone")

painted = {}; chev.label_widget:paintTo({}, 100, 200)
eq(painted[1][1], 110, "centred across"); eq(painted[1][2], 220, "centred down")
eq(painted[1][3], 0, "black on white"); eq(painted[2][3], 128, "softened edge")

chev.label_widget.fgcolor = c8(255); painted = {}; chev.label_widget:paintTo({}, 0, 0)
eq(painted[1][3], 255, "white on black while the tap flashes")
print(pass .. " passed, " .. fail .. " failed"); os.exit(fail == 0 and 0 or 1)
