--- Presets carry their pixel values at the scale of the screen they were made on.
--
-- Text in bookends is sized in KOReader's scaled units (Screen:scaleBySize,
-- which grows with the screen's short side), but margins, bar heights and
-- offsets, line nudges and inline bar widths are stored as raw pixels. A preset
-- made on a 758px-wide screen and opened on a 1236px-wide one therefore gets
-- text 63% larger and every gap the same size, so bars that sat clear of the
-- text cut through it, and margins look pinched.
--
-- A preset records `px_scale`, the scaleBySize factor of the screen it was saved
-- on. Loading it on a screen with a different factor multiplies every pixel
-- value by mine / theirs, which lays it out as the author saw it, zoomed to fit.
-- The exception is where a full-width bar starts and ends: that is a share of the
-- screen's width, so it follows the widths (px_screen) rather than the text. The
-- two only differ when a DPI has been set on either side.
-- A preset without px_scale (everything saved before this existed) is left
-- alone: it was most likely made on the device that is loading it.
--
-- Deliberately NOT scaled: font sizes (already scaled by KOReader), percentages
-- (font_scale, tick/read height pcts, marker size, which is a % of a
-- screen-scaled base), colours, and tick_width_multiplier (a multiplier).
local M = {}

-- Ignore factors outside this range: no real screen is that far from another,
-- so a value out here is a hand-edited or corrupt file, not a different device.
local MIN_SCALE, MAX_SCALE = 0.3, 8
-- Below this relative difference, rescaling would only add rounding noise.
local TOLERANCE = 0.02

local function deepCopy(t)
    if type(t) ~= "table" then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = deepCopy(v) end
    return c
end

--- KOReader's own scale factor for this screen: (short side / 600, averaged with
--- the DPI override when one is set). Read back through scaleBySize itself rather
--- than re-deriving it, so a DPI override and any future change in KOReader are
--- picked up for free.
function M.currentScale(screen)
    local f = screen:scaleBySize(100000) / 100000
    return math.floor(f * 1000 + 0.5) / 1000
end

--- The screen a preset's pixel values are laid out for: its scale, and its size
--- and any DPI the user has set. The width is kept as well as the scale because
--- the scale follows the text: when a DPI is set it no longer says how much of
--- the width a bar covered. The height and DPI are only recorded, not used.
--- Short side first, so a preset saved in landscape reads the same.
function M.layoutOf(screen)
    local w, h = screen:getWidth(), screen:getHeight()
    return {
        px_scale = M.currentScale(screen),
        px_screen = { w = math.min(w, h), h = math.max(w, h),
                      dpi = screen.dpi_override and screen.dpi or nil },
    }
end

--- Stamp `preset` with a layoutOf() result.
function M.stamp(preset, layout)
    preset.px_scale = layout.px_scale
    preset.px_screen = deepCopy(layout.px_screen)
    return preset
end

local function valid(s)
    return type(s) == "number" and s >= MIN_SCALE and s <= MAX_SCALE
end
M.valid = valid

local function scalePx(v, f)
    if type(v) ~= "number" then return v end
    local r = math.floor(math.abs(v) * f + 0.5)
    -- A deliberate 1px nudge or border should not vanish on a smaller screen.
    if r == 0 and v ~= 0 then r = 1 end
    return v < 0 and -r or r
end
M.scalePx = scalePx

-- Brace contents that are NOT pixel widths (see Tokens.expand's brace handler).
local NON_PX_BRACE = {
    book_pct = true, book_pct_left = true, plugin_content = true,
    datetime = true, calibre = true, chap_time_left_eta = true,
    book_time_left_eta = true, book_finish_date = true,
}

--- Rescale the pixel values written into a line: %bar{W}, %bar{vH}, %bar{WvH}
--- and the %token{N} width caps.
function M.scaleLine(line, f)
    if type(line) ~= "string" or not line:find("{", 1, true) then return line end
    return (line:gsub("%%([%a_][%w_]*)(%b{})", function(name, brace)
        local content = brace:sub(2, -2)
        if name == "bar" then
            local w, h = content:match("^(%d*)v(%d+)$")
            if not h then w = content:match("^(%d+)$") end
            if not w and not h then return nil end
            local out = (w and w ~= "") and tostring(scalePx(tonumber(w), f)) or ""
            if h then out = out .. "v" .. scalePx(tonumber(h), f) end
            return "%bar{" .. out .. "}"
        end
        if NON_PX_BRACE[name] then return nil end
        local n = content:match("^(%d+)$")
        if not n then return nil end
        return "%" .. name .. "{" .. scalePx(tonumber(n), f) .. "}"
    end))
end

local function scaleFields(t, keys, f)
    if type(t) ~= "table" then return end
    for _i, k in ipairs(keys) do t[k] = scalePx(t[k], f) end
end

-- Per-line arrays (sparse, indexed by line number) holding pixel values.
local function scaleArray(arr, f)
    if type(arr) ~= "table" then return end
    for i, v in pairs(arr) do arr[i] = scalePx(v, f) end
end

local function scaleMarkers(markers, f)
    if type(markers) ~= "table" then return end
    for _i, side in ipairs({ "top", "bottom" }) do
        if type(markers[side]) == "table" then
            markers[side].offset = scalePx(markers[side].offset, f)
        end
    end
end

local function scaleColours(colours, f)
    if type(colours) == "table" then
        colours.border_thickness = scalePx(colours.border_thickness, f)
    end
end

--- A copy of `preset` with every pixel value multiplied by `f`. px_scale is left
--- as it was; the caller decides what the copy now claims to be.
--- `fx`, when given, is used instead for the ends of horizontal full-width bars.
function M.rescale(preset, f, fx)
    fx = fx or f
    local p = deepCopy(preset)
    scaleFields(p.defaults, { "margin_top", "margin_bottom", "margin_left",
        "margin_right", "overlap_gap", "v_offset", "h_offset" }, f)
    if type(p.positions) == "table" then
        for _k, pos in pairs(p.positions) do
            if type(pos) == "table" then
                scaleFields(pos, { "v_offset", "h_offset" }, f)
                scaleArray(pos.line_v_nudge, f)
                scaleArray(pos.line_h_nudge, f)
                scaleArray(pos.line_bar_height, f)
                scaleArray(pos.line_bar_unread_height, f)
                if type(pos.line_bar_markers) == "table" then
                    for _i, m in pairs(pos.line_bar_markers) do scaleMarkers(m, f) end
                end
                if type(pos.line_bar_colors) == "table" then
                    for _i, c in pairs(pos.line_bar_colors) do scaleColours(c, f) end
                end
                if type(pos.lines) == "table" then
                    for i, line in pairs(pos.lines) do pos.lines[i] = M.scaleLine(line, f) end
                end
            end
        end
    end
    if type(p.progress_bars) == "table" then
        for _i, bar in pairs(p.progress_bars) do
            if type(bar) == "table" then
                scaleFields(bar, { "height", "margin_v", "unread_height", "band_offset" }, f)
                -- On a side bar these are the gaps above and below it.
                local vertical = bar.v_anchor == "left" or bar.v_anchor == "right"
                scaleFields(bar, { "margin_left", "margin_right" }, vertical and f or fx)
                scaleMarkers(bar.markers, f)
                scaleColours(bar.colors, f)
            end
        end
    end
    return p
end

--- The preset as it should be loaded on a screen whose factor is `mine`: a
--- rescaled copy stamped with `mine` when it was made at a different scale,
--- otherwise the preset itself (unchanged, not copied). `my_screen` is this
--- screen's px_screen; without it, or without the preset's own, bar ends scale
--- with everything else.
function M.adapt(preset, mine, my_screen)
    if type(preset) ~= "table" or not valid(preset.px_scale) or not valid(mine) then
        return preset
    end
    local f = mine / preset.px_scale
    local theirs = type(preset.px_screen) == "table" and preset.px_screen.w
    local fx = f
    if my_screen and type(theirs) == "number" and theirs > 0 then
        local ratio = my_screen.w / theirs
        -- Same sanity check as the scale: a wild ratio is a bad file.
        if ratio >= MIN_SCALE / MAX_SCALE and ratio <= MAX_SCALE / MIN_SCALE then fx = ratio end
    end
    if math.abs(f - 1) < TOLERANCE then f = 1 end
    if math.abs(fx - 1) < TOLERANCE then fx = 1 end
    if f == 1 and fx == 1 then return preset end
    local p = M.rescale(preset, f, fx)
    p.px_scale = mine
    p.px_screen = nil   -- the other screen's; saving writes this one's
    return p
end

return M
