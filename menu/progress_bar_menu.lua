--- Full-width progress bar menus: list of bars, per-bar configuration,
-- and the bar-margin adjuster dialog.
local DialogHelpers = require("bookends_dialog_helpers")
local UIManager = require("ui/uimanager")
local Utils = require("bookends_utils")
local Screen = require("device").screen
local Colour = require("bookends_colour")
local _ = require("bookends_i18n").gettext
local T = require("ffi/util").template
local OverlayWidget = require("bookends_overlay_widget")

-- ── Position relative to line text ─────────────────────────────────────────
-- A full-width bar can be placed relative to the text band (band_offset)
-- rather than raw from the screen edge (margin_v); see OverlayWidget.bandBarY.
-- These convert between the two using the paint's own computeBarRect and the
-- band edges it recorded, so the bar never jumps when the option changes.

-- The bar's top edge and thickness as the paint would place it right now.
local function currentBarY(self, bar_cfg)
    local _x, y, _w, h = self._computeBarRect(bar_cfg, 0, 0, Screen:getWidth(), Screen:getHeight(),
        self._bs_strip_h or 0, self._band_extents)
    return y, h
end

-- Store in margin_v where the bar is now, measured the raw way. Done whenever
-- band_offset changes, so an older bookends, which ignores band_offset, draws
-- the bar in the same place on this screen.
local function syncMarginV(self, bar_cfg)
    local y, h = currentBarY(self, bar_cfg)
    if (bar_cfg.v_anchor or "bottom") == "top" then
        bar_cfg.margin_v = y - (self._bs_strip_h or 0)
    else
        bar_cfg.margin_v = Screen:getHeight() - h - y
    end
end

-- Only a top or bottom bar, on a side that currently has text to follow.
local function canPositionRelative(self, bar_cfg)
    local anchor = bar_cfg.v_anchor or "bottom"
    local e = self._band_extents
    if not e then return false end
    if anchor == "top" then return e.top_any_enabled and true or false end
    if anchor == "bottom" then return e.bottom_any_enabled and true or false end
    return false
end

return function(Bookends)

function Bookends:buildProgressBarMenu()
    local items = {}

    local function swapBars(a, b, touchmenu_instance)
        self.progress_bars[a], self.progress_bars[b] = self.progress_bars[b], self.progress_bars[a]
        self.settings:saveSetting("progress_bar_" .. a, self.progress_bars[a])
        self.settings:saveSetting("progress_bar_" .. b, self.progress_bars[b])
        self:markDirty()
        if touchmenu_instance then
            touchmenu_instance.item_table = self:buildProgressBarMenu()
            touchmenu_instance:updateItems()
        end
    end

    local num_bars = #self.progress_bars
    for idx in ipairs(self.progress_bars) do
        table.insert(items, {
            text_func = function()
                local bar_cfg = self.progress_bars[idx]
                local label = _("Bar") .. " " .. idx
                if bar_cfg.enabled then
                    local type_label = bar_cfg.type == "chapter" and _("chapter") or _("book")
                    local anchor_labels = { top = _("top"), bottom = _("bottom"), left = _("left"), right = _("right") }
                    local orient = anchor_labels[bar_cfg.v_anchor or "bottom"]
                    return label .. " (" .. type_label .. ", " .. orient .. ")"
                end
                return label
            end,
            checked_func = function() return self.progress_bars[idx].enabled end,
            hold_callback = function(touchmenu_instance)
                local buttons = {}
                if idx > 1 then
                    table.insert(buttons, {{
                        text = _("Move up"),
                        callback = function()
                            UIManager:close(self._bar_manage_dialog)
                            swapBars(idx, idx - 1, touchmenu_instance)
                        end,
                    }})
                end
                if idx < num_bars then
                    table.insert(buttons, {{
                        text = _("Move down"),
                        callback = function()
                            UIManager:close(self._bar_manage_dialog)
                            swapBars(idx, idx + 1, touchmenu_instance)
                        end,
                    }})
                end
                if #buttons == 0 then return end
                local ButtonDialog = require("ui/widget/buttondialog")
                self._bar_manage_dialog = ButtonDialog:new(DialogHelpers.withClose({
                    title = T(_("Bar %1"), idx),
                    buttons = buttons,
                }))
                UIManager:show(self._bar_manage_dialog)
            end,
            sub_item_table_func = function()
                return self:buildSingleBarMenu(idx, self.progress_bars[idx])
            end,
        })
    end
    table.insert(items, {
        text = _("Long press to change render order"),
        enabled_func = function() return false end,
    })
    table.insert(items, {
        text = _("Inline progress bars can be added via the line editor"),
        enabled_func = function() return false end,
    })
    return items
end

function Bookends:buildSingleBarMenu(bar_idx, bar_cfg)
    local function saveBar()
        self.settings:saveSetting("progress_bar_" .. bar_idx, bar_cfg)
        self:markDirty()
    end

    local function isEnabled() return bar_cfg.enabled end

    return {
        {
            text = _("Enable"),
            checked_func = function() return bar_cfg.enabled end,
            callback = function()
                bar_cfg.enabled = not bar_cfg.enabled
                saveBar()
            end,
        },
        {
            text_func = function()
                return _("Type") .. ": " .. (bar_cfg.type == "chapter" and _("Chapter") or _("Book"))
            end,
            enabled_func = isEnabled,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                bar_cfg.type = bar_cfg.type == "book" and "chapter" or "book"
                saveBar()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
        },
        {
            text_func = function()
                local labels = {
                    off = _("Chapter ticks: off"),
                    all = _("Chapter ticks: all levels"),
                    level1 = _("Chapter ticks: top level"),
                    level2 = _("Chapter ticks: top 2 levels"),
                }
                return labels[bar_cfg.chapter_ticks or "off"]
            end,
            enabled_func = function() return bar_cfg.enabled and bar_cfg.type == "book" and bar_cfg.style ~= "pacman" end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                bar_cfg.chapter_ticks = Utils.cycleNext(
                    { "off", "level1", "level2", "all" },
                    bar_cfg.chapter_ticks or "off")
                saveBar()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
        },
        {
            text_func = function()
                local style_labels = { solid = _("Solid"), bordered = _("Bordered"), rounded = _("Rounded"), metro = _("Metro"), wavy = _("Wave"), radial = _("Radial"), radial_hollow = _("Radial hollow"), pacman = _("Pacman") }
                return _("Style") .. ": " .. (style_labels[bar_cfg.style] or _("Solid"))
            end,
            enabled_func = isEnabled,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                bar_cfg.style = Utils.cycleNext(
                    { "solid", "bordered", "rounded", "metro", "wavy", "radial", "radial_hollow", "pacman" },
                    bar_cfg.style or "solid")
                saveBar()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
        },
        {
            text_func = function()
                local labels = { top = _("Top"), bottom = _("Bottom"), left = _("Left"), right = _("Right") }
                return _("Anchor") .. ": " .. (labels[bar_cfg.v_anchor or "bottom"])
            end,
            enabled_func = isEnabled,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local new_anchor = Utils.cycleNext(
                    { "top", "bottom", "left", "right" },
                    bar_cfg.v_anchor or "bottom")
                bar_cfg.v_anchor = new_anchor
                -- An offset from one band means nothing against the other.
                bar_cfg.band_offset = nil
                local new_vert = new_anchor == "left" or new_anchor == "right"
                local cur_dir = bar_cfg.direction or "ltr"
                local cur_is_vert = cur_dir == "ttb" or cur_dir == "btt"
                if new_vert and not cur_is_vert then
                    bar_cfg.direction = "btt"
                elseif not new_vert and cur_is_vert then
                    bar_cfg.direction = nil
                end
                saveBar()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
        },
        {
            text_func = function()
                local style = bar_cfg.style or "solid"
                if style == "radial" or style == "radial_hollow" then
                    return _("Fill: clockwise")
                end
                local labels = {
                    ltr = _("Fill: left to right"),
                    rtl = _("Fill: right to left"),
                    ttb = _("Fill: top to bottom"),
                    btt = _("Fill: bottom to top"),
                }
                local is_side = bar_cfg.v_anchor == "left" or bar_cfg.v_anchor == "right"
                local default_dir = is_side and "ttb" or "ltr"
                return labels[bar_cfg.direction or default_dir]
            end,
            enabled_func = function()
                if not isEnabled() then return false end
                local style = bar_cfg.style or "solid"
                return style ~= "radial" and style ~= "radial_hollow"
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local style = bar_cfg.style or "solid"
                if style == "radial" or style == "radial_hollow" then return end
                local is_side = bar_cfg.v_anchor == "left" or bar_cfg.v_anchor == "right"
                local axis_locked = style == "metro" or style == "wavy"
                local cycle
                if axis_locked and is_side then
                    cycle = { "ttb", "btt" }
                elseif axis_locked then
                    cycle = { "ltr", "rtl" }
                else
                    cycle = { "ltr", "rtl", "ttb", "btt" }
                end
                local default_dir = is_side and "ttb" or "ltr"
                local cur = bar_cfg.direction or default_dir
                local next_dir = Utils.cycleNext(cycle, cur)
                bar_cfg.direction = next_dir ~= default_dir and next_dir or nil
                saveBar()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
        },
        {
            text_func = function()
                local is_radial = (bar_cfg.style or "solid") == "radial" or bar_cfg.style == "radial_hollow"
                local label = is_radial and _("Diameter") or _("Thickness")
                local default = is_radial and 60 or 20
                local read_val = bar_cfg.height or default
                if bar_cfg.unread_height ~= nil and bar_cfg.unread_height ~= read_val then
                    return label .. ": " .. read_val .. "/" .. bar_cfg.unread_height .. "px"
                end
                return label .. ": " .. read_val .. "px"
            end,
            enabled_func = isEnabled,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local is_radial = (bar_cfg.style or "solid") == "radial" or bar_cfg.style == "radial_hollow"
                local title = is_radial and _("Diameter") or _("Bar thickness")
                local default = is_radial and 60 or 20
                DialogHelpers.showNudgeGrid{
                    title = title,
                    rows = {
                        { label = _("Read"),   field = "height" },
                        { label = _("Unread"), field = "unread_height" },
                    },
                    get_value = function(field)
                        if field == "height" then return bar_cfg.height or default end
                        return bar_cfg.unread_height or bar_cfg.height or default
                    end,
                    set_value = function(field, value)
                        if field == "height" then
                            bar_cfg.height = value
                            -- If unread_height was implicitly tracking the
                            -- old read value, leave it nil so it keeps
                            -- tracking — only an explicit unread nudge
                            -- materialises the field.
                        else
                            -- Clear when unread matches read; nil means symmetric.
                            local read_val = bar_cfg.height or default
                            bar_cfg.unread_height = (value ~= read_val) and value or nil
                        end
                    end,
                    on_row_change = saveBar,
                    on_cancel = saveBar,
                    on_default = function()
                        bar_cfg.height = default
                        bar_cfg.unread_height = nil
                        saveBar()
                    end,
                    default_text = _("Default") .. " " .. default .. "px",
                    parent_menu = touchmenu_instance,
                }
            end,
        },
        {
            text = _("Position relative to line text"),
            help_text = _("Keep the bar a set distance from the lines of text at the top or bottom, so it stays in place when the text is bigger or smaller, for example on a different screen. Adjust margins then sets that distance; negative values move the bar in towards the text."),
            enabled_func = function()
                return isEnabled() and (bar_cfg.band_offset ~= nil or canPositionRelative(self, bar_cfg))
            end,
            checked_func = function() return bar_cfg.band_offset ~= nil end,
            keep_menu_open = true,
            callback = function()
                if bar_cfg.band_offset ~= nil then
                    syncMarginV(self, bar_cfg)          -- margin_v = where it is now
                    bar_cfg.band_offset = nil
                elseif canPositionRelative(self, bar_cfg) then
                    local y, h = currentBarY(self, bar_cfg)
                    bar_cfg.band_offset = OverlayWidget.bandOffsetFor(bar_cfg.v_anchor or "bottom",
                        y, h, self._band_extents, self._bs_strip_h or 0)
                end
                saveBar()
            end,
        },
        {
            text_func = function()
                return _("Adjust margins") .. " (" ..
                    (bar_cfg.band_offset or bar_cfg.margin_v or 0) .. "/" ..
                    (bar_cfg.margin_left or 0) .. "/" ..
                    (bar_cfg.margin_right or 0) .. ")"
            end,
            enabled_func = isEnabled,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                self:showBarMarginAdjuster(bar_cfg, bar_idx, touchmenu_instance)
            end,
        },
        {
            text_func = function()
                if bar_cfg.colors then
                    return _("Custom colors and tick marks") .. " (\u{2713})"
                end
                return _("Custom colors and tick marks")
            end,
            enabled_func = isEnabled,
            sub_item_table_func = function()
                local custom_items = {}

                -- Toggle
                table.insert(custom_items, {
                    text = _("Use custom colors"),
                    checked_func = function() return bar_cfg.colors ~= nil end,
                    callback = function()
                        if bar_cfg.colors then
                            bar_cfg.colors = nil
                        else
                            bar_cfg.colors = {}
                        end
                        saveBar()
                    end,
                    separator = true,
                })

                -- Color items (only functional when custom colors enabled)
                local bc = bar_cfg.colors or {}
                local color_items = self:_buildColorItems(bc, function()
                    bar_cfg.colors = bc
                    saveBar()
                end)
                for _, item in ipairs(color_items) do
                    local orig_enabled = item.enabled_func
                    item.enabled_func = function()
                        if not bar_cfg.colors then return false end
                        return orig_enabled == nil or orig_enabled()
                    end
                    table.insert(custom_items, item)
                end

                -- Per-bar tick height override
                table.insert(custom_items, {
                    text_func = function()
                        return _("Tick height") .. ": " .. (bc.tick_height_pct or 100) .. "%"
                    end,
                    enabled_func = function() return bar_cfg.colors ~= nil end,
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        self:showNudgeDialog(_("Tick height"), bc.tick_height_pct or 100, 1, 400, 100, "%",
                            function(val)
                                bc.tick_height_pct = val ~= 100 and val or nil
                                bar_cfg.colors = bc
                                saveBar()
                            end,
                            nil, nil, nil, touchmenu_instance)
                    end,
                    hold_callback = function(touchmenu_instance)
                        bc.tick_height_pct = nil
                        bar_cfg.colors = bc
                        saveBar()
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })

                -- Per-bar tick width override
                table.insert(custom_items, {
                    text_func = function()
                        local m = bc.tick_width_multiplier
                        if m then
                            return _("Tick width") .. ": " .. m .. "x"
                        end
                        return _("Tick width") .. ": " .. _("default") .. " (" .. self.DEFAULT_TICK_WIDTH_MULTIPLIER .. "x)"
                    end,
                    enabled_func = function() return bar_cfg.colors ~= nil end,
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        local current = bc.tick_width_multiplier or self.DEFAULT_TICK_WIDTH_MULTIPLIER
                        self:showNudgeDialog(_("Tick width"), current, 1, 5, self.DEFAULT_TICK_WIDTH_MULTIPLIER, "x",
                            function(val)
                                bc.tick_width_multiplier = val
                                bar_cfg.colors = bc
                                self._tick_cache = nil
                                saveBar()
                            end,
                            nil, 1, false, touchmenu_instance)
                    end,
                    hold_callback = function(touchmenu_instance)
                        bc.tick_width_multiplier = nil
                        bar_cfg.colors = bc
                        self._tick_cache = nil
                        saveBar()
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })

                -- Reset custom to defaults
                table.insert(custom_items, {
                    text = _("Reset custom to defaults"),
                    enabled_func = function() return bar_cfg.colors ~= nil end,
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        bar_cfg.colors = {}
                        self._tick_cache = nil
                        saveBar()
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })

                return custom_items
            end,
        },
        {
            text_func = function()
                return bar_cfg.markers and (_("Markers") .. " (\u{2713})") or _("Markers")
            end,
            enabled_func = isEnabled,
            sub_item_table_func = function()
                return self:buildBarMarkerMenu(bar_cfg, saveBar)
            end,
        },
    }
end

-- Markers submenu (#77) for a full-width bar. Mirrors the line editor's marker
-- menu but as TouchMenu items. Reads/writes bar_cfg.markers = { top=…, bottom=… }.
function Bookends:buildBarMarkerMenu(bar_cfg, saveBar)
    local MARKER_TYPE_CYCLE = { "off", "session", "book_open", "bookmarks", "today" }
    local LABELS = { off = _("Off"), session = _("Start of session"), book_open = _("Book opened"), bookmarks = _("Bookmarks"), today = _("Today") }
    local STYLE_CYCLE = { "chevron", "solid" }
    local STYLE_LABELS = { chevron = _("Chevron"), solid = _("Solid") }
    local function getS(slot) return bar_cfg.markers and bar_cfg.markers[slot] end
    local function markerHex(v)
        if type(v) == "table" and v.hex then return v.hex end
        if type(v) == "table" and v.grey then
            local g = string.format("%02X", v.grey); return "#" .. g .. g .. g
        end
        return nil
    end
    local function slotMenu(slot)
        local enabledSlot = function() local s = getS(slot); return s ~= nil and s.type ~= nil end
        return {
            {
                text_func = function()
                    local s = getS(slot); return _("Type") .. ": " .. (LABELS[(s and s.type) or "off"])
                end,
                keep_menu_open = true,
                callback = function(tmi)
                    local s = getS(slot)
                    local nt = Utils.cycleNext(MARKER_TYPE_CYCLE, (s and s.type) or "off")
                    bar_cfg.markers = bar_cfg.markers or {}
                    if nt == "off" then
                        bar_cfg.markers[slot] = nil
                        if next(bar_cfg.markers) == nil then bar_cfg.markers = nil end
                    else
                        bar_cfg.markers[slot] = bar_cfg.markers[slot] or { size = 50, offset = 0 }
                        bar_cfg.markers[slot].type = nt
                    end
                    saveBar(); if tmi then tmi:updateItems() end
                end,
            },
            {
                text_func = function() local s = getS(slot); return _("Style") .. ": " .. (STYLE_LABELS[s and s.style] or STYLE_LABELS.chevron) end,
                enabled_func = enabledSlot,
                keep_menu_open = true,
                callback = function(tmi)
                    if getS(slot) then
                        local cur = getS(slot).style == "solid" and "solid" or "chevron"
                        getS(slot).style = Utils.cycleNext(STYLE_CYCLE, cur)
                        saveBar()
                    end
                    if tmi then tmi:updateItems() end
                end,
            },
            {
                text_func = function() local s = getS(slot); return _("Size") .. ": " .. ((s and s.size) or 50) .. "%" end,
                enabled_func = enabledSlot,
                keep_menu_open = true,
                callback = function(tmi)
                    local s = getS(slot)
                    self:showNudgeDialog(_("Marker size"), (s and s.size) or 50, 10, 400, 50, "%",
                        function(val) if getS(slot) then getS(slot).size = val; saveBar() end end,
                        nil, nil, nil, tmi)
                end,
            },
            {
                text_func = function() local s = getS(slot); return _("Offset") .. ": " .. ((s and s.offset) or 0) .. "px" end,
                enabled_func = enabledSlot,
                keep_menu_open = true,
                callback = function(tmi)
                    local s = getS(slot)
                    self:showNudgeDialog(_("Marker offset"), (s and s.offset) or 0, -50, 200, 0, "px",
                        function(val) if getS(slot) then getS(slot).offset = val; saveBar() end end,
                        nil, nil, nil, tmi)
                end,
            },
            {
                text_func = function() local s = getS(slot); return (s and s.color) and (_("Colour") .. " \u{2713}") or _("Colour") end,
                enabled_func = enabledSlot,
                keep_menu_open = true,
                callback = function(tmi)
                    if Screen:isColorEnabled() then
                        self:showColourPicker(_("Marker colour"),
                            markerHex(getS(slot) and getS(slot).color), "#000000",
                            function(new_hex) if getS(slot) then getS(slot).color = Colour.toStorageShape(new_hex); saveBar() end end,
                            function() if getS(slot) then getS(slot).color = nil; saveBar() end end,
                            nil, tmi)
                    else
                        local v = getS(slot) and getS(slot).color
                        local byte = (type(v) == "table" and v.grey) or nil
                        local current = byte and math.floor((0xFF - byte) * 100 / 0xFF + 0.5) or 100
                        self:showNudgeDialog(_("Marker colour"), current, 0, 100, 100, "%",
                            function(val) if getS(slot) then getS(slot).color = { grey = 0xFF - math.floor(val * 0xFF / 100 + 0.5) }; saveBar() end end,
                            nil, nil, nil, tmi,
                            function() if getS(slot) then getS(slot).color = nil; saveBar() end end,
                            _("Default") .. " (" .. _("tick colour") .. ")")
                    end
                end,
            },
        }
    end
    return {
        {
            text_func = function() local s = getS("top"); return _("Top marker") .. ": " .. (LABELS[(s and s.type) or "off"]) end,
            sub_item_table_func = function() return slotMenu("top") end,
        },
        {
            text_func = function() local s = getS("bottom"); return _("Bottom marker") .. ": " .. (LABELS[(s and s.type) or "off"]) end,
            sub_item_table_func = function() return slotMenu("bottom") end,
        },
    }
end

function Bookends:showBarMarginAdjuster(bar_cfg, bar_idx, touchmenu_instance)
    local vert = bar_cfg.v_anchor == "left" or bar_cfg.v_anchor == "right"
    local setting_key = "progress_bar_" .. bar_idx
    local function persist()
        self.settings:saveSetting(setting_key, bar_cfg)
        self:markDirty()
    end
    -- Relative to the line text: the vertical row edits band_offset, which can
    -- go negative (into the band), and margin_v follows it for older versions.
    local relative = bar_cfg.band_offset ~= nil and not vert
    DialogHelpers.showNudgeGrid{
        title = _("Adjust margins"),
        rows = {
            { label = vert and _("Edge") or _("Vertical"),
              field = relative and "band_offset" or "margin_v",
              min_val = relative and -9999 or nil },
            { label = vert and _("Top") or _("Left"),      field = "margin_left" },
            { label = vert and _("Bottom") or _("Right"),  field = "margin_right" },
        },
        get_value = function(field) return bar_cfg[field] or 0 end,
        set_value = function(field, value)
            bar_cfg[field] = value
            if field == "band_offset" then syncMarginV(self, bar_cfg) end
        end,
        on_row_change = persist,
        on_cancel = persist,                 -- originals already restored; re-persist reverted state
        on_default = function()
            if relative then
                bar_cfg.band_offset = 0
                syncMarginV(self, bar_cfg)
            else
                bar_cfg.margin_v = 0
            end
            bar_cfg.margin_left = 0
            bar_cfg.margin_right = 0
            persist()
        end,
        default_text = _("Default") .. " 0",
        parent_menu = touchmenu_instance,
        -- No on_apply: values are already persisted live.
    }
end

end
