-- Long-press to skim (#83, #137): in the bottom margin and on progress bars,
-- unless KOReader's Gesture manager has something set for that corner.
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

-- hold(x, y, gestures plugin) -> whether Skim opened, what the handler returned
local function hold(x, y, gestures, over)
    local sent
    local b = setmetatable({
        enabled = true, skim_on_hold = true,
        _hold_rects = { { x = 0, y = 0, w = W, h = 10 }, { x = 0, y = H - 10, w = W, h = 10 } },
        ui = { rolling = {}, view = { view_mode = "page" }, gestures = gestures, _zones = ZONES,
            document = { getPageMargins = function() return { bottom = 100 } end },
            handleEvent = function(_, ev) sent = ev.name end },
    }, { __index = Bookends })
    for k, v in pairs(over or {}) do b[k] = v end
    local ret = b:onHoldBookends({ pos = { x = x, y = y } })
    return sent == "ShowSkimtoDialog", ret
end
local function skims(...) local s, r = hold(...); assert(s and r == true, "should open Skim") end
local function passes(...) local s, r = hold(...); assert(not s and not r, "should be left to the next zone") end

local none = { gestures = {} }
local left = { gestures = { hold_bottom_left_corner = { toggle_frontlight = true } } }
local top = { gestures = { hold_top_right_corner = { refresh_content = true } } }

test("margin and bars open Skim", function()
    skims(600, H - 50, none); skims(600, 5, none); skims(600, H - 5, none)
end)
test("text is left alone", function() passes(600, 800, none) end)
test("the setting turns all of it off", function()
    passes(600, H - 5, none, { skim_on_hold = false }); passes(600, 5, none, { skim_on_hold = false })
end)
test("a corner with a gesture set keeps it, in the margin and on a bar", function()
    passes(20, H - 50, left); passes(20, H - 5, left); passes(W - 20, 5, top)
end)
test("the rest of the edge, and corners with nothing set, still skim", function()
    skims(600, H - 5, left); skims(W - 20, H - 5, left); skims(20, 5, top); skims(20, H - 5, none)
end)
test("an empty gesture is nothing set", function()
    skims(20, H - 5, { gestures = { hold_bottom_left_corner = {} } })
end)
test("KOReader's 'Ignore long-press on corners' frees the corner", function()
    skims(20, H - 5, { gestures = left.gestures, ignore_hold_corners = true })
end)
test("no Gestures plugin", function() skims(20, H - 5, nil) end)

print(string.format("skim hold: %d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
