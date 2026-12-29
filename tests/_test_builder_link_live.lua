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
        for f in pairs(self.files) do out[#out + 1] = { filename = f, name = f, preset = preset(self.files[f]) } end
        return out
    end
    function b:writePresetFile(name, d) self.files[name] = d.positions.bc.lines[1]; return name end
    function b:updatePresetFile(f, _name, d) self.files[f] = d.positions.bc.lines[1]; return true end
    function b:deletePresetFile(f) self.files[f] = nil end
    function b:applyPresetFile(f)
        local ok, err = pcall(self.loadPreset, self, preset(self.files[f]))
        if ok then self.active = f end
        return ok, err
    end
    function b:applyManualPresetFile(f)
        local ok, err = self:applyPresetFile(f)
        if ok then self.manual = f end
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

local function send(b, s, text, name, replaces)
    local d = preset(text); d.name, d.replaces = name, replaces
    local ok, res = BuilderLink.install(b, s, d)
    return ok, res, d
end
local function count(b) local n = 0; for _f in pairs(b.files) do n = n + 1 end return n end

test("Send of the preset that was opened updates it", function()
    local b, s = plugin("own"), {}
    local ok, name, d = send(b, s, "edited", "own", "own")
    eq(ok, true); eq(name, "own"); eq(b.files.own, "edited"); eq(count(b), 1, "files"); eq(b.active, "own")
    eq(d.replaces, nil, "the marker is not saved")
    eq(b.manual, nil, "the default preset for other books")
end)

test("and again after pairing afresh, when another preset is in use", function()
    local b = plugin("own"); b.files.other, b.active = "other", "other"
    local _ok, name = send(b, {}, "edited", "own", "own")
    eq(name, "own"); eq(b.files.own, "edited"); eq(b.files.other, "other"); eq(count(b), 2); eq(b.active, "own")
end)

test("a changed name saves a new one and leaves the first alone", function()
    local b, s = plugin("own"), {}
    local _ok, name = send(b, s, "edited", "New", "own")
    eq(name, "New"); eq(b.files.own, "own"); eq(b.files.New, "edited"); eq(b.active, "New")
    _ok, name = send(b, s, "again", "New", "New")
    eq(name, "New"); eq(b.files.New, "again"); eq(count(b), 2)
end)

test("a preset from elsewhere never replaces one of the same name", function()
    local b, s = plugin("own"), {}
    local _ok, name = send(b, s, "gallery", "own", nil)
    eq(name, "own (2)"); eq(b.files.own, "own")
    _ok, name = send(b, s, "gallery 2", "own (2)", "own (2)")
    eq(name, "own (2)"); eq(count(b), 2)
end)

test("nor one that was sent earlier in the same pairing", function()
    local b, s = plugin("own"), {}
    send(b, s, "edited", "own", "own")
    local _ok, name = send(b, s, "gallery", "own", nil)
    eq(name, "own (2)"); eq(b.files.own, "edited")
end)

test("one that was deleted since is saved again", function()
    local b = plugin("own"); b.files.gone = nil
    local _ok, name = send(b, {}, "x", "gone", "gone")
    eq(name, "gone"); eq(b.files.gone, "x")
end)

test("an update that won't load puts the old preset back in its file", function()
    local b, s = plugin("own"), {}
    eq((send(b, s, "BOOM", "own", "own")), nil)
    eq(b.files.own, "own"); eq(b.live, "own"); eq(b.active, "own"); eq(b.manual, nil)
end)

test("an invalid preset, or one with no positions, is refused", function()
    local b, s = plugin("own"), {}
    eq(BuilderLink.preview(b, s, { bad = true, positions = {} }), nil)
    eq(BuilderLink.preview(b, s, {}), nil)
    eq(b.live, "own"); assert(not b._previewing)
end)

-- The page background: the same rules, for a setting instead of a preset.
local files, removed = {}, {}
package.loaded["libs/libkoreader-lfs"] = { attributes = function(path, what)
    local size = files[path:match("[^/]+$")]
    if not size then return nil end
    return what == "size" and size or "file"
end }
package.loaded["datastorage"] = { getFullDataDir = function() return "/x" end, getDataDir = function() return "/x" end,
    getSettingsDir = function() return "/x/settings" end }
local PB = require("bookends_page_background")
local real_remove, real_rename = os.remove, os.rename
os.remove = function(path) local n = path:match("[^/]+$"); removed[n] = true; files[n] = nil; return true end
os.rename = function(from, to) files[to:match("[^/]+$")] = files[from:match("[^/]+$")]; return true end

local function paged(saved)
    files, removed = { ["a.png"] = 1, ["b.png"] = 2 }, {}
    local store = saved
    local b = plugin("own")
    b.redraws = 0
    b.settings = { readSetting = function(_s, k) return store[k] end, saveSetting = function(_s, k, v) store[k] = v end,
        delSetting = function(_s, k) store[k] = nil end, isTrue = function() return true end }
    local ui = { rolling = true, view = { drawPageView = function() end, drawScrollView = function() end } }
    b.ui = ui
    b.page_background = PB.attach(b)
    function b:_pageBackgroundChanged() self.redraws = self.redraws + 1; self.page_background:changed() end
    local function shown(k) return b.page_background:reader()(k) end
    return b, store, shown
end
local function route(b, s, name, data)
    BuilderLink._decode = function() return data end
    local st = BuilderLink._routes(b, s)[name].handler({ body = "x" })
    return st
end

test("a background change is on the page and not in the settings", function()
    local b, store, shown = paged{ page_bg_image = "a.png", page_bg_contrast = 10 }
    eq(route(b, {}, "POST /background/preview", { image = "b.png", page_bg_brightness = 40, page_bg_scaling = "tile" }), 200)
    eq(shown("page_bg_image"), "b.png"); eq(shown("page_bg_brightness"), 40); eq(shown("page_bg_scaling"), "tile")
    eq(shown("page_bg_contrast"), 10, "what was not sent"); eq(b.redraws, 1)
    eq(store.page_bg_image, "a.png"); eq(store.page_bg_brightness, nil); eq(store.page_bg_scaling, nil)
end)

test("no image can be tried too, and stopping brings the saved one back", function()
    local b, store, shown = paged{ page_bg_image = "a.png" }
    route(b, {}, "POST /background/preview", { none = true })
    eq(shown("page_bg_image"), nil); eq(b.page_background:isOn(), false)
    BuilderLink.endBackground(b, {})
    eq(shown("page_bg_image"), "a.png"); eq(b.page_background:isOn(), true); eq(store.page_bg_image, "a.png"); eq(b.redraws, 2)
    BuilderLink.endBackground(b, {}); eq(b.redraws, 2, "nothing left to undo")
end)

test("Send saves it, and stopping keeps it", function()
    local b, store, shown = paged{ page_bg_image = "a.png" }
    local s = {}
    route(b, s, "POST /background/preview", { image = "b.png" })
    eq(route(b, s, "POST /background", { image = "b.png", page_bg_brightness = 20 }), 200)
    BuilderLink.endBackground(b, s)
    eq(store.page_bg_image, "b.png"); eq(store.page_bg_brightness, 20); eq(shown("page_bg_image"), "b.png")
end)

test("a setting the website doesn't know about survives a preview and a Send", function()
    local b, store, shown = paged{ page_bg_image = "a.png", page_bg_quality = "high" }
    local s = {}
    route(b, s, "POST /background/preview", { image = "b.png" }); eq(shown("page_bg_quality"), "high")
    route(b, s, "POST /background", { image = "b.png" }); eq(store.page_bg_quality, "high")
end)

test("in a book with its own image, the phone changes that one", function()
    local b, store, shown = paged{ page_bg_image = "a.png" }
    local book = {}
    b.ui.doc_settings = { readSetting = function(_s, k) return book[k] end, saveSetting = function(_s, k, v) book[k] = v end,
        delSetting = function(_s, k) book[k] = nil end }
    PB.setOwn(b, true); PB.setImage(b, "b.png")
    eq(BuilderLink.backgroundState(b).image, "b.png")
    local s = { uploads = { ["b.png"] = true } }
    route(b, s, "POST /background/preview", { page_bg_brightness = 5 }); eq(shown("page_bg_image"), "b.png")
    BuilderLink.endBackground(b, s); eq(removed["b.png"], nil, "in use by this book")
    s.uploads = { ["a.png"] = true }
    BuilderLink.endBackground(b, s); eq(removed["a.png"], nil, "in use by the others")
    files["c.png"] = 3
    route(b, s, "POST /background", { image = "c.png" })
    eq(shown("page_bg_image"), "c.png"); eq(store.page_bg_image, "a.png")
    route(b, s, "POST /background", { none = true })
    eq(shown("page_bg_image"), nil); eq(store.page_bg_image, "a.png")
end)

test("an image that isn't there leaves the page alone", function()
    local b, _store, shown = paged{ page_bg_image = "a.png" }
    eq(route(b, {}, "POST /background/preview", { image = "../../x.png" }), 422)
    eq(route(b, {}, "POST /background/preview", { image = "gone.png" }), 422)
    eq(shown("page_bg_image"), "a.png"); eq(b.redraws, 0)
end)

test("an upload never sent is deleted, one that was sent or already there is not", function()
    local b = paged{ page_bg_image = "a.png" }
    local s = { uploads = { ["mine.png"] = true, ["sent.png"] = true } }
    files["mine.png"], files["sent.png"] = 5, 6
    route(b, s, "POST /background", { image = "sent.png" })
    route(b, s, "POST /background", { image = "b.png" })
    BuilderLink.endBackground(b, s)
    eq(removed["mine.png"], true); eq(removed["sent.png"], nil); eq(removed["b.png"], nil); eq(removed["a.png"], nil)
end)

test("a book with no page background: nothing to draw, nothing breaks", function()
    local b = paged{ page_bg_image = "a.png" }; b.page_background = nil
    eq(route(b, {}, "POST /background/preview", { image = "b.png" }), 200)
    BuilderLink.endBackground(b, {})
end)
os.remove, os.rename = real_remove, real_rename

print(("%d passed, %d failed"):format(pass, fail))
if fail > 0 then os.exit(1) end
