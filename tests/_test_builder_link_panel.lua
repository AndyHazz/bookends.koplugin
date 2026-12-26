-- Pairing screen: a status that wraps to more lines makes the frame taller, and
-- the refresh has to cover all of it. KOReader's containers keep the size of
-- their first paint, so only the bottom edge went missing, and only on e-ink.
-- Run: lua tests/_test_builder_link_panel.lua   (from the plugin folder)

package.path = "./?.lua;" .. package.path

local dirty
package.loaded["gettext"] = setmetatable({}, { __call = function(_s, t) return t end })
package.loaded["bookends_i18n"] = { gettext = function(t) return t end }
package.loaded["ffi/util"] = { template = function(t) return t end }
package.loaded["ui/uimanager"] = { setDirty = function(_s, _w, fn) dirty = fn end }

local BuilderLink = require("bookends_builder_link")

local Rect = {}
Rect.__index = Rect
local function rect(x, y, w, h) return setmetatable({ x = x, y = y, w = w, h = h }, Rect) end
function Rect:copy() return rect(self.x, self.y, self.w, self.h) end
function Rect:combine(o)
    local x, y = math.min(self.x, o.x), math.min(self.y, o.y)
    return rect(x, y, math.max(self.x + self.w, o.x + o.w) - x, math.max(self.y + self.h, o.y + o.h) - y)
end

local LINE, SCREEN = 35, 1000
-- A panel laid out and painted as KOReader does it: width and height are
-- recorded once, then only the position moves.
local function session(lines)
    local frame = { lines = lines }
    function frame:getSize() return { w = 700, h = 600 + self.lines * LINE } end
    local movable = {}
    local function paint()
        local size = frame:getSize()
        local y = math.floor((SCREEN - (movable.dimen or size).h) / 2)
        for _i, w in ipairs({ movable, frame }) do
            if w.dimen then w.dimen.y = y else w.dimen = rect(150, y, size.w, size.h) end
        end
    end
    paint()
    local s = { status = "new", status_shown = "old",
        panel = { frame = frame, movable = movable, column = { resetLayout = function() end } } }
    return s, frame, movable, paint
end

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1 else fail = fail + 1; print("FAIL  " .. name .. ": " .. tostring(err)) end
end
local function change(from, to)
    dirty = nil
    local s, frame, movable, paint = session(from)
    local before = frame.dimen:copy()
    s.status_widget = { setText = function() frame.lines = to end }
    BuilderLink._updatePanel(s)
    paint()
    assert(dirty, "no refresh asked for")
    local mode, r = dirty()
    local h = frame:getSize().h
    return mode, r, before, frame, movable, h
end

test("a taller frame is refreshed down to its bottom edge", function()
    local mode, r, before, frame, _m, h = change(1, 2)
    assert(mode == "ui")
    assert(r.y <= math.min(before.y, frame.dimen.y), "top missed")
    assert(r.y + r.h >= frame.dimen.y + h, "bottom missed by " .. frame.dimen.y + h - r.y - r.h)
end)

test("a shorter frame clears where the taller one was", function()
    local _mode, r, before, frame, _m, h = change(3, 1)
    assert(r.y <= before.y and r.y + r.h >= before.y + before.h)
    assert(frame.dimen.h == h)
end)

test("closing and dragging know the new size", function()
    local _mode, _r, _before, frame, movable, h = change(1, 2)
    assert(frame.dimen.h == h, "frame")
    assert(movable.dimen.h == h, "movable")
end)

test("the same status asks for nothing", function()
    dirty = nil
    local s = session(1)
    s.status_widget = { setText = function() error("set") end }
    s.status_shown = s.status
    BuilderLink._updatePanel(s)
    assert(dirty == nil)
end)

print(("%d passed, %d failed"):format(pass, fail))
if fail > 0 then os.exit(1) end
