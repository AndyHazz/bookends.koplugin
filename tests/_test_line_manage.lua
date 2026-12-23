-- The long-press line dialog (Delete / Move up / Move down / Move to):
-- every per-line table in Config.LINE_FIELDS has to follow its line.
-- Drives the real dialog callbacks through a stubbed ConfirmBox.
-- Run from the plugin dir: `luajit tests/_test_line_manage.lua`.
package.path = "./?.lua;" .. package.path

local shown
package.loaded["ui/widget/buttondialog"] = {}
package.loaded["ui/widget/confirmbox"] = { new = function(_self, o) return o end }
package.loaded["ui/widget/inputdialog"] = {}
package.loaded["ui/uimanager"] = { show = function(_self, w) shown = w end }
package.loaded["ui/font"] = {}
package.loaded["ui/geometry"] = {}
package.loaded["device"] = { screen = {} }
package.loaded["util"] = {}
package.loaded["ffi/util"] = { template = function(s, ...)
    local a = { ... }
    return (s:gsub("%%(%d)", function(n) return tostring(a[tonumber(n)]) end))
end }
package.loaded["bookends_i18n"] = { gettext = function(s) return s end }
package.loaded["bookends_colour"] = {}
package.loaded["bookends_dialog_helpers"] = {}
package.loaded["bookends_tokens"] = {}

local Config = require("bookends_config")
local LineEditor = dofile("bookends_line_editor.lua")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected=" .. tostring(b) .. " got=" .. tostring(a), 2) end
end

-- A position whose line `i` carries the value "<field>#<tag><i>" in every
-- per-line table, so a table that fails to follow its line shows up by name.
local function position(tag, n)
    local ps = { lines = {} }
    for i = 1, n do ps.lines[i] = tag .. i end
    for _i, field in ipairs(Config.LINE_FIELDS) do
        ps[field] = {}
        for i = 1, n do ps[field][i] = field .. "#" .. tag .. i end
    end
    return ps
end

local function plugin(positions)
    local B = {
        positions = positions,
        POSITIONS = {
            { key = "tl", label = "Top left" },
            { key = "bc", label = "Bottom centre" },
        },
        savePositionSetting = function() end,
        markDirty = function() end,
    }
    LineEditor.attach(B)
    return B
end

-- Open the dialog for (pos_key, line_idx) and return the callback of the
-- button whose text is `label` (the ok button for "Delete").
local function button(B, pos_key, line_idx, label)
    shown = nil
    B:showLineManageDialog({ key = pos_key }, line_idx)
    if label == "Delete" then return shown.ok_callback end
    for _i, row in ipairs(shown.other_buttons) do
        if row[1].text == label then return row[1].callback end
    end
    error("no button: " .. label)
end

local function assertLine(ps, idx, want)
    eq(ps.lines[idx], want, "lines[" .. idx .. "]")
    for _i, field in ipairs(Config.LINE_FIELDS) do
        local expect = want and (field .. "#" .. want) or nil
        eq(ps[field] and ps[field][idx], expect, field .. "[" .. idx .. "]")
    end
end

test("Move to carries every per-line table to the target", function()
    local src, dst = position("a", 3), position("b", 1)
    local B = plugin({ tl = src, bc = dst })
    button(B, "tl", 2, "Move to Bottom centre")()
    assertLine(dst, 1, "b1")
    assertLine(dst, 2, "a2")
    assertLine(src, 1, "a1")
    assertLine(src, 2, "a3")
    assertLine(src, 3, nil)
end)

test("Move to a position that has no per-line tables yet", function()
    local src, dst = position("a", 2), {}
    local B = plugin({ tl = src, bc = dst })
    button(B, "tl", 1, "Move to Bottom centre")()
    assertLine(dst, 1, "a1")
    assertLine(src, 1, "a2")
    assertLine(src, 2, nil)
end)

test("Move to: a plain line does not pick up a stale target value", function()
    local src = { lines = { "plain" } }
    local dst = position("b", 1)
    -- Leftover entry beyond the target's last line.
    dst.line_page_filter[2] = "odd"
    dst.line_bar_markers[2] = { stale = true }
    local B = plugin({ tl = src, bc = dst })
    button(B, "tl", 1, "Move to Bottom centre")()
    eq(dst.lines[2], "plain")
    for _i, field in ipairs(Config.LINE_FIELDS) do
        eq(dst[field][2], nil, field .. "[2]")
    end
end)

test("Move down swaps every per-line table", function()
    local src = position("a", 3)
    local B = plugin({ tl = src, bc = {} })
    button(B, "tl", 1, "Move down")()
    assertLine(src, 1, "a2"); assertLine(src, 2, "a1"); assertLine(src, 3, "a3")
end)

test("Move up swaps every per-line table", function()
    local src = position("a", 3)
    local B = plugin({ tl = src, bc = {} })
    button(B, "tl", 3, "Move up")()
    assertLine(src, 1, "a1"); assertLine(src, 2, "a3"); assertLine(src, 3, "a2")
end)

test("Delete shifts every per-line table down", function()
    local src = position("a", 3)
    local B = plugin({ tl = src, bc = {} })
    button(B, "tl", 1, "Delete")()
    assertLine(src, 1, "a2"); assertLine(src, 2, "a3"); assertLine(src, 3, nil)
end)

-- Guard the list itself: a per-line table the editor reads or writes but
-- LINE_FIELDS does not name would be dropped by all four operations.
test("LINE_FIELDS names every per-line table the editor uses", function()
    local known = {}
    for _i, field in ipairs(Config.LINE_FIELDS) do known[field] = true end
    local f = assert(io.open("bookends_line_editor.lua"))
    local src = f:read("*a"); f:close()
    for field in src:gmatch("pos_settings%.(line_[%w_]+)") do
        if not known[field] then error("not in LINE_FIELDS: " .. field) end
    end
end)

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
