-- Tests for the optional inactivity auto-hide: timer arming/disarming, the
-- transient hidden state, reveal-by-toggle, and what shows it again: a page
-- turn, a tap, or only the gesture (with the move from the old On | Off key).
-- Run: cd into the plugin dir, then `lua tests/_test_auto_hide.lua`.

local function permissive()
    local t, mt = {}, nil
    mt = { __index = function() return setmetatable({}, mt) end,
           __call  = function() return setmetatable({}, mt) end }
    return setmetatable(t, mt)
end

package.loaded["bookends_colour"] = { parseColorValue = function(v) return v end, toStorageShape = function(x) return x end }
_G.TOUCH = true
package.loaded["device"] = {
    isTouchDevice = function() return _G.TOUCH end,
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
        -- The page handlers' session bookkeeping is not under test here.
        getSessionPageNumber = function() return nil end,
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

test("Tap: a tap while hidden reveals at once and is taken", function()
    local s = newSelf({ _auto_hidden = true, auto_hide_reveal = "tap" })
    eq(s:_onAutoHideTap(), true, "tap consumed: no page turn")
    eq(s._auto_hidden, false, "revealed")
    eq(s._md, 1, "repaint requested")
    eq(#scheduled, 1, "timer restarted")
end)

test("a tap while showing goes on to the other zones", function()
    for _i, mode in ipairs({ "page", "tap", "gesture" }) do
        local s = newSelf({ _auto_hidden = false, auto_hide_reveal = mode })
        eq(s:_onAutoHideTap(), false, mode .. ": not consumed")
        eq(s._md, 0, mode .. ": no repaint")
    end
end)

test("a tap while disabled or format-hidden is left alone", function()
    local s = newSelf({ _auto_hidden = true, enabled = false, auto_hide_reveal = "tap" })
    eq(s:_onAutoHideTap(), false, "disabled: not consumed")
    s = newSelf({ _auto_hidden = true, _format_hidden = true, auto_hide_reveal = "tap" })
    eq(s:_onAutoHideTap(), false, "format-hidden: not consumed")
end)

test("Tap: a page turn leaves it hidden", function()
    local s = newSelf({ _auto_hidden = true, auto_hide_reveal = "tap" })
    s:onPageUpdate()
    s:onPosUpdate()
    eq(s._auto_hidden, true, "still hidden")
    eq(#scheduled, 0, "no countdown")
end)

test("Gesture only: taps and page turns leave it hidden; the toggle shows it", function()
    local s = newSelf({ _auto_hidden = true, auto_hide_reveal = "gesture" })
    eq(s:_onAutoHideTap(), false, "tap not consumed")
    s:onPageUpdate()
    s:onPosUpdate()
    eq(s._auto_hidden, true, "still hidden")
    eq(s._md, 0, "no repaint")
    eq(#scheduled, 0, "no countdown")
    s:onToggleBookends()
    eq(s._auto_hidden, false, "the toggle still brings it back")
end)

test("Page turn: a page turn shows it and restarts the countdown", function()
    for _i, handler in ipairs({ "onPageUpdate", "onPosUpdate" }) do
        scheduled = {}
        local s = newSelf({ _auto_hidden = true, auto_hide_reveal = "page" })
        s[handler](s)
        eq(s._auto_hidden, false, handler .. ": revealed")
        eq(s.dirty, true, handler .. ": rebuilt by the page turn's own paint")
        eq(s._md, 0, handler .. ": no repaint of its own (no second refresh)")
        eq(#scheduled, 1, handler .. ": countdown restarted")
        eq(scheduled[1].delay, 30, handler .. ": configured seconds")
        -- ...and it hides again once the countdown runs out.
        top_widget = reader_ui
        scheduled[1].fn()
        eq(s._auto_hidden, true, handler .. ": hidden again")
    end
end)

test("Page turn: no tap is consumed, hidden or showing", function()
    local s = newSelf({ _auto_hidden = true, auto_hide_reveal = "page" })
    eq(s:_onAutoHideTap(), false, "hidden: the tap goes on to turn the page")
    eq(s._auto_hidden, true, "the tap itself does not reveal")
    eq(s._md, 0, "no repaint from the tap")
    s:onPageUpdate()
    eq(s._auto_hidden, false, "the page turn it caused does")
    eq(s:_onAutoHideTap(), false, "showing: not consumed")
end)

test("Page turn: the visibility gesture still shows it", function()
    local s = newSelf({ _auto_hidden = true, auto_hide_reveal = "page" })
    s:onToggleBookends()
    eq(s._auto_hidden, false, "revealed")
    eq(s.enabled, true, "still enabled")
end)

test("Page turn: under a menu it shows but the countdown waits", function()
    local s = newSelf({ _auto_hidden = true, auto_hide_reveal = "page" })
    top_widget = { name = "SkimToWidget" }
    s:onPageUpdate()
    eq(s._auto_hidden, false, "revealed")
    eq(s._md, 0, "no repaint requested under the menu")
    eq(#scheduled, 1, "one recheck")
    eq(scheduled[1].delay, 1, "a recheck, not the countdown")
end)

test("Page turn: nothing to do while disabled, format-hidden or showing", function()
    local s = newSelf({ _auto_hidden = true, enabled = false, auto_hide_reveal = "page" })
    s:onPosUpdate()
    eq(s._auto_hidden, true, "disabled: left alone")
    s = newSelf({ _auto_hidden = true, _format_hidden = true, auto_hide_reveal = "page" })
    s:onPosUpdate()
    eq(s._auto_hidden, true, "format-hidden: left alone")
    eq(#scheduled, 0, "no countdown for either")
    s = newSelf({ _auto_hidden = false, auto_hide_reveal = "page" })
    s:onPosUpdate()
    eq(#scheduled, 0, "showing: input frames arm the countdown, not page turns")
end)

test("auto-hide off: page turns arm nothing, in every mode", function()
    for _i, mode in ipairs({ "page", "tap", "gesture" }) do
        local s = newSelf({ auto_hide_seconds = 0, auto_hide_reveal = mode })
        s:onPageUpdate()
        s:onPosUpdate()
        s:onInputEvent()
        eq(#scheduled, 0, mode .. ": no timer")
        eq(s._auto_hidden, nil, mode .. ": never hidden")
        eq(s:_onAutoHideTap(), false, mode .. ": taps untouched")
    end
end)

test("an unknown or missing mode behaves as Page turn", function()
    for _i, mode in ipairs({ "outline", false }) do
        local s = newSelf({ _auto_hidden = true, auto_hide_reveal = mode or nil })
        eq(s:_onAutoHideTap(), false, "tap not consumed")
        s:onPageUpdate()
        eq(s._auto_hidden, false, "page turn reveals")
    end
end)

--- A settings store with only the given keys.
local function store(t)
    return {
        data = t,
        readSetting = function(self, k, default)
            if self.data[k] == nil then return default end
            return self.data[k]
        end,
        saveSetting = function(self, k, v) self.data[k] = v end,
        delSetting = function(self, k) self.data[k] = nil end,
        isTrue = function(self, k) return self.data[k] == true end,
    }
end

test("migration: nothing stored is the new default, Page turn", function()
    eq(Bookends.resolveAutoHideReveal(store({})), "page")
end)

test("migration: the old switch stored off is Gesture only", function()
    eq(Bookends.resolveAutoHideReveal(store({ auto_hide_tap_reveal = false })), "gesture")
end)

test("migration: the old switch stored on is Tap", function()
    eq(Bookends.resolveAutoHideReveal(store({ auto_hide_tap_reveal = true })), "tap")
end)

test("migration: the new key wins over the old one", function()
    for _i, mode in ipairs({ "page", "tap", "gesture" }) do
        eq(Bookends.resolveAutoHideReveal(store({ auto_hide_reveal = mode, auto_hide_tap_reveal = false })), mode)
        eq(Bookends.resolveAutoHideReveal(store({ auto_hide_reveal = mode, auto_hide_tap_reveal = true })), mode)
        eq(Bookends.resolveAutoHideReveal(store({ auto_hide_reveal = mode })), mode)
    end
end)

test("migration: an unknown stored value falls back as if unset", function()
    eq(Bookends.resolveAutoHideReveal(store({ auto_hide_reveal = "swipe" })), "page")
    eq(Bookends.resolveAutoHideReveal(store({ auto_hide_reveal = "swipe", auto_hide_tap_reveal = false })), "gesture")
end)

test("loadSettings reads the mode through the migration", function()
    local src = io.open("main.lua"):read("*a")
    assert(src:find("self.auto_hide_reveal = Bookends.resolveAutoHideReveal(self.settings)", 1, true),
        "loadSettings resolves auto_hide_reveal")
end)

test("the panel offers the three ways back, the picked one explained", function()
    local hints = {}
    for _i, mode in ipairs({ "page", "tap", "gesture" }) do
        local s = newSelf({ auto_hide_reveal = mode, settings = store({}) })
        local blocks = s:autoHideRevealBlocks(function() end)
        eq(blocks[1].type, "segmented", "a segmented choice")
        eq(blocks[1].label, "Show again on", "its label")
        local keys, labels = {}, {}
        for _j, item in ipairs(blocks[1].items) do
            keys[#keys + 1] = item.key
            labels[#labels + 1] = item.label
        end
        eq(table.concat(keys, ","), "page,tap,gesture", "three options")
        eq(table.concat(labels, "|"), "Page turn|Tap|Gesture only", "their labels")
        eq(blocks[1].active, mode, "the stored one is picked")
        eq(blocks[2].type, "hint", "a hint under it")
        assert(type(blocks[2].text) == "string" and #blocks[2].text > 0, "hint text")
        hints[blocks[2].text] = true
    end
    local n = 0
    for _k in pairs(hints) do n = n + 1 end
    eq(n, 3, "each option has its own hint")
end)

test("picking an option saves it under the new key and redraws", function()
    local st = store({ auto_hide_tap_reveal = true })
    local s = newSelf({ auto_hide_reveal = "tap", settings = st })
    local redrawn = 0
    local blocks = s:autoHideRevealBlocks(function() redrawn = redrawn + 1 end)
    blocks[1].on_pick("page")
    eq(s.auto_hide_reveal, "page", "live value")
    eq(st.data.auto_hide_reveal, "page", "saved")
    eq(st.data.auto_hide_tap_reveal, true, "the old key is left as it was")
    eq(redrawn, 1, "panel redrawn")
    eq(s:autoHideRevealBlocks(function() end)[1].active, "page", "shown picked")
end)

test("Cancel puts back what was stored, including nothing", function()
    -- Never stored: Cancel must not pin today's default into the settings.
    local st = store({})
    local s = newSelf({ auto_hide_reveal = Bookends.resolveAutoHideReveal(st), settings = st })
    local revert = s:autoHideRevealRevert()
    s:autoHideRevealBlocks(function() end)[1].on_pick("gesture")
    eq(st.data.auto_hide_reveal, "gesture", "saved as picked")
    revert()
    eq(st.data.auto_hide_reveal, nil, "unset again")
    eq(s.auto_hide_reveal, "page", "live value back to the default")

    -- Migrated from the old key: back to what the old key means.
    st = store({ auto_hide_tap_reveal = false })
    s = newSelf({ auto_hide_reveal = Bookends.resolveAutoHideReveal(st), settings = st })
    revert = s:autoHideRevealRevert()
    s:autoHideRevealBlocks(function() end)[1].on_pick("page")
    revert()
    eq(st.data.auto_hide_reveal, nil, "unset again")
    eq(s.auto_hide_reveal, "gesture", "the old switch's meaning")

    -- Stored: back to the stored value.
    st = store({ auto_hide_reveal = "tap" })
    s = newSelf({ auto_hide_reveal = "tap", settings = st })
    revert = s:autoHideRevealRevert()
    s:autoHideRevealBlocks(function() end)[1].on_pick("page")
    revert()
    eq(st.data.auto_hide_reveal, "tap", "stored value back")
    eq(s.auto_hide_reveal, "tap", "live value back")
end)

test("the menu panel uses the shared blocks and revert", function()
    local src = io.open("menu/main_menu.lua"):read("*a")
    assert(src:find("self:autoHideRevealBlocks(refresh)", 1, true), "blocks")
    assert(src:find("on_revert = self:autoHideRevealRevert()", 1, true), "revert")
    assert(not src:find("auto_hide_tap_reveal", 1, true), "the old key is not written any more")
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
        { blocks = function() return { { type = "segmented", label = "Show again on" } } end,
          on_revert = function() reverted = true end })
    local blocks = captured.page().blocks
    eq(#blocks, 2, "stepper and the extra block")
    eq(blocks[2].label, "Show again on", "extra block under the value")
    captured.footer[1].callback() -- Cancel
    eq(reverted, true, "Cancel reverts the extra setting")
end)

test("without a touch screen, a saved Tap shows Bookends on the next page turn", function()
    _G.TOUCH = false
    local b = setmetatable({ auto_hide_reveal = "tap" }, { __index = Bookends })
    local mode = b:_autoHideReveal()
    b.auto_hide_reveal = "gesture"
    local other = b:_autoHideReveal()
    _G.TOUCH = true
    b.auto_hide_reveal = "tap"
    eq(mode, "page", "tap falls back to page")
    eq(other, "gesture", "the other choices stand")
    eq(b:_autoHideReveal(), "tap", "with a touch screen, tap is tap")
end)

print(pass .. " pass / " .. fail .. " fail")
os.exit(fail == 0 and 0 or 1)
