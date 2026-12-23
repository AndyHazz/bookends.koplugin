-- Pure-Lua test for bookends_preset_scale: a preset's pixel values follow the
-- screen scale it was made at, and nothing that is not a pixel value moves.
-- Run: cd into the plugin dir, then `luajit tests/_test_preset_scale.lua`.
local PS = dofile("bookends_preset_scale.lua")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected=" .. tostring(b) .. " got=" .. tostring(a), 2) end
end

local function sample()
    return {
        name = "Sample", author = "x", px_scale = 1.0,
        defaults = { font_size = 14, font_scale = 100, margin_top = 10, margin_bottom = 12,
                     margin_left = 18, margin_right = 20, overlap_gap = 50,
                     truncation_priority = "center" },
        positions = {
            tl = { lines = { "%title{200} · %book_pct{2}", "%bar{100v10}" },
                   line_font_size = { 12, 14 }, line_v_nudge = { -3, [2] = 4 },
                   line_h_nudge = { [2] = 1 }, line_bar_height = { [2] = 6 },
                   line_bar_unread_height = { [2] = 2 }, v_offset = 5, h_offset = -7,
                   line_bar_markers = { [2] = { top = { offset = 3, size = 60 } } },
                   line_bar_colors = { [2] = { border_thickness = 2, fill = { grey = 40 },
                                               tick_height_pct = 50 } } },
            bc = { lines = { "%datetime{%d %B} %plugin_content{readtimer} %bar{v8} %bar{300}" } },
        },
        progress_bars = {
            { enabled = true, height = 5, margin_v = 68, margin_left = 4, margin_right = 0,
              unread_height = 1, band_offset = 6, v_anchor = "bottom", style = "solid",
              markers = { bottom = { offset = 2, size = 50 } },
              colors = { border_thickness = 1, tick_width_multiplier = 2,
                         tick_height_pct = 30, fill = { grey = 0 } } },
        },
        text_color = { grey = 30 },
    }
end

test("scalePx rounds, keeps sign, and never rounds a real value to zero", function()
    eq(PS.scalePx(10, 1.5), 15)
    eq(PS.scalePx(-3, 2), -6)
    eq(PS.scalePx(1, 0.4), 1, "1px stays visible")
    eq(PS.scalePx(-1, 0.4), -1)
    eq(PS.scalePx(0, 3), 0)
    eq(PS.scalePx(5, 1.25), 6, "6.25 rounds to 6")
    eq(PS.scalePx(nil, 2), nil)
end)

test("rescale doubles every pixel value", function()
    local p = PS.rescale(sample(), 2)
    local d = p.defaults
    eq(d.margin_top, 20); eq(d.margin_bottom, 24); eq(d.margin_left, 36)
    eq(d.margin_right, 40); eq(d.overlap_gap, 100)
    local tl = p.positions.tl
    eq(tl.line_v_nudge[1], -6); eq(tl.line_v_nudge[2], 8); eq(tl.line_h_nudge[2], 2)
    eq(tl.line_bar_height[2], 12); eq(tl.line_bar_unread_height[2], 4)
    eq(tl.v_offset, 10); eq(tl.h_offset, -14)
    eq(tl.line_bar_markers[2].top.offset, 6)
    eq(tl.line_bar_colors[2].border_thickness, 4)
    local b = p.progress_bars[1]
    eq(b.height, 10); eq(b.margin_v, 136); eq(b.margin_left, 8); eq(b.margin_right, 0)
    eq(b.unread_height, 2); eq(b.band_offset, 12)
    eq(b.markers.bottom.offset, 4); eq(b.colors.border_thickness, 2)
end)

test("rescale leaves fonts, percentages, colours and multipliers alone", function()
    local p = PS.rescale(sample(), 2)
    eq(p.defaults.font_size, 14); eq(p.defaults.font_scale, 100)
    eq(p.positions.tl.line_font_size[1], 12)
    eq(p.positions.tl.line_bar_markers[2].top.size, 60, "marker size is a %")
    eq(p.positions.tl.line_bar_colors[2].tick_height_pct, 50)
    eq(p.positions.tl.line_bar_colors[2].fill.grey, 40)
    local b = p.progress_bars[1]
    eq(b.colors.tick_width_multiplier, 2); eq(b.colors.tick_height_pct, 30)
    eq(b.markers.bottom.size, 50); eq(b.colors.fill.grey, 0)
    eq(p.text_color.grey, 30); eq(p.defaults.truncation_priority, "center")
    eq(p.px_scale, 1.0, "rescale does not restamp")
end)

test("rescale does not touch the original", function()
    local s = sample()
    PS.rescale(s, 3)
    eq(s.defaults.margin_top, 10); eq(s.progress_bars[1].margin_v, 68)
    eq(s.positions.tl.lines[2], "%bar{100v10}")
end)

test("scaleLine rescales inline bar sizes and width caps only", function()
    eq(PS.scaleLine("%title{200} · %book_pct{2}", 2), "%title{400} · %book_pct{2}")
    eq(PS.scaleLine("%bar{100v10}", 2), "%bar{200v20}")
    eq(PS.scaleLine("%bar{v8} %bar{300}", 0.5), "%bar{v4} %bar{150}")
    eq(PS.scaleLine("%datetime{%d %B} %plugin_content{readtimer}", 2),
        "%datetime{%d %B} %plugin_content{readtimer}")
    eq(PS.scaleLine("%book_pct_left{1} %book_finish_date{%d}", 2),
        "%book_pct_left{1} %book_finish_date{%d}")
    eq(PS.scaleLine("%calibre{12}", 2), "%calibre{12}", "a calibre column name, not a width")
    eq(PS.scaleLine("%chap_title{150}%author{90}", 1.5), "%chap_title{225}%author{135}")
    eq(PS.scaleLine("no braces %title", 2), "no braces %title")
    eq(PS.scaleLine("%bar{wide}", 2), "%bar{wide}", "unparseable content is left as written")
end)

test("adapt leaves a preset without px_scale exactly as it is", function()
    local s = sample(); s.px_scale = nil
    eq(PS.adapt(s, 2.06), s)
end)

test("adapt ignores a scale within rounding distance of this screen", function()
    local s = sample(); s.px_scale = 2.06
    eq(PS.adapt(s, 2.07), s)
end)

test("adapt ignores nonsense scales", function()
    for _i, bad in ipairs({ 0, -1, 99, "2.06", 0.1 }) do
        local s = sample(); s.px_scale = bad
        eq(PS.adapt(s, 2.06), s, "px_scale=" .. tostring(bad))
    end
    local s = sample()
    eq(PS.adapt(s, nil), s, "no screen scale")
end)

test("adapt rescales by mine / theirs and stamps mine", function()
    local s = sample(); s.px_scale = 1.263
    local p = PS.adapt(s, 2.06)
    eq(p.px_scale, 2.06)
    -- 68 * 2.06 / 1.263 = 110.9
    eq(p.progress_bars[1].margin_v, 111)
    eq(s.progress_bars[1].margin_v, 68, "original untouched")
    -- Loading the adapted copy again on the same screen changes nothing.
    eq(PS.adapt(p, 2.06), p)
end)

test("a round trip through another scale returns within a pixel", function()
    local s = sample(); s.px_scale = 2.06
    local there = PS.adapt(s, 1.263)
    local back = PS.adapt(there, 2.06)
    local function near(a, b, what) assert(math.abs(a - b) <= 1, what .. ": " .. a .. " vs " .. b) end
    near(back.defaults.margin_left, s.defaults.margin_left, "margin_left")
    near(back.progress_bars[1].margin_v, s.progress_bars[1].margin_v, "margin_v")
    near(back.positions.tl.line_v_nudge[1], s.positions.tl.line_v_nudge[1], "nudge")
end)

test("currentScale reads KOReader's factor back through scaleBySize", function()
    local function screen(w, dpi_scale)
        return { scaleBySize = function(_self, px)
            local size_scale = w / 600
            return math.ceil(px * (size_scale + (dpi_scale or size_scale)) / 2)
        end }
    end
    eq(PS.currentScale(screen(1236)), 2.06)
    eq(PS.currentScale(screen(1072)), 1.787)
    eq(PS.currentScale(screen(1080, 400 / 160)), 2.15, "a DPI override counts")
end)

io.write(string.format("%d passed, %d failed\n", pass, fail))
if fail > 0 then os.exit(1) end
