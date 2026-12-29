-- Build a preset on a phone or computer and send it here.
--
-- A tap starts a small web server on the local network (bookends_web_server)
-- and shows its address, a QR code of it and a pairing code. The page the
-- server gives out is only a shell: it frames the preset builder on the docs
-- site and passes messages between that frame and this device. A plain-http
-- page may frame an https one, and the shell talks to the device from the
-- device's own origin, so no browser rule about mixed content or private
-- networks is in the way. (The other way round, the https builder framing or
-- calling the device, is blocked.)
--
-- The e-reader itself makes no request: the phone fetches the builder. The
-- pairing code stays in the shell page (URL fragment, then a request header)
-- and is never given to the frame. A preset arrives as JSON, never as Lua, so
-- nothing from the network is run: it is checked, turned into a table, and
-- written with the plugin's own serialiser.
--
-- The session ends with its screen: Stop, a tap outside, Back, suspend, ten
-- minutes without a request, or five wrong codes.
--
--   BuilderLink.start(bookends)   from a tap only
--   BuilderLink.stop()

local _ = require("bookends_i18n").gettext

local BuilderLink = {}

BuilderLink.BUILDER_URL = "https://andyhazz.github.io/bookends-docs/presets/builder/"
BuilderLink.PORTS = { 8775, 8776, 8777, 8778, 8779 }
BuilderLink.IDLE = 600
BuilderLink.MAX_BODY = 256 * 1024
BuilderLink.MAX_DEPTH = 12
BuilderLink.MAX_NODES = 20000
BuilderLink.MAX_STRING = 4000
BuilderLink.MAX_NAME = 60

-- Seams for tests and the desktop check.
BuilderLink._ip = nil           -- fn() -> address
BuilderLink._now = nil
BuilderLink._execute = nil
BuilderLink._decode = nil       -- fn(text) -> value (JSON)

local session = nil

local function T(...) return require("ffi/util").template(...) end
local function UI() return require("ui/uimanager") end
local function now() return (BuilderLink._now or os.time)() end
local function logWarn(...)
    local ok, logger = pcall(require, "logger")
    if ok and type(logger) == "table" and logger.warn then logger.warn("Bookends builder link:", ...) end
end

local function builderUrl()
    return BuilderLink._builder_url or os.getenv("BOOKENDS_BUILDER_URL") or BuilderLink.BUILDER_URL
end

-- JSON ---------------------------------------------------------------------

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
    ["<"] = "\\u003c" }

local function jsonString(s)
    return '"' .. s:gsub('[%c"\\<]', function(c)
        return ESCAPES[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

-- toJson(v): a table whose keys are exactly 1..n becomes an array; any other
-- table an object, its number keys written as strings (a preset's per-line
-- tables are sparse: { [2] = "bold" }). "<" is escaped, so the text is safe
-- inside a <script> block too. Functions, userdata and the like are left out.
function BuilderLink.toJson(v, depth)
    depth = depth or 0
    local tv = type(v)
    if tv == "string" then return jsonString(v) end
    if tv == "boolean" then return v and "true" or "false" end
    if tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "null" end
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
        return string.format("%.14g", v)
    end
    if tv ~= "table" or depth > BuilderLink.MAX_DEPTH then return "null" end
    local n, count = #v, 0
    for _k in pairs(v) do count = count + 1 end
    local out = {}
    if count > 0 and count == n then
        for i = 1, n do out[i] = BuilderLink.toJson(v[i], depth + 1) end
        return "[" .. table.concat(out, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do
        if type(k) == "string" or type(k) == "number" then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _i, k in ipairs(keys) do
        local tk = type(v[k])
        if tk == "string" or tk == "number" or tk == "boolean" or tk == "table" then
            local key = type(k) == "number" and string.format("%d", k) or k
            out[#out + 1] = jsonString(key) .. ":" .. BuilderLink.toJson(v[k], depth + 1)
        end
    end
    return "{" .. table.concat(out, ",") .. "}"
end

local function decode(text)
    if BuilderLink._decode then return BuilderLink._decode(text) end
    return require("rapidjson").decode(text)
end

-- plain(v): a copy holding only tables, strings, numbers and booleans.
-- Whole-number string keys ("2") become numbers, as the preset files have
-- them. nil, err when it is too deep, too big, or holds an over-long string.
local function plain(v, depth, budget)
    local tv = type(v)
    if tv == "boolean" then return v end
    if tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return nil end
        return v
    end
    if tv == "string" then
        if #v > BuilderLink.MAX_STRING then return nil, "a text is too long" end
        return v
    end
    if tv ~= "table" then return nil end   -- JSON null and anything else: left out
    if depth > BuilderLink.MAX_DEPTH then return nil, "nested too deep" end
    local out = {}
    for k, item in pairs(v) do
        budget.n = budget.n + 1
        if budget.n > BuilderLink.MAX_NODES then return nil, "too big" end
        local key
        if type(k) == "number" then
            if k == math.floor(k) and k >= 1 and k <= 9999 then key = k end
        elseif type(k) == "string" then
            if k:match("^[1-9]%d?%d?%d?$") then key = tonumber(k)
            elseif #k <= 64 and k:match("^[%a_][%w_]*$") then key = k end
        end
        if key ~= nil then
            local val, err = plain(item, depth + 1, budget)
            if err then return nil, err end
            out[key] = val
        end
    end
    return out
end

-- fromJson(text) -> a plain table, or nil, reason.
function BuilderLink.fromJson(text)
    if type(text) ~= "string" or text == "" then return nil, "empty" end
    local ok, v = pcall(decode, text)
    if not ok or type(v) ~= "table" then return nil, "not JSON" end
    local out, err = plain(v, 0, { n = 0 })
    if type(out) ~= "table" then return nil, err or "not a preset" end
    return out
end

-- A preset's name ends up in a Lua comment at the top of its file and in
-- menus: one line, no control characters, a sensible length.
function BuilderLink.cleanName(name)
    if type(name) ~= "string" then return nil end
    name = name:gsub("%c", " "):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    if #name > BuilderLink.MAX_NAME then
        name = name:sub(1, BuilderLink.MAX_NAME):gsub("[\128-\191]*$", ""):gsub("[\192-\255]$", "")
    end
    if name == "" then return nil end
    return name
end

-- Receiving ------------------------------------------------------------------

local function reply(status, t)
    return status, "application/json; charset=utf-8", BuilderLink.toJson(t)
end

local function nameTaken(bookends, name, except_filename)
    for _i, p in ipairs(bookends:readPresetFiles()) do
        if p.name == name and p.filename ~= except_filename then return true end
    end
    return false
end

-- Live drawing ---------------------------------------------------------------
-- While a phone or computer is connected the page follows the builder. Nothing
-- is saved: _previewing holds the autosave off, as the preset library's own
-- previews do, and s.original is what the page goes back to.

-- endPreview(bookends, s): back to the page as it was before the first change
-- not sent. Nothing to do when there is none.
function BuilderLink.endPreview(bookends, s)
    local original = s.original
    if not original then return end
    s.original, s.drawn = nil, nil
    bookends._previewing = false
    local ok, err = pcall(bookends.loadPreset, bookends, original)
    if not ok then logWarn("could not put the page back:", err) end
    pcall(bookends.markDirty, bookends)
end

-- preview(bookends, s, data) -> true | nil, message. One that would not load
-- leaves the last good one on the page.
function BuilderLink.preview(bookends, s, data)
    local clean, verr = bookends.validatePreset(data)
    if not clean then return nil, T(_("That preset isn't valid: %1"), tostring(verr)) end
    if type(clean.positions) ~= "table" then
        return nil, _("That preset has no text positions.")
    end
    if not s.original then
        -- A change made in the menus may still be waiting for the autosave.
        pcall(bookends.autosaveActivePreset, bookends)
        s.original = bookends:buildPreset()
    end
    bookends._previewing = true
    local ok, err = pcall(bookends.loadPreset, bookends, clean)
    if not ok then
        logWarn("live change would not load:", err)
        if s.drawn then pcall(bookends.loadPreset, bookends, s.drawn)
        else BuilderLink.endPreview(bookends, s) end
        return nil, _("That preset couldn't be loaded, so it was not kept.")
    end
    s.drawn = bookends:buildPreset()
    return true
end

-- The preset on this device that `replaces` names, the one in use first; or nil.
local function findPreset(bookends, replaces)
    if type(replaces) ~= "string" then return nil end
    local active, found = bookends:getActivePresetFilename(), nil
    for _i, p in ipairs(bookends:readPresetFiles()) do
        if p.name == replaces and (not found or p.filename == active) then found = p end
    end
    return found
end

-- install(bookends, s, data) -> true, name | nil, message. data.replaces is
-- the name of this device's preset it was opened from: sent back under the
-- same name, it updates that one, as editing it here would. Anything else is
-- saved as a new preset, never over one that is here (a taken name gets a
-- number). The builder learns that name from the reply and sends it as
-- replaces next time, so "change, send, look" does not fill the library.
function BuilderLink.install(bookends, s, data)
    local replaces = data.replaces
    data.replaces = nil
    local clean, verr = bookends.validatePreset(data)
    if not clean then return nil, T(_("That preset isn't valid: %1"), tostring(verr)) end
    if type(clean.positions) ~= "table" then
        return nil, _("That preset has no text positions.")
    end
    local name = BuilderLink.cleanName(clean.name) or _("Phone preset")
    if type(clean.description) == "string" then clean.description = clean.description:gsub("%c", " ") end
    if type(clean.author) == "string" then clean.author = clean.author:gsub("%c", " ") end

    local previous = bookends:getActivePresetFilename()
    local filename, created, shown
    local own = findPreset(bookends, replaces)
    if own and BuilderLink.cleanName(own.name) == name then
        if not bookends:updatePresetFile(own.filename, own.name, clean) then
            return nil, _("Couldn't save the preset on this device.")
        end
        filename, shown = own.filename, own.name
    else
        own = nil
        local unique, n = name, 2
        while nameTaken(bookends, unique) do
            unique = name .. " (" .. n .. ")"
            n = n + 1
        end
        filename = bookends:writePresetFile(unique, clean)
        if not filename then return nil, _("Couldn't save the preset on this device.") end
        created = true
        shown = unique
    end

    bookends._previewing = false
    -- The preset already in use stays in use: a file type's rule may have
    -- chosen it, and it must not become the default for every book.
    local apply = filename == previous and bookends.applyPresetFile or bookends.applyManualPresetFile
    local ok, aerr = apply(bookends, filename)
    if not ok then
        logWarn("received preset would not load:", aerr)
        if created then pcall(bookends.deletePresetFile, bookends, filename) end
        if own then pcall(bookends.updatePresetFile, bookends, filename, own.name, own.preset) end
        BuilderLink.endPreview(bookends, s)
        if previous then pcall(bookends.applyPresetFile, bookends, previous) end
        return nil, _("That preset couldn't be loaded, so it was not kept.")
    end
    s.original, s.drawn = nil, nil
    pcall(bookends.markDirty, bookends)
    return true, shown
end

-- current(bookends) -> what the page shows now, as a preset table with the
-- active preset's name, description and author.
function BuilderLink.current(bookends)
    local preset = bookends:buildPreset()
    local active = bookends:getActivePresetFilename()
    if active then
        for _i, p in ipairs(bookends:readPresetFiles()) do
            if p.filename == active then
                preset.name = p.name
                if type(p.preset) == "table" then
                    preset.description = p.preset.description
                    preset.author = p.preset.author
                end
            end
        end
    end
    return preset
end

-- Page backgrounds ---------------------------------------------------------------
-- A page background is a setting of this device, not part of a preset, so it
-- has routes of its own. They answer only where the plugin has the feature.

BuilderLink.MAX_IMAGE = 8 * 1024 * 1024
local LEVEL_KEYS = { "page_bg_brightness", "page_bg_contrast", "page_bg_night_brightness", "page_bg_night_contrast" }

local function backgrounds()
    local ok, P = pcall(require, "bookends_page_background")
    if ok and type(P) == "table" and P.CHOICES and P.dir then return P end
    return nil
end

-- What the first bytes say the file is, or nil: only real images are kept.
function BuilderLink.imageType(head)
    if type(head) ~= "string" then return nil end
    if head:sub(1, 8) == "\137PNG\r\n\26\n" then return "image/png" end
    if head:sub(1, 3) == "\255\216\255" then return "image/jpeg" end
    if head:sub(1, 4) == "GIF8" then return "image/gif" end
    if head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then return "image/webp" end
    if head:sub(1, 2) == "BM" then return "image/bmp" end
    return nil
end

-- A file name from the phone (percent-encoded in a header): no folders, no
-- control characters, not hidden, an image extension, a sensible length.
function BuilderLink.cleanFileName(raw, P)
    if type(raw) ~= "string" or raw == "" or #raw > 600 then return nil end
    local name = raw:gsub("%%(%x%x)", function(hx) return string.char(tonumber(hx, 16)) end)
    name = name:gsub("%c", ""):gsub("^.*[/\\]", ""):gsub("^%.+", "")
    if #name > 100 then
        local stem, ext = name:match("^(.+)(%.[^.]+)$")
        if not stem then return nil end
        name = stem:sub(1, 100 - #ext):gsub("[\128-\191]*$", ""):gsub("[\192-\255]$", "") .. ext
    end
    if name == "" or not P.split(name) then return nil end
    return name
end

function BuilderLink.backgroundState(bookends)
    local P = backgrounds()
    if not P then return { ok = true, available = false } end
    local read = P.saved(bookends)
    local out = { ok = true, available = true, settings = {}, images = {}, max = BuilderLink.MAX_IMAGE }
    for key in pairs(P.CHOICES) do out.settings[key] = P.choice(read, key) end
    for _i, k in ipairs(LEVEL_KEYS) do out.settings[k] = P.level(read, k) end
    local name = read(P.KEY_IMAGE)
    if type(name) == "string" then
        out.image = P.basename(name)
        if P.isPath(name) then out.elsewhere = true end
    end
    for _i, e in ipairs(P.list()) do out.images[#out.images + 1] = e.file end
    return out
end

-- The image and settings in use on the page now: the ones being tried out, or
-- the saved ones.
local function backgroundReader(bookends)
    local bg = bookends.page_background
    if bg and bg.reader then return bg:reader() end
    return function(k) return bookends.settings:readSetting(k) end
end

local function knownImage(P, name)
    local lfs = require("libs/libkoreader-lfs")
    return not name:find("[/\\%c]") and P.split(name) ~= nil
        and lfs.attributes(P.dir() .. "/" .. name, "mode") == "file"
end

-- tryBackground(bookends, data) -> true | nil, message. As applyBackground, on
-- the page only: nothing is saved.
function BuilderLink.tryBackground(bookends, data)
    local P = backgrounds()
    if not P then return nil, _("This version of Bookends has no page backgrounds.") end
    local bg = bookends.page_background
    if not (bg and bg.setTrial) then return true end   -- a PDF: nothing to draw behind
    local saved = P.saved(bookends)
    local trial = { [P.KEY_IMAGE] = saved(P.KEY_IMAGE) }
    if data.none == true then
        trial[P.KEY_IMAGE] = nil
    elseif type(data.image) == "string" then
        if not knownImage(P, data.image) then
            return nil, _("That image isn't in this device's backgrounds folder.")
        end
        trial[P.KEY_IMAGE] = data.image
    end
    local function pick(k) if data[k] ~= nil then return data[k] end return saved(k) end
    for key in pairs(P.CHOICES) do trial[key] = P.choice(pick, key) end
    for _i, k in ipairs(LEVEL_KEYS) do trial[k] = P.level(pick, k) end
    bg:setTrial(trial)
    pcall(bookends._pageBackgroundChanged, bookends)
    return true
end

-- endBackground(bookends, s): back to the saved background, and uploaded
-- images that were never sent are deleted.
function BuilderLink.endBackground(bookends, s)
    local bg = bookends.page_background
    if bg and bg.trial then
        bg:setTrial(nil)
        pcall(bookends._pageBackgroundChanged, bookends)
    end
    local P = s.uploads and backgrounds()
    if P then
        -- The one for all books stays too, when this book has its own.
        local in_use, shared = P.image(bookends), bookends.settings:readSetting(P.KEY_IMAGE)
        for name in pairs(s.uploads) do
            if name ~= in_use and name ~= shared then os.remove(P.dir() .. "/" .. name) end
        end
        s.uploads = nil
    end
end

-- applyBackground(bookends, data) -> true | nil, message. data: none = true
-- for no image, or image = a file in the backgrounds folder; any of the
-- choice and level settings. Anything not understood is left as it was.
function BuilderLink.applyBackground(bookends, data)
    local P = backgrounds()
    if not P then return nil, _("This version of Bookends has no page backgrounds.") end
    local settings = bookends.settings
    if data.none == true then
        P.setImage(bookends, nil)
    elseif type(data.image) == "string" then
        if not knownImage(P, data.image) then
            return nil, _("That image isn't in this device's backgrounds folder.")
        end
        P.setImage(bookends, data.image)
    end
    for key, spec in pairs(P.CHOICES) do
        for _i, allowed in ipairs(spec) do
            if data[key] == allowed then settings:saveSetting(key, allowed) end
        end
    end
    for _i, k in ipairs(LEVEL_KEYS) do
        if type(data[k]) == "number" then
            local v = P.level(function() return data[k] end, k)
            if v == 0 then settings:delSetting(k) else settings:saveSetting(k, v) end
        end
    end
    if bookends.page_background and bookends.page_background.setTrial then
        bookends.page_background:setTrial(nil)
    end
    if bookends._pageBackgroundChanged then pcall(bookends._pageBackgroundChanged, bookends) end
    return true
end

local function readHead(path, n)
    local f = io.open(path, "rb")
    if not f then return nil end
    local head = f:read(n)
    f:close()
    return head
end

-- keepUpload(part, name) -> the name it was kept under | nil, message. A
-- file of the same name and size is taken to be the same image and replaced;
-- a different one is never overwritten: the new image gets a number.
function BuilderLink.keepUpload(part, name)
    local P = backgrounds()
    if not P then return nil, _("This version of Bookends has no page backgrounds.") end
    local lfs = require("libs/libkoreader-lfs")
    if not BuilderLink.imageType(readHead(part, 16)) then
        os.remove(part)
        return nil, _("That file isn't an image this device can show.")
    end
    local dir, size = P.dir(), lfs.attributes(part, "size")
    local stem, ext = name:match("^(.+)(%.[^.]+)$")
    local final, n = name, 2
    while lfs.attributes(dir .. "/" .. final, "mode") and lfs.attributes(dir .. "/" .. final, "size") ~= size do
        final = stem .. " (" .. n .. ")" .. ext
        n = n + 1
    end
    local is_new = not lfs.attributes(dir .. "/" .. final, "mode")
    if not os.rename(part, dir .. "/" .. final) then
        os.remove(part)
        return nil, _("Couldn't save the image on this device.")
    end
    return final, is_new
end

-- The shell page ---------------------------------------------------------------

local function originOf(url)
    return url:match("^(https?://[^/]+)") or "https://andyhazz.github.io"
end

function BuilderLink.csp()
    return "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
        .. "connect-src 'self'; frame-src " .. originOf(builderUrl())
end

local PAGE = [[<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Bookends</title>
<style>
html,body{margin:0;height:100%;font:16px/1.4 system-ui,sans-serif;background:#f6f4ef;color:#1c1b19}
body{display:flex;flex-direction:column}
#bar{display:none;padding:.6rem .9rem;background:#1c1b19;color:#f6f4ef}
#bar.on{display:block}
#bar form{display:flex;gap:.5rem;margin-top:.4rem}
#bar input{font:inherit;width:6em;padding:.3rem .5rem;border:0;border-radius:4px}
#bar button{font:inherit;padding:.3rem .8rem;border:0;border-radius:4px;background:#f6f4ef;color:#1c1b19}
#bar a{color:inherit}
iframe{flex:1;width:100%;border:0}
</style></head><body>
<div id="bar" role="status"><span id="msg"></span>
<form id="ask" hidden><input id="code" inputmode="numeric" autocomplete="off" maxlength="8" aria-label="Code"><button id="go"></button></form></div>
<iframe id="f" title="Bookends preset builder" allow="clipboard-write"></iframe>
<script id="s" type="application/json">__DATA__</script>
<script>
(function () {
  var D = JSON.parse(document.getElementById('s').textContent), S = D.strings;
  var frame = document.getElementById('f'), bar = document.getElementById('bar'), msg = document.getElementById('msg');
  var ask = document.getElementById('ask'), input = document.getElementById('code');
  var origin = D.origin, ready = false, code = '';
  document.getElementById('go').textContent = S.go;

  // The fragment is "#<code>" or "#<code>&p=<preset>": a preset brought over
  // from the builder opened on its own (base64url of its JSON).
  var carried = null;
  function readHash() {
    var parts = location.hash.replace(/^#/, '').split('&'), c = '';
    try { c = decodeURIComponent(parts[0] || ''); } catch (e) {}
    c = c.replace(/\D/g, '').slice(0, 8);
    if (c) code = c;
    for (var i = 1; i < parts.length; i++) {
      if (parts[i].slice(0, 2) !== 'p=') continue;
      try {
        var b = atob(parts[i].slice(2).replace(/-/g, '+').replace(/_/g, '/'));
        var p = JSON.parse(decodeURIComponent(escape(b)));
        if (p && typeof p === 'object') carried = p;
      } catch (e) {}
      try { history.replaceState(null, '', location.pathname + (c ? '#' + c : '')); } catch (e) {}
    }
    return code;
  }
  function note(text, wantCode) {
    msg.textContent = text || '';
    ask.hidden = !wantCode;
    bar.className = text ? 'on' : '';
  }
  function post(m) { if (frame.contentWindow) frame.contentWindow.postMessage(m, origin); }
  // Tells the builder whether the e-reader answers, so it can say how to
  // connect again when it does not.
  var state = null;
  function tell(connected, reason) {
    var key = connected + '|' + (reason || '');
    if (key === state) return;
    state = key;
    post({ bookends: 'state', connected: connected, reason: reason || null });
  }
  // The e-reader serves one request at a time and turns away a second (503),
  // so they wait here: a Send pressed while a change is being drawn was lost.
  var line = Promise.resolve();
  function call(method, path, body, name, raw) {
    var done = line.then(function () { return request(method, path, body, name, raw); });
    line = done.then(function () {}, function () {});
    return done;
  }
  function request(method, path, body, name, raw) {
    if (!code) { note(S.need, true); tell(false, 'code'); return Promise.resolve({ ok: false, error: S.need }); }
    var head = { 'X-Bookends-Code': code };
    if (name) head['X-Bookends-Name'] = encodeURIComponent(name);
    // An e-reader that has stopped listening, or is asleep, may not answer at
    // all (a Kindle's firewall drops the request), so waiting has an end.
    var quit = new AbortController(), timer = setTimeout(function () { quit.abort(); }, raw || method === 'PUT' ? 60000 : 10000);
    return fetch(path, { method: method, headers: head, body: body, cache: 'no-store', signal: quit.signal })
      .then(function (r) {
        if (!raw) clearTimeout(timer);
        if (r.status === 403) {
          code = '';
          try { history.replaceState(null, '', location.pathname); } catch (e) {}
          note(S.wrong, true); tell(false, 'code');
          return { ok: false, error: S.wrong };
        }
        if (msg.textContent === S.gone || msg.textContent === S.wrong || msg.textContent === S.need) note('');
        tell(true);
        if (raw) return r.ok ? r.arrayBuffer().then(function (b) { return { ok: true, bytes: b, type: r.headers.get('Content-Type') }; }) : { ok: false };
        return r.json().then(function (j) { return j; }, function () { return { ok: false, error: S.failed }; });
      }, function () { note(S.gone, true); tell(false, 'gone'); return { ok: false, error: S.gone }; });
  }
  function ping() { return call('GET', '/ping'); }

  ask.addEventListener('submit', function (e) {
    e.preventDefault();
    code = input.value.replace(/\D/g, '');
    input.value = '';
    if (code) { note(''); ping(); }
  });
  window.addEventListener('hashchange', function () { if (readHash()) { note(''); ping(); } });
  document.addEventListener('visibilitychange', function () { if (!document.hidden && ready) ping(); });

  window.addEventListener('message', function (e) {
    if (e.origin !== origin || e.source !== frame.contentWindow) return;
    var m = e.data;
    if (!m || typeof m !== 'object') return;
    if (m.bookends === 'ready') {
      ready = true;
      if (msg.textContent === S.slow) note('');
      post({ bookends: 'hello', version: 1, preset: carried, session: D.session, live: true, bgLive: true });
      carried = null;
      state = null;
      ping();
    } else if (m.bookends === 'active') {
      ping();
    } else if (m.bookends === 'send' && m.preset && typeof m.preset === 'object') {
      call('POST', '/preset', JSON.stringify(m.preset)).then(function (r) { post({ bookends: 'reply', id: m.id, result: r }); });
    } else if (m.bookends === 'preview' && m.preset && typeof m.preset === 'object') {
      call('POST', '/preview', JSON.stringify(m.preset)).then(function (r) { post({ bookends: 'reply', id: m.id, result: r }); });
    } else if (m.bookends === 'bg-get') {
      // the settings, then the image in use (for the preview) when there is one
      call('GET', '/background').then(function (r) {
        if (!r.ok || !r.available || !r.image) return post({ bookends: 'reply', id: m.id, result: r });
        call('GET', '/background/image', null, null, true).then(function (i) {
          if (i.ok) { r.bytes = i.bytes; r.type = i.type; }
          post({ bookends: 'reply', id: m.id, result: r });
        });
      });
    } else if (m.bookends === 'bg-image') {
      call('GET', '/background/image', null, null, true).then(function (i) { post({ bookends: 'reply', id: m.id, result: i }); });
    } else if ((m.bookends === 'bg-send' || m.bookends === 'bg-try') && m.settings && typeof m.settings === 'object') {
      var put = m.file && m.file.bytes
        ? call('PUT', '/background/image', m.file.bytes, String(m.file.name || 'image.png'))
        : Promise.resolve({ ok: true });
      put.then(function (u) {
        if (!u.ok) return post({ bookends: 'reply', id: m.id, result: u });
        if (u.name) m.settings.image = u.name;
        call('POST', m.bookends === 'bg-try' ? '/background/preview' : '/background', JSON.stringify(m.settings)).then(function (r) {
          if (r.ok && u.name) r.name = u.name;
          post({ bookends: 'reply', id: m.id, result: r });
        });
      });
    } else if (m.bookends === 'fetch') {
      call('GET', '/preset').then(function (r) { post({ bookends: 'reply', id: m.id, result: r }); });
    }
  });

  readHash();
  frame.src = D.builder + (D.builder.indexOf('?') < 0 ? '?' : '&') + 'device=1';
  if (!code) note(S.need, true);
  setTimeout(function () { if (!ready && !bar.className) note(S.slow); }, 10000);
})();
</script></body></html>
]]

-- session: tells one pairing from the next, so the builder opens the current
-- preset once for each. Not the code, which stays with this page.
function BuilderLink.pageHtml(session_id)
    local url = builderUrl()
    local data = BuilderLink.toJson({
        builder = url,
        origin = originOf(url),
        session = tostring(session_id or ""),
        strings = {
            go = _("Connect"),
            need = _("Type the code shown on your e-reader."),
            wrong = _("That code wasn't right. Type the code shown on your e-reader."),
            gone = _("Your e-reader has stopped listening. Open Build on a phone or computer there again, then type its new code here."),
            failed = _("Your e-reader gave an answer this page couldn't read."),
            slow = _("The builder is taking a while to load. It needs an internet connection on this phone or computer."),
        },
    })
    -- A function, so "%" in the data is not read as a capture.
    return (PAGE:gsub("__DATA__", function() return data end))
end

local function routes(bookends, s)
    return {
        ["GET /"] = { needs_code = false, any_site = true, handler = function()
            return 200, "text/html; charset=utf-8", BuilderLink.pageHtml(s.id)
        end },
        -- Sent while the builder is being used, so the idle timer counts
        -- time without editing, not time without sending.
        ["GET /ping"] = { needs_code = true, handler = function()
            return reply(200, { ok = true })
        end },
        ["GET /preset"] = { needs_code = true, handler = function()
            -- What is saved, not changes still being tried out: asking for it
            -- is how to start over.
            BuilderLink.endPreview(bookends, s)
            return reply(200, { ok = true, preset = BuilderLink.current(bookends) })
        end },
        ["GET /background"] = { needs_code = true, handler = function()
            BuilderLink.endBackground(bookends, s)   -- what is saved, as for /preset
            return reply(200, BuilderLink.backgroundState(bookends))
        end },
        -- The image in use, so the builder can show it.
        ["GET /background/image"] = { needs_code = true, handler = function()
            local P = backgrounds()
            local name = P and backgroundReader(bookends)(P.KEY_IMAGE)
            if type(name) ~= "string" then return 404 end
            local lfs = require("libs/libkoreader-lfs")
            local path = P.pathOf(name)
            local size = lfs.attributes(path, "size")
            if not size or size > BuilderLink.MAX_IMAGE then return 404 end
            local f = io.open(path, "rb")
            local data = f and f:read("*a")
            if f then f:close() end
            local ctype = BuilderLink.imageType(data and data:sub(1, 16))
            if not ctype then return 404 end
            return 200, ctype, data
        end },
        ["PUT /background/image"] = {
            needs_code = true, to_file = true, max_body = BuilderLink.MAX_IMAGE,
            accept = function(req)
                local P = backgrounds()
                if not P then return reply(404, { ok = false, error = _("This version of Bookends has no page backgrounds.") }) end
                if not BuilderLink.cleanFileName(req.headers["x-bookends-name"], P) then
                    return reply(400, { ok = false, error = _("That file isn't an image this device can show.") })
                end
            end,
            handler = function(req)
                local name = BuilderLink.cleanFileName(req.headers["x-bookends-name"], backgrounds())
                local kept, is_new = BuilderLink.keepUpload(req.body_file, name)
                if not kept then return reply(422, { ok = false, error = is_new }) end
                if is_new then
                    s.uploads = s.uploads or {}
                    s.uploads[kept] = true
                end
                return reply(200, { ok = true, name = kept })
            end,
        },
        -- Every change to it, drawn and not saved.
        ["POST /background/preview"] = { needs_code = true, max_body = 4096, handler = function(req)
            local data = BuilderLink.fromJson(req.body)
            if not data then return reply(400, { ok = false, error = _("That request couldn't be read.") }) end
            local ok, err = BuilderLink.tryBackground(bookends, data)
            if not ok then return reply(422, { ok = false, error = err }) end
            return reply(200, { ok = true })
        end },
        ["POST /background"] = { needs_code = true, max_body = 4096, handler = function(req)
            local data = BuilderLink.fromJson(req.body)
            if not data then return reply(400, { ok = false, error = _("That request couldn't be read.") }) end
            local ok, err = BuilderLink.applyBackground(bookends, data)
            if not ok then return reply(422, { ok = false, error = err }) end
            -- A sent upload is the reader's now, also if another replaces it.
            if s.uploads and type(data.image) == "string" then s.uploads[data.image] = nil end
            s.status = _("Page background changed.")
            return reply(200, { ok = true })
        end },
        -- Every change in the builder, drawn and not saved.
        ["POST /preview"] = { needs_code = true, max_body = BuilderLink.MAX_BODY, handler = function(req)
            local data = BuilderLink.fromJson(req.body)
            if not data then return reply(400, { ok = false, error = _("That preset couldn't be read.") }) end
            local ok, err = BuilderLink.preview(bookends, s, data)
            if not ok then return reply(422, { ok = false, error = err }) end
            return reply(200, { ok = true })
        end },
        ["POST /preset"] = { needs_code = true, max_body = BuilderLink.MAX_BODY, handler = function(req)
            local data, err = BuilderLink.fromJson(req.body)
            if not data then
                logWarn("preset refused:", err)
                return reply(400, { ok = false, error = _("That preset couldn't be read.") })
            end
            local ok, res = BuilderLink.install(bookends, s, data)
            if not ok then return reply(422, { ok = false, error = res }) end
            s.status = T(_("Received “%1”. It is now on the page."), res)
            return reply(200, { ok = true, name = res })
        end },
    }
end

BuilderLink._routes = routes   -- for tests

-- The device screen ----------------------------------------------------------------

-- The address this device uses on its network. Naming a UDP peer picks the
-- outgoing interface; no packet is sent.
function BuilderLink.localIp()
    if BuilderLink._ip then return BuilderLink._ip() end
    local ok, ip = pcall(function()
        local udp = require("socket").udp()
        if not udp then return nil end
        local good = udp:setpeername("192.0.2.1", 9)
        local addr = good and udp:getsockname()
        udp:close()
        return addr
    end)
    if ok and type(ip) == "string" and ip ~= "" and ip ~= "0.0.0.0" then return ip end
    return nil
end

-- "NNNN" from /dev/urandom (never math.random), or nil. Values from 60000 up
-- are drawn again, so every code is equally likely.
function BuilderLink.newCode()
    local f = io.open("/dev/urandom", "rb")
    if not f then return nil end
    local code
    for _try = 1, 10 do
        local s = f:read(2)
        if type(s) ~= "string" or #s < 2 then break end
        local n = s:byte(1) * 256 + s:byte(2)
        if n < 60000 then
            code = string.format("%04d", n % 10000)
            break
        end
    end
    f:close()
    return code
end

-- The Kindle firewall, as KOReader's HTTP Inspector opens it.
local function firewall(op, port)
    local execute = BuilderLink._execute or os.execute
    execute(string.format("iptables %s INPUT -p tcp --dport %d -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT", op, port))
    execute(string.format("iptables %s OUTPUT -p tcp --sport %d -m conntrack --ctstate ESTABLISHED -j ACCEPT", op, port))
end

local function qrWidget(text, side)
    local ok, qrencode = pcall(require, "ffi/qrencode")
    if not ok or not qrencode then return nil end
    local ok2, good, grid = pcall(qrencode.qrcode, text)
    if not (ok2 and good and type(grid) == "table" and #grid > 0) then return nil end
    local Blitbuffer = require("ffi/blitbuffer")
    local quiet = 4
    local n = #grid + 2 * quiet
    local px = math.max(1, math.floor(side / n))
    local size = px * n
    local bb = Blitbuffer.new(size, size, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    for x, col in ipairs(grid) do
        for y, v in ipairs(col) do
            if v > 0 then
                bb:paintRect((x - 1 + quiet) * px, (y - 1 + quiet) * px, px, px, Blitbuffer.COLOR_BLACK)
            end
        end
    end
    return require("ui/widget/imagewidget"):new{ image = bb, width = size, height = size,
        original_in_nightmode = true }
end

local function stopSession(reason)
    local s = session
    if not s then return end
    session = nil
    local ui = UI()
    if s.tick_cb then ui:unschedule(s.tick_cb) end
    if s.server then pcall(s.server.stop, s.server) end
    if s.kindle and s.port then pcall(firewall, "-D", s.port) end
    if s.standby then pcall(ui.allowStandby, ui) end
    if s.bookends then
        local bg = s.bookends.page_background
        local unsent = s.original or (bg and bg.trial)
        BuilderLink.endPreview(s.bookends, s)
        pcall(BuilderLink.endBackground, s.bookends, s)
        -- Bookends asks for its refresh on the next tick. Stopped by the timer,
        -- the page is repainted before that, which then finds nothing to do and
        -- leaves the old page on an e-ink screen. So it is asked for here.
        if unsent and s.bookends.ui then ui:setDirty(s.bookends.ui, "ui") end
    end
    if s.panel and not s.panel_closed then
        s.panel_closed = true
        pcall(ui.close, ui, s.panel)
    end
    if reason then
        ui:show(require("ui/widget/infomessage"):new{ text = reason })
    end
end

function BuilderLink.stop() stopSession() end

local function showPanel(s)
    local Blitbuffer       = require("ffi/blitbuffer")
    local Button           = require("ui/widget/button")
    local CenterContainer  = require("ui/widget/container/centercontainer")
    local Device           = require("device")
    local Font             = require("ui/font")
    local FrameContainer   = require("ui/widget/container/framecontainer")
    local Geom             = require("ui/geometry")
    local GestureRange     = require("ui/gesturerange")
    local FocusManager     = require("ui/widget/focusmanager")
    local MovableContainer = require("ui/widget/container/movablecontainer")
    local Size             = require("ui/size")
    local TextBoxWidget    = require("ui/widget/textboxwidget")
    local VerticalGroup    = require("ui/widget/verticalgroup")
    local VerticalSpan     = require("ui/widget/verticalspan")
    local Screen = Device.screen
    local ui = UI()

    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local frame_w = math.min(math.floor(sw * 0.8), Screen:scaleBySize(420))
    local pad = Screen:scaleBySize(20)
    local content_w = frame_w - pad * 2
    local gap = Screen:scaleBySize(10)
    local function box(text, size, bold)
        return TextBoxWidget:new{ text = text, face = Font:getFace("cfont", size), bold = bold,
            width = content_w, alignment = "center" }
    end
    local url = "http://" .. s.ip .. ":" .. s.port
    local column = VerticalGroup:new{ align = "center",
        box(_("Build on a phone or computer"), 22, true),
        VerticalSpan:new{ width = gap * 2 },
        box(_("On the same Wi-Fi, scan this code or open:"), 16),
        VerticalSpan:new{ width = gap },
        box(url, 16, true),
        VerticalSpan:new{ width = gap },
    }
    local qr = qrWidget(url .. "/#" .. s.code, math.min(content_w, Screen:scaleBySize(130)))
    if qr then
        column[#column + 1] = qr
        column[#column + 1] = VerticalSpan:new{ width = gap }
    end
    column[#column + 1] = box(T(_("Code: %1"), s.code), 16, true)
    column[#column + 1] = VerticalSpan:new{ width = gap * 2 }
    s.status_shown = s.status
    s.status_widget = box(s.status, 16)
    column[#column + 1] = s.status_widget
    column[#column + 1] = VerticalSpan:new{ width = gap * 2 }
    local stop = Button:new{
        text = _("Stop"), width = math.floor(content_w / 2),
        callback = function() BuilderLink.stop() end,
    }
    column[#column + 1] = stop
    local frame = FrameContainer:new{
        radius = Size.radius.window, padding = pad, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        column,
    }
    local movable = MovableContainer:new{ frame }
    local panel = FocusManager:new{
        layout = { { stop } },
        align = "center",
        dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
        CenterContainer:new{
            dimen = Geom:new{ w = sw, h = sh },
            movable,
        },
    }
    if Device:isTouchDevice() then
        panel.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = Geom:new{ x = 0, y = 0, w = sw, h = sh } } },
        }
        function panel:onTapClose(_arg, ges_ev)
            if not frame.dimen or ges_ev.pos:notIntersectWith(frame.dimen) then ui:close(self) end
            return true
        end
    end
    if Device:hasKeys() then
        panel.key_events.Close = { { Device.input.group.Back } }
        function panel:onClose()
            ui:close(self)
            return true
        end
    end
    require("kit/popup_kit").ringFocus(stop)
    require("kit/popup_kit").keyFocus(panel, {}, 1)
    -- Refreshed on show and on close, as InfoMessage is: a show with no
    -- refresh type queues none, and on e-ink nothing appears until one is.
    function panel:onShow()
        ui:setDirty(self, function() return "ui", frame.dimen end)
        return true
    end
    function panel:onCloseWidget()
        ui:setDirty(nil, function() return "ui", frame.dimen end)
        if session == s then
            s.panel_closed = true
            stopSession()
        end
    end
    -- The session never outlives its screen, so sleep is heard here.
    -- Returns nothing, so the event still reaches everything else.
    local function onSleep()
        if session == s then stopSession() end
    end
    panel.onSuspend, panel.onPowerOff, panel.onReboot = onSleep, onSleep, onSleep
    panel.frame, panel.column, panel.movable = frame, column, movable
    ui:show(panel)
    return panel
end

local function updatePanel(s)
    if not s.status_widget or s.status == s.status_shown then return end
    s.status_shown = s.status
    pcall(function()
        local frame = s.panel and s.panel.frame
        local old = frame and frame.dimen and frame.dimen:copy()
        s.status_widget:setText(s.status)
        if s.panel and s.panel.column and s.panel.column.resetLayout then s.panel.column:resetLayout() end
        -- Both containers keep the size of their first paint. A status that
        -- wraps to more lines makes the frame taller, and a refresh of the old
        -- height left its bottom edge off an e-ink screen.
        if old then
            local size = frame:getSize()
            for _i, w in ipairs({ frame, s.panel.movable }) do
                if w.dimen then w.dimen.w, w.dimen.h = size.w, size.h end
            end
        end
        UI():setDirty("all", function()
            local now_d = frame and frame.dimen
            if old and now_d then return "ui", old:combine(now_d) end
            return "ui", now_d or old
        end)
    end)
end

BuilderLink._updatePanel = updatePanel   -- for tests

local function tick(s)
    if session ~= s then return end
    if now() - s.last >= BuilderLink.IDLE then
        return stopSession(_("Stopped after 10 minutes without use."))
    end
    updatePanel(s)
    UI():scheduleIn(1, s.tick_cb)
end

local function begin(bookends)
    if session then return end
    local InfoMessage = require("ui/widget/infomessage")
    local function info(text) UI():show(InfoMessage:new{ text = text }) end
    local ip = BuilderLink.localIp()
    if not ip then return info(_("Couldn't find this device's network address.")) end
    local code = BuilderLink.newCode()
    if not code then return info(_("Couldn't make a pairing code on this device.")) end

    local s = { ip = ip, code = code, last = now(), id = now(), bookends = bookends,
        status = _("Waiting for a phone or computer.") }
    -- Uploaded images are written straight into the backgrounds folder (as
    -- upload.part, which the picker does not list) and renamed when whole.
    local P = backgrounds()
    if P then
        pcall(P.ensureDir, bookends.settings)
        s.upload_dir = P.dir()
    end
    local WebServer = require("bookends_web_server")
    for _i, port in ipairs(BuilderLink.PORTS) do
        local server = WebServer.new({
            port = port,
            code = code,
            body_dir = s.upload_dir,
            host_ok = function(host) return host == ip .. ":" .. port end,
            routes = routes(bookends, s),
            csp = BuilderLink.csp(),
            on_activity = function()
                s.last = now()
                if not s.seen then
                    s.seen = true
                    s.status = _("Connected. Your changes show here as you make them. Send keeps them.")
                end
            end,
            on_lockout = function()
                if session == s then stopSession(_("Stopped after 5 wrong codes.")) end
            end,
            on_error = function(err)
                logWarn("server error:", err)
                if session == s then stopSession(_("Stopped: the web server failed.")) end
            end,
        })
        if server:start() then
            s.server, s.port = server, port
            break
        end
    end
    if not s.server then
        return info(T(_("Couldn't start: ports %1 to %2 are all in use."),
            BuilderLink.PORTS[1], BuilderLink.PORTS[#BuilderLink.PORTS]))
    end
    session = s
    local ui = UI()
    s.tick_cb = function() tick(s) end
    ui:scheduleIn(1, s.tick_cb)
    local ok, err = pcall(function()
        local Device = require("device")
        s.kindle = Device.isKindle and Device:isKindle() and true or false
        if s.kindle then
            -- A crash may have left the rule behind: cleared first.
            firewall("-D", s.port)
            firewall("-A", s.port)
        end
        ui:preventStandby()
        s.standby = true
        s.panel = showPanel(s)
    end)
    if not ok then
        logWarn("start failed:", err)
        if session == s then stopSession(_("Couldn't start the pairing screen.")) end
    end
end

-- start(bookends): from a tap only. KOReader's usual Wi-Fi prompt runs first
-- when the network is off; the local network is enough for the e-reader.
function BuilderLink.start(bookends)
    if session then return end
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:runWhenConnected(function() begin(bookends) end)
end

return BuilderLink
