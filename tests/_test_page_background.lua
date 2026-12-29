-- Page backgrounds: everything in bookends_page_background.lua that can be
-- decided without KOReader - which file is shown and how at night, how stored
-- settings read, where the text area and its fade lie, how an image is laid
-- out, and when a page has to be blended again.
--
-- Usage: luajit tests/_test_page_background.lua
package.path = "./?.lua;" .. package.path
local PB = dofile("bookends_page_background.lua")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected=" .. tostring(b) .. " got=" .. tostring(a), 2) end
end
local function reader(t) return function(k) return t[k] end end

test("a dark file pairs with its image across extensions and is never listed", function()
    local e = PB.entries({ "paper.png", "paper.dark.jpg", "Dots.PNG", "notes.txt", ".hidden.png", "lone.dark.png" })
    eq(#e, 2)
    eq(e[1].file, "Dots.PNG"); eq(e[1].dark, nil)
    eq(e[2].file, "paper.png"); eq(e[2].dark, "paper.dark.jpg"); eq(e[2].label, "paper")
end)

test("dots in a name are kept", function()
    local base, dark = PB.split("v1.2 paper.png")
    eq(base, "v1.2 paper"); eq(dark, false)
end)

test("unknown stored choices read as the default", function()
    eq(PB.choice(reader{ page_bg_scaling = "fit" }, "page_bg_scaling"), "auto")
    eq(PB.choice(reader{ page_bg_night = 7 }, "page_bg_night"), "invert")
    eq(PB.choice(reader{}, "page_bg_edge"), "soft")
    eq(PB.choice(reader{}, "page_bg_quality"), "fast")
    eq(PB.choice(reader{}, "page_bg_numbers"), "clear")
    eq(PB.choice(reader{ page_bg_edge = "hard" }, "page_bg_edge"), "hard")
end)

test("levels are clamped whole numbers", function()
    eq(PB.level(reader{ k = 250 }, "k"), 100)
    eq(PB.level(reader{ k = -101 }, "k"), -100)
    eq(PB.level(reader{ k = "junk" }, "k"), 0)
    eq(PB.level(reader{}, "k"), 0)
end)

test("night rules", function()
    local function p(night, dark, set)
        local r = PB.nightPlan(night, dark, set)
        return tostring(r.dark) .. "," .. tostring(r.invert) .. "," .. r.suffix
    end
    eq(p(false, true, "invert"), "false,false,", "by day the dark file is ignored")
    eq(p(true, true, "invert"), "true,true,night_", "a dark file is shown as drawn")
    eq(p(true, true, "keep"), "true,true,night_")
    eq(p(true, false, "invert"), "false,false,", "the frame's own inversion does it")
    eq(p(true, false, "keep"), "false,true,night_")
    local b, c = PB.levelKeys(PB.nightPlan(true, true, "invert"))
    eq(b, "page_bg_night_brightness"); eq(c, "page_bg_night_contrast")
    b = PB.levelKeys(PB.nightPlan(true, false, "invert"))
    eq(b, "page_bg_brightness", "an inverted image keeps the day values")
end)

test("automatic scaling tiles small images only", function()
    eq(PB.resolveScaling("auto", 256, 256, 1236, 1648), "tile")
    eq(PB.resolveScaling("auto", 618, 824, 1236, 1648), "tile")
    eq(PB.resolveScaling("auto", 1236, 200, 1236, 1648), "stretch")
    eq(PB.resolveScaling("auto", nil, nil, 1236, 1648), "stretch")
    eq(PB.resolveScaling("fill", 10, 10, 1236, 1648), "fill")
end)

test("fill keeps the centre, in the screen's shape", function()
    local x, y, w, h = PB.fillCrop(2000, 1000, 500, 1000)
    eq(x, 750); eq(y, 0); eq(w, 500); eq(h, 1000)
    x, y, w, h = PB.fillCrop(100, 100, 200, 100)
    eq(x, 0); eq(y, 25); eq(w, 100); eq(h, 50)
end)

local M = { left = 90, right = 60, top = 30, bottom = 45 }
local function area(g)
    g.w, g.h, g.margins = g.w or 1000, g.h or 1400, g.margins or M
    return PB.textAreas(g)
end

test("page mode: the area passes the text by a third of each margin", function()
    local a = area{ header = 20 }
    eq(#a, 1); a = a[1]
    eq(a.x0, 60); eq(a.x1, 960)
    eq(a.y0, 40); eq(a.y1, 1370)
    eq(a.fl, 60); eq(a.fr, 40); eq(a.ft, 20); eq(a.fb, 30)
end)

test("scroll mode: text runs the full height, so the area does", function()
    local a = area{ header = 20, scroll = true }[1]
    eq(a.y0, 0); eq(a.y1, 1400); eq(a.x0, 60)
end)

test("two pages: each has its own area, covering its text", function()
    local a = area{ page2_x = 470 }
    eq(#a, 2)
    eq(a[1].x0, 60); eq(a[1].x1, 1000 - 470 - 60 + 20)
    eq(a[2].x0, 470 + 60); eq(a[2].x1, 960)
end)

test("all the text gets the full effect, with no margins too", function()
    local a = area{ margins = { left = 0, right = 0, top = 0, bottom = 0 } }[1]
    eq(a.x0, 0); eq(a.x1, 1000); eq(a.y0, 0); eq(a.y1, 1400)
    for _i, x in ipairs{ 0, 999 } do eq(PB.ramp(x, a.x0, a.x1, a.fl, a.fr, true), 256) end
end)

test("hard edge stops dead; soft edge falls steadily to nothing", function()
    eq(PB.ramp(59, 60, 960, 60, 40, false), 0)
    eq(PB.ramp(60, 60, 960, 60, 40, false), 256)
    local last = 256
    for x = 959, 1010 do
        local v = PB.ramp(x, 60, 960, 60, 40, true)
        assert(v <= last and v >= 0, "not monotonic at " .. x)
        last = v
    end
    eq(last, 0)
    assert(PB.ramp(0, 60, 960, 60, 40, true) < 4, "the screen's edge is all but untouched")
end)

local function greys(med, lo, hi, spread) return { med = med, lo = lo, hi = hi, spread = spread } end
local MID = greys(128, 60, 200, 200)

test("brightness and contrast curves", function()
    local id = PB.levelsLUT(MID, 0, 0)
    for i = 0, 255 do eq(id[i], i) end
    local white = PB.levelsLUT(MID, 100, 0)
    eq(white[0], 255); eq(white[255], 255)
    local black = PB.levelsLUT(MID, -100, 0)
    eq(black[255], 0)
    local flat = PB.levelsLUT(greys(90, 60, 200, 200), 0, -100)
    eq(flat[0], 90); eq(flat[255], 90)
end)

test("more contrast shows on an image that is nearly all one grey", function()
    -- The numbers of the supplied Paper grain.
    local paper = greys(242, 232, 251, 33)
    local lut = PB.levelsLUT(paper, 0, 100)
    assert(lut[251] >= 250, "the light end stays white, got " .. lut[251])
    assert(lut[251] - lut[232] >= 51, "three e-ink greys between light and dark")
    -- The same at the dark end, for a night image.
    local night = PB.levelsLUT(greys(13, 4, 23, 33), 0, 100)
    assert(night[4] <= 5, "the dark end stays black, got " .. night[4])
    assert(night[23] - night[4] >= 51)
    -- It comes in steadily from no change.
    for c = 5, 100, 5 do
        local a, b = PB.levelsLUT(paper, 0, c - 5), PB.levelsLUT(paper, 0, c)
        assert(b[251] - b[232] >= a[251] - a[232], "at " .. c)
        assert(math.abs(b[242] - a[242]) <= 4, "jump at " .. c)
    end
end)

test("more contrast on a full-range image turns about its middle grey", function()
    local lut = PB.levelsLUT(MID, 0, 100)
    eq(lut[128], 128); eq(lut[138], 148); eq(lut[118], 108)
    eq(PB.levelsLUT(greys(255, 254, 255, 0), 0, 100)[255], 255, "all one grey")
end)

test("a page is blended again only when CREngine drew it again", function()
    eq(PB.needsCompose("p5", "p5", "p5"), false, "menu closing over the same page")
    eq(PB.needsCompose("p5", "p6", "p5"), true, "page turn")
    eq(PB.needsCompose(nil, "p5", "p5"), true, "same page, redrawn after a setting changed")
    eq(PB.needsCompose("p6", "p6", "p5"), true, "drawn while the background was off")
    eq(PB.needsCompose(nil, nil, nil), true, "no call cache")
end)

test("image size from the header", function()
    local png = "\137PNG\r\n\26\n\0\0\0\13IHDR\0\0\4\212\0\0\6\112"
    local w, h = PB.probeSize(png)
    eq(w, 1236); eq(h, 1648)
    local jpg = "\255\216\255\224\0\4ab\255\192\0\17\8\1\2\3\4\1\1\1\1"
    w, h = PB.probeSize(jpg)
    eq(w, 772); eq(h, 258)
    eq(PB.probeSize("GIF89a"), nil)
    eq(PB.probeSize(""), nil)
end)

test("the page's own blit is held back, everything else passes through", function()
    local log = {}
    local bb = { w = 7,
        blitFrom = function(_s, src) log[#log + 1] = "blit " .. tostring(src) end,
        paintRect = function(_s, x) log[#log + 1] = "rect " .. x end }
    local held
    local stand_in = PB.holdPage(bb, { buffer = "page" }, function(src, x) held = src .. x end)
    stand_in:blitFrom("page", 3)
    stand_in:blitFrom("other")
    stand_in:paintRect(9)
    eq(held, "page3"); eq(stand_in.w, 7)
    eq(table.concat(log, ";"), "blit other;rect 9")
end)

test("a changed background asks for the whole page until it is drawn", function()
    local set = { enabled = true }
    local settings = { isTrue = function(_s, k) return set[k] == true end,
        readSetting = function(_s, k) return set[k] end }
    local view = { drawPageView = function() end, drawScrollView = function() end }
    local bg = PB.attach({ settings = settings, ui = { rolling = true, view = view, document = {} } })
    bg.paint = function() return true end
    local function draw() view:drawPageView({}, 0, 0) end
    draw(); eq(bg:needsWholePage(), false, "none set")
    set[PB.KEY_IMAGE] = "a.png"; bg:changed()
    eq(bg:needsWholePage(), true, "picked"); draw(); eq(bg:needsWholePage(), false, "drawn")
    set[PB.KEY_IMAGE] = "b.png"; bg:changed()
    eq(bg:needsWholePage(), true, "another picked"); draw()
    set.enabled = false
    eq(bg:needsWholePage(), true, "Bookends turned off"); draw(); eq(bg:needsWholePage(), false, "off, drawn")
    set.enabled = true
    eq(bg:needsWholePage(), true, "Bookends turned on")
end)

-- ReaderView:paintTo ends by setting dialog.dithered from CREngine's own
-- picture count, which knows nothing of an image blended in afterwards. That
-- flag is what turns on the colour refresh (KOReader's framebuffer_mxcfb).
test("high quality flags a page with a background as having a picture on it", function()
    local was_device, was_ui = package.loaded["device"], package.loaded["ui/uimanager"]
    package.loaded["device"], package.loaded["ui/uimanager"] = { screen = {} }, {}
    local set = { enabled = true, [PB.KEY_IMAGE] = "a.png", page_bg_quality = "high" }
    local settings = { isTrue = function(_s, k) return set[k] == true end,
        readSetting = function(_s, k) return set[k] end }
    local dialog, from_cre = {}, nil
    local View = { drawPageView = function() end, drawScrollView = function() end }
    View.__index = View
    function View:paintTo(bb, x, y)
        self:drawPageView(bb, x, y)
        self.dialog.dithered = from_cre
    end
    local view = setmetatable({ dialog = dialog }, View)
    local bg = PB.attach({ settings = settings, ui = { rolling = true, view = view, document = {} } })
    local painted = true
    bg.paint = function() return painted end
    view:paintTo({}, 0, 0); eq(dialog.dithered, true, "background drawn")
    set.page_bg_quality = nil
    view:paintTo({}, 0, 0); eq(dialog.dithered, nil, "fast, the default")
    from_cre = true
    view:paintTo({}, 0, 0); eq(dialog.dithered, true, "fast, on a page with the book's own picture")
    from_cre, set.page_bg_quality = nil, "high"
    painted = false
    view:paintTo({ blitFrom = function() end }, 0, 0); eq(dialog.dithered, nil, "it could not be drawn")
    painted = true; set[PB.KEY_IMAGE] = nil; bg:changed()
    view:paintTo({}, 0, 0); eq(dialog.dithered, nil, "none set")
    from_cre = true
    view:paintTo({}, 0, 0); eq(dialog.dithered, true, "the book's own picture")
    from_cre, set[PB.KEY_IMAGE] = nil, "a.png"
    bg:detach()
    view:paintTo({}, 0, 0); eq(dialog.dithered, nil, "detached")
    eq(rawget(view, "paintTo"), nil, "hook removed")
    package.loaded["device"], package.loaded["ui/uimanager"] = was_device, was_ui
end)

-- KOReader's page numbers in the margin (ReaderPageMap) are text boxes filled
-- with white, copied over the page once the background is already on it.
test("the margin's page numbers go on as ink, and only over a background", function()
    local set = { enabled = true, [PB.KEY_IMAGE] = "a.png" }
    local settings = { isTrue = function(_s, k) return set[k] == true end,
        readSetting = function(_s, k) return set[k] end }
    local view = { drawPageView = function() end, drawScrollView = function() end }
    local PageMap = { paintTo = function(_s, bb, x, y) bb:blitFrom("label", x + 5, y + 6, 0, 0, 7, 8) end }
    PageMap.__index = PageMap
    local pagemap = setmetatable({}, PageMap)
    local bg = PB.attach({ settings = settings,
        ui = { rolling = true, view = view, document = {}, pagemap = pagemap } })
    local painted, log = true, {}
    bg.paint = function() return painted end
    local real = PB.ink
    PB.ink = function(_out, src, x, y, _ox, _oy, w, h) log[#log + 1] = table.concat({ "ink", src, x, y, w, h }, " "); return true end
    local bb = { blitFrom = function(_s, src, x, y) log[#log + 1] = table.concat({ "blit", tostring(src), tostring(x), tostring(y) }, " ") end }
    local function draw()
        log = {}
        view:drawPageView(bb, 0, 0); pagemap:paintTo(bb, 100, 200)
        return table.concat(log, ";")
    end
    eq(draw(), "ink label 105 206 7 8", "over a background")
    set.page_bg_numbers = "solid"
    eq(draw(), "blit label 105 206", "solid chosen")
    set.page_bg_numbers = nil
    painted = false
    eq(draw(), "blit label 105 206", "the background could not be drawn")
    painted = true; set[PB.KEY_IMAGE] = nil; bg:changed()
    eq(draw(), "blit label 105 206", "none set")
    set[PB.KEY_IMAGE] = "a.png"; bg:changed()
    PB.ink = function() return false end
    eq(draw(), "blit label 105 206", "a buffer that cannot go on as ink")
    draw(); bg:detach(); PB.ink = real; log = {}
    pagemap:paintTo(bb, 100, 200); eq(table.concat(log, ";"), "blit label 105 206", "detached")
    eq(rawget(pagemap, "paintTo"), nil, "hook removed")
end)

test("the choice for the margin's page numbers is offered only when the book shows them", function()
    eq(PB.numbersShown(nil), false)
    eq(PB.numbersShown({}), false, "no page map module")
    eq(PB.numbersShown({ pagemap = { has_pagemap = true } }), false, "not shown")
    eq(PB.numbersShown({ pagemap = { show_page_labels = true } }), false, "book has none")
    eq(PB.numbersShown({ pagemap = { has_pagemap = true, show_page_labels = true } }), true)
end)

-- One image for all books, and a book may have its own (or none) instead.
local function shelf(shared)
    local set, book = { enabled = true, [PB.KEY_IMAGE] = shared }, {}
    local function store(t)
        return { isTrue = function(_s, k) return t[k] == true end,
            readSetting = function(_s, k) return t[k] end,
            saveSetting = function(_s, k, v) t[k] = v end,
            delSetting = function(_s, k) t[k] = nil end }
    end
    local plugin = { settings = store(set), ui = { rolling = true, document = {}, doc_settings = store(book),
        view = { drawPageView = function() end, drawScrollView = function() end } } }
    return plugin, set, book
end

test("a book's own image is used instead of the one for all books", function()
    local plugin, set, book = shelf("a.png")
    local bg = PB.attach(plugin)
    eq(PB.image(plugin), "a.png"); eq(PB.hasOwn(plugin), false)
    PB.setOwn(plugin, true)
    eq(PB.hasOwn(plugin), true); eq(PB.image(plugin), "a.png", "starts from the image in use")
    PB.setImage(plugin, "b.png")
    eq(PB.image(plugin), "b.png"); eq(bg:reader()(PB.KEY_IMAGE), "b.png", "drawn"); eq(set[PB.KEY_IMAGE], "a.png", "other books keep theirs")
    PB.setImage(plugin, nil)
    eq(PB.image(plugin), nil, "none for this book"); eq(PB.hasOwn(plugin), true); eq(bg:isOn(), false)
    eq(set[PB.KEY_IMAGE], "a.png")
    PB.setOwn(plugin, false)
    eq(PB.image(plugin), "a.png"); eq(PB.hasOwn(plugin), false); eq(bg:isOn(), true); eq(next(book), nil, "nothing left in the book")
    PB.setImage(plugin, "c.png"); eq(set[PB.KEY_IMAGE], "c.png", "for all books again"); eq(next(book), nil)
end)

test("a book can have an image where the others have none", function()
    local plugin, set = shelf(nil)
    local bg = PB.attach(plugin)
    PB.setOwn(plugin, true); eq(PB.hasOwn(plugin), true); eq(bg:isOn(), false)
    PB.setImage(plugin, "b.png"); eq(bg:isOn(), true); eq(set[PB.KEY_IMAGE], nil)
    eq(bg:reader()("enabled"), true, "every other setting is the shared one")
    plugin.ui.doc_settings = nil
    eq(PB.image(plugin), nil, "no book open"); eq(PB.hasOwn(plugin), false)
    PB.setOwn(plugin, true); eq(PB.hasOwn(plugin), false)
end)

test("the colour refresh is asked for only in high quality with a background on a colour screen", function()
    local set = { enabled = true, [PB.KEY_IMAGE] = "a.png", page_bg_quality = "high" }
    local settings = { isTrue = function(_s, k) return set[k] == true end,
        readSetting = function(_s, k) return set[k] end }
    local view = { drawPageView = function() end, drawScrollView = function() end }
    local bg = PB.attach({ settings = settings, ui = { rolling = true, view = view, document = {} } })
    local kaleido, colour = true, true
    local was = package.loaded["device"]
    package.loaded["device"] = { hasKaleidoWfm = function() return kaleido end,
        screen = { isColorEnabled = function() return colour end } }
    eq(bg:wantsColourRefresh(), true)
    set.page_bg_quality = nil; eq(bg:wantsColourRefresh(), false, "fast"); set.page_bg_quality = "high"
    colour = false; eq(bg:wantsColourRefresh(), false, "colour turned off"); colour = true
    kaleido = false; eq(bg:wantsColourRefresh(), false, "no colour screen"); kaleido = true
    set[PB.KEY_IMAGE] = nil; eq(bg:wantsColourRefresh(), false, "no background")
    set[PB.KEY_IMAGE] = "a.png"
    package.loaded["device"].hasKaleidoWfm = nil
    eq(bg:wantsColourRefresh(), false, "a KOReader without the check")
    package.loaded["device"] = was
end)

-- A page turn is queued as "partial", which KOReader sends on many screens as
-- an update of every pixel; over an image that is a flash of the whole page.
do
    local was_device, was_ui = package.loaded["device"], package.loaded["ui/uimanager"]
    local sent
    local Fb = { waveform_reagl = 4, waveform_color_reagl = 11, night_is_reagl = true, CFA_PROCESSING_FLAG = 1536 }
    Fb.__index = Fb
    function Fb:refreshPartialImp() sent = "koreader's own" end
    -- what KOReader's driver code would make an update of everything
    function Fb:mech_refresh(flash, wfm, _x, _y, _w, _h, dither)
        local whole = flash or wfm == self.waveform_reagl or wfm == self.waveform_color_reagl
            or (self.night_mode and self.night_is_reagl)
        sent = ("wfm %d dither=%s flags=%d %s"):format(wfm, tostring(dither), self.update_data.flags, whole and "all" or "changed")
        if self.broken then error("ioctl") end
    end
    -- turn(mode, dither, w, h) -> what a repaint with that refresh queued sent
    local function rig(set)
        local screen = setmetatable({ update_data = { flags = 0 }, isColorEnabled = function() return true end,
            getWidth = function() return 100 end, getHeight = function() return 200 end }, Fb)
        package.loaded["device"] = { screen = screen, hasKaleidoWfm = function() return true end }
        local um = {}
        package.loaded["ui/uimanager"] = um
        set.enabled = true; set[PB.KEY_IMAGE] = "a.png"
        local settings = { isTrue = function(_s, k) return set[k] == true end, readSetting = function(_s, k) return set[k] end }
        local View = { drawPageView = function() end, drawScrollView = function() end }
        View.__index = View
        function View:paintTo(bb, x, y) self:drawPageView(bb, x, y); self.dialog.dithered = nil end
        local view = setmetatable({ dialog = {} }, View)
        local bg = PB.attach({ settings = settings, ui = { rolling = true, view = view, document = {} } })
        bg.paint = function() return true end
        local function turn(mode, w, h)
            um._refresh_stack = { { mode = mode, region = { x = 0, y = 0, w = w or 100, h = h or 200 } } }
            sent = "nothing"
            view:paintTo({ blitFrom = function() end }, 0, 0)
            eq(um._refresh_stack[1].mode, mode)
            if mode == "partial" then
                screen.update_data.flags = 0
                screen:refreshPartialImp(0, 0, w or 100, h or 200, view.dialog.dithered)
            end
            return sent
        end
        return turn, bg, screen
    end
    local OWN, CHANGED = "koreader's own", "wfm 4 dither=nil flags=0 changed"

    test("a page turn over a background refreshes only what changed", function()
        local set = {}
        local turn, bg, screen = rig(set)
        eq(turn("partial"), OWN, "the image is not on the screen yet")
        eq(turn("partial"), CHANGED); eq(turn("partial"), CHANGED)
        eq(turn("partial", 100, 40), OWN, "not a page turn")
        bg:changed(); eq(turn("partial"), OWN, "the image changed"); eq(turn("partial"), CHANGED)
        set[PB.KEY_IMAGE] = nil; eq(turn("partial"), OWN, "no background")
        set[PB.KEY_IMAGE] = "a.png"; eq(turn("partial"), OWN, "back on"); eq(turn("partial"), CHANGED)
        turn("full"); eq(rawget(screen, "refreshPartialImp"), nil, "KOReader's periodic and chapter refresh")
        bg:detach(); eq(turn("partial"), OWN, "detached")
    end)

    test("a high quality turn keeps the colour waveform and its boost", function()
        local turn = rig{ page_bg_quality = "high" }
        turn("partial"); eq(turn("partial"), "wfm 11 dither=true flags=1536 changed")
    end)

    test("so do turns at night", function()
        local turn, _bg, screen = rig{}
        screen.night_mode = true
        turn("partial"); eq(turn("partial"), CHANGED)
    end)

    test("a turn waits for the one before it to finish on the screen", function()
        local turn, _bg, screen = rig{}
        local waited = {}
        screen.mech_wait_update_complete = function(_fb, marker) waited[#waited + 1] = marker end
        turn("partial"); eq(#waited, 0)
        screen.marker = 0; turn("partial"); eq(#waited, 0, "nothing sent yet")
        screen.marker = 7; turn("partial"); eq(table.concat(waited, ","), "7")
        screen.dont_wait_for_marker = 7; turn("partial"); eq(#waited, 1, "KOReader has waited for it already")
    end)

    test("the screen object is put back after each turn, whatever happens", function()
        local turn, _bg, screen = rig{}
        turn("partial"); screen.broken = true
        eq(pcall(turn, "partial"), false)
        for _i, k in ipairs{ "refreshPartialImp", "waveform_reagl", "waveform_color_reagl", "night_is_reagl" } do
            eq(rawget(screen, k), nil, k)
        end
        screen.broken = nil; turn("partial"); eq(rawget(screen, "refreshPartialImp"), nil)
    end)

    test("a screen that never redraws everything for a page turn is left alone", function()
        local turn, _bg, screen = rig{}
        screen.waveform_reagl = false
        turn("partial"); eq(turn("partial"), OWN)
    end)
    package.loaded["device"], package.loaded["ui/uimanager"] = was_device, was_ui
end

test("quality is offered only where the screen can do something with it", function()
    local was = package.loaded["device"]
    package.loaded["device"] = { screen = { hw_dithering = true } }
    eq(PB.qualityMatters(), true)
    package.loaded["device"] = { screen = { hw_dithering = false } }
    eq(PB.qualityMatters(), false)
    package.loaded["device"] = was
end)

-- Images from another folder: a fake file system and folder.
do
    local fs = {
        ["/books/art"] = "directory",
        ["/books/art/linen.png"] = "file", ["/books/art/linen.dark.jpg"] = "file",
        ["/books/art/linen.Dark.png"] = "file", ["/books/art/lone.png"] = "file",
        ["/data/bg"] = "directory", ["/data/bg/paper.png"] = "file",
    }
    package.loaded["libs/libkoreader-lfs"] = {
        attributes = function(path, what)
            local mode = fs[path]
            if not mode then return nil end
            if what == "mode" then return mode end
            return { mode = mode, size = 1, modification = 1 }
        end,
        dir = function(dir)
            local names = {}
            for path in pairs(fs) do
                local d, f = path:match("^(.*)/([^/]+)$")
                if d == dir then names[#names + 1] = f end
            end
            local i = 0
            return function() i = i + 1; return names[i] end
        end,
    }
    package.loaded["ffi/util"] = { realpath = function(p) return p end }
    local real_dir = PB.dir
    PB.dir = function() return "/data/bg" end

    test("an image in the folder is kept by name, one elsewhere by full path", function()
        eq(PB.stored("/data/bg/paper.png"), "paper.png")
        eq(PB.stored("/books/art/linen.png"), "/books/art/linen.png")
        eq(PB.pathOf("paper.png"), "/data/bg/paper.png")
        eq(PB.pathOf("/books/art/linen.png"), "/books/art/linen.png")
        eq(PB.label("/books/art/linen.png"), "linen")
        eq(PB.label("paper.png"), "paper")
    end)

    test("the night version of an image elsewhere is found beside it, first by name", function()
        eq(PB.darkBeside("/books/art/linen.png"), "/books/art/linen.Dark.png")
        eq(PB.darkBeside("/books/art/lone.png"), nil)
        eq(PB.darkBeside("/nowhere/x.png"), nil)
    end)

    test("an image elsewhere is shown, with its night version", function()
        local set = { enabled = true, [PB.KEY_IMAGE] = "/books/art/linen.png" }
        local settings = { readSetting = function(_s, k) return set[k] end,
            isTrue = function(_s, k) return set[k] == true end }
        local view = { drawPageView = function() end, drawScrollView = function() end }
        local bg = PB.attach({ settings = settings, ui = { rolling = true, view = view, document = {} } })
        local main, dark = bg:files(set[PB.KEY_IMAGE])
        eq(main and main.path, "/books/art/linen.png")
        eq(dark and dark.path, "/books/art/linen.Dark.png")
        main = bg:files("paper.png")
        eq(main and main.path, "/data/bg/paper.png")
        eq((bg:files("/books/art/gone.png")), nil)
    end)

    PB.dir = real_dir
end

io.write(string.format("%d passed, %d failed\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
