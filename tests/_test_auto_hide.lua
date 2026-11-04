-- Tests for the optional inactivity auto-hide: timer arming/disarming, the
-- transient hidden state, reveal-by-toggle, and "tap but not page turn".
-- Run: cd into the plugin dir, then `lua tests/_test_auto_hide.lua`.

local function permissive()
    local t, mt = {}, nil
    mt = { __index = function() return setmetatable({}, mt) end,
           __call  = function() return setmetatable({}, mt) end }
    return setmetatable(t, mt)
end

package.loaded["bookends_colour"] = { parseColorValue = function(v) return v end, toStorageShape = function(x) return x end }
package.loaded["device"] = {
    screen = { isColorEnabled = function() return false end },
    hasKeys = function() return false end,
}
package.loaded["ui/widget/container/widgetcontainer"] = {
    extend = function(self, t) t = t or {}; return setmetatable(t, { __index = self }) end,
    new    = function(self, t) return setmetatable(t or {}, { __index = self }) end,
}
package.loaded["bookends_i18n"] = { gettext = function(s) return s end }

local scheduled, ticks, unscheduled = {}, {}, {}
local top_widget = nil
package.loaded["ui/uimanager"] = {
    scheduleIn = function(_, delay, fn) table.insert(scheduled, { delay = delay, fn = fn }) end,
    unschedule = function(_, fn) table.insert(unscheduled, fn) end,
    nextTick = function(_, fn) table.insert(ticks, fn) end,
    setDirty = function() end,
    getTopmostVisibleWidget = function() return top_widget end,
    show = function() end,
    close = function() end,
}

_G.require = function(name)
    if package.loaded[name] then return package.loaded[name] end
    local stub = permissive(); package.loaded[name] = stub; return stub
end
_G.G_reader_settings = permissive()

local Bookends = dofile("main.lua")

local pass, fail = 0, 0
local function test(name, fn)
    scheduled, ticks, unscheduled = {}, {}, {}
    top_widget = nil
    local ok, err = pcall(fn)
    if ok then
        pass = pass + 1
    else
        fail = fail + 1
        io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n")
    end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected=" .. tostring(b) .. " got=" .. tostring(a), 2) end
end

--- Fake plugin instance: real methods via __index, with markDirty counted so
-- timer tests do not depend on the repaint pipeline.
local reader_ui = { name = "ReaderUI" }
local function newSelf(overrides)
    local s = setmetatable({
        ui = reader_ui,
        enabled = true,
        auto_hide_seconds = 30,
        settings = {
            saveSetting = function() end,
            isTrue = function() return true end,
        },
        dirty = false,
        _md = 0,
        markDirty = function(self) self._md = self._md + 1 end,
        _paintToInner = function() error("paintTo should not paint while hidden") end,
    }, { __index = Bookends })
    for k, v in pairs(overrides or {}) do s[k] = v end
    return s
end

test("startAutoHideTimer arms the configured delay", function()
    local s = newSelf()
    s:startAutoHideTimer()
    eq(#scheduled, 1, "one timer")
    eq(scheduled[1].delay, 30, "configured seconds")
end)

test("startAutoHideTimer is a no-op when disabled or hidden", function()
    for _, overrides in ipairs({
        { auto_hide_seconds = 0 },
        { enabled = false },
        { _format_hidden = true },
        { _auto_hidden = true },
    }) do
        local s = newSelf(overrides)
        s:startAutoHideTimer()
        eq(#scheduled, 0, "no timer")
    end
end)

test("timeout hides the overlay and requests a repaint", function()
    local s = newSelf()
    top_widget = reader_ui
    s:startAutoHideTimer()
    scheduled[1].fn()
    eq(s._auto_hidden, true, "hidden")
    eq(s._auto_hide_timer, nil, "timer cleared")
    eq(s._md, 1, "repaint requested")
end)

test("startAutoHideTimer waits while a menu covers the reader", function()
    local s = newSelf()
    top_widget = { name = "TouchMenu" }
    s:startAutoHideTimer()
    eq(#scheduled, 1, "one recheck scheduled")
    eq(scheduled[1].delay, 1, "recheck after one second")
end)

test("closing the menu arms the timer without another page turn", function()
    local s = newSelf()
    top_widget = { name = "TouchMenu" }
    s:startAutoHideTimer()
    -- Still covered: the recheck keeps waiting.
    scheduled[1].fn()
    eq(#scheduled, 2, "another recheck while the menu stays open")
    eq(scheduled[2].delay, 1, "still one-second rechecks")
    -- Menu closed; the next recheck arms the real countdown.
    top_widget = reader_ui
    scheduled[2].fn()
    eq(#scheduled, 3, "real countdown armed")
    eq(scheduled[3].delay, 30, "configured timeout")
    scheduled[3].fn()
    eq(s._auto_hidden, true, "overlay hidden after the timeout")
end)

test("timeout under an open menu leaves the overlay alone", function()
    local s = newSelf()
    -- Arm while uncovered, then a menu opens before the timeout expires.
    s:startAutoHideTimer()
    top_widget = { name = "TouchMenu" }
    scheduled[1].fn()
    eq(s._auto_hidden, nil, "overlay must not hide under the menu")
    eq(s._md, 0, "must not paint under the menu")
    eq(s.dirty, false, "no pending repaint")
end)

test("input re-arms the timer while visible but does nothing when hidden", function()
    local s = newSelf()
    s:onInputEvent()
    eq(#scheduled, 1, "visible input arms the timer")

    scheduled, ticks, unscheduled = {}, {}, {}
    s._auto_hidden = true
    s:onInputEvent()
    eq(#scheduled, 0, "hidden input does not arm a timer")
end)

test("toggle gesture reveals an auto-hidden overlay instead of disabling it", function()
    local s = newSelf({ _auto_hidden = true })
    s:onToggleBookends()
    eq(s._auto_hidden, false, "revealed")
    eq(s.enabled, true, "still enabled")
    eq(s._md, 1, "repaint requested")
    eq(#scheduled, 1, "hide timer restarted")
end)

test("toggle gesture still disables a visible overlay", function()
    local s = newSelf()
    s:onToggleBookends()
    eq(s.enabled, false, "disabled")
    eq(s._md, 1, "repaint requested")
    eq(#scheduled, 0, "no hide timer while disabled")
end)

test("set visibility on reveals; off disables", function()
    local s = newSelf({ _auto_hidden = true })
    s:onSetBookends(true)
    eq(s._auto_hidden, false, "on clears hidden state")
    eq(s.enabled, true, "enabled")
    eq(#scheduled, 1, "timer armed")

    scheduled, ticks, unscheduled = {}, {}, {}
    s:onSetBookends(false)
    eq(s.enabled, false, "disabled")
    eq(#scheduled, 0, "timer stopped")
end)

test("a tap while hidden reveals at once and is taken", function()
    local s = newSelf({ _auto_hidden = true })
    eq(s:_onAutoHideTap(), true, "tap consumed: no page turn")
    eq(s._auto_hidden, false, "revealed")
    eq(s._md, 1, "repaint requested")
    eq(#scheduled, 1, "timer restarted")
end)

test("a tap while showing goes on to the other zones", function()
    local s = newSelf({ _auto_hidden = false })
    eq(s:_onAutoHideTap(), false, "not consumed")
    eq(s._md, 0, "no repaint")
end)

test("a tap while disabled or format-hidden is left alone", function()
    local s = newSelf({ _auto_hidden = true, enabled = false })
    eq(s:_onAutoHideTap(), false, "disabled: not consumed")
    s = newSelf({ _auto_hidden = true, _format_hidden = true })
    eq(s:_onAutoHideTap(), false, "format-hidden: not consumed")
end)

test("Tap shows it again off: the tap is left to turn the page", function()
    local s = newSelf({ _auto_hidden = true, auto_hide_tap_reveal = false })
    eq(s:_onAutoHideTap(), false, "not consumed")
    eq(s._auto_hidden, true, "still hidden")
    eq(s._md, 0, "no repaint")
    s:onToggleBookends()
    eq(s._auto_hidden, false, "the toggle still brings it back")
end)

test("the tap zone runs before the page-turn and menu zones", function()
    local src = io.open("main.lua"):read("*a")
    local zone = src:match('id = "bookends_auto_hide_tap",(.-)\n        },')
    assert(zone, "zone found")
    for _i, id in ipairs({ "tap_forward", "tap_backward", "readermenu_tap", "tap_link" }) do
        assert(zone:find('"' .. id .. '"', 1, true), "overrides " .. id)
    end
end)

test("paintTo suppresses drawing while auto-hidden and clears dirty", function()
    local s = newSelf({ _auto_hidden = true, dirty = true })
    Bookends.paintTo(s, {}, 0, 0)
    eq(s.dirty, false, "dirty cleared")
end)

test("markOverlayDirty does nothing while auto-hidden", function()
    local s = newSelf({
        _auto_hidden = true,
        markDirty = function() error("markOverlayDirty must not repaint while hidden") end,
    })
    s:markOverlayDirty()
end)

test("a nudge over a wide range is a stepper, with its big step and an extra button", function()
    local captured
    package.loaded["kit/page_dialog"] = {
        show = function(opts)
            captured = opts
            return { refresh = function() end }
        end,
    }
    local s = newSelf({ hideMenu = function() return function() end end })
    s:showNudgeDialog("Auto-hide", 0, 0, 3600, 0, " s",
        function() end, nil, 1, 60, nil, nil, nil,
        { text = "Off", value = 0 }, 10)
    -- 3600 s is 60 big steps: a number, so a stepper (STYLE.md).
    local st = captured.page().blocks[1]
    eq(st.type, "stepper", "a stepper")
    eq(st.big, 60, "big step")
    st.on_inc(); eq(captured.page().blocks[1].value, "1 s", "+1")
    st = captured.page().blocks[1]; st.on_big_inc(); eq(captured.page().blocks[1].value, "61 s", "+60")
    local texts = {}
    for _i, f in ipairs(captured.footer) do texts[#texts + 1] = f.text end
    eq(table.concat(texts, ","), "Cancel,Default,Off,Done", "footer")
    eq(type(captured.title), "function", "the title follows the value")
end)

test("the nudge takes extra blocks under the value, and Cancel reverts them", function()
    local captured
    package.loaded["kit/page_dialog"] = {
        show = function(opts) captured = opts; return { refresh = function() end } end,
    }
    local s = newSelf({ hideMenu = function() return function() end end })
    local reverted = false
    s:showNudgeDialog("Auto-hide", 0, 0, 3600, 0, " s",
        function() end, nil, 1, 60, nil, nil, nil,
        { text = "Off", value = 0 }, 10,
        { blocks = function() return { { type = "segmented", label = "Tap shows it again" } } end,
          on_revert = function() reverted = true end })
    local blocks = captured.page().blocks
    eq(#blocks, 2, "stepper and the extra block")
    eq(blocks[2].label, "Tap shows it again", "extra block under the value")
    captured.footer[1].callback() -- Cancel
    eq(reverted, true, "Cancel reverts the extra setting")
end)

print(pass .. " pass / " .. fail .. " fail")
os.exit(fail == 0 and 0 or 1)
