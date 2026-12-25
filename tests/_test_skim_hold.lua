-- The bottom center long-press gesture (#83, #137): in the bottom margin and on
-- progress bars at the bottom, unless KOReader's Gesture manager has something
-- set for that corner. Skims unless another action is picked.
--
-- Bookends' hold zone covers the screen and is registered before the Gestures
-- plugin's corner zones, so it is asked first; it has to step aside itself.
--
-- Run: cd into the plugin dir, then `lua tests/_test_skim_hold.lua`.

local function permissive()
    local t, mt = {}, nil
    mt = { __index = function() return setmetatable({}, mt) end,
           __call  = function() return setmetatable({}, mt) end }
    return setmetatable(t, mt)
end

package.loaded["bookends_colour"] = { parseColorValue = function(v) return v end, toStorageShape = function(x) return x end }
package.loaded["device"] = { screen = { isColorEnabled = function() return false end } }
package.loaded["ui/widget/container/widgetcontainer"] = {
    extend = function(self, t) t = t or {}; return setmetatable(t, { __index = self }) end,
    new    = function(self, t) return setmetatable(t or {}, { __index = self }) end,
}
package.loaded["bookends_i18n"] = { gettext = function(s) return s end }

local W, H = 1200, 1600
package.loaded["device"] = { screen = {
    isColorEnabled = function() return false end,
    getWidth = function() return W end, getHeight = function() return H end,
    scaleBySize = function(_, n) return n end,
} }
package.loaded["ui/event"] = { new = function(_, name) return { name = name } end }
_G.require = function(name)
    if package.loaded[name] then return package.loaded[name] end
    local stub = permissive(); package.loaded[name] = stub; return stub
end
_G.G_reader_settings = permissive()

local Bookends = dofile("main.lua")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end

-- A corner zone as InputContainer keeps it.
local function zone(x, y)
    local r = { x = x, y = y, w = W / 8, h = H / 8 }
    return { gs_range = { range = r } }
end
local ZONES = {
    hold_top_left_corner = zone(0, 0), hold_top_right_corner = zone(W * 7 / 8, 0),
    hold_bottom_left_corner = zone(0, H * 7 / 8), hold_bottom_right_corner = zone(W * 7 / 8, H * 7 / 8),
}

-- hold(x, y, gestures plugin, overrides, saved settings) -> what ran, what the handler returned
local BARS = { { x = 0, y = 0, w = W, h = 10 }, { x = 0, y = H - 10, w = W, h = 10 }, { x = 0, y = 0, w = 10, h = H } }
local function hold(x, y, gestures, over, saved)
    local ran
    local b = setmetatable({
        enabled = true, _hold_rects = BARS,
        settings = { readSetting = function(_, k) return (saved or {})[k] end },
        ui = { rolling = {}, view = { view_mode = "page" }, gestures = gestures, _zones = ZONES,
            document = { getPageMargins = function() return { bottom = 100 } end },
            handleEvent = function(_, ev) ran = ev.name end },
        onToggleBookends = function() ran = "toggle"; return true end,
        onCycleBookendsPreset = function() ran = "cycle"; return true end,
        onOpenPresetManager = function() ran = "library" end,
    }, { __index = Bookends })
    for k, v in pairs(over or {}) do b[k] = v end
    local ret = b:onHoldBookends({ pos = { x = x, y = y } })
    return ran, ret
end
local function runs(what, ...)
    local r, ret = hold(...)
    assert(r == what and ret == true, "should run " .. what .. ", ran " .. tostring(r) .. ", returned " .. tostring(ret))
end
local function skims(...) runs("ShowSkimtoDialog", ...) end
local function passes(...) local r, ret = hold(...); assert(not r and not ret, "should be left to the next zone, ran " .. tostring(r)) end

local none = { gestures = {} }
local left = { gestures = { hold_bottom_left_corner = { toggle_frontlight = true } } }

test("the margin and a bar at the bottom skim", function() skims(600, H - 50, none); skims(600, H - 5, none) end)
test("text, and bars at the top and sides, are left alone", function()
    passes(600, 800, none); passes(600, 5, none); passes(5, 800, none)
end)
test("a page that fills the screen has only its bottom bar", function()
    local over = { _belowText = function() return false end }
    skims(600, H - 5, none, over); passes(600, H - 50, none, over)
end)
test("each action runs its own thing", function()
    for _, a in ipairs{ "toggle", "cycle", "library" } do
        runs(a, 600, H - 50, none, nil, { bottom_center_hold_action = a })
        passes(600, 800, none, nil, { bottom_center_hold_action = a })
    end
    skims(600, H - 50, none, nil, { bottom_center_hold_action = "skim" })
    passes(600, H - 50, none, nil, { bottom_center_hold_action = "none" })
end)
test("the old on/off setting carries over until something is picked", function()
    skims(600, H - 5, none, nil, { skim_on_hold = true })
    passes(600, H - 5, none, nil, { skim_on_hold = false })
    skims(600, H - 5, none, nil, { skim_on_hold = false, bottom_center_hold_action = "skim" })
end)
test("an action this version doesn't know does nothing", function()
    passes(600, H - 5, none, nil, { bottom_center_hold_action = "later" })
end)
test("hidden Bookends doesn't skim, but can be toggled back", function()
    for _, k in ipairs{ "_auto_hidden", "_format_hidden" } do passes(600, H - 50, none, { [k] = true }) end
    passes(600, H - 50, none, { enabled = false })
    runs("toggle", 600, H - 50, none, { enabled = false }, { bottom_center_hold_action = "toggle" })
    runs("toggle", 600, H - 50, none, { _auto_hidden = true }, { bottom_center_hold_action = "toggle" })
end)
test("picking an action keeps the old setting right for an older version", function()
    local saved = {}
    local b = setmetatable({ settings = { saveSetting = function(_, k, v) saved[k] = v end } }, { __index = Bookends })
    b:setHoldAction("library"); assert(saved.bottom_center_hold_action == "library" and saved.skim_on_hold == false)
    b:setHoldAction("skim"); assert(saved.bottom_center_hold_action == "skim" and saved.skim_on_hold == true)
end)
test("a corner with a gesture set keeps it, in the margin and on a bar", function()
    passes(20, H - 50, left); passes(20, H - 5, left)
    passes(20, H - 50, left, nil, { bottom_center_hold_action = "library" })
end)
test("the rest of the edge, and corners with nothing set, still skim", function()
    skims(600, H - 5, left); skims(W - 20, H - 5, left); skims(20, H - 5, none)
end)
test("an empty gesture is nothing set", function()
    skims(20, H - 5, { gestures = { hold_bottom_left_corner = {} } })
end)
test("KOReader's 'Ignore long-press on corners' frees the corner", function()
    skims(20, H - 5, { gestures = left.gestures, ignore_hold_corners = true })
end)
test("no Gestures plugin", function() skims(20, H - 5, nil) end)

print(string.format("bottom center hold: %d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
