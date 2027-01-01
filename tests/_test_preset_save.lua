-- Saving the active preset: written only when it changed, and never through
-- the file it replaces. Opening a book re-applies the preset, and the minute
-- tick behind a clock repaints; both used to rewrite the settings and the
-- preset with nothing changed, and the preset was truncated in place, so a
-- crash or a flat battery in that moment lost it.
-- Run: cd into the plugin dir, then `lua tests/_test_preset_save.lua`.

local function permissive()
    local t, mt = {}, nil
    mt = { __index = function() return setmetatable({}, mt) end,
           __call  = function() return setmetatable({}, mt) end }
    return setmetatable(t, mt)
end
if not setfenv then
    -- Lua 5.2+: enough of setfenv for loadPresetFile's sandbox.
    _G.setfenv = function(fn) return fn end
end
package.loaded["bookends_colour"] = { parseColorValue = function(v) return v end, toStorageShape = function(x) return x end }
package.loaded["device"] = { screen = { isColorEnabled = function() return false end } }
package.loaded["ui/widget/container/widgetcontainer"] = {
    extend = function(self, t) t = t or {}; return setmetatable(t, { __index = self }) end,
    new    = function(self, t) return setmetatable(t or {}, { __index = self }) end,
}
package.loaded["bookends_i18n"] = { gettext = function(s) return s end }
package.loaded["libs/libkoreader-lfs"] = { attributes = function() return "directory" end, mkdir = function() end }
package.loaded["ffi/util"] = { fsyncOpenedFile = function(f) f:flush() return true end, fsyncDirectory = function() return true end }
package.loaded["bookends_migrations"] = {}
local PresetManager = dofile("preset_manager.lua")
package.loaded["preset_manager"] = PresetManager

local queue, top_widget = {}, nil
package.loaded["ui/uimanager"] = {
    scheduleIn = function(_, _delay, fn) queue[#queue + 1] = fn end,
    nextTick = function() end, setDirty = function() end,
    getTopmostVisibleWidget = function() return top_widget end,
    unschedule = function(_, fn)
        for i = #queue, 1, -1 do if queue[i] == fn then table.remove(queue, i) end end
    end,
}
local real_require = require
_G.require = function(name)
    if package.loaded[name] then return package.loaded[name] end
    local stub = permissive(); package.loaded[name] = stub; return stub
end
_G.G_reader_settings = permissive()
local Bookends = dofile("main.lua")
_G.require = real_require

local pass, fail = 0, 0
local function test(name, fn)
    queue = {}
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end

-- A preset folder on disk, and every open-for-writing and rename under it.
local dir = os.tmpname(); os.remove(dir); assert(os.execute("mkdir '" .. dir .. "'"))
local real_open, real_rename = io.open, os.rename
local function watched(fn)
    local log = {}
    io.open = function(p, mode) -- luacheck: ignore
        if mode and mode:find("w") then log[#log + 1] = "write " .. p:sub(#dir + 2) end
        return real_open(p, mode)
    end
    os.rename = function(a, b) -- luacheck: ignore
        log[#log + 1] = "rename " .. a:sub(#dir + 2) .. " " .. b:sub(#dir + 2)
        return real_rename(a, b)
    end
    local ok, err = pcall(fn)
    io.open, os.rename = real_open, real_rename -- luacheck: ignore
    assert(ok, err)
    return table.concat(log, ", ")
end
local function read(name) local f = real_open(dir .. "/" .. name); if not f then return nil end local s = f:read("*a"); f:close(); return s end

local B = {}
PresetManager.attach(B)
local function owner(size)
    return setmetatable({
        presetDir = function() return dir end, ensurePresetDir = function() return dir end,
        getActivePresetFilename = function() return "mine.lua" end,
        buildPreset = function() return { defaults = { font_size = size }, positions = { tl = { lines = { "%title" } } } } end,
    }, { __index = B })
end

test("a changed preset is written beside the old one, then swapped in", function()
    local log = watched(function() owner(10):autosaveActivePreset() end)
    assert(log == "write mine.lua.tmp, rename mine.lua.tmp mine.lua", log)
    assert(read("mine.lua"):find("font_size = 10", 1, true))
    assert(read("mine.lua.tmp") == nil, "left its temporary file behind")
end)

test("an unchanged preset is not written at all", function()
    local log = watched(function() owner(10):autosaveActivePreset() end)
    assert(log == "", log)
end)

test("the name, author and description survive a save", function()
    B.updatePresetFile(owner(10), "mine.lua", "Mine", { author = "Me", description = "D", defaults = {} })
    owner(11):autosaveActivePreset()
    local s = read("mine.lua")
    for _i, want in ipairs{ 'name = "Mine"', 'author = "Me"', 'description = "D"', "font_size = 11" } do
        assert(s:find(want, 1, true), want .. " missing")
    end
end)

-- A full disk: the file opens, the write does not go through.
local function full_disk(fn)
    io.open = function(p, mode) -- luacheck: ignore
        if mode and mode:find("w") then
            local f = real_open(p, mode)
            return { write = function() return nil, "No space left on device" end, flush = function() end, close = function() return f:close() end }
        end
        return real_open(p, mode)
    end
    local ok, res = pcall(fn)
    io.open = real_open -- luacheck: ignore
    assert(ok, res)
    return res
end

test("a rename that fails keeps the preset it was renaming", function()
    local before = read("mine.lua")
    package.loaded["libs/libkoreader-lfs"].attributes = function(p)
        return real_open(p) and "file" or nil
    end
    local res = full_disk(function() return B.renamePresetFile(owner(11), "mine.lua", "Other") end)
    package.loaded["libs/libkoreader-lfs"].attributes = function() return "directory" end
    assert(res == nil, "reported success")
    assert(read("mine.lua") == before, "the preset is gone")
end)

test("a save that fails leaves the old preset whole", function()
    local before = read("mine.lua")
    local res = full_disk(function() return B.updatePresetFile(owner(12), "mine.lua", "Mine") end)
    assert(res == false, "reported success")
    assert(read("mine.lua") == before, "the old preset was touched")
    assert(read("mine.lua.tmp") == nil, "left its temporary file behind")
end)

local function book()
    local b
    b = setmetatable({
        ui = {}, _top_paint_rect = {},
        settings = { isTrue = function() return true end, flush = function() end },
        autosaveActivePreset = function() end,
    }, { __index = Bookends })
    top_widget = b.ui
    return b
end

test("the minute tick repaints without scheduling a save", function()
    local b = book()
    b:markOverlayDirty()
    assert(b._repaint_scheduled, "no repaint")
    assert(#queue == 0, "a save was scheduled")
end)

test("nor does it before the first paint, or put off one already waiting", function()
    local b = book()
    b._top_paint_rect = nil
    b:markOverlayDirty()
    assert(#queue == 0, "a save was scheduled")
    b:markDirty()
    local waiting = b._pending_autosave
    b._top_paint_rect = {}
    b:markOverlayDirty()
    assert(#queue == 1 and queue[1] == waiting, "the waiting save was moved or dropped")
end)

test("a real change still schedules one", function()
    local b = book()
    b:markDirty()
    assert(#queue == 1 and b._pending_autosave)
end)

test("opening a book re-applies the preset without scheduling a save", function()
    local b = book()
    b.getActivePresetFilename = function() return "mine.lua" end
    b.presetDir = function() return dir end
    b.applyPresetFile = function(self) self:markDirty() return true end
    package.loaded["libs/libkoreader-lfs"].attributes = function() return "file" end
    b:_reapplyActivePreset()
    package.loaded["libs/libkoreader-lfs"].attributes = function() return "directory" end
    assert(b._repaint_scheduled, "the preset was not applied")
    assert(#queue == 0 and b._pending_autosave == nil, "a save was scheduled")
end)

os.execute("rm -rf '" .. dir .. "'")
print(string.format("%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
