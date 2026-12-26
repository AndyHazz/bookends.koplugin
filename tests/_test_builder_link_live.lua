-- Live drawing while a phone is connected: the page follows the builder, the
-- active preset's file is never touched, and stopping without Send puts the
-- page back.
-- Run: lua tests/_test_builder_link_live.lua   (from the plugin folder)

package.path = "./?.lua;" .. package.path
package.loaded["bookends_i18n"] = { gettext = function(t) return t end }
package.loaded["ffi/util"] = { template = function(t, a) return (t:gsub("%%1", tostring(a))) end }
package.loaded["logger"] = { warn = function() end }

local BuilderLink = require("bookends_builder_link")

local function preset(text) return { positions = { bc = { lines = { text } } } } end

-- Bookends, as far as the link sees it: live state, files, and the autosave
-- that writes live state over the active file unless a preview is showing.
local function plugin(active)
    local b = { live = "own", files = { own = "own" }, active = active, dirty = 0 }
    b.validatePreset = function(d) if d.bad then return nil, "bad" end return d end
    function b:buildPreset() return preset(self.live) end
    function b:loadPreset(p)
        local text = p.positions.bc.lines[1]
        if text == "BOOM" then self.live = "half"; error("boom") end
        self.live = text
    end
    function b:autosaveActivePreset()
        if self._previewing or not self.active then return end
        self.files[self.active] = self.live
    end
    function b:getActivePresetFilename() return self.active end
    function b:readPresetFiles()
        local out = {}
        for f in pairs(self.files) do out[#out + 1] = { filename = f, name = f } end
        return out
    end
    function b:writePresetFile(name, d) self.files[name] = d.positions.bc.lines[1]; return name end
    function b:updatePresetFile(f, _name, d) self.files[f] = d.positions.bc.lines[1]; return true end
    function b:deletePresetFile(f) self.files[f] = nil end
    function b:applyManualPresetFile(f)
        local ok, err = pcall(self.loadPreset, self, preset(self.files[f]))
        if ok then self.active = f end
        return ok, err
    end
    function b:markDirty() self.dirty = self.dirty + 1 end
    return b
end

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1 else fail = fail + 1; print("FAIL  " .. name .. ": " .. tostring(err)) end
end
local function eq(got, want, what)
    if got ~= want then error((what or "") .. " got " .. tostring(got) .. ", wanted " .. tostring(want), 2) end
end

test("a change is on the page and not in the file", function()
    local b, s = plugin("own"), {}
    eq(BuilderLink.preview(b, s, preset("one")), true)
    eq(b.live, "one"); b:autosaveActivePreset(); eq(b.files.own, "own", "file")
end)

test("a tweak not yet saved is saved before the first change", function()
    local b, s = plugin("own"), {}
    b.live = "tweaked"
    BuilderLink.preview(b, s, preset("one"))
    eq(b.files.own, "tweaked")
end)

test("stopping without Send puts the page back", function()
    local b, s = plugin("own"), {}
    BuilderLink.preview(b, s, preset("one")); BuilderLink.preview(b, s, preset("two"))
    BuilderLink.endPreview(b, s)
    eq(b.live, "own"); b:autosaveActivePreset(); eq(b.files.own, "own", "file")
    assert(not b._previewing, "autosave still off")
end)

test("stopping with nothing changed does nothing", function()
    local b, s = plugin("own"), {}
    BuilderLink.endPreview(b, s)
    eq(b.live, "own"); eq(b.dirty, 0)
end)

test("Send keeps it, and a later change goes back to what was sent", function()
    local b, s = plugin("own"), {}
    BuilderLink.preview(b, s, preset("one"))
    local d = preset("sent"); d.name = "Mine"
    assert(BuilderLink.install(b, s, d))
    eq(b.active, "Mine"); assert(not b._previewing, "autosave still off")
    BuilderLink.endPreview(b, s); eq(b.live, "sent", "after stop")
    BuilderLink.preview(b, s, preset("three")); eq(b.live, "three")
    BuilderLink.endPreview(b, s); eq(b.live, "sent", "after a later change")
    eq(b.files.own, "own", "the first preset"); eq(b.files.Mine, "sent", "the sent one")
end)

test("a preset that won't load leaves the last good one showing", function()
    local b, s = plugin("own"), {}
    BuilderLink.preview(b, s, preset("one"))
    local ok = BuilderLink.preview(b, s, preset("BOOM"))
    eq(ok, nil); eq(b.live, "one")
    BuilderLink.endPreview(b, s); eq(b.live, "own")
end)

test("the first one failing leaves the page as it was", function()
    local b, s = plugin("own"), {}
    eq(BuilderLink.preview(b, s, preset("BOOM")), nil); eq(b.live, "own")
end)

test("a Send that won't load, with no active preset, puts the page back", function()
    local b, s = plugin(nil), {}
    BuilderLink.preview(b, s, preset("one"))
    local ok = BuilderLink.install(b, s, preset("BOOM"))
    eq(ok, nil); eq(b.live, "own"); assert(not b._previewing)
end)

test("the builder asking for the preset gets the saved one, and the page shows it", function()
    local b, s = plugin("own"), {}
    BuilderLink.preview(b, s, preset("one"))
    local _st, _ct, body = BuilderLink._routes(b, s)["GET /preset"].handler({})
    assert(body:find('"own"', 1, true) and not body:find('"one"', 1, true), body)
    eq(b.live, "own")
end)

test("an invalid preset, or one with no positions, is refused", function()
    local b, s = plugin("own"), {}
    eq(BuilderLink.preview(b, s, { bad = true, positions = {} }), nil)
    eq(BuilderLink.preview(b, s, {}), nil)
    eq(b.live, "own"); assert(not b._previewing)
end)

print(("%d passed, %d failed"):format(pass, fail))
if fail > 0 then os.exit(1) end
