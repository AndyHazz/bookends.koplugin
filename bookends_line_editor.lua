--- Line-level editing: the InputDialog-based format editor and the
-- long-press manage dialog (delete/reorder/move-to-region).

local Colour = require("bookends_colour")
local ConfirmBox = require("ui/widget/confirmbox")
local Config = require("bookends_config")
local Device = require("device")
local DialogHelpers = require("bookends_dialog_helpers")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InputDialog = require("ui/widget/inputdialog")
local Tokens = require("bookends_tokens")
local UIManager = require("ui/uimanager")
local Utils = require("bookends_utils")
local util = require("util")
local _ = require("bookends_i18n").gettext
local T = require("ffi/util").template
local Screen = Device.screen

local LineEditor = {}

--- Remove all per-line attribute fields at index `idx`, shifting higher indices down.
local function removeLineFields(ps, idx)
    for _, field in ipairs(Config.LINE_FIELDS) do
        Utils.sparseRemove(ps[field], idx)
    end
end

--- Swap all per-line attribute fields between indices `a` and `b`.
local function swapLineFields(ps, a, b)
    for _, field in ipairs(Config.LINE_FIELDS) do
        if ps[field] then
            ps[field][a], ps[field][b] = ps[field][b], ps[field][a]
        end
    end
end

function LineEditor.attach(Bookends)
    -- Expose helpers in case buildPreset or other code needs them
    Bookends.removeLineFields = removeLineFields
    Bookends.swapLineFields = swapLineFields

    function Bookends:editLineString(pos, line_idx, touchmenu_instance)
        local restoreMenu = self:hideMenu(touchmenu_instance)
        local IconsLibrary = require("menu.icons_library")

        local pos_settings = self.positions[pos.key]

        -- Stored text is guaranteed to be on the current schema (v5) because
        -- migrateSchemaIfNeeded ran at startup. No per-open canonicalise
        -- needed; the editor just shows whatever is stored.
        local current_text = pos_settings.lines[line_idx] or ""

        -- Per-line style state
        pos_settings.line_style = pos_settings.line_style or {}
        pos_settings.line_font_size = pos_settings.line_font_size or {}
        pos_settings.line_font_face = pos_settings.line_font_face or {}
        pos_settings.line_v_nudge = pos_settings.line_v_nudge or {}
        pos_settings.line_h_nudge = pos_settings.line_h_nudge or {}
        pos_settings.line_uppercase = pos_settings.line_uppercase or {}
        pos_settings.line_page_filter = pos_settings.line_page_filter or {}
        pos_settings.line_bar_type = pos_settings.line_bar_type or {}
        pos_settings.line_bar_height = pos_settings.line_bar_height or {}
        pos_settings.line_bar_style = pos_settings.line_bar_style or {}
        pos_settings.line_bar_chapter_ticks = pos_settings.line_bar_chapter_ticks or {}
        pos_settings.line_bar_direction = pos_settings.line_bar_direction or {}
        pos_settings.line_bar_unread_height = pos_settings.line_bar_unread_height or {}
        pos_settings.line_bar_colors = pos_settings.line_bar_colors or {}
        pos_settings.line_bar_markers = pos_settings.line_bar_markers or {}

        -- Snapshot for cancel/restore (style / font / nudge / etc.; the
        -- canonicalise migration above is already baked into this snapshot
        -- on purpose, so Cancel keeps it).
        local original_settings = util.tableDeepCopy(pos_settings)

        local line_style = pos_settings.line_style[line_idx] or "regular"
        local line_size = pos_settings.line_font_size[line_idx] -- nil = use default
        local line_face = pos_settings.line_font_face[line_idx] -- nil = use default
        local line_v_nudge = pos_settings.line_v_nudge[line_idx] or 0
        local line_h_nudge = pos_settings.line_h_nudge[line_idx] or 0
        local line_uppercase = pos_settings.line_uppercase[line_idx] or false
        local line_page_filter = pos_settings.line_page_filter[line_idx] -- nil = all pages
        local line_bar_type = pos_settings.line_bar_type[line_idx] -- nil = "chapter"
        local line_bar_height = pos_settings.line_bar_height[line_idx] -- nil = use font size
        local line_bar_style = pos_settings.line_bar_style[line_idx] -- nil = "bordered"
        local line_bar_chapter_ticks = pos_settings.line_bar_chapter_ticks[line_idx] -- nil = "off"
        local line_bar_direction = pos_settings.line_bar_direction[line_idx] -- nil = "ltr"
        local line_bar_unread_height = pos_settings.line_bar_unread_height[line_idx] -- nil = symmetric
        local line_bar_colors = pos_settings.line_bar_colors[line_idx] -- nil = inherit global
        local line_bar_markers = pos_settings.line_bar_markers[line_idx] -- nil = no markers

        -- Live preview: write current local state to settings and repaint.
        local function applyLivePreview()
            pos_settings.line_style[line_idx] = line_style ~= "regular" and line_style or nil
            pos_settings.line_font_size[line_idx] = line_size
            pos_settings.line_font_face[line_idx] = line_face
            pos_settings.line_v_nudge[line_idx] = line_v_nudge ~= 0 and line_v_nudge or nil
            pos_settings.line_h_nudge[line_idx] = line_h_nudge ~= 0 and line_h_nudge or nil
            pos_settings.line_uppercase[line_idx] = line_uppercase or nil
            pos_settings.line_page_filter[line_idx] = line_page_filter
            pos_settings.line_bar_type[line_idx] = line_bar_type
            pos_settings.line_bar_height[line_idx] = line_bar_height
            pos_settings.line_bar_style[line_idx] = line_bar_style
            pos_settings.line_bar_chapter_ticks[line_idx] = line_bar_chapter_ticks
            pos_settings.line_bar_direction[line_idx] = line_bar_direction
            pos_settings.line_bar_unread_height[line_idx] = line_bar_unread_height
            pos_settings.line_bar_colors[line_idx] = line_bar_colors
            pos_settings.line_bar_markers[line_idx] = line_bar_markers
            self:markDirty()
        end

        -- Style cycle button
        local style_button = {
            text_func = function()
                return self.STYLE_LABELS[line_style] or _("Regular")
            end,
            callback = function() end,
        }
        local size_button = {
            text_func = function()
                return _("Size") .. ": " .. (line_size or self:getPositionSetting(pos.key, "font_size"))
            end,
            callback = function() end,
        }
        local font_button = {
            text_func = function()
                if line_face then
                    return _("Font") .. " \xE2\x9C\x93"
                end
                return _("Font...")
            end,
            callback = function() end,
        }
        local case_button = {
            text_func = function()
                return line_uppercase and "AA" or "Aa"
            end,
            callback = function() end,
        }
        local page_filter_button = {
            text_func = function()
                if line_page_filter == "odd" then return _("Odd pg")
                elseif line_page_filter == "even" then return _("Even pg")
                else return _("All pg") end
            end,
            callback = function() end,
        }

        local format_dialog

        case_button.callback = function()
            format_dialog:onCloseKeyboard()
            line_uppercase = not line_uppercase
            applyLivePreview()
            format_dialog:reinit()
        end

        page_filter_button.callback = function()
            format_dialog:onCloseKeyboard()
            if line_page_filter == nil then
                line_page_filter = "odd"
            elseif line_page_filter == "odd" then
                line_page_filter = "even"
            else
                line_page_filter = nil
            end
            applyLivePreview()
            format_dialog:reinit()
        end

        -- Bar row: [+ Bar] [Ch./Book/Book+] [Bdr/Sld]
        local function hasBarToken()
            if not format_dialog then return current_text:find("%%bar") ~= nil end
            local t = format_dialog:getInputText()
            return t and t:find("%%bar") ~= nil
        end

        local bar_insert_button = {
            text_func = function()
                return hasBarToken() and _("- Progress bar") or _("+ Progress bar")
            end,
            callback = function() end,
        }
        local bar_style_menu_button = {
            text = _("Bar style…"),
            enabled_func = hasBarToken,
            callback = function() end,  -- wired below
        }

        bar_insert_button.callback = function()
            format_dialog:onCloseKeyboard()
            if hasBarToken() then
                local t = format_dialog:getInputText()
                t = t:gsub("%s*%%bar%s*", " "):gsub("^%s+", ""):gsub("%s+$", "")
                format_dialog._input_widget:setText(t)
                pos_settings.lines[line_idx] = t
                self:markDirty()
            else
                format_dialog:addTextToInput("%bar")
                -- Ensure single space before/after %bar (but not at string edges)
                local t = format_dialog:getInputText() or ""
                t = t:gsub("(%S)(%%bar)", "%1 %%bar")   -- space before if touching text
                t = t:gsub("(%%bar)(%S)", "%%bar %2")    -- space after if touching text
                t = t:gsub("%s+%%bar", " %%bar")          -- collapse multiple spaces before
                t = t:gsub("%%bar%s+", "%%bar ")           -- collapse multiple spaces after
                t = t:gsub("^%s+", ""):gsub("%s+$", "")  -- trim edges
                format_dialog._input_widget:setText(t)
                pos_settings.lines[line_idx] = t
                self:markDirty()
            end
            format_dialog:reinit()
        end

        local STYLE_CYCLE = { "bordered", "solid", "rounded", "metro", "wavy", "radial", "radial_hollow", "pacman" }
        local STYLE_LABELS = {
            bordered = _("Bordered"), solid = _("Solid"), rounded = _("Rounded"),
            metro = _("Metro"), wavy = _("Wave"), radial = _("Radial"),
            radial_hollow = _("Radial hollow"), pacman = _("Pacman"),
        }

        local plugin = self  -- captured so openColoursMenu can call self:_buildColorItems
        local _bar_style_dialog

        -- Forward declare so the menus can call each other.
        local openBarStyleMenu, openColoursMenu, openMarkersMenu, openMarkerSlotMenu

        -- Bar marker (#77) menu helpers. line_bar_markers is nil or
        -- { top = {type,size,offset,color}, bottom = {...} }; an absent slot = Off.
        local MARKER_TYPE_CYCLE = { "off", "session", "book_open", "bookmarks", "today" }
        local MARKER_TYPE_LABELS = {
            off = _("Off"),
            session = _("Start of session"),
            book_open = _("Book opened"),
            bookmarks = _("Bookmarks"),
            today = _("Today"),
        }
        local MARKER_STYLE_LABELS = {
            chevron = _("Chevron"), solid = _("Solid"),
        }
        local function saveMarkers()
            if line_bar_markers and next(line_bar_markers) == nil then
                line_bar_markers = nil
            end
            applyLivePreview()
        end
        -- stored colour value ({hex=…}/{grey=…}) -> hex string for the picker
        local function markerHex(v)
            if type(v) == "table" and v.hex then return v.hex end
            if type(v) == "table" and v.grey then
                local g = string.format("%02X", v.grey)
                return "#" .. g .. g .. g
            end
            return nil
        end

        -- The bar's style settings are pages of one menu (bookshelf STYLE.md,
        -- Pages), built on the vendored kit's PageDialog: Bar style, and from
        -- it Bar colours and Markers, and from Markers each marker. A choice
        -- among a few is a segmented control, among many the same control
        -- wrapped to rows (the "pills" block, kit/widget); a setting
        -- that opens something is a row reading its value. A page shows only
        -- what applies (no fill direction for a radial bar, nothing but Type
        -- for a marker that is off). The chevron and Back go back a page;
        -- the X leaves. A nudge or picker opened from a page closes the page
        -- and opens it again when done.
        local PageDialog = require("kit/page_dialog")
        local function showPage(o)
            if _bar_style_dialog then UIManager:close(_bar_style_dialog) end
            _bar_style_dialog = PageDialog.show(o)
            return _bar_style_dialog
        end
        local function refreshPage()
            if _bar_style_dialog then _bar_style_dialog:refresh() end
        end
        -- leave(fn): close the page, then fn (a nudge or picker that reopens it).
        local function leave(fn)
            return function()
                if _bar_style_dialog then UIManager:close(_bar_style_dialog); _bar_style_dialog = nil end
                fn()
            end
        end
        -- A menu item's "Label: value" as a row's label and value.
        local function splitLabel(text)
            local label, value = (text or ""):match("^(.-):%s+(.+)$")
            return label or text or "", value
        end

        openColoursMenu = function()
            local lc = line_bar_colors or {}
            -- Mirrors the global menu's saveColors but writes the per-line
            -- override. Reopening the page is on_reopen's job (the 3rd arg to
            -- _buildColorItems), which runs when a row's picker CLOSES; wiring
            -- it to saveColors stacked dialogs (issue #57).
            local function saveColors()
                line_bar_colors = next(lc) ~= nil and lc or nil
                applyLivePreview()
            end
            local function page()
                local blocks = {
                    { type = "segmented", label = _("Custom colours"),
                      items = { { key = "on", label = _("On") }, { key = "off", label = _("Off") } },
                      active = line_bar_colors and "on" or "off",
                      on_pick = function(k)
                          if k == "on" then
                              line_bar_colors = line_bar_colors or {}
                              lc = line_bar_colors
                          else
                              line_bar_colors = nil
                              lc = {}
                          end
                          applyLivePreview()
                          refreshPage()
                      end },
                }
                if not line_bar_colors then return { blocks = blocks } end
                for _i, item in ipairs(plugin:_buildColorItems(lc, saveColors, function() openColoursMenu() end)) do
                    if item.checked_func then
                        -- A saved on/off acts in place, so it is an On | Off
                        -- control, not a grey row that looks like it opens
                        -- something (STYLE.md).
                        blocks[#blocks + 1] = { type = "segmented", label = item.text,
                            items = { { key = "on", label = _("On") }, { key = "off", label = _("Off") } },
                            active = item.checked_func() and "on" or "off",
                            on_pick = function(k)
                                if (k == "on") ~= (item.checked_func() and true or false) and item.callback then
                                    item.callback(nil)
                                end
                                refreshPage()
                            end }
                    else
                        local label, value = splitLabel(item.text_func and item.text_func() or item.text)
                        blocks[#blocks + 1] = { type = "row", label = label, value = value or "",
                            callback = leave(function() item.callback(nil) end) }
                    end
                end
                blocks[#blocks + 1] = { type = "row", label = _("Tick height"),
                    value = (lc.tick_height_pct or 100) .. "%",
                    callback = leave(function()
                        self:showNudgeDialog(_("Tick height"), lc.tick_height_pct or 100, 1, 400, 100, "%",
                            function(val)
                                lc.tick_height_pct = val ~= 100 and val or nil
                                saveColors()
                            end,
                            function() openColoursMenu() end)
                    end) }
                blocks[#blocks + 1] = { type = "row", label = _("Tick width"),
                    value = (lc.tick_width_multiplier or self.DEFAULT_TICK_WIDTH_MULTIPLIER) .. "x",
                    callback = leave(function()
                        self:showNudgeDialog(_("Tick width"),
                            lc.tick_width_multiplier or self.DEFAULT_TICK_WIDTH_MULTIPLIER, 1, 5,
                            self.DEFAULT_TICK_WIDTH_MULTIPLIER, "x",
                            function(val)
                                lc.tick_width_multiplier = val ~= self.DEFAULT_TICK_WIDTH_MULTIPLIER and val or nil
                                self._tick_cache = nil
                                saveColors()
                            end,
                            function() openColoursMenu() end, 1, false)
                    end) }
                return { blocks = blocks }
            end
            showPage{ title = _("Bar colours"), page = page, on_back = openBarStyleMenu }
        end

        openMarkersMenu = function()
            local function page()
                local m = line_bar_markers or {}
                local function slotRow(slot, name)
                    local t = (m[slot] and m[slot].type) or "off"
                    return { type = "row", label = name,
                        value = MARKER_TYPE_LABELS[t] or MARKER_TYPE_LABELS.off,
                        callback = function() openMarkerSlotMenu(slot) end }
                end
                return { blocks = { slotRow("top", _("Top marker")), slotRow("bottom", _("Bottom marker")) } }
            end
            showPage{ title = _("Markers"), page = page, on_back = openBarStyleMenu }
        end

        openMarkerSlotMenu = function(slot)
            local Colour = require("bookends_colour")
            -- The markers table is read afresh on every change: saveMarkers
            -- drops an empty one (line_bar_markers = nil), so a table held from
            -- before a slot went Off was no longer the stored one, and what was
            -- set after that was lost.
            local function marker() return line_bar_markers and line_bar_markers[slot] end
            local function page()
                local s = marker()
                local cur_type = (s and s.type) or "off"
                local blocks = { { type = "heading", text = _("Type") } }
                local types = { active = cur_type, on_pick = function(t)
                    if t == "off" then
                        if line_bar_markers then line_bar_markers[slot] = nil end
                    else
                        line_bar_markers = line_bar_markers or {}
                        line_bar_markers[slot] = line_bar_markers[slot] or { size = 50, offset = 0 }
                        line_bar_markers[slot].type = t
                    end
                    saveMarkers()
                    refreshPage()
                end }
                for _i, t in ipairs(MARKER_TYPE_CYCLE) do
                    types[#types + 1] = { key = t, label = MARKER_TYPE_LABELS[t] }
                end
                blocks[#blocks + 1] = { type = "pills", items = types }
                if cur_type == "off" then return { blocks = blocks } end
                -- Unknown/legacy styles (a removed "outline") read as Chevron.
                blocks[#blocks + 1] = { type = "segmented", label = _("Style"),
                    items = { { key = "chevron", label = MARKER_STYLE_LABELS.chevron },
                              { key = "solid", label = MARKER_STYLE_LABELS.solid } },
                    active = (s.style == "solid") and "solid" or "chevron",
                    on_pick = function(k)
                        if marker() then marker().style = k; saveMarkers() end
                        refreshPage()
                    end }
                blocks[#blocks + 1] = { type = "row", label = _("Size"), value = (s.size or 50) .. "%",
                    callback = leave(function()
                        self:showNudgeDialog((slot == "top") and _("Top marker size") or _("Bottom marker size"),
                            (marker() and marker().size) or 50, 10, 400, 50, "%",
                            function(val) if marker() then marker().size = val; saveMarkers() end end,
                            function() openMarkerSlotMenu(slot) end)
                    end) }
                blocks[#blocks + 1] = { type = "row", label = _("Offset"), value = (s.offset or 0) .. "px",
                    callback = leave(function()
                        self:showNudgeDialog((slot == "top") and _("Top marker offset") or _("Bottom marker offset"),
                            (marker() and marker().offset) or 0, -50, 200, 0, "px",
                            function(val) if marker() then marker().offset = val; saveMarkers() end end,
                            function() openMarkerSlotMenu(slot) end)
                    end) }
                -- nil = the bar's tick colour; the picker on every screen
                -- (grey chips on a greyscale one).
                blocks[#blocks + 1] = { type = "row", label = _("Colour"),
                    value = s.color and (markerHex(s.color) or _("Custom")) or _("Tick colour"),
                    callback = leave(function()
                        local original = marker() and marker().color
                        self:showColourPicker((slot == "top") and _("Top marker colour") or _("Bottom marker colour"),
                            markerHex(original), "#000000",
                            function(new_hex)
                                if marker() then marker().color = Colour.toStorageShape(new_hex); saveMarkers() end
                            end,
                            function()
                                if marker() then marker().color = nil; saveMarkers() end
                            end,
                            -- Cancel, the X, Back: the colour it had (each
                            -- swatch tap was saved as a preview).
                            function()
                                if marker() then marker().color = original; saveMarkers() end
                            end,
                            nil, nil, nil,
                            function() openMarkerSlotMenu(slot) end)
                    end) }
                return { blocks = blocks }
            end
            showPage{ title = (slot == "top") and _("Top marker") or _("Bottom marker"),
                page = page, on_back = openMarkersMenu }
        end

        openBarStyleMenu = function()
            -- Normalise legacy book_ticks* into the new (type, ticks) split so
            -- the page always reads the new shape regardless of preset age.
            -- The legacy mapping wins: see Utils.resolveLineBarTypeAndTicks.
            local norm_type, norm_depth = Utils.resolveLineBarTypeAndTicks(line_bar_type, line_bar_chapter_ticks)
            line_bar_type = norm_type ~= "chapter" and norm_type or nil
            if norm_type == "book" then
                if norm_depth == 1 then line_bar_chapter_ticks = "level1"
                elseif norm_depth == 2 then line_bar_chapter_ticks = "level2"
                elseif norm_depth == math.huge then line_bar_chapter_ticks = "all"
                else line_bar_chapter_ticks = nil end
            else
                line_bar_chapter_ticks = nil
            end

            local function pick(apply)
                return function(k) apply(k); applyLivePreview(); refreshPage() end
            end
            local function page()
                local current_type  = line_bar_type or "chapter"
                local current_style = line_bar_style or "bordered"
                local current_dir   = line_bar_direction or "ltr"
                local current_ticks = line_bar_chapter_ticks or "off"
                local blocks = {
                    { type = "segmented", label = _("Type"),
                      items = { { key = "chapter", label = _("Chapter") }, { key = "book", label = _("Book") } },
                      active = current_type,
                      on_pick = pick(function(k) line_bar_type = k ~= "chapter" and k or nil end) },
                }
                -- Chapter ticks: a book bar's, and not Pacman's.
                if current_type == "book" and current_style ~= "pacman" then
                    blocks[#blocks + 1] = { type = "segmented", label = _("Chapter ticks"),
                        items = { { key = "off", label = _("Off") }, { key = "level1", label = _("Top level") },
                                  { key = "level2", label = _("Top 2") }, { key = "all", label = _("All") } },
                        active = current_ticks,
                        on_pick = pick(function(k) line_bar_chapter_ticks = k ~= "off" and k or nil end) }
                end
                blocks[#blocks + 1] = { type = "heading", text = _("Style") }
                local styles = { active = current_style,
                    on_pick = pick(function(k) line_bar_style = k ~= "bordered" and k or nil end) }
                for _i, st in ipairs(STYLE_CYCLE) do
                    styles[#styles + 1] = { key = st, label = STYLE_LABELS[st] }
                end
                blocks[#blocks + 1] = { type = "pills", items = styles }
                -- Fill direction: a radial bar always fills clockwise.
                if current_style ~= "radial" and current_style ~= "radial_hollow" then
                    blocks[#blocks + 1] = { type = "segmented", label = _("Fill"),
                        items = { { key = "ltr", label = _("Left to right") }, { key = "rtl", label = _("Right to left") } },
                        active = current_dir,
                        on_pick = pick(function(k) line_bar_direction = k ~= "ltr" and k or nil end) }
                end
                local read_h, unread_h = line_bar_height, line_bar_unread_height
                local thickness
                if not read_h then
                    thickness = _("Auto")
                elseif unread_h and unread_h ~= read_h then
                    thickness = read_h .. "/" .. unread_h .. "px"
                else
                    thickness = read_h .. "px"
                end
                blocks[#blocks + 1] = { type = "row", label = _("Thickness"), value = thickness,
                    callback = leave(function()
                        local default = 12
                        -- What Cancel puts back: the stored values, nil (Auto)
                        -- included. The grid's own revert sets what get_value
                        -- showed, which is 12 for Auto.
                        local raw_h, raw_u = line_bar_height, line_bar_unread_height
                        DialogHelpers.showNudgeGrid{
                            title = _("Bar thickness"),
                            rows = {
                                { label = _("Read"),   field = "height" },
                                { label = _("Unread"), field = "unread_height" },
                            },
                            get_value = function(field)
                                if field == "height" then return line_bar_height or default end
                                return line_bar_unread_height or line_bar_height or default
                            end,
                            set_value = function(field, value)
                                if field == "height" then
                                    line_bar_height = value
                                else
                                    local r = line_bar_height or default
                                    line_bar_unread_height = (value ~= r) and value or nil
                                end
                                applyLivePreview()
                            end,
                            on_row_change = function() applyLivePreview() end,
                            on_cancel = function()
                                line_bar_height, line_bar_unread_height = raw_h, raw_u
                                applyLivePreview()
                            end,
                            on_default = function()
                                line_bar_height = nil
                                line_bar_unread_height = nil
                                applyLivePreview()
                            end,
                            default_text = _("Default (auto)"),
                            on_close = function() openBarStyleMenu() end,
                        }
                    end) }
                blocks[#blocks + 1] = { type = "row", label = _("Custom colours"),
                    value = line_bar_colors and _("On") or _("Off"),
                    callback = function() openColoursMenu() end }
                local m = line_bar_markers or {}
                local n_on = (m.top and 1 or 0) + (m.bottom and 1 or 0)
                blocks[#blocks + 1] = { type = "row", label = _("Markers"),
                    value = n_on == 0 and _("Off") or (n_on == 1 and _("1 marker") or _("2 markers")),
                    callback = function() openMarkersMenu() end }
                return { blocks = blocks }
            end
            showPage{ title = _("Bar style"), page = page }
        end

        bar_style_menu_button.callback = function()
            format_dialog:onCloseKeyboard()
            openBarStyleMenu()
        end

        style_button.callback = function()
            format_dialog:onCloseKeyboard()
            line_style = Utils.cycleNext(self.STYLES, line_style)
            applyLivePreview()
            format_dialog:reinit()
        end

        size_button.callback = function()
            format_dialog:onCloseKeyboard()
            local current = line_size or self:getPositionSetting(pos.key, "font_size")
            self:showNudgeDialog(T(_("Font size, line %1"), line_idx),
                current, 1, 36, self:getPositionSetting(pos.key, "font_size"), "px",
                function(val)
                    -- The position's own size is no override (nil), so Cancel or
                    -- Default on a line that had none leaves it following the
                    -- position, not pinned to today's number.
                    line_size = (val ~= self:getPositionSetting(pos.key, "font_size")) and val or nil
                    applyLivePreview()
                end,
                function()
                    format_dialog:reinit()
                end, 1, false)
        end

        font_button.callback = function()
            format_dialog:onCloseKeyboard()
            self:showFontPicker(
                line_face or self:getPositionSetting(pos.key, "font_face"),
                function(font_filename)
                    line_face = font_filename
                    applyLivePreview()
                    format_dialog:reinit()
                end,
                self:getPositionSetting(pos.key, "font_face")
            )
        end

        -- Nudge buttons (1px per tap). Use Nerd Font chevron glyphs rendered
        -- as button text rather than KOReader stock icons: ButtonTable doesn't
        -- forward icon_rotation_angle to Button (its forwarded-fields allowlist
        -- omits it), and stock KOReader ships chevron.up/left/right but not
        -- chevron.down. The bundled Symbols Nerd Font has matched chevrons in
        -- all four directions (mdi range U+E83F-E842), and ButtonTable does
        -- forward `font_face` to text_font_face — so no patches, no shared-
        -- icons-folder workaround, no stylistic split inside the dialog.
        -- They are drawn over by DialogHelpers.drawChevrons, so they keep the
        -- default font size: a larger one made this row taller than the rest.
        local nudge_up = {
            text = "\xEE\xA1\x82",  -- U+E842 mdi-chevron-up
            font_face = "symbols",
            callback = function() end,
        }
        local nudge_down = {
            text = "\xEE\xA0\xBF",  -- U+E83F mdi-chevron-down
            font_face = "symbols",
            callback = function() end,
        }
        local nudge_left = {
            text = "\xEE\xA1\x80",  -- U+E840 mdi-chevron-left
            font_face = "symbols",
            callback = function() end,
        }
        local nudge_right = {
            text = "\xEE\xA1\x81",  -- U+E841 mdi-chevron-right
            font_face = "symbols",
            callback = function() end,
        }
        local nudge_label = {
            text_func = function()
                if line_v_nudge == 0 and line_h_nudge == 0 then
                    return _("Position")
                end
                return line_h_nudge .. "," .. line_v_nudge
            end,
            callback = function() end,  -- reset, wired below
        }

        local function doNudge(axis, delta)
            format_dialog:onCloseKeyboard()
            if axis == "v" then
                line_v_nudge = line_v_nudge + delta
            else
                line_h_nudge = line_h_nudge + delta
            end
            applyLivePreview()
            format_dialog:reinit()
        end
        nudge_up.callback = function() doNudge("v", -1) end
        nudge_up.hold_callback = function() doNudge("v", -10) end
        nudge_down.callback = function() doNudge("v", 1) end
        nudge_down.hold_callback = function() doNudge("v", 10) end
        nudge_left.callback = function() doNudge("h", -1) end
        nudge_left.hold_callback = function() doNudge("h", -10) end
        nudge_right.callback = function() doNudge("h", 1) end
        nudge_right.hold_callback = function() doNudge("h", 10) end
        nudge_label.callback = function()
            format_dialog:onCloseKeyboard()
            line_v_nudge = 0
            line_h_nudge = 0
            applyLivePreview()
            format_dialog:reinit()
        end

        local function buildDialogButtons()
            -- Icons and Tokens insert into the line, as the bar buttons do, so
            -- they sit with them; the footer holds only the way out, Cancel |
            -- Save (bookshelf STYLE.md, Lines and edges).
            local icons_button = {
                text = _("Icons"),
                callback = function()
                    format_dialog:onCloseKeyboard()
                    IconsLibrary:show(function(value)
                        format_dialog:addTextToInput(value)
                    end)
                end,
            }
            local tokens_button = {
                text = _("Tokens"),
                callback = function()
                    format_dialog:onCloseKeyboard()
                    local TokensLibrary = require("menu.tokens_library")
                    TokensLibrary:show(self, function(token)
                        format_dialog:addTextToInput(token)
                    end)
                end,
            }
            local rows = {
                { style_button, size_button, font_button, case_button, page_filter_button },
                { nudge_left, nudge_right, nudge_label, nudge_up, nudge_down },
                { tokens_button, icons_button, bar_insert_button, bar_style_menu_button },
            }
            table.insert(rows, {
                {
                    id = "close",
                    text = _("Cancel"),
                    callback = function()
                        self._live_edit_position = nil
                        self._live_edit_line_idx = nil
                        self.positions[pos.key] = util.tableDeepCopy(original_settings)
                        self:savePositionSetting(pos.key)
                        UIManager:close(format_dialog)
                        self:markDirty()
                        if touchmenu_instance then
                            touchmenu_instance.item_table = self:buildPositionMenu(pos)
                        end
                        restoreMenu()
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        self._live_edit_position = nil
                        self._live_edit_line_idx = nil
                        local new_text = format_dialog:getInputText()
                        if new_text == "" then
                            table.remove(pos_settings.lines, line_idx)
                            removeLineFields(pos_settings, line_idx)
                        else
                            pos_settings.lines[line_idx] = new_text
                            applyLivePreview()
                        end
                        self:savePositionSetting(pos.key)
                        UIManager:close(format_dialog)
                        self:markDirty()
                        if touchmenu_instance then
                            touchmenu_instance.item_table = self:buildPositionMenu(pos)
                        end
                        restoreMenu()
                    end,
                },
            })
            return rows
        end

        -- Measure line height for the InputDialog's default font to set a 3-line text area
        local input_face = Font:getFace("x_smallinfofont")
        local TextBoxWidget = require("ui/widget/textboxwidget")
        local measure = TextBoxWidget:new{
            text = "M",
            face = input_face,
            width = Screen:getWidth(),
            for_measurement_only = true,
        }
        local input_text_height = measure:getLineHeight() * 2
        measure:free(true)

        self._live_edit_position = pos.key
        self._live_edit_line_idx = line_idx
        format_dialog = InputDialog:new{
            title = T(_("%1, line %2"), pos.label, line_idx),
            input = current_text,
            allow_newline = true,
            text_height = input_text_height,
            edited_callback = function()
                -- Live preview of text changes (guard: fires during init before format_dialog is assigned)
                if not format_dialog then return end
                local live_text = format_dialog:getInputText()
                if live_text and live_text ~= "" then
                    pos_settings.lines[line_idx] = live_text
                    -- Mark dirty and request repaint immediately (not via nextTick)
                    -- so it merges into the InputDialog's own paint cycle.  A deferred
                    -- repaint causes a *separate* e-ink refresh that briefly flashes
                    -- book text through the Bookends area.
                    --
                    -- Tick cache is intentionally NOT cleared here: the format
                    -- string doesn't affect tick fractions (those depend on TOC
                    -- pages / total pages, keyed by flow id at the rebuild
                    -- check). Sparing this clear lets typing in the editor
                    -- skip the per-keystroke TOC walk on books with many
                    -- chapters or hidden flows.
                    --
                    -- The refresh covers this line's band (top or bottom), not
                    -- the whole page: where the band was painted before and
                    -- where it is painted now (read after the repaint, so a
                    -- line that grew or shrank is covered), as one rectangle.
                    -- No band known yet: the whole page, as before.
                    self.dirty = true
                    local field = (pos.key:sub(1, 1) == "t") and "_top_paint_rect" or "_bottom_paint_rect"
                    local before = self[field]
                    before = before and Geom:new{ x = before.x, y = before.y, w = before.w, h = before.h }
                    UIManager:setDirty(self.ui, function()
                        local now = self[field]
                        if not (before and now) then return "fast" end
                        return "fast", before:combine(now)
                    end)
                end
            end,
            buttons = buildDialogButtons(),
        }
        -- init runs again on every reinit and keyboard toggle, with new buttons.
        DialogHelpers.drawChevrons(format_dialog.button_table)
        function format_dialog:init(...)
            InputDialog.init(self, ...)
            DialogHelpers.drawChevrons(self.button_table)
        end
        -- Allow tap-outside to hide keyboard, but never close dialog
        function format_dialog:onTap(arg, ges)
            if self:isKeyboardVisible() then
                if self._input_widget.keyboard and self._input_widget.keyboard.dimen
                        and ges.pos:notIntersectWith(self._input_widget.keyboard.dimen) then
                    self:onCloseKeyboard()
                end
            end
            -- Never close the dialog on tap-outside
        end
        -- Always report keyboard as visible so dialog layout stays in upper portion.
        -- But track real keyboard state to avoid reopening it on reinit.
        local real_kb_visible = false
        local orig_onShowKeyboard = format_dialog.onShowKeyboard
        function format_dialog:isKeyboardVisible()
            return true  -- layout always reserves keyboard space
        end
        function format_dialog:onShowKeyboard(...)
            real_kb_visible = true
            return orig_onShowKeyboard(self, ...)
        end
        local orig_onCloseKeyboard = format_dialog.onCloseKeyboard
        function format_dialog:onCloseKeyboard(...)
            real_kb_visible = false
            return orig_onCloseKeyboard(self, ...)
        end
        local orig_reinit = format_dialog.reinit
        function format_dialog:reinit(...)
            -- reinit checks isKeyboardVisible (returns true for layout),
            -- then calls onShowKeyboard if true. Suppress that when kb was actually hidden.
            local was_visible = real_kb_visible
            -- InputDialog:reinit ends with setDirty("all", "flashui") and no
            -- region: a whole-screen flash after every Size, Font, Style...
            -- (maintainer, PW5). The editor keeps its place, so refresh the
            -- box it had and the box it has now, without the flash. The
            -- overlay's live preview refreshes its own bands.
            local function box()
                local d = self.movable and self.movable.dimen
                return d and d.x and Geom:new{ x = d.x, y = d.y, w = d.w, h = d.h } or nil
            end
            local before = box()
            local setDirty = UIManager.setDirty
            UIManager.setDirty = function(um, widget, mode, region, ...)
                if widget == "all" and mode == "flashui" and region == nil and before then
                    return setDirty(um, "all", function()
                        local after = box()
                        return "ui", after and before:combine(after) or before
                    end)
                end
                return setDirty(um, widget, mode, region, ...)
            end
            local ok, err = pcall(orig_reinit, self, ...)
            UIManager.setDirty = setDirty
            if not ok then error(err, 0) end
            if not was_visible then
                self._input_widget:onCloseKeyboard()
                real_kb_visible = false
            end
            if self.movable then
                self.movable.ges_events.MovableHold = nil
                self.movable.ges_events.MovableHoldPan = nil
                self.movable.ges_events.MovableHoldRelease = nil
            end
        end
        if format_dialog.movable then
            format_dialog.movable.ges_events.MovableHold = nil
            format_dialog.movable.ges_events.MovableHoldPan = nil
            format_dialog.movable.ges_events.MovableHoldRelease = nil
        end
        UIManager:show(format_dialog)
        -- Hide keyboard after show — dialog is already positioned for keyboard-open,
        -- so it stays in the upper portion of screen, clear of the keyboard when reopened.
        format_dialog:onCloseKeyboard()
    end

    function Bookends:showLineManageDialog(pos, line_idx, touchmenu_instance)
        local ps = self.positions[pos.key]
        local num_lines = #ps.lines

        local function refreshMenu()
            if touchmenu_instance then
                touchmenu_instance.item_table = self:buildPositionMenu(pos)
                touchmenu_instance:updateItems()
            end
        end

        local function removeLine()
            table.remove(ps.lines, line_idx)
            removeLineFields(ps, line_idx)
            self:savePositionSetting(pos.key)
            self:markDirty()
            refreshMenu()
        end

        local function swapLines(a, b)
            ps.lines[a], ps.lines[b] = ps.lines[b], ps.lines[a]
            swapLineFields(ps, a, b)
            self:savePositionSetting(pos.key)
            self:markDirty()
            refreshMenu()
        end

        local other_buttons = {}
        if line_idx > 1 then
            table.insert(other_buttons, {
                {
                    text = _("Move up"),
                    callback = function()
                        swapLines(line_idx, line_idx - 1)
                    end,
                },
            })
        end
        if line_idx < num_lines then
            table.insert(other_buttons, {
                {
                    text = _("Move down"),
                    callback = function()
                        swapLines(line_idx, line_idx + 1)
                    end,
                },
            })
        end

        -- Move to another region
        local function moveToRegion(target_key)
            local target = self.positions[target_key]
            target.lines = target.lines or {}
            target.line_style = target.line_style or {}
            target.line_font_size = target.line_font_size or {}
            target.line_font_face = target.line_font_face or {}
            target.line_v_nudge = target.line_v_nudge or {}
            target.line_h_nudge = target.line_h_nudge or {}
            target.line_uppercase = target.line_uppercase or {}
            target.line_bar_type = target.line_bar_type or {}
            target.line_bar_height = target.line_bar_height or {}
            target.line_bar_style = target.line_bar_style or {}
            target.line_bar_chapter_ticks = target.line_bar_chapter_ticks or {}
            target.line_bar_direction = target.line_bar_direction or {}
            target.line_bar_unread_height = target.line_bar_unread_height or {}
            target.line_bar_colors = target.line_bar_colors or {}

            -- Append to target
            local ti = #target.lines + 1
            target.lines[ti] = ps.lines[line_idx]
            target.line_style[ti] = ps.line_style and ps.line_style[line_idx] or nil
            target.line_font_size[ti] = ps.line_font_size and ps.line_font_size[line_idx] or nil
            target.line_font_face[ti] = ps.line_font_face and ps.line_font_face[line_idx] or nil
            target.line_v_nudge[ti] = ps.line_v_nudge and ps.line_v_nudge[line_idx] or nil
            target.line_h_nudge[ti] = ps.line_h_nudge and ps.line_h_nudge[line_idx] or nil
            target.line_uppercase[ti] = ps.line_uppercase and ps.line_uppercase[line_idx] or nil
            target.line_bar_type[ti] = ps.line_bar_type and ps.line_bar_type[line_idx] or nil
            target.line_bar_height[ti] = ps.line_bar_height and ps.line_bar_height[line_idx] or nil
            target.line_bar_style[ti] = ps.line_bar_style and ps.line_bar_style[line_idx] or nil
            target.line_bar_chapter_ticks[ti] = ps.line_bar_chapter_ticks and ps.line_bar_chapter_ticks[line_idx] or nil
            target.line_bar_direction[ti] = ps.line_bar_direction and ps.line_bar_direction[line_idx] or nil
            target.line_bar_unread_height[ti] = ps.line_bar_unread_height and ps.line_bar_unread_height[line_idx] or nil
            target.line_bar_colors[ti] = ps.line_bar_colors and ps.line_bar_colors[line_idx] or nil

            -- Remove from source
            removeLine()

            self:savePositionSetting(target_key)
        end

        -- Build "Move to" buttons — one row per available region (excluding current)
        for _i, p in ipairs(self.POSITIONS) do
            if p.key ~= pos.key then
                table.insert(other_buttons, {
                    {
                        text = T(_("Move to %1"), p.label),
                        callback = function()
                            moveToRegion(p.key)
                        end,
                    },
                })
            end
        end

        UIManager:show(ConfirmBox:new{
            text = T(_("Line %1: %2"), line_idx, ps.lines[line_idx]),
            icon = "notice-question",
            ok_text = _("Delete"),
            ok_callback = function()
                removeLine()
            end,
            cancel_text = _("Cancel"),
            other_buttons_first = true,
            other_buttons = other_buttons,
        })
    end
end

return LineEditor
