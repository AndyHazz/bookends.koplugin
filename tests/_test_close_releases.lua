-- A closed book leaves memory at once. The 2 s autosave, scheduled by every
-- book opened with a preset, held its Bookends instance and through self.ui
-- the whole closed reader until it fired; the presets folder shortcut held
-- the first book's for the whole session.
-- Run: cd into the plugin dir, then `lua tests/_test_close_releases.lua`.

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
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return "directory" end }

local queue = {}
package.loaded["ui/uimanager"] = {
    scheduleIn = function(_, _delay, fn) queue[#queue + 1] = fn end,
    nextTick = function() end, setDirty = function() end,
    unschedule = function(_, fn)
        for i = #queue, 1, -1 do if queue[i] == fn then table.remove(queue, i) end end
    end,
}
_G.require = function(name)
    if package.loaded[name] then return package.loaded[name] end
    local stub = permissive(); package.loaded[name] = stub; return stub
end
_G.G_reader_settings = permissive()
local Bookends = dofile("main.lua")

local pass, fail = 0, 0
local function test(name, fn)
    queue = {}
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end

local function book()
    local log = {}
    return setmetatable({
        ui = {}, log = log,
        settings = { isTrue = function() return true end, flush = function() log[#log + 1] = "settings" end },
        autosaveActivePreset = function() log[#log + 1] = "preset" end,
        stopRefreshTimer = function() end, stopAutoHideTimer = function() end,
    }, { __index = Bookends })
end

test("closing a book cancels what was scheduled for it", function()
    local b = book()
    b:_scheduleRepaint(function() end)
    b._gated_repaint_pending = function() end
    queue[#queue + 1] = b._gated_repaint_pending
    assert(#queue == 2, "the autosave was not scheduled")
    b:onCloseWidget()
    assert(#queue == 0, #queue .. " still scheduled after the close")
    assert(b._pending_autosave == nil and b._gated_repaint_pending == nil)
end)

test("and nothing is lost: KOReader flushes the settings first", function()
    local b = book()
    b:_scheduleRepaint(function() end)
    b:onFlushSettings(); b:onCloseWidget()
    assert(table.concat(b.log, ","):find("^settings,preset"), "not saved on the way out: " .. table.concat(b.log, ","))
end)

test("the folder shortcut KOReader keeps holds no book", function()
    local kept
    local b = book()
    b.presetDir = function() return "/presets" end
    b.ui.folder_shortcuts = { registerShortcut = function(s) if s.provider == "bookends" then kept = s end end }
    b:registerFolderShortcut()
    assert(kept.get() == "/presets")
    for i = 1, 20 do
        local name, v = debug.getupvalue(kept.get, i)
        if not name then break end
        assert(v ~= b and v ~= b.ui, "it holds the instance through " .. name)
    end
end)

print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
