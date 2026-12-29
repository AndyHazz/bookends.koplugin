--- Page backgrounds: an image behind the text of the page being read.
--
-- The page is blended ONTO the image, in ordinary memory, right after
-- CREngine has drawn it and before ReaderView paints highlights, the dog-ear,
-- the footer and the view modules (the Bookends overlay among them). The
-- framebuffer is never read: it is slow memory on Kindles.
--
--   prepare   decode, scale, brightness/contrast, night inversion. Done once,
--             and again only when something it depends on changes.
--   compose   prepared image x page. Once per page CREngine draws; a repaint
--             of the same page (a menu closing, the clock ticking) reuses it.
--
-- Measured on a PW5 (1236x1648): about 45 ms per page turn in greyscale, where
-- CREngine's own setBackgroundImage costs about 180 and lets the image move
-- with the text in scroll mode.
--
-- The first half of this file is pure and runs under plain luajit (see
-- tests/_test_page_background.lua); KOReader modules are required on use.

local M = {}

-- ── Settings ──────────────────────────────────────────────────────────────

M.SUBDIR = "bookends_backgrounds"
M.KEY_IMAGE = "page_bg_image"                     -- file name in the folder, or a full path; absent = none
M.KEY_OWN = "bookends_page_bg_image"               -- in the BOOK's settings: its own image, false = none
M.KEY_BROWSE = "page_bg_browse_dir"               -- the folder Browse last chose from
M.KEY_SEEDED = "page_bg_starters_copied"

-- Every choice setting, its values and its default. A stored value that is
-- not in the list reads as the default, so removing an option later cannot
-- break a menu label or the renderer.
M.CHOICES = {
    page_bg_scaling = { default = "auto", "auto", "stretch", "fill", "tile" },
    page_bg_night   = { default = "invert", "invert", "keep" },
    page_bg_area    = { default = "page", "page", "text" },
    page_bg_edge    = { default = "soft", "soft", "hard" },
    page_bg_quality = { default = "fast", "fast", "high" },
    page_bg_numbers = { default = "clear", "clear", "solid" },
}

-- qualityMatters() -> whether page_bg_quality does anything on this screen:
-- KOReader passes the picture hint on only where the screen dithers in
-- hardware, which includes every colour e-ink one it knows.
function M.qualityMatters()
    return require("device").screen.hw_dithering == true
end

function M.choice(read, key)
    local spec = M.CHOICES[key]
    local v = read(key)
    for _i, allowed in ipairs(spec) do
        if v == allowed then return v end
    end
    return spec.default
end

function M.level(read, key)
    local v = tonumber(read(key)) or 0
    if v ~= v then v = 0 end
    return math.max(-100, math.min(100, math.floor(v + 0.5)))
end

-- nightPlan(night, has_dark, night_setting) -> how the image is shown now:
--   dark    use the .dark file
--   invert  invert the prepared image. KOReader turns the whole frame negative
--           at night, so an image to be seen AS DRAWN is inverted in advance,
--           and one to be seen as its negative is left alone.
--   suffix  which brightness/contrast pair applies. An image shown as its
--           negative keeps the day pair, applied before the inversion, so
--           night is the exact negative of day.
function M.nightPlan(night, has_dark, night_setting)
    if not night then return { dark = false, invert = false, suffix = "" } end
    if has_dark then return { dark = true, invert = true, suffix = "night_" } end
    if night_setting == "keep" then
        return { dark = false, invert = true, suffix = "night_" }
    end
    return { dark = false, invert = false, suffix = "" }
end

function M.levelKeys(plan)
    return "page_bg_" .. plan.suffix .. "brightness", "page_bg_" .. plan.suffix .. "contrast"
end

-- ── Files ─────────────────────────────────────────────────────────────────

M.EXT_LIST = { "png", "jpg", "jpeg", "webp", "bmp", "gif" }
local EXTS = {}
for _i, e in ipairs(M.EXT_LIST) do EXTS[e] = true end

-- split("paper.dark.png") -> "paper", true ; nil for anything not an image.
function M.split(file)
    if file:sub(1, 1) == "." then return nil end
    local stem, ext = file:match("^(.+)%.([^.]+)$")
    if not stem or not EXTS[ext:lower()] then return nil end
    local base = stem:match("^(.+)%.[Dd][Aa][Rr][Kk]$")
    if base then return base, true end
    return stem, false
end

-- entries(files) -> { { file, label, dark }, ... } sorted by label. dark is
-- the file name of the night version, if there is one. A .dark file is never
-- an entry itself.
function M.entries(files)
    local darks, out = {}, {}
    local sorted = {}
    for _i, f in ipairs(files) do sorted[#sorted + 1] = f end
    table.sort(sorted)
    for _i, f in ipairs(sorted) do
        local base, is_dark = M.split(f)
        if base and is_dark and not darks[base] then darks[base] = f end
    end
    for _i, f in ipairs(sorted) do
        local base, is_dark = M.split(f)
        if base and not is_dark then
            out[#out + 1] = { file = f, label = base, dark = darks[base] }
        end
    end
    table.sort(out, function(a, b)
        local la, lb = a.label:lower(), b.label:lower()
        if la ~= lb then return la < lb end
        return a.file < b.file
    end)
    return out
end

-- probeSize(head) -> w, h from the first bytes of a PNG or JPEG, else nil.
function M.probeSize(head)
    if head:sub(1, 8) == "\137PNG\r\n\26\n" and #head >= 24 then
        local a, b, c, d, e, f, g, h = head:byte(17, 24)
        return ((a * 256 + b) * 256 + c) * 256 + d, ((e * 256 + f) * 256 + g) * 256 + h
    end
    if head:sub(1, 2) == "\255\216" then
        local i = 3
        while i + 8 <= #head do
            if head:byte(i) ~= 0xFF then return nil end
            local m = head:byte(i + 1)
            if m == 0xFF then
                i = i + 1
            elseif m >= 0xC0 and m <= 0xCF and m ~= 0xC4 and m ~= 0xC8 and m ~= 0xCC then
                local h1, h2, w1, w2 = head:byte(i + 5, i + 8)
                return w1 * 256 + w2, h1 * 256 + h2
            else
                i = i + 2 + head:byte(i + 2) * 256 + head:byte(i + 3)
            end
        end
    end
    return nil
end

-- ── Geometry ──────────────────────────────────────────────────────────────

-- resolveScaling(mode, iw, ih, w, h) -> "stretch", "fill" or "tile". Auto
-- repeats an image no bigger than half the screen each way (a texture tile)
-- and stretches anything else (a border, which a crop would cut).
function M.resolveScaling(mode, iw, ih, w, h)
    if mode ~= "auto" then return mode end
    if iw and ih and iw * 2 <= w and ih * 2 <= h then return "tile" end
    return "stretch"
end

-- fillCrop(iw, ih, w, h) -> x, y, cw, ch: the centred part of the image that
-- has the screen's shape.
function M.fillCrop(iw, ih, w, h)
    local s = math.max(w / iw, h / ih)
    local cw = math.max(1, math.min(iw, math.floor(w / s + 0.5)))
    local ch = math.max(1, math.min(ih, math.floor(h / s + 0.5)))
    return math.floor((iw - cw) / 2), math.floor((ih - ch) / 2), cw, ch
end

-- How far past the text "Behind the text" reaches, as a share of each margin.
-- An edge exactly on the margin sits tight against the letters.
M.PAD = 1 / 3

-- textAreas(g) -> { {x0, x1, y0, y1, fl, fr, ft, fb}, ... }: where the effect
-- is at full strength (x1 and y1 exclusive), and the width of the fade beyond
-- each side (the rest of that margin).
-- g: w, h, margins {left, top, right, bottom}, header (the status line CRE
-- draws at the top), scroll (text runs the full height), page2_x (left edge
-- of the second page in two-page mode, else nil).
function M.textAreas(g)
    local m, w, h = g.margins, g.w, g.h
    local function side(size) -- margin -> reach, fade
        size = math.max(0, size or 0)
        local reach = math.floor(size * M.PAD)
        return reach, size - reach
    end
    local rl, fl = side(m.left)
    local rr, fr = side(m.right)
    local y0, y1, ft, fb = 0, h, 0, 0
    if not g.scroll then
        local rt, rb
        rt, ft = side(m.top)
        rb, fb = side(m.bottom)
        y0 = (g.header or 0) + m.top - rt
        y1 = h - m.bottom + rb
    end
    local function area(left, right)
        local x0 = math.max(0, left - rl)
        local x1 = math.min(w, right + rr)
        return { x0 = x0, x1 = math.max(x0, x1), y0 = math.max(0, y0), y1 = math.max(y0, math.min(h, y1)),
                 fl = fl, fr = fr, ft = ft, fb = fb }
    end
    if g.page2_x and g.page2_x > 0 then
        -- CRE places the two pages symmetrically about the middle.
        return { area(m.left, w - g.page2_x - m.right),
                 area(g.page2_x + m.left, w - m.right) }
    end
    return { area(m.left, w - m.right) }
end

-- ramp(i, a0, a1, before, after, soft) -> 0..256: the effect's strength at
-- pixel i along one axis.
function M.ramp(i, a0, a1, before, after, soft)
    if a1 <= a0 then return 0 end
    if i >= a0 and i < a1 then return 256 end
    if not soft then return 0 end
    local d, width
    if i < a0 then d, width = a0 - i, before else d, width = i - a1 + 1, after end
    if d > width then return 0 end
    local t = 1 - d / (width + 1)
    return math.floor(256 * t * t * (3 - 2 * t) + 0.5)
end

-- ── Brightness and contrast ───────────────────────────────────────────────
-- levelsLUT, greys and applyLUT follow bookshelf.koplugin's
-- lib/bookshelf_image_contrast.lua (wallpaperLUT, levels, applyLUT), except
-- that more contrast goes further here on faint images: a wallpaper is a
-- picture, but what suits text is nearly white.

-- Contrast scales each grey's distance from the image's median; brightness
-- then moves every grey that share of the way to white or black.
--
-- Full contrast doubles those distances, or stretches a faint image (paper
-- grain spans two e-ink greys) to CONTRAST_SPREAD, by CONTRAST_MAX at most.
-- Where that would push the bulk of the image past white, everything moves
-- darker to make room, or the pattern would be lost in it; likewise at black.
-- g: M.greys' table.
local CONTRAST_SPREAD, CONTRAST_MAX = 110, 6
function M.levelsLUT(g, brightness, contrast)
    local lut, b, k = {}, brightness / 100, 1 + contrast / 100
    local med, centre = g.med, g.med
    if contrast > 0 then
        local full = g.spread > 0 and CONTRAST_SPREAD / g.spread or 2
        k = 1 + contrast / 100 * (math.max(2, math.min(CONTRAST_MAX, full)) - 1)
        local lo, hi = med + (g.lo - med) * k, med + (g.hi - med) * k
        if hi > 255 then centre = centre - math.min(hi - 255, math.max(0, lo))
        elseif lo < 0 then centre = centre + math.min(-lo, 255 - hi) end
    end
    for i = 0, 255 do
        local v = math.max(0, math.min(255, centre + (i - med) * k))
        if b > 0 then v = v + (255 - v) * b else v = v * (1 + b) end
        lut[i] = math.floor(v + 0.5)
    end
    return lut
end

-- needsCompose(before, after, composed_tag) -> must the page be blended again?
-- before and after are CreDocument's buffer tag around a draw: it redraws when
-- the tag was empty or differs from the page's, and otherwise only blits the
-- buffer it has. With no tags (call cache turned off) every draw is new.
function M.needsCompose(before, after, composed_tag)
    if before == nil or after == nil or composed_tag == nil then return true end
    return before ~= after or after ~= composed_tag
end

-- ── Buffers (KOReader's ffi) ──────────────────────────────────────────────
-- Everything below works on BB8 or BBRGB32 buffers, whichever CREngine's page
-- buffer is.

local function pixels(bb, ctype)
    local ffi = require("ffi")
    return ffi.cast(ctype or "uint8_t *", bb.data), tonumber(bb.stride)
end
local function isGrey(bb)
    return bb:getType() == require("ffi/blitbuffer").TYPE_BB8
end

-- greys(bb) -> { med, lo, hi, spread }: the median grey, the greys that a
-- tenth of the image is darker and lighter than, and the width of the range
-- it uses, leaving out the odd stray pixel.
function M.greys(bb)
    local p, stride = pixels(bb)
    local w, h, grey = bb:getWidth(), bb:getHeight(), isGrey(bb)
    local hist, n = {}, 0
    for i = 0, 255 do hist[i] = 0 end
    local step = math.max(1, math.floor(math.sqrt(w * h / 20000)))
    local rshift = require("bit").rshift
    for y = 0, h - 1, step do
        for x = 0, w - 1, step do
            local v
            if grey then
                v = p[y * stride + x]
            else
                local q = p + y * stride + x * 4
                v = rshift(q[0] * 77 + q[1] * 150 + q[2] * 29, 8)
            end
            hist[v] = hist[v] + 1
            n = n + 1
        end
    end
    local function at(share)
        local acc = 0
        for i = 0, 255 do
            acc = acc + hist[i]
            if acc >= n * share then return i end
        end
        return 255
    end
    return { med = at(0.5), lo = at(0.1), hi = at(0.9), spread = at(0.995) - at(0.005) }
end

-- applyLUT(bb, lut, areas, soft): in place. areas nil = the whole image,
-- otherwise textAreas' list. Colour pixels move in brightness only, so hues
-- stay put.
function M.applyLUT(bb, lut, areas, soft)
    local ffi, bit = require("ffi"), require("bit")
    local rshift = bit.rshift
    local p, stride = pixels(bb)
    local w, h, grey = bb:getWidth(), bb:getHeight(), isGrey(bb)
    local L = ffi.new("int32_t[256]")
    for i = 0, 255 do L[i] = lut[i] - i end
    local cov = ffi.new("int32_t[?]", w)
    local columns = {}
    for n, a in ipairs(areas or {}) do
        local col = ffi.new("int32_t[?]", w)
        for x = 0, w - 1 do col[x] = M.ramp(x, a.x0, a.x1, a.fl, a.fr, soft) end
        columns[n] = col
    end
    for x = 0, w - 1 do cov[x] = 256 end
    for y = 0, h - 1 do
        local any = true
        if areas then
            any = false
            ffi.fill(cov, w * 4)
            for n, a in ipairs(areas) do
                local cy = M.ramp(y, a.y0, a.y1, a.ft, a.fb, soft)
                if cy > 0 then
                    any = true
                    local col = columns[n]
                    for x = 0, w - 1 do
                        local c = rshift(col[x] * cy, 8)
                        if c > cov[x] then cov[x] = c end
                    end
                end
            end
        end
        if any then
            local row = p + y * stride
            if grey then
                for x = 0, w - 1 do
                    row[x] = row[x] + bit.arshift(L[row[x]] * cov[x] + 128, 8)
                end
            else
                for x = 0, w - 1 do
                    local q = row + x * 4
                    local r, g, b = q[0], q[1], q[2]
                    local d = bit.arshift(L[rshift(r * 77 + g * 150 + b * 29, 8)] * cov[x] + 128, 8)
                    q[0] = math.max(0, math.min(255, r + d))
                    q[1] = math.max(0, math.min(255, g + d))
                    q[2] = math.max(0, math.min(255, b + d))
                end
            end
        end
    end
end

-- ink(out, src, dx, dy, ox, oy, w, h) -> true once src's ink is on out and its
-- white left off. src is greyscale, black on white, and comes back unchanged.
-- Inverted, it is a map of how much ink each pixel carries; painting black
-- through that map is a multiply, done in C.
function M.ink(out, src, dx, dy, ox, oy, w, h)
    if not isGrey(src) then return false end
    local sw, sh = src:getWidth(), src:getHeight()
    src:invertRect(0, 0, sw, sh)
    local ok, err = pcall(out.colorblitFrom, out, src, dx, dy, ox, oy, w, h,
        require("ffi/blitbuffer").COLOR_BLACK)
    src:invertRect(0, 0, sw, sh) -- its owner draws from this buffer again
    if not ok then error(err) end
    return true
end

-- compose(page, image, out): out = page x image, all of one type. ox, oy is
-- where the page's top left falls on the image. page comes back unchanged.
function M.compose(page, image, out, ox, oy)
    local w, h = page:getWidth(), page:getHeight()
    ox, oy = ox or 0, oy or 0
    if isGrey(page) then
        out:blitFrom(image, 0, 0, ox, oy, w, h)
        M.ink(out, page, 0, 0, 0, 0, w, h)
        return
    end
    local bit = require("bit")
    local band, bor, rshift, lshift = bit.band, bit.bor, bit.rshift, bit.lshift
    local pp, ps = pixels(page)
    local ip, is = pixels(image)
    local op, os_ = pixels(out)
    local ffi = require("ffi")
    for y = 0, h - 1 do
        local a = ffi.cast("uint32_t *", pp + y * ps)
        local b = ffi.cast("uint32_t *", ip + (y + oy) * is) + ox
        local o = ffi.cast("uint32_t *", op + y * os_)
        for x = 0, w - 1 do
            local av = band(a[x], 0xFFFFFF)
            if av == 0xFFFFFF then
                o[x] = b[x] -- bare paper, which is most of a page
            else
                local bv = b[x]
                local c0 = band(av, 0xFF) * band(bv, 0xFF) + 128
                local c1 = band(rshift(av, 8), 0xFF) * band(rshift(bv, 8), 0xFF) + 128
                local c2 = band(rshift(av, 16), 0xFF) * band(rshift(bv, 16), 0xFF) + 128
                c0 = rshift(c0 + rshift(c0, 8), 8)
                c1 = rshift(c1 + rshift(c1, 8), 8)
                c2 = rshift(c2 + rshift(c2, 8), 8)
                o[x] = bor(c0, lshift(c1, 8), lshift(c2, 16), 0xFF000000)
            end
        end
    end
end

-- toType(src, btype, ground): src flattened onto grey `ground` in a new
-- buffer of btype; frees src. MuPDF hands transparent images back
-- premultiplied.
local function toType(src, btype, ground)
    local BB = require("ffi/blitbuffer")
    local t, w, h = src:getType(), src:getWidth(), src:getHeight()
    local alpha = t == BB.TYPE_BBRGB32 or t == BB.TYPE_BB8A
    if t == btype and not alpha then return src end
    local out = BB.new(w, h, btype)
    out:fill(BB.Color8(ground))
    if alpha then
        out:pmulalphablitFrom(src, 0, 0, 0, 0, w, h)
    else
        out:blitFrom(src, 0, 0, 0, 0, w, h)
    end
    src:free()
    return out
end

local function readHead(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local head = f:read(65536) or ""
    f:close()
    return head
end

-- scalingFor(path, mode, w, h) -> how the image will be laid out, as far as
-- its header tells ("auto" when it does not).
function M.scalingFor(path, mode, w, h)
    local iw, ih = M.probeSize(readHead(path) or "")
    if not iw then return mode end
    return M.resolveScaling(mode, iw, ih, w, h)
end

-- load(path, w, h, mode, btype, ground) -> a w x h buffer of btype, or nil.
function M.load(path, w, h, mode, btype, ground)
    local BB = require("ffi/blitbuffer")
    local RenderImage = require("ui/renderimage")
    local head = readHead(path)
    if not head then return nil end
    local iw, ih = M.probeSize(head)
    local src
    if not iw and mode ~= "stretch" then
        src = RenderImage:renderImageFile(path, false)
        if not src then return nil end
        iw, ih = src:getWidth(), src:getHeight()
    end
    mode = M.resolveScaling(mode, iw, ih, w, h)
    if mode == "stretch" then
        if src then
            src = RenderImage:scaleBlitBuffer(src, w, h, true)
        else
            src = RenderImage:renderImageFile(path, false, w, h)
        end
        return src and toType(src, btype, ground)
    end
    src = src or RenderImage:renderImageFile(path, false)
    if not src then return nil end
    src = toType(src, btype, ground)
    iw, ih = src:getWidth(), src:getHeight()
    if mode == "fill" then
        local x, y, cw, ch = M.fillCrop(iw, ih, w, h)
        if cw ~= iw or ch ~= ih then
            local part = BB.new(cw, ch, btype)
            part:blitFrom(src, 0, 0, x, y, cw, ch)
            src:free()
            src = part
        end
        return RenderImage:scaleBlitBuffer(src, w, h, true)
    end
    local out = BB.new(w, h, btype)
    for y = 0, h - 1, ih do
        for x = 0, w - 1, iw do
            out:blitFrom(src, x, y, 0, 0, math.min(iw, w - x), math.min(ih, h - y))
        end
    end
    src:free()
    return out
end

-- ── The folder ────────────────────────────────────────────────────────────

function M.dir()
    local DataStorage = require("datastorage")
    return (DataStorage:getFullDataDir() or DataStorage:getDataDir()) .. "/settings/" .. M.SUBDIR
end

-- An image is kept as its file name when it is in the folder, and as a full
-- path when it is anywhere else.
function M.isPath(name) return name:sub(1, 1) == "/" end
function M.pathOf(name) return M.isPath(name) and name or M.dir() .. "/" .. name end
function M.basename(name) return name:match("([^/]+)$") or name end
-- label(name) -> what the picker and menu call it: the file name without
-- its extension.
function M.label(name) return M.split(M.basename(name)) end

-- stored(path) -> what to keep for an image chosen by its full path.
function M.stored(path)
    local dir, file = path:match("^(.*)/([^/]+)$")
    local real = require("ffi/util").realpath
    if dir and (dir == M.dir() or (real(dir) or dir) == (real(M.dir()) or M.dir())) then return file end
    return path
end

-- darkBeside(path) -> the full path of the night version in the same folder,
-- or nil. The same rule as entries(): the first by name.
function M.darkBeside(path)
    local lfs = require("libs/libkoreader-lfs")
    local dir, file = path:match("^(.*)/([^/]+)$")
    local base = file and M.split(file)
    if not base or lfs.attributes(dir, "mode") ~= "directory" then return nil end
    local found = {}
    for f in lfs.dir(dir) do
        local b, is_dark = M.split(f)
        if is_dark and b == base and lfs.attributes(dir .. "/" .. f, "mode") == "file" then
            found[#found + 1] = f
        end
    end
    table.sort(found)
    return found[1] and dir .. "/" .. found[1]
end

function M.list()
    local lfs = require("libs/libkoreader-lfs")
    local dir, files = M.dir(), {}
    if lfs.attributes(dir, "mode") ~= "directory" then return {} end
    for f in lfs.dir(dir) do
        if M.split(f) and lfs.attributes(dir .. "/" .. f, "mode") == "file" then
            files[#files + 1] = f
        end
    end
    return M.entries(files)
end

-- The image is one for all books, unless the open book has its own (or has
-- chosen none), kept with the book in its KOReader settings.
local function bookSettings(plugin) return plugin.ui and plugin.ui.doc_settings end

-- hasOwn(plugin) -> whether the open book has a choice of its own.
function M.hasOwn(plugin)
    local book = bookSettings(plugin)
    return book ~= nil and book:readSetting(M.KEY_OWN) ~= nil
end

-- image(plugin) -> the image saved for the open book, or nil.
function M.image(plugin)
    if M.hasOwn(plugin) then return bookSettings(plugin):readSetting(M.KEY_OWN) or nil end
    local s = plugin.settings
    return s and s:readSetting(M.KEY_IMAGE)
end

-- setImage(plugin, file): save it (nil = none) where the one in use comes from.
function M.setImage(plugin, file)
    if M.hasOwn(plugin) then
        bookSettings(plugin):saveSetting(M.KEY_OWN, file or false)
    elseif file then
        plugin.settings:saveSetting(M.KEY_IMAGE, file)
    else
        plugin.settings:delSetting(M.KEY_IMAGE)
    end
end

-- setOwn(plugin, own): give the open book its own choice, starting from the
-- image in use, or let it go back to the one for all books.
function M.setOwn(plugin, own)
    local book = bookSettings(plugin)
    if not book or own == M.hasOwn(plugin) then return end
    if own then book:saveSetting(M.KEY_OWN, M.image(plugin) or false)
    else book:delSetting(M.KEY_OWN) end
end

-- saved(plugin) -> fn(key), the saved settings the background is drawn from.
function M.saved(plugin)
    return function(k)
        if k == M.KEY_IMAGE then return M.image(plugin) end
        local s = plugin.settings
        return s and s:readSetting(k)
    end
end

-- ensureDir(settings): make the folder and, once ever, copy the starter
-- images in. Once: deleting a starter is the reader's decision.
function M.ensureDir(settings)
    local lfs = require("libs/libkoreader-lfs")
    local dir = M.dir()
    if lfs.attributes(dir, "mode") ~= "directory" then
        require("util").makePath(dir)
    end
    if settings:readSetting(M.KEY_SEEDED) then return end
    local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
    local from = here .. "/backgrounds"
    if lfs.attributes(from, "mode") ~= "directory" then return end
    local all_ok, copied = true, {}
    for f in lfs.dir(from) do
        if M.split(f) and not lfs.attributes(dir .. "/" .. f, "mode") then
            local src = io.open(from .. "/" .. f, "rb")
            local data = src and src:read("*a")
            if src then src:close() end
            local dst = data and io.open(dir .. "/" .. f, "wb")
            if dst then
                dst:write(data)
                dst:close()
                copied[f] = #data
            else
                all_ok = false
            end
        end
    end
    if all_ok then settings:saveSetting(M.KEY_SEEDED, copied) end
end

-- removeStarters(settings): for "Also delete plugin settings". Only starters
-- still the size we copied go, then the folder if that emptied it. The
-- reader's own images are never deleted.
function M.removeStarters(settings)
    local lfs = require("libs/libkoreader-lfs")
    local dir, copied = M.dir(), settings and settings:readSetting(M.KEY_SEEDED)
    for f, size in pairs(type(copied) == "table" and copied or {}) do
        local path = dir .. "/" .. f
        if lfs.attributes(path, "size") == size then os.remove(path) end
    end
    os.remove(dir)
end

-- ── One reader's background ───────────────────────────────────────────────

local Background = {}
Background.__index = Background

-- standIn(bb, blit) -> a stand-in for bb whose blitFrom is blit(...) and which
-- passes everything else through.
local function standIn(bb, blit)
    return setmetatable({}, { __index = function(_t, k)
        local v = bb[k]
        if type(v) ~= "function" then return v end
        return function(_self, ...)
            if k == "blitFrom" then return blit(...) end
            return v(bb, ...)
        end
    end })
end

-- holdPage(bb, doc, hold) -> a stand-in for bb that hands the blit of the
-- document's page buffer to hold(). The plain page must not reach the
-- framebuffer before the blended one: that is a second write to slow memory,
-- and a panel refresh already under way would show it.
function M.holdPage(bb, doc, hold)
    return standIn(bb, function(...)
        if (...) == doc.buffer then return hold(...) end
        return bb:blitFrom(...)
    end)
end

-- numbersShown(ui) -> whether this book has KOReader's page numbers in the
-- margin on.
function M.numbersShown(ui)
    local p = ui and ui.pagemap
    return p ~= nil and p.has_pagemap == true and p.show_page_labels == true
end

-- attach(plugin) -> the background for this reader, hooked into its view. nil
-- unless the document is drawn by CREngine.
function M.attach(plugin)
    local ui = plugin.ui
    local view = ui and ui.view
    if not (ui and ui.rolling and view and view.drawPageView and view.drawScrollView) then return nil end
    local self = setmetatable({ plugin = plugin, view = view, hooks = {} }, Background)
    for _i, name in ipairs({ "drawPageView", "drawScrollView" }) do
        -- rawget: normally nil, the method being the class's. Another plugin's
        -- own hook on this instance is called through and put back.
        local previous, original = rawget(view, name), view[name]
        local hook = function(v, bb, x, y)
            self.stale, self.shown, self.drawn = nil, self:isOn(), nil
            if not self.shown then
                if self.image then self:free() end
                return original(v, bb, x, y)
            end
            local before = self:bufferTag()
            local held
            original(v, M.holdPage(bb, ui.document, function(...) held = { ... } end), x, y)
            self.drawn = self:paint(bb, x, y, before)
            if not self.drawn and held then bb:blitFrom(unpack(held, 1, 7)) end
        end
        self.hooks[name] = { on = view, hook = hook, previous = previous }
        view[name] = hook
    end
    -- KOReader refreshes a page with pictures on it differently: dithered where
    -- the screen can, and on colour e-ink with the colour waveforms and their
    -- saturation boost. It decides at the end of ReaderView:paintTo, from
    -- CREngine's count of the pictures it drew, which ours is not in. A choice,
    -- and off by default, as it is slower: on a Kobo Libra Colour 0.74 s a page
    -- turn against 0.48, for colour about 25% stronger.
    if view.paintTo then
        local previous, original = rawget(view, "paintTo"), view.paintTo
        local hook = function(v, ...)
            -- the same image as last time, so it is on the screen already
            local settled = self.shown and not self.stale
            self.drawn = nil
            self:unhookTurn()
            original(v, ...)
            if self.drawn and self:highQuality() and v.dialog then v.dialog.dithered = true end
            if self.drawn and settled then self:softenTurn() end
        end
        self.hooks.paintTo = { on = view, hook = hook, previous = previous }
        view.paintTo = hook
    end
    -- KOReader's page numbers in the margin are text boxes filled with white,
    -- which would cut blocks out of the image. ReaderView paints them after
    -- the page, so self.drawn is already this page's.
    local pagemap = ui.pagemap
    if pagemap and pagemap.paintTo then
        local previous, original = rawget(pagemap, "paintTo"), pagemap.paintTo
        local hook = function(m, bb, x, y)
            if self.drawn and not self.detached and M.choice(self:reader(), "page_bg_numbers") == "clear" then
                local target = bb
                bb = standIn(target, function(...)
                    if not M.ink(target, ...) then return target:blitFrom(...) end
                end)
            end
            return original(m, bb, x, y)
        end
        self.hooks.numbers = { on = pagemap, name = "paintTo", hook = hook, previous = previous }
        pagemap.paintTo = hook
    end
    return self
end

function Background:detach()
    for key, h in pairs(self.hooks) do
        -- Only undo our own: something hooked after us keeps working, and our
        -- hook, still under it, does nothing once `detached` is set.
        local name = h.name or key
        if rawget(h.on, name) == h.hook then h.on[name] = h.previous end
    end
    self.detached = true
    self:unhookTurn()
    self:free()
end

function Background:free()
    self:dropComposed()
    if self.image then self.image:free() end
    self.image, self.image_key = nil, nil
    self.files_memo = nil
end

function Background:dropComposed()
    if self.composed then self.composed:free() end
    self.composed, self.composed_tag = nil, nil
end

-- Settings changed, or files may have: look at everything afresh, and give a
-- background that failed another chance.
function Background:changed()
    self.failed = nil
    self.files_memo = nil
    self.stale = true
end

-- reader() -> fn(key), the settings the background is drawn from: the saved
-- ones, or the ones being tried out (setTrial).
function Background:reader()
    local trial = self.trial
    if trial then return function(k) return trial[k] end end
    return M.saved(self.plugin)
end

-- setTrial(values): draw from these page_bg_* values instead of the saved ones
-- until setTrial(nil). Only in memory, so nothing has to be put back after a
-- crash. The caller repaints (Bookends:_pageBackgroundChanged).
function Background:setTrial(values)
    self.trial = values
end

-- needsWholePage() -> true when the next repaint changes the page itself and
-- not only the overlay: the background's settings changed, or it came on or
-- went off, since the page was last drawn. A refresh of the overlay's own
-- bands would leave the rest of the old page on an e-ink screen.
function Background:needsWholePage()
    return self.stale == true or self:isOn() ~= (self.shown or false)
end

function Background:highQuality()
    return M.choice(self:reader(), "page_bg_quality") == "high"
end

-- softenTurn(): have the page turn now being painted refresh only the pixels
-- that change. KOReader queues it as "partial", and on many screens sends that
-- as an update of EVERY pixel, because the waveform is one it calls REAGL:
-- nothing to see on white paper, a flash of the whole page over an image. Only
-- what is still "partial" at paint time is touched, so KOReader has already
-- counted the turn and made its periodic and chapter refreshes "full".
--
-- The waveform stays the one KOReader would use, at night and in colour too.
-- KOReader itself sends it for changed pixels only on some Kobos (the Mark 7s
-- and the Elipsa 2E).
function Background:softenTurn()
    local Screen = require("device").screen
    if not (Screen.waveform_reagl and Screen.mech_refresh and Screen.refreshPartialImp) then return end
    for _i, r in ipairs(require("ui/uimanager")._refresh_stack or {}) do
        local g = r.region
        if r.mode == "partial" and g.w >= Screen:getWidth() and g.h >= Screen:getHeight() then
            return self:hookTurn(Screen)
        end
    end
end

-- What KOReader's framebuffer code (ffi/framebuffer_mxcfb.lua) recognises the
-- waveforms by that it sends as an update of everything.
local WHOLE = { "waveform_reagl", "waveform_color_reagl", "night_is_reagl" }

-- hookTurn(Screen): the next partial refresh goes out with those unset, and
-- the hook is gone again.
function Background:hookTurn(Screen)
    local previous = rawget(Screen, "refreshPartialImp")
    local hook = function(fb, x, y, w, h, dither)
        self:unhookTurn()
        local waveform, Device = fb.waveform_reagl, require("device")
        -- KOReader picks the colour waveform by recognising the plain one, and
        -- adds the colour boost with it, so both are done here instead.
        if dither and fb.waveform_color_reagl and Device.hasKaleidoWfm and Device:hasKaleidoWfm()
                and fb:isColorEnabled() then
            waveform = fb.waveform_color_reagl
            fb.update_data.flags = fb.CFA_PROCESSING_FLAG or 0
        end
        -- KOReader lets the last update finish before one with this waveform,
        -- also by recognising it. Quick turns would run into each other.
        local last = fb.marker
        if last and last ~= 0 and last ~= fb.dont_wait_for_marker and fb.mech_wait_update_complete then
            fb:mech_wait_update_complete(last)
            fb.dont_wait_for_marker = last
        end
        local saved = {}
        for _i, k in ipairs(WHOLE) do saved[k] = rawget(fb, k); fb[k] = false end
        local ok, err = pcall(fb.mech_refresh, fb, false, waveform, x, y, w, h, dither)
        for _i, k in ipairs(WHOLE) do fb[k] = saved[k] end
        if not ok then error(err, 0) end
    end
    self.turn_hook = { on = Screen, hook = hook, previous = previous }
    Screen.refreshPartialImp = hook
end

function Background:unhookTurn()
    local t = self.turn_hook
    if t and rawget(t.on, "refreshPartialImp") == t.hook then t.on.refreshPartialImp = t.previous end
    self.turn_hook = nil
end

-- wantsColourRefresh() -> true when a change to the whole page should get
-- KOReader's colour refresh: a high quality background on colour e-ink. It
-- gives colour to "partial" and "full" refreshes only, not to "ui". Not for the
-- overlay's own bands: KOReader waits for each of those, 1.2 s a clock tick.
function Background:wantsColourRefresh()
    local Device = require("device")
    return self:isOn() and self:highQuality()
        and Device.hasKaleidoWfm ~= nil and Device:hasKaleidoWfm()
        and Device.screen:isColorEnabled() and true or false
end

function Background:bufferTag()
    local doc = self.plugin.ui.document
    return doc and doc._callCacheGet and doc._callCacheGet("current_buffer_tag") or nil
end

function Background:isOn()
    local p = self.plugin
    if self.detached or self.failed or p._is_subprocess or p._format_hidden then return false end
    local s = p.settings
    return s ~= nil and s:isTrue("enabled") and self:reader()(M.KEY_IMAGE) ~= nil
end

-- files(name) -> the image's and its night version's { path, stamp }, or nil
-- when the image is gone. Remembered, as it lists the folder.
function Background:files(name)
    local memo = self.files_memo
    if memo and memo.name == name then return memo.main, memo.dark end
    local lfs = require("libs/libkoreader-lfs")
    local function info(path)
        local a = lfs.attributes(path)
        if not (a and a.mode == "file") then return nil end
        return { path = path, stamp = path .. "|" .. tostring(a.size) .. "|" .. tostring(a.modification) }
    end
    memo = { name = name }
    if name and M.isPath(name) then
        memo.main = info(name)
        local dark = memo.main and M.darkBeside(name)
        memo.dark = dark and info(dark)
    elseif name then
        for _i, e in ipairs(M.list()) do
            if e.file == name then
                memo.main = info(M.dir() .. "/" .. e.file)
                memo.dark = e.dark and info(M.dir() .. "/" .. e.dark)
            end
        end
    end
    self.files_memo = memo
    return memo.main, memo.dark
end

-- plan() -> nightPlan for the image in use now.
function Background:plan()
    local read = self:reader()
    local name = read(M.KEY_IMAGE)
    local dark
    if name then
        local _main
        _main, dark = self:files(name)
    end
    local night = require("device").screen.night_mode and true or false
    return M.nightPlan(night, dark ~= nil, M.choice(read, "page_bg_night"))
end

function Background:areas(w, h)
    local doc, view = self.plugin.ui.document, self.view
    local scroll = view.view_mode == "scroll"
    local page2_x
    if not scroll and doc:getVisiblePageCount() > 1 then
        local page = doc:getCurrentPage(true)
        page2_x = doc:getPageOffsetX(page)
        if page < doc:getPageCount(true) then
            page2_x = math.max(page2_x, doc:getPageOffsetX(page + 1))
        end
    end
    local m = doc:getPageMargins()
    return M.textAreas{
        w = w, h = h, scroll = scroll, page2_x = page2_x,
        header = not scroll and doc:getHeaderHeight() or 0,
        margins = { left = m.left, top = m.top, right = m.right, bottom = m.bottom },
    }
end

-- prepared(w, h, btype) -> the image ready to blend, w x h, or nil when its
-- file is gone.
function Background:prepared(w, h, btype)
    local read = self:reader()
    local main, dark = self:files(read(M.KEY_IMAGE))
    if not main then return nil end
    local BB, Device = require("ffi/blitbuffer"), require("device")
    local plan = self:plan()
    local file = plan.dark and dark or main
    local scaling = M.choice(read, "page_bg_scaling")
    local kb, kc = M.levelKeys(plan)
    local brightness, contrast = M.level(read, kb), M.level(read, kc)
    local adjust = brightness ~= 0 or contrast ~= 0
    local areas, soft
    if adjust and M.choice(read, "page_bg_area") == "text" then
        areas = self:areas(w, h)
        soft = M.choice(read, "page_bg_edge") == "soft"
    end
    -- A soft edge is a gradient, which 16 greys turn into steps.
    local dither = btype == BB.TYPE_BB8 and Device:hasEinkScreen()
        and ((areas and soft) or Device.screen.sw_dithering) and true or false
    local parts = { file.stamp, w, h, btype, scaling, tostring(plan.invert), brightness, contrast,
                    tostring(soft), tostring(dither) }
    for _i, a in ipairs(areas or {}) do
        for _j, k in ipairs({ "x0", "x1", "y0", "y1", "fl", "fr", "ft", "fb" }) do
            parts[#parts + 1] = a[k]
        end
    end
    local key = table.concat(parts, "|")
    if self.image and self.image_key == key then return self.image end

    self:dropComposed()
    if self.image then self.image:free() end
    self.image, self.image_key = nil, nil
    -- See-through parts show the page: white, or black at night when the image
    -- is shown as drawn.
    local bb = M.load(file.path, w, h, scaling, btype, plan.invert and 0 or 255)
    if not bb then error("cannot read image " .. file.path) end
    if adjust then
        M.applyLUT(bb, M.levelsLUT(M.greys(bb), brightness, contrast), areas, soft)
    end
    if plan.invert then bb:invertRect(0, 0, w, h) end
    if dither then
        local d = BB.new(w, h, btype)
        d:ditherblitFrom(bb, 0, 0, 0, 0, w, h)
        bb:free()
        bb = d
    end
    self.image, self.image_key = bb, key
    return bb
end

-- paint(bb, x, y, before) -> true when the blended page was drawn; otherwise
-- the caller draws the plain one. An error turns the background off until a
-- setting changes or the book is reopened.
function Background:paint(bb, x, y, before)
    local ok, res = xpcall(function()
        local view = self.view
        local page = self.plugin.ui.document.buffer
        if not page then return end
        local BB = require("ffi/blitbuffer")
        local btype = page:getType()
        if btype ~= BB.TYPE_BB8 and btype ~= BB.TYPE_BBRGB32 then return end
        local ox, oy = view.state.offset.x, view.state.offset.y
        local w, h = page:getWidth(), page:getHeight()
        local full_w = math.max(view.dimen.w, w + ox)
        local full_h = math.max(view.dimen.h, h + oy)
        local image = self:prepared(full_w, full_h, btype)
        if not image then self:dropComposed() return end
        local after = self:bufferTag()
        local c = self.composed
        if c and (c:getWidth() ~= w or c:getHeight() ~= h or c:getType() ~= btype) then
            self:dropComposed()
            c = nil
        end
        if not c or M.needsCompose(before, after, self.composed_tag) then
            if not c then
                c = BB.new(w, h, btype)
                self.composed = c
            end
            self.composed_tag = nil
            M.compose(page, image, c, ox, oy)
            self.composed_tag = after
            self.compose_count = (self.compose_count or 0) + 1
        end
        bb:blitFrom(c, x + ox, y + oy, 0, 0, w, h)
        return true
    end, debug.traceback)
    if not ok then
        self:free()
        self.failed = true
        require("logger").warn("bookends: page background turned off:", res)
        return false
    end
    return res
end

return M
