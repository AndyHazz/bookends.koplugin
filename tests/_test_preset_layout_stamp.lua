-- A preset is stamped with the screen its pixel values were laid out for, not
-- the screen as it is at the moment of saving: KOReader applies a DPI change at
-- once, with a book open, and the autosave that follows still holds the old
-- pixel values.
--
-- Usage: luajit tests/_test_preset_layout_stamp.lua
local PS = dofile("bookends_preset_scale.lua")

local function slice(path, head)
    local f = assert(io.open(path)); local src = f:read("*a"); f:close()
    local from = assert(src:find(head, 1, true), "not found: " .. head)
    local _, to = src:find("\nend\n", from, true)
    return src:sub(from, to)
end

local function copy(t)
    if type(t) ~= "table" then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = copy(v) end
    return c
end

local screen = { w = 1236, h = 1648 }
function screen:getWidth() return self.w end
function screen:getHeight() return self.h end
function screen:scaleBySize(px)
    local s = math.min(self.w, self.h) / 600
    return math.ceil(px * (s + (self.dpi_override and self.dpi / 160 or s)) / 2)
end
local function setDPI(n) screen.dpi, screen.dpi_override = n, n and true or nil end

Bookends = { POSITIONS = { { key = "bc" } } }
local env = setmetatable({ PresetScale = PS, Device = { screen = screen }, util = { tableDeepCopy = copy },
    Tokens = { canonicaliseLegacy = function(s) return s end },
    Config = { PRESET_OPTIONAL_KEYS = {}, DEFAULTS_KEYS = {}, DEFAULT_MARGINS = {}, MAX_BARS = 1, BAR_DEFAULTS = {}, SCHEMA_VERSION = 5 } },
    { __index = _G })
for _i, name in ipairs({ "buildPreset", "loadPreset" }) do
    local src = slice("main.lua", "function Bookends:" .. name .. "(")
    local fn = setfenv and setfenv(assert(loadstring(src)), env) or assert(load(src, name, "t", env))
    fn()
end
local function plugin()
    return setmetatable({ defaults = {}, positions = { bc = { lines = {} } }, progress_bars = {},
        settings = { readSetting = function() end, saveSetting = function() end, delSetting = function() end },
        savePositionSetting = function() end, markDirty = function() end }, { __index = Bookends })
end
local function made(margin) return { px_scale = 2.06, defaults = { margin_left = margin }, positions = { bc = { lines = { "%bar{1000v20}" } } } } end

local pass, fail = 0, 0
local function test(name, fn)
    setDPI(nil); screen.w, screen.h = 1236, 1648
    local ok, err = pcall(fn)
    if ok then pass = pass + 1 else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected=" .. tostring(b) .. " got=" .. tostring(a), 2) end
end

test("saved on the screen it was loaded on: that screen's scale and size", function()
    local b = plugin(); b:loadPreset(made(40)); local p = b:buildPreset()
    eq(p.px_scale, 2.06); eq(p.px_screen.w, 1236); eq(p.px_screen.h, 1648); eq(p.px_screen.dpi, nil)
end)
test("a DPI of the user's own is recorded", function()
    setDPI(200); local b = plugin(); b:loadPreset(made(40)); local p = b:buildPreset()
    eq(p.px_scale, 1.655); eq(p.px_screen.dpi, 200); eq(p.defaults.margin_left, 32)
end)
test("the DPI changes with the book open: the autosave keeps the old stamp, the next open rescales", function()
    local b = plugin(); b:loadPreset(made(40)); setDPI(200)
    local file = b:buildPreset()
    eq(file.px_scale, 2.06, "stamp"); eq(file.px_screen.dpi, nil, "screen"); eq(file.defaults.margin_left, 40)
    local again = plugin(); again:loadPreset(file)
    eq(again.defaults.margin_left, 32, "rescaled on the next open"); eq(again:buildPreset().px_scale, 1.655)
end)
test("the size is written the same way up in landscape", function()
    screen.w, screen.h = 1648, 1236
    local b = plugin(); b:loadPreset(made(40)); local p = b:buildPreset()
    eq(p.px_screen.w, 1236); eq(p.px_screen.h, 1648)
end)
test("nothing loaded yet: the screen as it is", function()
    eq(plugin():buildPreset().px_scale, 2.06)
end)
test("a rescaled preset doesn't carry the other screen's size", function()
    local p = made(40); p.px_screen = { w = 758, h = 1024 }
    eq(PS.adapt(p, 1.655).px_screen, nil); eq(p.px_screen.w, 758, "original untouched")
end)
local function bars(theirs_w, scale)
    return { px_scale = scale, px_screen = theirs_w and { w = theirs_w, h = 1648 }, progress_bars = {
        { v_anchor = "bottom", height = 20, margin_v = 10, margin_left = 618, margin_right = 40 },
        { v_anchor = "left", height = 20, margin_v = 10, margin_left = 100, margin_right = 100 } } }
end
local mine = { w = 1236, h = 1648 }
test("a DPI on one side only: a bar still ends where it did, its height follows the text", function()
    local b = PS.adapt(bars(1236, 2.06), 1.655, mine).progress_bars
    eq(b[1].margin_left, 618); eq(b[1].margin_right, 40); eq(b[1].height, 16); eq(b[1].margin_v, 8)
    eq(b[2].margin_left, 80, "side bar's ends follow the text")
end)
test("same text scale, different width: the bar ends still move", function()
    local b = PS.adapt(bars(824, 1.655), 1.655, mine).progress_bars
    eq(b[1].margin_left, 927); eq(b[1].height, 20)
end)
test("no usable width recorded: bar ends scale with the rest", function()
    for _i, w in ipairs({ false, 0, 1 }) do
        eq(PS.adapt(bars(w or nil, 2.06), 1.03, mine).progress_bars[1].margin_left, 309)
    end
end)
print(pass .. " passed, " .. fail .. " failed"); os.exit(fail == 0 and 0 or 1)
