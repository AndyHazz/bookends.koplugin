-- The background fill sizes itself to the lines that actually paint. A place
-- whose lines are all hidden (a false [if:...], or the odd/even filter) paints
-- nothing, so it must not count; it used to fall back to counting every line
-- and leave a blank coloured band. Bars placed relative to the line text use
-- the same extents, and must stay put when a whole row is hidden.
--
-- Usage: luajit tests/_test_fill_hidden_lines.lua

local function slice(path, head)
    local f = assert(io.open(path)); local src = f:read("*a"); f:close()
    local from = assert(src:find(head, 1, true), "not found: " .. head)
    local _, to = src:find("\nend\n", from, true)
    return src:sub(from, to)
end
local load_src = loadstring or load

OverlayWidget, Bookends = {}, {}
Device = { screen = { scaleBySize = function(_, n) return n * 2 end } }
assert(load_src(slice("bookends_overlay_widget.lua", "function OverlayWidget.computeEndFillExtents")))()
assert(load_src(slice("main.lua", "function Bookends:_assembleFillPositionsData")))()
assert(load_src(slice("main.lua", "function Bookends:_computeBandExtents")))()

local H = 1000
Bookends.defaults = { font_scale = 100 }
Bookends.POSITIONS = { {key="tl"}, {key="tc"}, {key="tr"}, {key="bl"}, {key="bc"}, {key="br"} }
function Bookends:getPositionSetting(key, name)
    if name == "font_size" then return 10 end
    return self.positions[key] and self.positions[key][name] or 0
end
function Bookends:getMargin() return 10 end
local function extents(positions, active)
    Bookends.positions = positions
    return Bookends:_computeBandExtents(active, H)
end

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected=" .. tostring(b) .. " got=" .. tostring(a), 2) end
end

-- One line is 24 px (10 * 2 * 1.2), so a one-line row ends at 10 + 24 + 12.
local ONE, TWO = 46, 70

test("a row whose only line is hidden has no fill", function()
    local fill = extents({ tc = { lines = { "x" } }, bc = { lines = { "x" } } }, {})
    eq(fill.top_any_enabled, false)
    eq(fill.bottom_any_enabled, false)
end)

test("a hidden place does not size the fill of a row that has text", function()
    local fill, band = extents({ tl = { lines = { "x", "x" } }, tc = { lines = { "x" } } }, { tc = { 1 } })
    eq(fill.top_any_enabled, true)
    eq(fill.top_y, ONE)
    eq(band.top_y, ONE, "a bar follows the same edge")
end)

test("a disabled place still holds the fill's height", function()
    local fill = extents({ tl = { lines = { "x", "x" }, disabled = true }, tc = { lines = { "x" } } }, { tc = { 1 } })
    eq(fill.top_y, TWO)
end)

test("a bar placed relative to the text keeps its place when the row is hidden", function()
    local places = { tc = { lines = { "x" } }, bc = { lines = { "x" } } }
    local _, shown = extents(places, { tc = { 1 }, bc = { 1 } })
    local _, hidden = extents(places, {})
    for _i, k in ipairs({ "top_y", "bottom_y", "top_any_enabled", "bottom_any_enabled" }) do
        eq(hidden[k], shown[k], k)
    end
end)

test("the two rows are judged apart", function()
    local fill, band = extents({ tc = { lines = { "x" } }, bc = { lines = { "x" } } }, { bc = { 1 } })
    eq(fill.top_any_enabled, false)
    eq(fill.bottom_any_enabled, true)
    eq(fill.bottom_y, H - ONE)
    eq(band.top_y, ONE)
end)

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
