-- One-time cleanup: pre-v4.0.1 Bookends shipped its internal modules with
-- generic names (config.lua, utils.lua, i18n.lua, etc.) which collided with
-- identically-named modules in other plugins via Lua's package.loaded cache.
-- v4.0.1 renamed them to bookends_*.lua but upgrades via the updates manager
-- extract over the old dir, leaving orphan copies behind. Delete them before
-- any other plugin has a chance to require one of them.
do
    local info = debug.getinfo(1, "S")
    local src = info and info.source or ""
    local plugin_dir = src:match("^@(.+)/[^/]+$")
    if plugin_dir then
        local orphans = {
            "config.lua", "utils.lua", "tokens.lua", "updater.lua", "i18n.lua",
            "overlay_widget.lua", "dialog_helpers.lua", "icon_picker.lua",
            "line_editor.lua",
        }
        for _, f in ipairs(orphans) do
            os.remove(plugin_dir .. "/" .. f)
        end
    end
end

local Blitbuffer = require("ffi/blitbuffer")
local Colour = require("bookends_colour")
local Migrations = require("bookends_migrations")
local Geom = require("ui/geometry")
local Config = require("bookends_config")
local ConfirmBox = require("ui/widget/confirmbox")
local DialogHelpers = require("bookends_dialog_helpers")
local Device = require("device")
local Font = require("ui/font")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local OverlayWidget = require("bookends_overlay_widget")
local PresetScale = require("bookends_preset_scale")
local Tokens = require("bookends_tokens")
local StatusLine = require("status_line")
local Updater = require("bookends_updater")
local UIManager = require("ui/uimanager")
local Utils = require("bookends_utils")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local util = require("util")
local _ = require("bookends_i18n").gettext
local Screen = Device.screen
local T = require("ffi/util").template

--- Show an error on-screen and log it, instead of crashing.
local _error_dialog_shown = false
local function bookends_error(context, err)
    local tb = debug.traceback(tostring(err), 2)
    local msg = "Bookends error in " .. context .. ":\n" .. tb
    -- Log to stderr (appears in crash.log on next launch)
    io.stderr:write(msg .. "\n")
    -- Show only one error dialog at a time
    if _error_dialog_shown then return end
    _error_dialog_shown = true
    UIManager:scheduleIn(0, function()
        UIManager:show(ConfirmBox:new{
            text = msg,
            icon = "notice-warning",
            -- No restart on Android: exit code 85 shows the launcher's
            -- crash screen there, so quit cleanly instead (see updater).
            ok_text = Device:canRestart() and _("Restart") or _("Close"),
            cancel_text = _("Dismiss"),
            ok_callback = function()
                if Device:canRestart() then
                    UIManager:restartKOReader()
                else
                    UIManager:quit()
                end
            end,
            cancel_callback = function()
                _error_dialog_shown = false
            end,
            other_buttons_first = true,
        })
    end)
end

--- Wrap a function with error handling; on error show message instead of crash.
local function safe(context, fn)
    return function(...)
        local ok, result = xpcall(fn, debug.traceback, ...)
        if not ok then
            bookends_error(context, result)
            return true  -- still consume the event to prevent propagation
        end
        return result
    end
end

local Bookends = WidgetContainer:extend{
    name = "bookends",
    is_doc_only = true,
}

-- Toast overlay that paints a page-coloured halo behind ReaderFlipping's
-- top-left indicator (CRe re-render, page-flip, highlight-mode icons) and
-- re-paints the icon on top. Lives on UIManager._window_stack so it paints
-- after every ReaderView pass — the in-ReaderView attempt was clobbered by
-- whichever view module happened to iterate last. invisible=true keeps it
-- out of getTopmostVisibleWidget so it can't block ReaderRolling's reload
-- gate (the bug we fixed by gutting the old dogear overlay).
local FlippingHaloOverlay = WidgetContainer:extend{
    name = "BookendsFlippingHalo",
    toast = true,
    invisible = true,
    covers_fullscreen = false,
}

function FlippingHaloOverlay:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = 0, h = 0 }
end

function FlippingHaloOverlay:paintTo(bb, x, y)
    local b = self._bookends
    -- Gated on `enabled` only, NOT on `_format_hidden`, and that's deliberate.
    -- The halo is a legibility backing for KOReader's own flipping/render
    -- icon (it re-stamps that icon over a page-coloured circle), independent
    -- of the Bookends text overlay. A format rule that hides Bookends for
    -- CBZ/PDF suppresses the text, but the icon-vs-content clash the halo
    -- solves is if anything worse over comic/PDF artwork - so the halo should
    -- keep drawing there. Do not add `or b._format_hidden` here.
    if not b or not b.enabled then return end
    if not b:_flippingWillPaintIcon() then return end
    -- Suppress if the topmost widget above ReaderUI has a dimen that covers
    -- the icon corner (TouchMenu, TOC, etc). Small dialogs with centred
    -- dimens don't reach the corner, so they pass. ButtonDialog does this
    -- correctly on its own; widgets wrapping a CenterContainer need to
    -- override paintTo to report the inner frame's dimen (see the preset
    -- library modal).
    local icon_size = Screen:scaleBySize(32)
    local top = UIManager:getTopmostVisibleWidget()
    if top and top.name ~= "ReaderUI" and top.dimen then
        local d, px, py = top.dimen, x + icon_size / 2, y + icon_size / 2
        if px >= d.x and px < d.x + d.w and py >= d.y and py < d.y + d.h then
            return
        end
    end

    local view = b.ui.view
    local flipping = view.flipping
    local icon_size = Screen:scaleBySize(32)
    local halo_pad = Screen:scaleBySize(6)
    local halo_radius = math.floor(icon_size / 2) + halo_pad
    local halo_color = view.page_bgcolor or Blitbuffer.COLOR_WHITE
    local border_color = Blitbuffer.gray(0.65) -- medium-light grey
    local border_width = math.max(1, Screen:scaleBySize(1))
    local cx = x + math.floor(icon_size / 2)
    local cy = y + math.floor(icon_size / 2)
    -- Filled halo in page colour, then a thin grey outline to keep it
    -- reading as an intentional shape where it crops nearby content.
    bb:paintCircle(cx, cy, halo_radius, halo_color, halo_radius)
    bb:paintCircle(cx, cy, halo_radius, border_color, border_width)
    flipping:paintTo(bb, x, y)
end

-- Position keys and their properties
Bookends.POSITIONS = {
    { key = "tl", label = _("Top-left"),      row = "top",    h_anchor = "left",   v_anchor = "top" },
    { key = "tc", label = _("Top-center"),     row = "top",    h_anchor = "center", v_anchor = "top" },
    { key = "tr", label = _("Top-right"),      row = "top",    h_anchor = "right",  v_anchor = "top" },
    { key = "bl", label = _("Bottom-left"),    row = "bottom", h_anchor = "left",   v_anchor = "bottom" },
    { key = "bc", label = _("Bottom-center"),  row = "bottom", h_anchor = "center", v_anchor = "bottom" },
    { key = "br", label = _("Bottom-right"),   row = "bottom", h_anchor = "right",  v_anchor = "bottom" },
}

Bookends.MAX_BARS = Config.MAX_BARS
Bookends.DEFAULT_MARGINS = Config.DEFAULT_MARGINS
Bookends.DEFAULT_TICK_WIDTH_MULTIPLIER = Config.DEFAULT_TICK_WIDTH_MULTIPLIER

-- Attach non-core behaviour defined in dedicated files to keep main.lua focused.
require("bookends_line_editor").attach(Bookends)
require("preset_manager").attach(Bookends)
require("menu.colours_menu")(Bookends)
require("menu.page_background_menu")(Bookends)
require("menu.main_menu")(Bookends)
require("menu.position_menu")(Bookends)
require("menu.progress_bar_menu")(Bookends)
require("bookends_colour_palette").attach(Bookends)
require("bookends_textwidget_patch")  -- TextWidget: paint ColorRGB32 fgcolor as true colour

function Bookends:init()
    self:openSettings()
    self:loadSettings()
    -- Inactivity auto-hide is transient: every document starts visible.
    self._auto_hidden = false
    self:startAutoHideTimer()
    self.ui.menu:registerToMainMenu(self)
    self.ui.view:registerViewModule("bookends", self)
    self:registerFolderShortcut()
    self.page_background = require("bookends_page_background").attach(self)
    -- The folder listing behind %file_num / %file_count (#89) is memoised for
    -- the folder it was built from. Drop it on every document open so a folder
    -- that has gained or lost files since last time is re-counted; nothing else
    -- would notice, and the rebuild only happens if a preset uses the tokens.
    Tokens.flushFolderCache()
    -- %published looks once per book open, so a date set in bookshelf since
    -- shows next time.
    require("bookends_published").forget()
    self.session_elapsed = 0
    self.session_resume_time = os.time()
    self.session_start_page = nil -- set on first onPageUpdate (stable or raw per setting)
    self.session_max_page = nil   -- highest page reached (stable or raw per setting)
    -- Anchors for bar markers (#77), tracked separately from the stable session
    -- pages above because the bar fill is computed on the raw, flow-aware page
    -- scale. Each is a { page, xp } anchor rather than a bare page number so it
    -- stays pinned to the text across re-renders (#99/#100); the resolved page
    -- for the current pagination lands in _marker_*_page at paint time. Session
    -- marker resets on each wake; book_open is captured once per book open and
    -- survives wakes.
    self._marker_session_anchor = nil
    self._marker_book_open_anchor = nil
    self._marker_session_page = nil
    self._marker_book_open_page = nil
    self.dirty = true
    self.position_cache = {}

    -- Migrate embedded presets to individual files (one-time)
    self:migratePresetsToFiles()

    -- Preset Manager: one-time migration + first-run provisioning
    self:runPresetManagerMigration()

    -- Re-apply the active preset on startup to re-establish the invariant
    -- "live settings == active preset file". An interrupted preview (crash,
    -- back-button dismissal) can leave bookends.lua holding the preview's
    -- state while active_preset_filename still points at the previous
    -- preset. Without this, the next autosave flush would overwrite the
    -- active preset file with the leaked preview data.
    self:_reapplyActivePreset()

    -- Apply any format-based auto-rule for this document (#87). Must run
    -- after the invariant re-apply above so getActivePresetFilename()
    -- already reflects the persisted value before deciding whether a
    -- (potentially different) auto-pick needs to be applied on top.
    self:applyFormatPresetRule()

    -- Register gesture/dispatcher actions
    self:onDispatcherRegisterActions()

    -- Register hold-to-skim touch zone
    self:setupTouchZones()

    -- Tag broadcast events, so a popup passing an action on to the reader
    -- (kit/gesture_zones) never delivers one the reader already had.
    pcall(function() require("kit/gesture_zones").installBroadcastTag() end)

    -- Watch every input frame so the auto-hide deadline follows real activity.
    -- registerWidget() also unregisters the hook from onCloseWidget.
    if not self._auto_hide_input_hook and UIManager.event_hook
            and UIManager.event_hook.registerWidget then
        UIManager.event_hook:registerWidget("InputEvent", self)
        self._auto_hide_input_hook = true
    end

    -- Apply stock bar disable if our setting is active
    if self.stock_bar_disabled then
        local footer = self.ui.view.footer
        if footer then
            footer:applyFooterMode(footer.mode_list.off)
        end
    end

    -- Background update check on book open (opt-in only, throttled to once/hour)
    self:backgroundUpdateCheck()

    -- Register the flipping-halo toast overlay (see FlippingHaloOverlay above).
    if not self._flipping_halo then
        self._flipping_halo = FlippingHaloOverlay:new{ _bookends = self }
        UIManager:show(self._flipping_halo)
    end

    -- Skip overlay painting in any forked subprocess (page-browser thumbnail
    -- generation). The hook fires inside the child immediately after fork(),
    -- flipping the class-level flag that paintTo checks. See paintTo for the
    -- comment on why this is necessary (lipc FDs shared with parent block on
    -- first child-side query).
    require("ffi/util").addRunInSubProcessAfterForkFunc("bookends_skip_paint", function()
        Bookends._is_subprocess = true
    end)
end

function Bookends:_reapplyActivePreset()
    local active = self:getActivePresetFilename()
    if not active then return end
    local lfs = require("libs/libkoreader-lfs")
    if lfs.attributes(self:presetDir() .. "/" .. active, "mode") ~= "file" then return end
    pcall(self.applyPresetFile, self, active)
    -- Nothing has been edited, so there is nothing to save: the settings now
    -- say what the preset file says. Anything this did put right (a leaked
    -- preview, a preset from another screen size) goes out with the flush when
    -- the book closes, and is put right again on the next open if that never
    -- comes.
    self:_cancelAutosave()
end

function Bookends:onCloseDocument()
    self:stopAutoHideTimer()
    self._auto_hidden = false
    if self.page_background then
        self.page_background:detach()
        self.page_background = nil
    end
    if self._flipping_halo then
        UIManager:close(self._flipping_halo)
        self._flipping_halo = nil
    end
    -- Clear bar-marker anchors (#77) so reopening the book recaptures book_open
    -- at the reopen position (harmless if the plugin instance is recreated).
    self._marker_session_anchor = nil
    self._marker_book_open_anchor = nil
    self._marker_session_page = nil
    self._marker_book_open_page = nil
    -- Folder listing for %file_num / %file_count (#89): dropped here as well as
    -- on init, so a file deleted from the file manager between books doesn't
    -- leave a stale count behind (the plugin instance may survive).
    Tokens.flushFolderCache()
end

--- Offer the bookends presets folder as a KOReader folder shortcut (#40), so it
--- shows up in the file manager's shortcuts list alongside Home, Downloads etc.
---
--- ui.folder_shortcuts is the FileManagerShortcuts module instance that both
--- ReaderUI (readerui.lua:431) and FileManager register, so its absence is the
--- entire feature gate for KOReader releases predating the feature — no
--- pcall(require, "apps/filemanager/filemanageshortcuts"), which would seed an
--- empty folder_shortcuts table into G_reader_settings as a side effect of
--- merely loading the class, and no package.searchpath probing. This is what
--- KOReader's own cloudstorage / exporter / movetoarchive plugins do.
---
--- registerShortcut is a static that mutates class-level tables and ignores a
--- provider that's already known, so registering from the reader also surfaces
--- the shortcut in the file manager, and re-running per document open is free.
---
--- No `set`: the presets folder is a fixed path under the settings dir. KOReader
--- gates its "Set folder" button on `set ~= nil`
--- (filemanagershortcuts.lua:307), so omitting it is how a read-only provider is
--- expressed — better than a no-op set that offers relocation and does nothing.
function Bookends:registerFolderShortcut()
    local shortcuts = self.ui and self.ui.folder_shortcuts
    if not (shortcuts and shortcuts.registerShortcut) then return end
    -- KOReader keeps the first registration for the whole session: capture the
    -- path, not self, or that first book's reader stays in memory with it.
    local dir = self:presetDir()
    shortcuts.registerShortcut({
        provider = "bookends",
        name = _("Bookends presets folder"),
        get = function()
            local lfs = require("libs/libkoreader-lfs")
            -- nil rather than a path that isn't there yet: KOReader's
            -- add-shortcut dialog does `enabled = folder ~= nil`.
            if dir and lfs.attributes(dir, "mode") == "directory" then return dir end
        end,
    })
    shortcuts.registerShortcut({
        provider = "bookends_backgrounds",
        name = _("Bookends page backgrounds folder"),
        get = function()
            local lfs = require("libs/libkoreader-lfs")
            local dir = require("bookends_page_background").dir()
            if lfs.attributes(dir, "mode") == "directory" then return dir end
        end,
    })
end

function Bookends:onDispatcherRegisterActions()
    local Dispatcher = require("dispatcher")
    -- Titles all begin with "Bookends:" so the four actions read as a single
    -- block in KOReader's Gesture Manager. Registration order controls the
    -- picker's display order (see Dispatcher.dispatcher_menu_order) so they
    -- appear consecutively. Separator on the last item closes the group.
    -- IDs are kept stable — renaming IDs would break existing bindings.
    Dispatcher:registerAction("toggle_bookends", {
        category = "none",
        event = "ToggleBookends",
        title = _("Bookends: toggle visibility"),
        reader = true,
    })
    Dispatcher:registerAction("cycle_bookends_preset", {
        category = "none",
        event = "CycleBookendsPreset",
        title = _("Bookends: cycle preset"),
        reader = true,
    })
    Dispatcher:registerAction("set_bookends", {
        category = "string",
        event = "SetBookends",
        title = _("Bookends: set visibility"),
        reader = true,
        args = {true, false},
        toggle = {_("on"), _("off")},
    })
    Dispatcher:registerAction("bookends_open_manager", {
        category = "none",
        event = "OpenPresetManager",
        title = _("Bookends: open preset library"),
        reader = true,
        separator = true,
    })
end

function Bookends:onOpenPresetManager()
    local PresetManagerModal = require("menu/preset_manager_modal")
    PresetManagerModal.show(self)
    return true
end

--- One-time migration + first-run provisioning for the Preset Manager.
--- Idempotent — gated by preset_manager_migration_done flag.
function Bookends:runPresetManagerMigration()
    if self.settings:isTrue("preset_manager_migration_done") then return end

    local lfs = require("libs/libkoreader-lfs")

    -- 1. Rename last_cycled_preset (human name) → active_preset_filename (file)
    local last_name = self.settings:readSetting("last_cycled_preset")
    if last_name and last_name ~= "" then
        local presets = self:readPresetFiles()
        for _, p in ipairs(presets) do
            if p.name == last_name then
                self.settings:saveSetting("active_preset_filename", p.filename)
                break
            end
        end
        self.settings:delSetting("last_cycled_preset")
    end

    -- 2. Seed preset_cycle with all existing Personal presets
    if not self.settings:readSetting("preset_cycle") then
        local presets = self:readPresetFiles()
        local cycle = {}
        for _, p in ipairs(presets) do
            table.insert(cycle, p.filename)
        end
        self.settings:saveSetting("preset_cycle", cycle)
    end

    -- 3. First-run provisioning. Two distinct cases:
    --    (a) Brand-new user — empty presets dir AND no existing layout →
    --        provision Basic bookends and make it active.
    --    (b) v3.x upgrader — empty presets dir BUT has a customised layout
    --        in settings → snapshot their layout as a preset called
    --        "My setup" and make THAT active. This preserves the v4
    --        "everything is a preset" invariant, so autosave / cycle /
    --        Preset menu all have something real to hook into.
    -- In both cases Basic bookends lands in the library as a reference.
    self:ensurePresetDir()
    local dir = self:presetDir()
    local has_any = false
    for f in lfs.dir(dir) do
        if f:match("%.lua$") then has_any = true; break end
    end
    if not has_any then
        -- Detect an existing v3.x layout: any position with configured lines.
        local has_existing_layout = false
        for _, pos in ipairs(self.POSITIONS) do
            local saved = self.settings:readSetting("pos_" .. pos.key)
            if saved and saved.lines and #saved.lines > 0 then
                has_existing_layout = true
                break
            end
        end

        -- Always copy Basic bookends into the library as a reference.
        local DataStorage = require("datastorage")
        local source = DataStorage:getDataDir() .. "/plugins/bookends.koplugin/basic_bookends.lua"
        local dest = dir .. "/basic_bookends.lua"
        local src_file = io.open(source, "rb")
        if src_file then
            local dst_file = io.open(dest, "wb")
            if dst_file then
                dst_file:write(src_file:read("*a"))
                dst_file:close()
            end
            src_file:close()
        end

        local cycle = self.settings:readSetting("preset_cycle") or {}
        table.insert(cycle, "basic_bookends.lua")

        if has_existing_layout then
            -- Snapshot the user's v3.x layout as a preset and make it active.
            local ok, data = pcall(self.buildPreset, self)
            if ok and data then
                data.name = _("My setup")
                data.description = _("Imported from your earlier Bookends settings")
                local ok_write, user_filename = pcall(self.writePresetFile, self, data.name, data)
                if ok_write and user_filename then
                    self.settings:saveSetting("active_preset_filename", user_filename)
                    table.insert(cycle, user_filename)
                end
            end
        elseif not self.settings:readSetting("active_preset_filename") then
            -- Genuine first-run: Basic bookends becomes active.
            self.settings:saveSetting("active_preset_filename", "basic_bookends.lua")
        end

        self.settings:saveSetting("preset_cycle", cycle)
    end

    self.settings:saveSetting("preset_manager_migration_done", true)

    -- Recovery migration for users who went through v4.0.0–v4.0.2's
    -- provisioning path and ended up in "detached state" — a customised
    -- layout in settings but no active_preset_filename, because the
    -- earlier migration either (a) wiped their layout onto Basic bookends
    -- and they restored from backup without re-applying a preset, or
    -- (b) v4.0.2 skipped setting active but didn't snapshot their layout.
    -- Idempotent via its own flag; only runs once.
    if not self.settings:isTrue("detached_state_recovery_done") then
        if not self:getActivePresetFilename() then
            local has_layout = false
            for _, pos in ipairs(self.POSITIONS) do
                local saved = self.settings:readSetting("pos_" .. pos.key)
                if saved and saved.lines and #saved.lines > 0 then
                    has_layout = true
                    break
                end
            end
            if has_layout then
                local ok, data = pcall(self.buildPreset, self)
                if ok and data then
                    data.name = _("My setup")
                    data.description = _("Imported from your earlier Bookends settings")
                    local ok_write, fn = pcall(self.writePresetFile, self, data.name, data)
                    if ok_write and fn then
                        self.settings:saveSetting("active_preset_filename", fn)
                        local cycle = self.settings:readSetting("preset_cycle") or {}
                        -- Only add if not already there
                        local already_in = false
                        for _, f in ipairs(cycle) do
                            if f == fn then already_in = true; break end
                        end
                        if not already_in then
                            table.insert(cycle, fn)
                            self.settings:saveSetting("preset_cycle", cycle)
                        end
                    end
                end
            end
        end
        self.settings:saveSetting("detached_state_recovery_done", true)
    end

    self.settings:flush()
end

--- Evaluate format_preset_rules for the currently-open document and apply
--- the result (#87). Runs once per document open - see init(). Prunes a
--- rule pointing at a since-deleted preset file as it goes (same treatment
--- deletePresetFile/renamePresetFile give the other filename-referencing
--- settings - see preset_manager.lua's pruneFormatRules/renameFormatRules).
function Bookends:applyFormatPresetRule()
    local ext = Tokens.getFileExtension(self.ui.document)
    local rules = self.settings:readSetting("format_preset_rules") or {}

    local outcome = rules[ext]
    if outcome and outcome ~= "HIDDEN" then
        local lfs = require("libs/libkoreader-lfs")
        local path = self:presetDir() .. "/" .. outcome
        if lfs.attributes(path, "mode") ~= "file" then
            rules[ext] = nil
            self.settings:saveSetting("format_preset_rules", rules)
        end
    end

    local manual_default = self.settings:readSetting("manual_active_preset_filename")
    local decision = Tokens.decideFormatPresetAction(
        ext, rules, self:getActivePresetFilename(), manual_default)

    self._format_hidden = decision.hidden
    if decision.apply then
        pcall(self.applyPresetFile, self, decision.apply)
    end
end

function Bookends:setupTouchZones()
    if not Device:isTouchDevice() then return end
    local DTAP_ZONE_MINIBAR = G_defaults:readSetting("DTAP_ZONE_MINIBAR")
    self.ui:registerTouchZones({
        {
            id = "bookends_footer_tap",
            ges = "tap",
            screen_zone = {
                ratio_x = DTAP_ZONE_MINIBAR.x, ratio_y = DTAP_ZONE_MINIBAR.y,
                ratio_w = DTAP_ZONE_MINIBAR.w, ratio_h = DTAP_ZONE_MINIBAR.h,
            },
            handler = function(ges)
                if self:_runBottomCenterAction(self.settings:readSetting("bottom_center_tap_action")) then
                    return true
                end
                -- Pass through: let KOReader's other tap zones (page turn etc.) handle this.
                -- The stock footer stays hidden via our overrides on readerfooter_tap.
            end,
            overrides = {
                "readerfooter_tap",
            },
        },
        {
            -- "Show again on: Tap" only (the handler returns false in the
            -- other two modes, so taps are untouched there).
            -- While the overlay is auto-hidden, the first tap anywhere brings
            -- it back and is used up doing so: no page turn, menu or link.
            -- The next tap is handled as normal. When the overlay is showing
            -- the handler returns false and every other zone works as usual.
            -- It has to run before every zone that takes a tap: the page-turn
            -- zones cover the whole screen, and as the last zone it never saw
            -- a tap at all (maintainer, PW5). Swipes and page-turn keys are
            -- not taps, so they still turn the page and leave it hidden.
            id = "bookends_auto_hide_tap",
            ges = "tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 0,
                ratio_w = 1, ratio_h = 1,
            },
            handler = function()
                return self:_onAutoHideTap()
            end,
            overrides = {
                "inertial_scrolling_tap",
                "tap_link",
                "readerhighlight_tap_select_mode",
                "readerhighlight_tap",
                "tap_top_left_corner",
                "tap_top_right_corner",
                "tap_left_bottom_corner",
                "tap_right_bottom_corner",
                "bookends_footer_tap",
                "readerfooter_tap",
                "readerconfigmenu_ext_tap",
                "readerconfigmenu_tap",
                "readermenu_ext_tap",
                "readermenu_tap",
                "tap_forward",
                "tap_backward",
            },
        },
        {
            id = "bookends_hold",
            ges = "hold",
            screen_zone = {
                ratio_x = 0, ratio_y = 0,
                ratio_w = 1, ratio_h = 1,
            },
            handler = function(ges) return self:onHoldBookends(ges) end,
            overrides = {
                "readerhighlight_hold",
            },
        },
    })
end

-- belowText(pos) -> whether pos is in the page's bottom margin, under the
-- last line of text, where the bottom row is drawn. The long-press gesture works
-- there like the stock status bar's, even where nothing is drawn (#137). Never
-- over text: in scroll mode the text runs to the bottom, and a paged document
-- (PDF, comic) fills the screen, so there only a bar at the bottom counts.
-- Measured from the screen's bottom edge, so with KOReader's own status bar
-- showing the strip is smaller than the real gap, never larger.
function Bookends:_belowText(pos)
    local ui = self.ui
    if not (ui and ui.rolling and ui.document) then return false end
    if ui.view and ui.view.view_mode == "scroll" then return false end
    local ok, m = pcall(ui.document.getPageMargins, ui.document)
    local bottom = ok and type(m) == "table" and tonumber(m.bottom) or 0
    if bottom <= 0 then return false end
    return pos.y >= Screen:getHeight() - bottom
end

-- cornerGestureAt(pos) -> whether KOReader's Gesture manager has a long-press
-- set for the corner pos is in. It wins there, as it does over the stock
-- status bar's Skim. Our zone covers the screen and is asked before the
-- Gestures plugin's (registered earlier, and neither overrides the other), so
-- stepping aside has to happen here.
local HOLD_CORNERS = { "hold_top_left_corner", "hold_top_right_corner",
    "hold_bottom_left_corner", "hold_bottom_right_corner" }
function Bookends:_cornerGestureAt(pos)
    local g = self.ui.gestures
    if type(g) ~= "table" or type(g.gestures) ~= "table" or g.ignore_hold_corners then return false end
    for _i, id in ipairs(HOLD_CORNERS) do
        local actions = g.gestures[id]
        local zone = self.ui._zones and self.ui._zones[id]
        local r = zone and zone.gs_range and zone.gs_range.range
        if r and type(actions) == "table" and next(actions) ~= nil
                and pos.x >= r.x and pos.x <= r.x + r.w and pos.y >= r.y and pos.y <= r.y + r.h then
            return true
        end
    end
    return false
end

-- onBottomBar(pos) -> whether pos is on (or a finger's width from) a full-width
-- progress bar in the lower half of the screen. Bars up the sides don't count.
function Bookends:_onBottomBar(pos)
    local PAD, H = Screen:scaleBySize(15), Screen:getHeight()
    for _i, r in ipairs(self._hold_rects or {}) do
        if r.h <= H * 0.5 and r.y + r.h * 0.5 >= H * 0.5
                and pos.x >= r.x - PAD and pos.x < r.x + r.w + PAD
                and pos.y >= r.y - PAD and pos.y < r.y + r.h + PAD then
            return true
        end
    end
    return false
end

-- What a tap or a long-press at the bottom center can do. Returns true when it
-- did something; anything else ("none", nil, a later version's action) passes
-- the gesture on.
function Bookends:_runBottomCenterAction(action)
    if action == "toggle" then
        self:onToggleBookends()
    elseif action == "cycle" then
        self:onCycleBookendsPreset()
    elseif action == "library" then
        self:onOpenPresetManager()
    elseif action == "skim" then
        self.ui:handleEvent(require("ui/event"):new("ShowSkimtoDialog"))
    else
        return false
    end
    return true
end

-- The long-press action: "skim" (the default), "toggle", "cycle", "library" or
-- "none". Up to 5.31.0 this was an on/off switch for Skim, skim_on_hold: read
-- it until an action is picked, and keep it right for anyone going back.
function Bookends:getHoldAction()
    return self.settings:readSetting("bottom_center_hold_action")
        or (self.settings:readSetting("skim_on_hold") == false and "none" or "skim")
end

function Bookends:setHoldAction(action)
    self.settings:saveSetting("bottom_center_hold_action", action)
    self.settings:saveSetting("skim_on_hold", action == "skim")
end

function Bookends:onHoldBookends(ges)
    local action = self:getHoldAction()
    -- Skim stands in for the stock bar's, so it goes when Bookends does. The
    -- others work hidden or not, as they do on a tap: toggle has to bring it back.
    if action == "skim" and (not self.enabled or self._format_hidden or self._auto_hidden) then return end
    local pos = ges.pos
    if self:_cornerGestureAt(pos) then return end
    if self:_belowText(pos) or self:_onBottomBar(pos) then
        return self:_runBottomCenterAction(action) or nil
    end
end

function Bookends:onToggleBookends()
    -- If inactivity hid the overlay, the first toggle brings it back rather
    -- than turning Bookends off (enabled is still true underneath).
    if self._auto_hidden then
        self:revealOverlay()
        return true
    end
    self.enabled = not self.enabled
    self.settings:saveSetting("enabled", self.enabled)
    if self.enabled then
        self:startAutoHideTimer()
    else
        self:stopAutoHideTimer()
    end
    self:markDirty()
    return true
end

function Bookends:onSetBookends(new_state)
    -- An explicit visibility request always clears the transient hidden state,
    -- so "set visibility: on" restores an overlay the timer took away.
    self._auto_hidden = false
    self.enabled = new_state
    self.settings:saveSetting("enabled", self.enabled)
    if self.enabled then
        self:startAutoHideTimer()
    else
        self:stopAutoHideTimer()
    end
    self:markDirty()
    return true
end

function Bookends:onCycleBookendsPreset()
    -- Flush first so unsaved overlay edits autosave to the departing preset.
    if self.settings then self.settings:flush() end
    local ok_save, save_err = pcall(self.autosaveActivePreset, self)
    if not ok_save then require("logger").warn("bookends: pre-cycle autosave failed:", save_err) end

    -- Strip any legacy "_empty" sentinel from the cycle. It used to mean
    -- "cycle to a blank overlay" but we've removed that concept — users who
    -- want a blank state can create an empty preset instead.
    -- Also self-heal stale entries pointing at preset files that no longer
    -- exist (issue #31): a Replace-from-Gallery, an external rename, or a
    -- legacy code path that didn't prune the cycle on delete can leave a
    -- filename in the list with no file behind it, which would trip every
    -- subsequent cycle on a parse error. Drop those silently.
    local lfs = require("libs/libkoreader-lfs")
    local dir = self:presetDir()
    local cycle_raw = self.settings:readSetting("preset_cycle") or {}
    local cycle = {}
    for _, entry in ipairs(cycle_raw) do
        if entry ~= "_empty"
            and lfs.attributes(dir .. "/" .. entry, "mode") == "file" then
            cycle[#cycle + 1] = entry
        end
    end
    if #cycle ~= #cycle_raw then
        self.settings:saveSetting("preset_cycle", cycle)
    end
    if #cycle == 0 then return true end

    local active = self:getActivePresetFilename()
    local idx = 1
    for i, entry in ipairs(cycle) do
        if entry == active then
            idx = (i % #cycle) + 1
            break
        end
    end

    local next_entry = cycle[idx]
    local Notification = require("ui/widget/notification")

    local ok, err = self:applyManualPresetFile(next_entry)
    if not ok then
        Notification:notify(T(_("Preset error: %1"), tostring(err)))
        return true
    end
    self:markDirty()
    local presets = self:readPresetFiles()
    local name = next_entry
    for _, p in ipairs(presets) do
        if p.filename == next_entry then name = p.name; break end
    end
    Notification:notify(T(_("Preset: %1"), name))
    return true
end

function Bookends:openSettings()
    local DataStorage = require("datastorage")
    local LuaSettings = require("luasettings")
    local settings_path = DataStorage:getSettingsDir() .. "/bookends.lua"
    self.settings = LuaSettings:open(settings_path)
    local today_marker_path = DataStorage:getSettingsDir() .. "/bookends_today_marker.lua"
    self.today_marker_settings = LuaSettings:open(today_marker_path)

    -- One-time migration from G_reader_settings
    if not self.settings:has("migrated") then
        for _, key in ipairs(Config.LEGACY_GLOBAL_KEYS) do
            local val = G_reader_settings:readSetting("bookends_" .. key)
            if val ~= nil then
                self.settings:saveSetting(key, val)
                G_reader_settings:delSetting("bookends_" .. key)
            end
        end
        for _, pos in ipairs(self.POSITIONS) do
            local val = G_reader_settings:readSetting("bookends_pos_" .. pos.key)
            if val ~= nil then
                self.settings:saveSetting("pos_" .. pos.key, val)
                G_reader_settings:delSetting("bookends_pos_" .. pos.key)
            end
        end
        self.settings:saveSetting("migrated", true)
        self.settings:flush()
    end
end

function Bookends:loadSettings()
    local footer_settings = self.ui.view.footer.settings
    self.enabled = self.settings:readSetting("enabled", false)
    self.defaults = {
        font_face = self.settings:readSetting("font_face", Font.fontmap["ffont"]),
        font_size = self.settings:readSetting("font_size", footer_settings.text_font_size),
        font_bold = self.settings:readSetting("font_bold", false),
        margin_top    = self.settings:readSetting("margin_top", self.DEFAULT_MARGINS.margin_top),
        margin_bottom = self.settings:readSetting("margin_bottom", self.DEFAULT_MARGINS.margin_bottom),
        margin_left   = self.settings:readSetting("margin_left", self.DEFAULT_MARGINS.margin_left),
        margin_right  = self.settings:readSetting("margin_right", self.DEFAULT_MARGINS.margin_right),
        font_scale = self.settings:readSetting("font_scale", 100),
        overlap_gap = self.settings:readSetting("overlap_gap", 50),
        truncation_priority = self.settings:readSetting("truncation_priority", "center"),
    }

    self.auto_hide_seconds = tonumber(self.settings:readSetting("auto_hide_seconds", 0)) or 0
    -- What brings an auto-hidden overlay back: "page" (a page turn, the
    -- default), "tap" or "gesture" (only the visibility toggle).
    self.auto_hide_reveal = Bookends.resolveAutoHideReveal(self.settings)
    self.disable_auto_refresh = self.settings:isTrue("disable_auto_refresh")
    self.check_updates = self.settings:readSetting("check_updates", false)
    self.dev_branch = self.settings:readSetting("dev_branch", "")
    self.last_install_source = self.settings:readSetting("last_install_source", "release")
    self.stock_bar_disabled = self.settings:readSetting("stock_bar_disabled", false)
    -- Mirror to the Tokens module so %L / %l can read without a settings
    -- handle. main.lua owns the settings; Tokens just consults the flag.
    Tokens.pages_left_includes_current = self.settings:isTrue("pages_left_includes_current")
    Tokens.author_format = self.settings:readSetting("author_format", "auto")

    -- Per-position settings
    self.positions = {}
    for _, pos in ipairs(self.POSITIONS) do
        local saved = self.settings:readSetting("pos_" .. pos.key)
        if saved then
            -- Migration: old format string → lines array
            if saved.format and saved.format ~= "" and not saved.lines then
                saved.lines = { saved.format }
                saved.format = nil
            end
            if not saved.lines then
                saved.lines = {}
            end
            self.positions[pos.key] = saved
        else
            -- First run: use default configuration (deep-copy the shared constant)
            self.positions[pos.key] = util.tableDeepCopy(Config.DEFAULT_POSITIONS[pos.key]) or { lines = {} }
        end
    end

    -- Full-width progress bars
    self.progress_bars = {}
    for i = 1, Config.MAX_BARS do
        local default = util.tableDeepCopy(Config.BAR_DEFAULTS)
        if i == 1 then default.chapter_ticks = "all" end
        if i == 2 then default.type = "chapter" end
        self.progress_bars[i] = self.settings:readSetting("progress_bar_" .. i, default)
        -- Migrate old boolean show_chapter_ticks → chapter_ticks string
        local bar = self.progress_bars[i]
        if bar.show_chapter_ticks ~= nil then
            bar.chapter_ticks = bar.show_chapter_ticks and "level1" or "off"
            bar.show_chapter_ticks = nil
            self.settings:saveSetting("progress_bar_" .. i, bar)
        end
    end

    self:migrateSchemaIfNeeded()
end

--- One-shot migration of persisted preset/position data to the current
--- Config.SCHEMA_VERSION. Runs at load time; cheap no-op once schema_version
--- is up to date. Walks live self.positions + every saved preset file on
--- disk, canonicalising any legacy tokens to their v5 equivalents.
--- The render-level alias table still handles legacy tokens forever for
--- gallery presets, so this migration is a local-data cleanup — not load-
--- bearing for compatibility.
function Bookends:migrateSchemaIfNeeded()
    -- Positions: canonicaliseLegacy is idempotent and cheap, so we run it
    -- every startup rather than gating on schema_version. Gating only fixed
    -- the "upgrade from v4" case; a legacy token introduced later (manual
    -- edit, gallery install before its own file-level migration completes)
    -- would otherwise persist forever. The per-line `changed` guard keeps
    -- startup cost near zero when there's nothing to rewrite.
    for _, pos in ipairs(self.POSITIONS) do
        local pos_settings = self.positions[pos.key]
        if pos_settings and pos_settings.lines then
            local changed = false
            for i, line in ipairs(pos_settings.lines) do
                local new_line = Tokens.canonicaliseLegacy(line or "")
                if new_line ~= line then
                    pos_settings.lines[i] = new_line
                    changed = true
                end
            end
            if changed then
                self.settings:saveSetting("pos_" .. pos.key, pos_settings)
            end
        end
    end
    self.settings:saveSetting("schema_version", Config.SCHEMA_VERSION)

    -- Preset files on disk: each file carries its own schema_version so
    -- newly-dropped legacy files (e.g. from a backup, a shared snippet, or
    -- a gallery install) get migrated on the next startup even after the
    -- settings-level flag has already been bumped. readPresetFiles() returns
    -- entries of shape { name, filename, preset } — `preset` is the parsed
    -- table already; no need to reload via loadPresetFile.
    local preset_infos = self:readPresetFiles() or {}
    for _, info in ipairs(preset_infos) do
        local data = info.preset
        if data then
            local file_version = tonumber(data.schema_version) or 1
            if file_version < Config.SCHEMA_VERSION then
                if type(data.positions) == "table" then
                    for _pos_key, pos_data in pairs(data.positions) do
                        if type(pos_data) == "table" and type(pos_data.lines) == "table" then
                            for i, line in ipairs(pos_data.lines) do
                                pos_data.lines[i] = Tokens.canonicaliseLegacy(line or "")
                            end
                        end
                    end
                end
                data.schema_version = Config.SCHEMA_VERSION
                self:updatePresetFile(info.filename, data.name or info.filename, data)
            end
        end
    end

    if not self.settings:isTrue("bar_colors_promoted_to_per_bar") then
        -- Promote global bar_colors / tick_height_pct / tick_width_multiplier
        -- into each enabled progress bar's per-bar colors. See spec
        -- docs/superpowers/specs/2026-05-25-remove-preset-bar-defaults-design.md.
        local logger = require("logger")

        -- 1) Active settings (the in-memory current preset state).
        if Migrations.barColorsToPerBar(self.settings.data) then
            logger.info("bookends: migrated active settings bar_colors → per-bar")
        end

        -- 2) Every preset file on disk. Load each, mutate, persist back via
        --    updatePresetFile (which preserves the filename — no auto-rename).
        --    Per-preset failures are logged and skipped so one corrupt file
        --    doesn't block migration of the rest.
        local lfs = require("libs/libkoreader-lfs")
        local presets_dir = self:presetDir()
        local ok_iter, err_iter = pcall(function()
            if lfs.attributes(presets_dir, "mode") ~= "directory" then return end
            for filename in lfs.dir(presets_dir) do
                if filename:match("%.lua$") then
                    local path = presets_dir .. "/" .. filename
                    -- loadPresetFile returns (nil, err_string) on failure; it
                    -- never raises, so no pcall needed. Capturing both values
                    -- preserves the actual parse error in the log.
                    local data, lerr = self.loadPresetFile(path)
                    if data and type(data) == "table" then
                        if Migrations.barColorsToPerBar(data) then
                            local preset_name = data.name or filename:gsub("%.lua$", "")
                            -- updatePresetFile now returns true on successful
                            -- write, false if io.open failed. Treat a false
                            -- return as a failure to migrate this preset.
                            local ok_w, werr = pcall(self.updatePresetFile, self, filename, preset_name, data)
                            local wrote_ok = ok_w and werr ~= false
                            if wrote_ok then
                                logger.info("bookends: migrated preset " .. filename)
                            else
                                logger.warn("bookends: failed to write migrated preset "
                                    .. filename .. ": "
                                    .. (ok_w and "io.open returned false" or tostring(werr)))
                            end
                        end
                    else
                        logger.warn("bookends: skip preset migration for "
                            .. filename .. ": " .. tostring(lerr))
                    end
                end
            end
        end)
        if not ok_iter then
            logger.warn("bookends: preset directory iteration failed; will retry on next startup: "
                .. tostring(err_iter))
        else
            self.settings:saveSetting("bar_colors_promoted_to_per_bar", true)
            self:markDirty()
            -- Flush settings explicitly. The migration mutated self.settings.data
            -- directly (setting top-level keys to nil); KOReader's autosave is
            -- debounced and may not fire before a fast restart, leaving the
            -- stripped keys on disk. An explicit flush guarantees the strip is
            -- persisted now, in the same session as the migration.
            self.settings:flush()
        end
    end

    if not self.settings:isTrue("manual_active_preset_seeded") then
        Migrations.seedManualActivePreset(self.settings.data)
        self.settings:saveSetting("manual_active_preset_seeded", true)
        self.settings:flush()
    end

    -- Orphan-key cleanup: strip any stale top-level bar_colors /
    -- tick_height_pct / tick_width_multiplier that survive on disk past
    -- the flag-gated migration above. Runs every init (idempotent) until
    -- the keys are gone, then becomes a no-op. Fixes users who migrated
    -- in pre-flush versions where KOReader's autosave didn't pick up the
    -- direct-table mutation before the next launch.
    if self.settings:has("bar_colors")
            or self.settings:has("tick_height_pct")
            or self.settings:has("tick_width_multiplier") then
        self.settings:delSetting("bar_colors")
        self.settings:delSetting("tick_height_pct")
        self.settings:delSetting("tick_width_multiplier")
        self.settings:flush()
    end
end

function Bookends:buildPreset()
    local preset = {
        -- `enabled` is deliberately NOT in presets — it's a global on/off
        -- switch, not a visual style. Older preset files may still contain
        -- it; loadPreset ignores the field.
        defaults = util.tableDeepCopy(self.defaults),
        positions = {},
    }
    -- Exclude default font so presets adapt to the user's installed font
    preset.defaults.font_face = nil
    for _, pos in ipairs(self.POSITIONS) do
        preset.positions[pos.key] = util.tableDeepCopy(self.positions[pos.key])
    end
    preset.progress_bars = util.tableDeepCopy(self.progress_bars)
    for _, key in ipairs(Config.PRESET_OPTIONAL_KEYS) do
        preset[key] = self.settings:readSetting(key)
    end
    preset.schema_version = Config.SCHEMA_VERSION
    -- The screen the pixel values were laid out for, so they can be rescaled on
    -- another (see bookends_preset_scale.lua). As it was when they were loaded:
    -- KOReader applies a new DPI at once, and an autosave after that still
    -- holds the old pixel values. The next book open rescales them.
    return PresetScale.stamp(preset, self._px_layout or PresetScale.layoutOf(Device.screen))
end

function Bookends:loadPreset(preset)
    -- Made on a screen of another size: lay its pixel values out at this one's
    -- scale. Returns a copy when it rescales, so the caller's table is untouched.
    self._px_layout = PresetScale.layoutOf(Device.screen)
    preset = PresetScale.adapt(preset, self._px_layout.px_scale, self._px_layout.px_screen)
    -- Ignore preset.enabled — it's a global on/off, not a style (kept in
    -- older files but no longer applied on load).
    if preset.defaults then
        local pd = preset.defaults
        -- Ignore old v_offset/h_offset keys from pre-v2 presets
        pd.v_offset = nil
        pd.h_offset = nil
        -- Never override the user's default font from a preset
        pd.font_face = nil
        -- Reset margins before applying preset values
        for k, v in pairs(Config.DEFAULT_MARGINS) do
            self.defaults[k] = v
        end
        for k, v in pairs(pd) do
            self.defaults[k] = v
        end
        for _, key in ipairs(Config.DEFAULTS_KEYS) do
            self.settings:saveSetting(key, self.defaults[key])
        end
    end
    if preset.positions then
        for _, pos in ipairs(self.POSITIONS) do
            if preset.positions[pos.key] then
                local copy = util.tableDeepCopy(preset.positions[pos.key])
                -- Canonicalise any legacy tokens on the way in, so gallery
                -- presets or side-loaded files don't leak %T/%A/etc. into
                -- live position state ahead of the next startup migration.
                if type(copy.lines) == "table" then
                    for i, line in ipairs(copy.lines) do
                        copy.lines[i] = Tokens.canonicaliseLegacy(line or "")
                    end
                end
                self.positions[pos.key] = copy
                self:savePositionSetting(pos.key)
            end
        end
    end
    self.progress_bars = preset.progress_bars and util.tableDeepCopy(preset.progress_bars) or {}
    -- Always ensure exactly MAX_BARS bar slots exist, then persist each
    for i = 1, Config.MAX_BARS do
        if not self.progress_bars[i] then
            self.progress_bars[i] = util.tableDeepCopy(Config.BAR_DEFAULTS)
        end
        self.settings:saveSetting("progress_bar_" .. i, self.progress_bars[i])
    end
    for _, key in ipairs(Config.PRESET_OPTIONAL_KEYS) do
        if preset[key] then
            self.settings:saveSetting(key, preset[key])
        else
            self.settings:delSetting(key)
        end
    end
    self._tick_cache = nil
    self:markDirty()
end

function Bookends:savePositionSetting(key)
    self.settings:saveSetting("pos_" .. key, self.positions[key])
end

function Bookends:getPositionSetting(key, field)
    local pos = self.positions[key]
    if pos[field] ~= nil then
        return pos[field]
    end
    return self.defaults[field] or 0
end

function Bookends:getMargin(key)
    local is_top = key == "tl" or key == "tc" or key == "tr"
    local is_left = key == "tl" or key == "bl"
    local v_margin = is_top and self.defaults.margin_top or self.defaults.margin_bottom
    local h_margin = is_left and self.defaults.margin_left or self.defaults.margin_right
    return v_margin, h_margin
end

function Bookends:isPositionActive(key)
    return self.enabled and not self._format_hidden
        and #self.positions[key].lines > 0 and not self.positions[key].disabled
end

--- Returns true if any active line's format string references one of the
--- given v5 bareword tokens (e.g. {"light", "warmth"}). Mirrors the
--- non-ident word-boundary rule used by Tokens.expand's `needs()` /
--- `refs()` helpers, scanning both %name substitutions and [if:cond]
--- condition keys. Issue #42: a line containing only [if:light=on]L[/if]
--- references `light` but has no %light, so the substitution-only check
--- skipped the gated repaint and the conditional only re-evaluated on
--- the next page turn.
function Bookends:anyActiveLineUses(token_names)
    if not self.enabled then return false end
    for _, pos in ipairs(self.POSITIONS) do
        if self:isPositionActive(pos.key) then
            for _, line in ipairs(self.positions[pos.key].lines) do
                for _, name in ipairs(token_names) do
                    if line:find("%%" .. name .. "[^%w_]") or line:match("%%" .. name .. "$") then
                        return true
                    end
                end
                -- [if:cond] bodies reference token names as condition keys,
                -- not as %name substitutions. Pad with \0 so names at the
                -- start/end of the body still get the boundary check, then
                -- mirror Tokens.expand's `refs()` non-ident boundary rule
                -- (bookends_tokens.lua:893-902) so a substring like
                -- "warmth" inside "warmth_pct" doesn't false-positive.
                for cond in line:gmatch("%[if:([^%]]+)%]") do
                    local padded = "\0" .. cond .. "\0"
                    for _, name in ipairs(token_names) do
                        if padded:find("[^%w_]" .. name .. "[^%w_]", 1, false) then
                            return true
                        end
                    end
                end
            end
        end
    end
    return false
end

-- Shared dirty-flag bookkeeping + nextTick debounce. Callers supply the
-- dispatcher that decides which setDirty calls to actually issue.
-- value_tick: only the values shown have moved on (the clock, the battery), so
-- no save is scheduled. The minute tick used to write the settings and the
-- preset every minute a book with a clock was open.
function Bookends:_scheduleRepaint(dispatcher, value_tick)
    self.dirty = true
    self._tick_cache = nil
    if not self._error_disabled then
        self.enabled = self.settings:isTrue("enabled")
    end
    if not self._repaint_scheduled then
        self._repaint_scheduled = true
        UIManager:nextTick(function()
            self._repaint_scheduled = false
            if not self.dirty then return end
            if self.page_background and self.page_background:needsWholePage() then
                UIManager:setDirty(self.ui, self.page_background:wantsColourRefresh() and "partial" or "ui")
            else
                dispatcher()
            end
        end)
    end

    if not value_tick then self:_scheduleAutosave() end
end

-- Debounced autosave. settings:saveSetting only updates RAM; without this
-- debounce, edits aren't persisted until onFlushSettings fires (book close
-- / suspend). 2s is tight enough to feel instant and loose enough to
-- coalesce a burst of menu taps or nudge-dialog adjustments.
function Bookends:_scheduleAutosave()
    self:_cancelAutosave()
    self._pending_autosave = function()
        self._pending_autosave = nil
        if self.settings then pcall(function() self.settings:flush() end) end
        pcall(self.autosaveActivePreset, self)
    end
    UIManager:scheduleIn(2, self._pending_autosave)
end

function Bookends:_cancelAutosave()
    if self._pending_autosave then
        UIManager:unschedule(self._pending_autosave)
        self._pending_autosave = nil
    end
end

-- _edgeStrips() -> top, bottom: the full-width strips the overlay painted
-- at the last paint, from the screen's edge to the inner edge of its band
-- (text, bars and the background fill, which runs edge to edge), as Geoms,
-- or nil for a side with nothing painted.
function Bookends:_edgeStrips()
    if not (self._top_paint_rect or self._bottom_paint_rect
            or self._top_fill_end or self._bottom_fill_start) then
        return nil, nil
    end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local top_end = 0
    if self._top_paint_rect then
        local r = self._top_paint_rect
        top_end = math.max(top_end, r.y + r.h)
    end
    if self._top_fill_end then top_end = math.max(top_end, self._top_fill_end) end
    local bot_start = sh
    if self._bottom_paint_rect then bot_start = math.min(bot_start, self._bottom_paint_rect.y) end
    if self._bottom_fill_start then bot_start = math.min(bot_start, self._bottom_fill_start) end
    local top = top_end > 0 and Geom:new{ x = 0, y = 0, w = sw, h = math.min(sh, top_end) } or nil
    local bot = bot_start < sh and Geom:new{ x = 0, y = math.max(0, bot_start), w = sw, h = sh - math.max(0, bot_start) } or nil
    return top, bot
end

-- markDirty: repaint the reader with the overlay rebuilt. The refresh covers
-- the strips at the top and bottom edges where the overlay was painted
-- before and where it is painted now (read after the repaint), not the
-- whole screen: a whole-screen "ui" merged with a dialog's closing flashui
-- into a whole-screen flash (maintainer, PW5). With no band painted on
-- either side, before or after, the whole screen as before.
function Bookends:markDirty(refresh_mode, value_tick)
    local mode = refresh_mode or "ui"
    self:_scheduleRepaint(function()
        local top0, bot0 = self:_edgeStrips()
        local function side(before, pick)
            return function()
                local top1, bot1 = self:_edgeStrips()
                if not (top0 or bot0 or top1 or bot1) then
                    -- Nothing known on either side: the whole screen, once.
                    if pick == 1 then return mode end
                    return nil
                end
                local now = pick == 1 and top1 or bot1
                if before and now then return mode, before:combine(now) end
                if before or now then return mode, before or now end
                return nil
            end
        end
        UIManager:setDirty(self.ui, side(top0, 1))
        -- Refresh only: ReaderUI is already flagged for the repaint above.
        UIManager:setDirty(nil, side(bot0, 2))
    end, value_tick)
end

-- Targeted refresh of just the overlay regions populated by the last paint.
-- Used by value-tick repaints (heartbeat timer, gated system events) where
-- the overlay's geometry hasn't changed — only the rendered content has.
-- Two benefits:
--   1. The setDirty calls carry a region, so user patches that hook _refresh
--      and look for "ui" + nil-region (e.g. 2-dim-during-refresh.lua) won't
--      treat our refresh as a flashing one and won't dim the frontlight.
--   2. Smaller dirty area = smaller nightmode flash and less battery.
-- Falls back to the full markDirty path until the first paint has populated
-- the region cache (chicken-and-egg: we don't know the dimen pre-paint).
-- Refresh, without repainting, the overlay bands the last paint populated.
-- For the #114 catch-up, where the framebuffer is already current and only the
-- e-ink refresh may be missing. UIManager:setDirty(nil, ...) is KOReader's
-- documented refresh-without-repaint: no widget is flagged, nothing is written
-- to the framebuffer, so unlike a repaint it is safe even if something has
-- covered the reader again by the time this runs. With no band painted yet
-- there is nothing to refresh regionally, so it falls back to the full path.
function Bookends:_refreshOverlayBands()
    if not self._top_paint_rect and not self._bottom_paint_rect then
        return self:markOverlayDirty()
    end
    -- With no widget named, KOReader does not look up the picture hint itself.
    local dithered = self.ui.dithered
    if self._top_paint_rect then
        UIManager:setDirty(nil, "ui", self._top_paint_rect, dithered)
    end
    if self._bottom_paint_rect then
        UIManager:setDirty(nil, "ui", self._bottom_paint_rect, dithered)
    end
end

function Bookends:markOverlayDirty()
    -- Nothing to refresh while the inactivity timer has hidden the overlay.
    -- Revealing marks dirty again, which rebuilds the current clock/battery state.
    if self._auto_hidden then return end
    -- #114: while a menu or dialog covers the reader the overlay is not
    -- visible, so repainting buys nothing except a full-page write to the
    -- framebuffer underneath the menu - and that write races KOReader's
    -- in-flight panel update for the menu's own region. The reporter's
    -- screenshots show the result: a rectangle of the menu replaced by
    -- correctly-positioned page content, varying in extent from part of the
    -- menu body to all of it, which is what a race looks like rather than a
    -- logic error. Flag the content stale instead, and let the repaint that
    -- follows the menu closing pick it up.
    --
    -- This sits in markOverlayDirty rather than in gatedRepaint because the
    -- 60s heartbeat calls it directly for clock and time-left tokens. Gating
    -- only the event path would have left a menu left open for a minute
    -- triggering the identical repaint - the reporter's own preset carries
    -- %time_12h, so they could have hit this without touching wifi at all.
    --
    -- markDirty is deliberately NOT gated. Every menu and the line editor use
    -- it for live preview, where the reader IS covered and repainting behind
    -- the dialog is the whole point. Only markOverlayDirty's two callers are
    -- value ticks that nobody can see under a menu.
    --
    -- getTopmostVisibleWidget skips `invisible` widgets, so our own flipping
    -- halo (and any other toast overlay of that shape) does not count as
    -- covering us.
    --
    -- Deliberately ANY visible widget on top, not only one overlapping our
    -- bands. It reads as too broad and a review flagged it; it is not.
    -- UIManager:_repaint calls paintTo on the WHOLE of ReaderUI whenever it is
    -- dirty - the region passed to setDirty only scopes the e-ink refresh - so
    -- a band-limited repaint still writes the full page into the framebuffer
    -- under whatever is on top, which is the #114 race exactly. Narrowing
    -- this to widgets that overlap our bands would bring the bug back for
    -- every dialog that sits clear of them. The cost of the broad check is
    -- that a value tick waits until nothing is on top; a toast holds it for
    -- seconds, and a third-party plugin that parked a non-invisible widget
    -- permanently would hold it until that widget went.
    local top = UIManager:getTopmostVisibleWidget()
    if top and top ~= self.ui then
        self.dirty = true
        self._tick_cache = nil
        self._deferred_overlay_repaint = true
        return
    end
    if not self._top_paint_rect and not self._bottom_paint_rect then
        return self:markDirty(nil, true)
    end
    self:_scheduleRepaint(function()
        if self._top_paint_rect then
            UIManager:setDirty(self.ui, "ui", self._top_paint_rect)
        end
        if self._bottom_paint_rect then
            UIManager:setDirty(self.ui, "ui", self._bottom_paint_rect)
        end
    end, true)
end

--- Compute chapter tick fractions for book progress bars (cached per dirty cycle).
function Bookends:_computeTickCache(current_pageno)
    -- Inline bars use the hardcoded default tick width since the
    -- bar_colors → per-bar migration removed the global setting.
    -- Per-bar full-width bars apply their own bar_cfg.colors
    -- .tick_width_multiplier downstream in the remap pass.
    local tick_m = self.DEFAULT_TICK_WIDTH_MULTIPLIER
    return Tokens.computeTickFractions(self.ui.document, self.ui.toc, tick_m, current_pageno)
end

-- Style constants and helpers
Bookends.STYLES = { "regular", "bold", "italic", "bolditalic" }
Bookends.STYLE_LABELS = {
    regular = _("Regular"),
    bold = _("Bold"),
    italic = _("Italic"),
    bolditalic = _("Bold italic"),
}

function Bookends:resolveLineConfig(face_name, font_size, style)
    style = style or "regular"
    -- Resolve @family:<key> sentinels before any variant lookup.
    face_name = Utils.resolveFontFace(face_name, self.defaults.font_face)
    local resolved_face = face_name
    local synthetic_bold = false

    if style ~= "regular" then
        -- Try to find the exact real font file for this style
        local variant = OverlayWidget.findFontVariant(face_name, style)
        if variant then
            resolved_face = variant
        elseif style == "bold" then
            synthetic_bold = true
        elseif style == "bolditalic" then
            -- Fallback: italic file + synthetic bold
            local italic = OverlayWidget.findFontVariant(face_name, "italic")
            if italic then
                resolved_face = italic
                synthetic_bold = true
            else
                synthetic_bold = true
            end
        end
        -- italic with no file found: use base face (no synthetic italic available)
    end

    -- Apply font scale
    local scale = self.defaults.font_scale or 100
    local scaled_size = math.max(1, math.floor(font_size * scale / 100 + 0.5))

    -- Font:getFace can return nil for unknown files. Fall back to cfont so a
    -- stale setting (font removed, family map points at uninstalled font) can't
    -- crash the overlay.
    local face = Font:getFace(resolved_face, scaled_size) or Font:getFace("cfont", scaled_size)

    return {
        face = face,
        bold = synthetic_bold,
        italic = (style == "italic" or style == "bolditalic"),
    }
end

-- Event handlers
function Bookends:onPageUpdate()
    local current = self:getSessionPageNumber()
    if current then
        if not self.session_start_page then
            self.session_start_page = current
            self.session_max_page = current
        elseif current > self.session_max_page then
            self.session_max_page = current
        end
    end
    -- Capture anchors for bar markers (#77). Both default to the first page seen
    -- after open; the session anchor is re-set on wake (see onResume).
    local raw = Tokens.getCurrentPageNumber(self.ui)
    if raw then
        if not self._marker_session_anchor then
            self._marker_session_anchor = Tokens.captureMarkerAnchor(self.ui, raw)
        end
        if not self._marker_book_open_anchor then
            self._marker_book_open_anchor = Tokens.captureMarkerAnchor(self.ui, raw)
        end
    end
    -- Re-enable after paint error disable
    if self._error_disabled then
        self._error_disabled = false
        self.enabled = self.settings:isTrue("enabled")
    end
    -- Mark dirty but don't request a repaint — KOReader's own page-turn
    -- paint cycle will call our paintTo, which picks up the dirty flag.
    -- Calling setDirty here would cause a second e-ink refresh (visible flicker).
    self.dirty = true
    self._tick_cache = nil
    self:_revealOnPageTurn()
end
function Bookends:onPosUpdate()
    self.dirty = true
    self._tick_cache = nil
    self:_revealOnPageTurn()
end
function Bookends:onReaderFooterVisibilityChange()
    -- Just set dirty; KOReader's own paint cycle for the visibility change
    -- will call our paintTo.  Avoid markDirty() which requests a full-screen
    -- "ui" e-ink refresh that causes a visible flash in dark mode.
    self.dirty = true
    self._tick_cache = nil
end
function Bookends:onSetDimensions() self:markDirty() end

--- KOReader broadcasts ColorRenderingUpdate when the user toggles colour
--- rendering in Settings → Screen (screen_color_menu_table.lua, single
--- broadcast site).  Flush the hex cache so the next paint reconstructs
--- Blitbuffer values in the new mode, then mark the overlay dirty so it
--- repaints.  The defensive auto-flush in parseColorValue is a belt-and-
--- braces fallback in case the event fires before our handler is registered
--- or a future KOReader refactor moves the broadcast site.
function Bookends:onColorRenderingUpdate()
    require("bookends_colour").flushCache()
    self:markDirty()
end

-- Repaint after system events that change token values (battery, frontlight, etc.).
-- These events don't trigger a ReaderView repaint on their own, so we need
-- markDirty() to request one.  Use a nextTick to avoid interrupting the
-- event's own processing.
function Bookends:delayedRepaint()
    UIManager:nextTick(function()
        self:markDirty()
    end)
end

-- Token-gated, optionally debounced repaint. Skips entirely when no active
-- line uses any of the given tokens — both an efficiency win and, for
-- frontlight events, the cure for a feedback loop with user patches like
-- 2-dim-during-refresh.lua: that patch calls setIntensity() inside its
-- _refresh hook, which broadcasts FrontlightStateChanged, which used to
-- schedule another "ui" refresh here, which the patch would then dim again.
-- The debounce coalesces the patch's dim/restore pair so any repaint we
-- do schedule lands outside the patch's 0.17 s `restoring` window.
function Bookends:gatedRepaint(token_names, debounce)
    if not self:anyActiveLineUses(token_names) then return end
    if debounce and debounce > 0 then
        if self._gated_repaint_pending then
            UIManager:unschedule(self._gated_repaint_pending)
        end
        self._gated_repaint_pending = function()
            self._gated_repaint_pending = nil
            self:markOverlayDirty()
        end
        UIManager:scheduleIn(debounce, self._gated_repaint_pending)
    else
        UIManager:nextTick(function() self:markOverlayDirty() end)
    end
end

-- Suffixed variants must be enumerated: anyActiveLineUses pattern-matches
-- "%name" + a non-identifier boundary, so listing only "light" misses
-- "%light_pct" / "%light_icon" (the "_" after "light" is an identifier
-- char and the boundary check fails). Without these the FrontlightState
-- event handler skips the repaint entirely and the icons/percentages
-- only refresh on the next page turn.
local FRONTLIGHT_TOKENS     = {
    "light", "light_pct", "light_icon",
    "warmth", "warmth_pct", "warmth_icon",
}
-- "charging" / "connected" are bareword condition states that change only
-- on these events (not on the heartbeat tick), so they belong here even
-- though there's no %charging or %connected substitution token. Without
-- them, [if:charging=yes]…[/if] / [if:connected=yes]…[/if] on a line
-- without %batt or %wifi would skip the gated repaint and only update
-- on the next page turn (same shape as issue #42).
local BATTERY_TOKENS        = { "batt", "batt_icon", "charging" }
local WIFI_TOKENS           = { "wifi", "connected" }
local PLUGIN_CONTENT_TOKENS = { "plugin_content" }

-- 0.3s is a coalescing-only debounce: long enough to merge slider-drag
-- events, short enough to feel instant. The original 1.0s was load-bearing
-- against a feedback loop with 2-dim-during-refresh.lua, but markOverlayDirty
-- now uses regional setDirty calls (see comment at the function definition)
-- which the dim patch ignores — so the loop is already broken at the source
-- and the debounce no longer needs to outlast multiple dim/restore cycles.
function Bookends:onFrontlightStateChanged()    self:gatedRepaint(FRONTLIGHT_TOKENS, 0.3) end
function Bookends:onCharging()                  self:gatedRepaint(BATTERY_TOKENS) end
function Bookends:onNotCharging()               self:gatedRepaint(BATTERY_TOKENS) end
function Bookends:onNetworkConnected()          self:gatedRepaint(WIFI_TOKENS) end
function Bookends:onNetworkDisconnected()       self:gatedRepaint(WIFI_TOKENS) end
-- Plugins (kobo.koplugin BT, readtimer countdown, ...) broadcast
-- RefreshAdditionalContent on state change. Stock footer repaints on this
-- (readerfooter.lua:2716); we do too so %plugin_content updates without
-- waiting for the next page turn.
function Bookends:onRefreshAdditionalContent() self:gatedRepaint(PLUGIN_CONTENT_TOKENS) end
Bookends.onToggleReadingOrder = Bookends.delayedRepaint
function Bookends:onAnnotationsModified()
    self:markDirty()
end
function Bookends:getSessionPageNumber()
    local pageno = Tokens.getCurrentPageNumber(self.ui)
    if not pageno then return nil end
    -- Use stable page numbers when available (pagemap index or flow-aware)
    if self.ui.pagemap and self.ui.pagemap:wantsPageLabels() then
        local _label, idx, _count = self.ui.pagemap:getCurrentPageLabel(true)
        if idx then return idx end
    end
    local doc = self.ui.document
    if doc and doc:hasHiddenFlows() then
        return doc:getPageNumberInFlow(pageno)
    end
    return pageno
end
function Bookends:getSessionElapsed()
    local elapsed = self.session_elapsed or 0
    if self.session_resume_time then
        elapsed = elapsed + (os.time() - self.session_resume_time)
    end
    return elapsed
end
function Bookends:getSessionPages()
    return math.max(0, (self.session_max_page or 0) - (self.session_start_page or 0))
end
-- Plain page-bookmarks (not highlights) for the current book, deduped by
-- page, as a flat list of page numbers. Used by the "Bookmarks" bar-marker
-- type (#79). Returns nil when there's nothing to show (no annotation
-- module, or an empty/absent annotations list) so callers can treat "nil"
-- and "empty list" the same way.
function Bookends:getBookmarkPages()
    local ann = self.ui.annotation
    if not ann or not ann.annotations then return nil end
    local seen, pages = {}, {}
    for _, item in ipairs(ann.annotations) do
        if not item.drawer and item.pageno and not seen[item.pageno] then
            seen[item.pageno] = true
            pages[#pages + 1] = item.pageno
        end
    end
    return pages
end

-- Persisted per-book anchor for the "Today" bar marker (#79 follow-up):
-- the page the reader was on at their first interaction of the current
-- calendar day, surviving app restarts/sleep/book-switches until the date
-- rolls over. Unlike session/book-open (in-memory, reset every init), this
-- needs real persistence, so it lives in its own settings file rather than
-- the main bookends.lua blob (modeled on the third-party hardcoverapp
-- plugin's own books[filename]-keyed settings file).
function Bookends:getTodayMarkerPage()
    local file = self.ui.document and self.ui.document.file
    if not file then return nil end
    local pageno = Tokens.getCurrentPageNumber(self.ui)
    if not pageno then return nil end
    local today = os.date("%Y-%m-%d")
    local books = self.today_marker_settings:readSetting("books") or {}
    local entry = books[file]
    if not entry or entry.date ~= today then
        local anchor = Tokens.captureMarkerAnchor(self.ui, pageno)
        books[file] = { page = anchor.page, xp = anchor.xp, date = today }
        self.today_marker_settings:saveSetting("books", books)
        self.today_marker_settings:flush()
        return pageno
    end
    -- The stored entry is anchor-shaped ({ page, xp }), so re-derive the page
    -- from the xpointer: a font-size change part-way through the day would
    -- otherwise leave the marker pointing at whatever text now happens to sit
    -- on the page index captured this morning (#99/#100).
    return Tokens.resolveMarkerAnchor(self.ui, entry)
end

-- Build the renderer-facing markers table (#77) for one bar line.
-- @param mk_cfg table: per-line config { top = {type,size,offset,color}, bottom = {...} }
-- @param src table or nil: the chosen bar_info (book/chapter) carrying
--   session_frac / book_open_frac for this paint.
-- @return table or nil: { top = {frac,size,offset,color}, bottom = {...} }, or
--   nil when no marker resolves (so the painter's fast path skips entirely).
function Bookends:buildBarMarkers(mk_cfg, src)
    if not mk_cfg or not src then return nil end
    local out
    for _, slot in ipairs({ "top", "bottom" }) do
        local m = mk_cfg[slot]
        if m and m.type then
            local entry
            if m.type == "bookmarks" then
                local fracs = src.bookmark_fracs
                if fracs and #fracs > 0 then
                    entry = { fracs = fracs }
                end
            else
                local frac
                if m.type == "book_open" then
                    frac = src.book_open_frac
                elseif m.type == "today" then
                    frac = src.today_frac
                else
                    frac = src.session_frac
                end
                if frac ~= nil then
                    entry = { frac = frac }
                end
            end
            if entry then
                entry.size = m.size or 50
                entry.offset = m.offset or 0
                entry.style = m.style or "chevron"
                entry.color = m.color and Colour.parseColorValue(m.color, Screen:isColorEnabled()) or nil
                out = out or {}
                out[slot] = entry
            end
        end
    end
    return out
end
function Bookends:onSuspend()
    self:stopRefreshTimer()
    self:stopAutoHideTimer()
    -- Drop any pending resume repaint; the next onResume re-arms it if needed.
    self._resume_repaint_pending = nil
end
function Bookends:onResume()
    -- Each wake from suspend starts a new reading session
    self.session_elapsed = 0
    self.session_resume_time = os.time()
    self.session_start_page = self.session_max_page
    -- Re-anchor the session bar marker (#77) to where we woke up; the book_open
    -- anchor is intentionally left untouched so it survives sleep/wake.
    self._marker_session_anchor = Tokens.captureMarkerAnchor(self.ui, Tokens.getCurrentPageNumber(self.ui))
        or self._marker_session_anchor
    self:backgroundUpdateCheck()
    -- Re-arm the inactivity timer after suspend, unless the overlay was hidden
    -- before sleeping (startAutoHideTimer no-ops while _auto_hidden is set).
    self:startAutoHideTimer()

    -- A repaint here would blit our overlay onto a screensaver that's still
    -- showing (some devices, e.g. Kobo Clara Color, keep the screensaver up with
    -- a delay / tap-to-dismiss), corrupting the screensaver image (issue #73).
    -- When the screensaver is still up, defer the repaint to onOutOfScreenSaver,
    -- mirroring ReaderFooter:onResume / :onOutOfScreenSaver. With no screensaver
    -- delay, OutOfScreenSaver + Screensaver:cleanup() run *before* this Resume
    -- event, so screen_saver_mode is already false here and we repaint now.
    if Device.screen_saver_mode then
        self._resume_repaint_pending = true
        return
    end
    self:_repaintAfterResume()
end

-- Fires when the screensaver is dismissed. NOTE: broadcast *before*
-- Screensaver:cleanup(), so Device.screen_saver_mode is still true in here —
-- do NOT re-guard on it, or the deferred repaint would never run.
function Bookends:onOutOfScreenSaver()
    if not self._resume_repaint_pending then return end
    self._resume_repaint_pending = nil
    self:_repaintAfterResume()
end

-- Repaint the overlay after a resume, allowing for the stock footer's async
-- resume refresh painting over us first (only needed when the footer is shown).
function Bookends:_repaintAfterResume()
    self:markDirty()
    if self.ui.view.footer_visible then
        UIManager:scheduleIn(1.5, function()
            self:markDirty()
        end)
    end
end

-- Mirror ReaderFlipping:paintTo's visibility conditions so we know whether
-- an icon would be drawn at this frame. Used to gate the halo repaint below.
function Bookends:_flippingWillPaintIcon()
    local ui = self.ui
    local view = ui and ui.view
    if not view or not view.flipping then return false end
    if ui.paging and view.flipping_visible then return true end
    if ui.highlight then
        if ui.highlight.select_mode then return true end
        if ui.highlight.long_hold_reached then return true end
    end
    if ui.rolling and ui.rolling.rendering_state then
        local f = view.flipping
        if f.getRollingRenderingStateIconWidget then
            return f:getRollingRenderingStateIconWidget() ~= nil
        end
    end
    return false
end

-- True only inside a forked thumbnail subprocess (page-browser tile generation).
-- Set by an after-fork hook registered in init() and never cleared, since the
-- subprocess only lives long enough to produce one tile and exit.
Bookends._is_subprocess = false

function Bookends:paintTo(bb, x, y)
    if not self.enabled or self._format_hidden or self._auto_hidden then
        -- Clear the flag even when nothing is drawn: the auto-hide repaint is
        -- a normal dirty request whose paintTo call happens to be a no-op.
        self.dirty = false
        return
    end
    -- Skip overlay painting in thumbnail subprocesses. Mirrors the stock
    -- footer's footer_visible=false in readerthumbnail.lua: a 200px-tall
    -- thumbnail can't legibly carry overlay text, and on Kindle several token
    -- code paths (notably %batt_icon → powerd:isCharging via lipc) block for
    -- ~10s after fork because the parent shares a stateful FD with the child.
    if Bookends._is_subprocess then return end

    -- #114: a value-tick repaint was deferred while something covered the
    -- reader. We are being painted now, so the framebuffer is current again,
    -- but the refresh that came with this paint belongs to whichever widget
    -- closed and its region need not include our two bands (an InfoMessage
    -- refreshes only its own rect). One regional refresh on the next tick
    -- makes sure they land.
    --
    -- This lives here rather than at the end of _paintToInner because the
    -- unchanged-frame fast path returns early from there, and by the time the
    -- menu closes the content usually IS unchanged: it was re-expanded during
    -- the covered paint underneath the menu. That early return is precisely
    -- the case the deferral has to survive.
    --
    -- Gated on being uncovered, because paintTo also runs while the menu is
    -- open (ReaderUI paints underneath it, before the menu paints on top), and
    -- clearing the deferral there would reinstate the repaint exactly where it
    -- was skipped. Scheduling rather than calling setDirty inline keeps the
    -- no-second-refresh-during-paint rule above intact.
    --
    -- A REFRESH, not a repaint (see _refreshOverlayBands). This paint is the
    -- one drawing current content - the deferred tick left self.dirty set - so
    -- only the e-ink refresh of our bands can still be missing. Routing it
    -- back through markOverlayDirty re-flagged dirty and marked ReaderUI dirty
    -- again: a second expansion, rebuild and full ReaderUI repaint for pixels
    -- that were already right.
    if self._deferred_overlay_repaint then
        local top = UIManager:getTopmostVisibleWidget()
        if not top or top == self.ui then
            self._deferred_overlay_repaint = nil
            UIManager:nextTick(function() self:_refreshOverlayBands() end)
        end
    end

    local ok, err = xpcall(self._paintToInner, debug.traceback, self, bb, x, y)
    if not ok then
        self._paint_error_count = (self._paint_error_count or 0) + 1
        if self._paint_error_count >= 3 then
            -- Disable rendering to break error loop; re-enabled on next page turn
            self.enabled = false
            self._error_disabled = true
            self._paint_error_count = 0
            bookends_error("paintTo (disabled until page turn)", err)
        else
            local now = os.time()
            if not self._last_paint_error or (now - self._last_paint_error) >= 10 then
                self._last_paint_error = now
                bookends_error("paintTo", err)
            end
        end
    else
        self._paint_error_count = 0
    end
end


--- Compute the progress percentage and tick marks for a single bar.
--- Returns (pct, ticks).
function Bookends:_computeBarProgress(bar_cfg, pageno_local)
    local doc = self.ui.document
    local pct = 0
    local ticks = {}

    if bar_cfg.type == "book" then
        -- Use page-based progress to match KOReader's footer bar
        local raw_total = doc:getPageCount()
        if raw_total and raw_total > 0 then
            if doc:hasHiddenFlows() then
                local flow = doc:getPageFlow(pageno_local)
                local flow_total = doc:getTotalPagesInFlow(flow)
                local flow_page = doc:getPageNumberInFlow(pageno_local)
                pct = flow_total > 0 and (flow_page / flow_total) or 0
            else
                pct = pageno_local / raw_total
            end
            pct = math.max(0, math.min(1, pct))
        end
        -- Chapter tick marks. Cache is keyed by current flow id when the
        -- document has hidden flows configured: tick fractions are flow-
        -- relative (matching the flow-aware bar fill above), so they have
        -- to be recomputed when the user navigates between flows. For
        -- documents without flows the cache is computed once and reused.
        local tick_level = bar_cfg.chapter_ticks
        if tick_level and tick_level ~= "off" then
            local current_flow = doc.hasHiddenFlows and doc:hasHiddenFlows()
                and doc:getPageFlow(pageno_local) or nil
            if not self._tick_cache or self._tick_cache_flow ~= current_flow then
                self._tick_cache = self:_computeTickCache(pageno_local)
                self._tick_cache_flow = current_flow
            end
            if tick_level == "all" then
                ticks = self._tick_cache or {}
            else
                local max_tick_depth = tick_level == "level2" and 2 or 1
                for _, tick in ipairs(self._tick_cache or {}) do
                    if type(tick) == "table" and tick[3] and tick[3] <= max_tick_depth then
                        table.insert(ticks, tick)
                    end
                end
            end
        end
        -- Per-bar tick width override: recompute widths if this bar has a custom multiplier
        local per_bar_tw = bar_cfg.colors and bar_cfg.colors.tick_width_multiplier
        if per_bar_tw and ticks and #ticks > 0 then
            local max_depth = self.ui.toc and self.ui.toc:getMaxDepth() or 1
            local remapped = {}
            for _, tick in ipairs(ticks) do
                local d = type(tick) == "table" and tick[3] or 1
                local tw = math.max(1, (max_depth - d + 1) * per_bar_tw - 1)
                table.insert(remapped, { tick[1], tw, d })
            end
            ticks = remapped
        end
    elseif bar_cfg.type == "chapter" then
        -- Match the inline-bar formula in bookends_tokens.lua so a chapter bar
        -- and an inline %chap_pct render the same fraction on the same page.
        if self.ui.toc then
            local chapter_start = self.ui.toc:getPreviousChapter(pageno_local)
            if self.ui.toc:isChapterStart(pageno_local) then
                chapter_start = pageno_local
            end
            if chapter_start then
                local next_chapter = self.ui.toc:getNextChapter(pageno_local)
                local chapter_end = next_chapter or (doc:getPageCount() + 1)
                local total = chapter_end - chapter_start
                if total > 1 then
                    local done = pageno_local - chapter_start
                    pct = math.max(0, math.min(1, done / (total - 1)))
                elseif total > 0 then
                    pct = 1
                end
            end
        end
    end

    return pct, ticks
end

--- Compute the pixel rectangle (x,y,w,h) of a bar given its anchor/margins.
-- top_inset: the height bookshelf's status strip occupies at the top of the
-- screen, when shown. It is ADDED to every top-anchored bar, exactly as it is
-- added to every top-anchored text row - the strip translates the whole top
-- region down by its own height, so relative spacing survives.
--
-- It was briefly clamped instead (max(margin_v, inset)), which reads as the
-- tighter, cleverer rule and is wrong: a bar already below the strip did not
-- move at all while the text rows moved by the full delta, so the gap between
-- a bar and the row under it changed depending on the bar's margin. Worst case
-- a margin_v=0 bar and the top row both landed on the strip's bottom edge and
-- painted over each other.
--
-- Vertical bars get their top edge pushed down and their height reduced, so a
-- full-height bar still ends where it did rather than overrunning the bottom.
local function computeBarRect(bar_cfg, x, y, screen_w, screen_h, top_inset, band_extents)
    top_inset = top_inset or 0
    local anchor = bar_cfg.v_anchor or "bottom"
    local vertical = anchor == "left" or anchor == "right"
    local is_radial = (bar_cfg.style or "solid") == "radial" or bar_cfg.style == "radial_hollow"
    local bar_thickness = bar_cfg.height or (is_radial and 60 or 20)
    if vertical then
        -- margin_left/right reinterpreted as top/bottom insets
        local bar_top = (bar_cfg.margin_left or 0) + top_inset
        local bar_h = screen_h - bar_top - (bar_cfg.margin_right or 0)
        local bar_y = y + bar_top
        local bar_x
        if anchor == "left" then
            bar_x = x + (bar_cfg.margin_v or 0)
        else
            bar_x = x + screen_w - bar_thickness - (bar_cfg.margin_v or 0)
        end
        -- Radial: shrink to a square centered along the long axis
        if is_radial then
            local side = math.min(bar_thickness, bar_h)
            bar_y = bar_y + math.floor((bar_h - side) / 2)
            bar_h = side
        end
        return bar_x, bar_y, bar_thickness, bar_h, vertical
    else
        local bar_w = screen_w - (bar_cfg.margin_left or 0) - (bar_cfg.margin_right or 0)
        local bar_x = x + (bar_cfg.margin_left or 0)
        local bar_y
        -- Positioned relative to the line text, when set and there is text on
        -- that side (see OverlayWidget.bandBarY); otherwise margin_v, raw.
        local band_y = OverlayWidget.bandBarY(anchor, bar_cfg.band_offset,
            bar_thickness, band_extents, top_inset)
        if band_y then
            bar_y = y + band_y
        elseif anchor == "top" then
            bar_y = y + (bar_cfg.margin_v or 0) + top_inset
        else
            bar_y = y + screen_h - bar_thickness - (bar_cfg.margin_v or 0)
        end
        -- Radial: shrink to a square centered along the long axis
        if is_radial then
            local side = math.min(bar_w, bar_thickness)
            bar_x = bar_x + math.floor((bar_w - side) / 2)
            bar_w = side
        end
        return bar_x, bar_y, bar_w, bar_thickness, vertical
    end
end

--- Render all enabled full-width progress bars (bars drawn behind text).
--- Populates self._hold_rects so long-press gestures can find the bars.
--- Returns (text_color, symbol_color) — colour values the
--- text-rendering phase also needs.
function Bookends:_renderProgressBars(bb, x, y, screen_w, screen_h)
    -- Tick cache is invalidated explicitly by the events that actually
    -- change tick fractions (onPageUpdate / onPosUpdate / footer-visibility
    -- change, applyPreset, _scheduleRepaint). The previous cascade clear
    -- here on any dirty paint was redundant for those paths and actively
    -- harmful on the live-line-editor path, where dirty=true fires per
    -- keystroke but tick fractions don't change. The flow-id check inside
    -- _computeBarProgress already handles cross-flow paint cycles.

    for _bar_idx, bar_cfg in ipairs(self.progress_bars or {}) do
        if bar_cfg.enabled then
            local bar_x, bar_y, bar_w, bar_h, vertical = computeBarRect(
                bar_cfg, x, y, screen_w, screen_h, self._bs_strip_h or 0, self._band_extents)
            if bar_w > 0 and bar_h > 0 then
                local pageno_local = Tokens.getCurrentPageNumber(self.ui) or 0
                local pct, ticks = self:_computeBarProgress(bar_cfg, pageno_local)

                local direction = bar_cfg.direction or (vertical and "ttb" or "ltr")
                local paint_vertical = direction == "ttb" or direction == "btt"
                local paint_reverse = direction == "rtl" or direction == "btt"
                -- Per-bar colours stand alone after the
                -- bar_colors_promoted_to_per_bar migration removed the
                -- preset-level bar_colors / tick_*_pct globals.
                -- Missing fields fall back to hardcoded defaults at paint
                -- time (in paintProgressBar's resolveColor helper).
                local colors = bar_cfg.colors
                    and Colour.resolveBarColors(bar_cfg.colors, Screen:isColorEnabled())
                    or nil
                -- Plumb asymmetric thickness when set. Geometry lives on
                -- bar_cfg directly; piggybacks on the colors table to avoid
                -- changing paintProgressBar's signature.
                if bar_cfg.unread_height then
                    if colors then
                        colors.unread_height = bar_cfg.unread_height
                    else
                        colors = { unread_height = bar_cfg.unread_height }
                    end
                end
                -- Strip Read/Unread thickness %s — those are inline-only.
                -- Full-width bars have their own per-bar absolute-px controls.
                if colors and (colors.read_height_pct or colors.unread_height_pct) then
                    colors.read_height_pct = nil
                    colors.unread_height_pct = nil
                end
                -- Bar markers (#77) for full-width bars: map the session/book-open
                -- anchors onto this bar's scale (book or chapter), then resolve the
                -- per-bar marker config the same way inline bars do.
                local markers
                if bar_cfg.markers then
                    local kind = bar_cfg.type == "chapter" and "chapter" or "book"
                    local doc, toc = self.ui.document, self.ui.toc
                    local bookmark_fracs
                    if self._bookmark_pages then
                        bookmark_fracs = {}
                        if kind == "book" then
                            for _, p in ipairs(self._bookmark_pages) do
                                local f = Tokens.markerFracForBar(doc, toc, kind, pageno_local, p)
                                if f then bookmark_fracs[#bookmark_fracs + 1] = f end
                            end
                        else
                            local cs, ce = Tokens.currentChapterRange(toc, doc, pageno_local)
                            if cs then
                                for _, p in ipairs(self._bookmark_pages) do
                                    if p >= cs and p < ce then
                                        local f = Tokens.markerFracForBar(doc, toc, kind, pageno_local, p)
                                        if f then bookmark_fracs[#bookmark_fracs + 1] = f end
                                    end
                                end
                            end
                        end
                    end
                    local src = {
                        session_frac   = Tokens.markerFracForBar(doc, toc, kind, pageno_local, self._marker_session_page),
                        book_open_frac = Tokens.markerFracForBar(doc, toc, kind, pageno_local, self._marker_book_open_page),
                        today_frac     = Tokens.markerFracForBar(doc, toc, kind, pageno_local, self._marker_today_page),
                        bookmark_fracs = bookmark_fracs,
                    }
                    markers = self:buildBarMarkers(bar_cfg.markers, src)
                end
                OverlayWidget.paintProgressBar(bb, bar_x, bar_y, bar_w, bar_h, pct, ticks,
                    bar_cfg.style or "solid", paint_vertical and "vertical" or nil, paint_reverse, colors, markers)
                table.insert(self._hold_rects, { x = bar_x, y = bar_y, w = bar_w, h = bar_h })
            end
        end
    end

    -- No return value; callers read text_color / symbol_color directly.
end

--- Assemble a per-position snapshot for OverlayWidget.computeEndFillExtents.
--- Returns a table keyed by position key (tl/tc/tr/bl/bc/br); each entry has
--- { disabled, height_px, v_offset, v_margin, first_line_h, last_line_h }.
--- @param active_line_indices table|nil  per-key array of line indices that
---   actually paint (from Phase 1). When supplied, only those lines contribute
---   to height_px so the fill matches the rendered band — empty conditional
---   lines and parity-filtered lines drop out, and a position with no entry
---   painted nothing at all, so it counts for nothing. Disabled positions are
---   the exception: Phase 1 skips them, so they never have an entry, and they
---   are measured by all their #lines to keep the fill the same height when a
---   position is switched off. Omitted, every position is measured that way.
function Bookends:_assembleFillPositionsData(active_line_indices)
    local Screen_local = Device.screen
    local font_scale = self.defaults.font_scale or 100
    local data = {}
    for _, pos in ipairs(self.POSITIONS) do
        local p = self.positions[pos.key] or {}
        local lines = p.lines or {}
        local default_font_size = self:getPositionSetting(pos.key, "font_size")
        -- Per-line height: each line uses its line_font_size override if any,
        -- else the position default. Match the paint path's scale formula
        -- (main.lua:1614) so the fill band lines up with rendered text on any
        -- font_scale setting.
        local function line_h_at(i)
            local line_font = (p.line_font_size and p.line_font_size[i]) or default_font_size
            local effective = math.max(1, math.floor(line_font * font_scale / 100 + 0.5))
            return math.floor(Screen_local:scaleBySize(effective) * 1.2 + 0.5)
        end
        local total_height = 0
        local first_line_h, last_line_h = 0, 0
        local indices
        if active_line_indices and not p.disabled then
            indices = active_line_indices[pos.key] or {}
        end
        if indices then
            for n, i in ipairs(indices) do
                local h = line_h_at(i)
                total_height = total_height + h
                if n == 1 then first_line_h = h end
                last_line_h = h
            end
        else
            for i = 1, #lines do
                local h = line_h_at(i)
                total_height = total_height + h
                if i == 1 then first_line_h = h end
                last_line_h = h
            end
        end
        local v_margin = self:getMargin(pos.key)
        local v_offset = self:getPositionSetting(pos.key, "v_offset")
        data[pos.key] = {
            disabled = p.disabled and true or false,
            height_px = total_height,
            v_offset = v_offset,
            v_margin = v_margin,
            first_line_h = first_line_h,
            last_line_h = last_line_h,
        }
    end
    return data
end

--- The edges of the text band, for this paint.
--- @return fill  extents of the lines that painted: what the background fill
---   covers. A row with nothing showing has no fill.
--- @return band  the same, for bars placed relative to the line text
---   (OverlayWidget.bandBarY), except that a row with nothing showing keeps the
---   edge its lines would have. Without that, a bar beside a line shown only on
---   odd pages would jump to a different place on every even one.
function Bookends:_computeBandExtents(active_line_indices, screen_h)
    local fill = OverlayWidget.computeEndFillExtents(
        self:_assembleFillPositionsData(active_line_indices), screen_h)
    if fill.top_any_enabled and fill.bottom_any_enabled then return fill, fill end
    local all = OverlayWidget.computeEndFillExtents(
        self:_assembleFillPositionsData(), screen_h)
    local top = fill.top_any_enabled and fill or all
    local bottom = fill.bottom_any_enabled and fill or all
    return fill, {
        top_y = top.top_y, top_any_enabled = top.top_any_enabled,
        bottom_y = bottom.bottom_y, bottom_any_enabled = bottom.bottom_any_enabled,
    }
end

--- How much room bookshelf's in-reader status line needs at the top, or 0.
---
--- Bookends does NOT draw that strip. Bookshelf draws it itself, with the same
--- builder its expanded shelf uses, so it works with bookends disabled and the
--- two views are identical by construction rather than by two renderers
--- agreeing. All that is needed here is to keep out of its way: bookshelf
--- publishes the space it occupies and we move the top row, and any
--- top-anchored progress bar, below it.
--- Returns the height the strip occupies, which is also the distance every
--- top-anchored element moves down. ONE number, deliberately: there were two
--- for a while - this absolute height, and a margin_top-adjusted delta for the
--- text rows - and the consumers picked different ones, so bars and text
--- stopped moving together. Anything anchored to the top adds this and nothing
--- else, which keeps the whole top region rigid.
---
--- The consequence, which is correct: a row's margin_top is now measured from
--- the bottom of the strip rather than from the top of the screen, so the row
--- sits margin_top px BELOW the strip instead of flush against it.
--- The y a top-anchored TEXT row paints at, given its stored v_offset and the
--- margin for its position. Extracted so the regression suite can measure the
--- real thing on both sides of the invariant: the bar side goes through
--- computeBarRect, and if this lived inline in the paint path the test could
--- only re-implement it, which is how the two drifted apart in the first place.
function Bookends:_topRowOffset(v_offset, v_margin)
    return v_offset + v_margin + (self._bs_strip_h or 0)
end

function Bookends:_bookshelfStatusReserve()
    local ok, h = pcall(StatusLine.reservedHeight, StatusLine.source())
    if not ok or not h or h <= 0 then return 0 end
    return h
end

function Bookends:_paintToInner(bb, x, y)
    self._hold_rects = {}
    self._bookmark_pages = self:getBookmarkPages()
    self._marker_today_page = self:getTodayMarkerPage()
    -- Resolve the in-memory anchors once per paint rather than per bar: each
    -- resolve is an xpointer lookup, and every bar asks for all three fracs.
    self._marker_session_page = Tokens.resolveMarkerAnchor(self.ui, self._marker_session_anchor)
    self._marker_book_open_page = Tokens.resolveMarkerAnchor(self.ui, self._marker_book_open_anchor)

    local screen_size = Screen:getSize()
    local screen_w = screen_size.w
    local screen_h = screen_size.h

    -- Hoisted from _renderProgressBars so Phase 1 can run before bar paint
    -- (BG fill in turn needs Phase 1's active_line_indices to size to the
    -- actually-rendered band rather than the configured #lines).
    local text_color = self.settings:readSetting("text_color")
    local symbol_color = self.settings:readSetting("symbol_color")

    -- Phase 1: Expand tokens for all active positions
    -- Filter lines by page parity, join with \n, then expand tokens
    local pageno = Tokens.getCurrentPageNumber(self.ui) or 0
    local is_odd_page = (pageno % 2) == 1
    local expanded = {}             -- key -> joined string (cache comparison only)
    local expanded_arrays = {}      -- key -> array of per-config-line expansions (for buildTextWidget)
    local active_line_indices = {} -- key -> { original indices of visible lines }
    local bar_data = {} -- key -> sparse table { [expanded_line_index] = bar_info }
    -- Shared across every Tokens.expand() call for this paint: lets expensive
    -- setup (buildConditionState) happen once even when many lines need it.
    local paint_ctx = {}
    -- Per-paint cache for SQLite-backed stats reads (getCurrentBookStats,
    -- getTodayBookStats). Same idea as paint_ctx — many lines may use stats
    -- tokens, but the underlying SQL only needs to run once per paint.
    -- Allocated fresh each paint so values stay current across page turns.
    local stats_cache = {}
    -- Pre-compute the union of all conditional-bearing lines across active
    -- positions so buildConditionState can gate SQL fetches to only the
    -- fields actually referenced in some [if:...] block. Must be populated
    -- before any Tokens.expand() call: buildConditionState caches its result
    -- on first call, so a partial gating source on the first line would
    -- starve later lines of state they need (issue #36 fix). Parity filter
    -- is intentionally omitted — overshooting by an even-only line on an odd
    -- page costs at most one extra stats query and avoids duplicating the
    -- visibility loop below.
    do
        local union = {}
        for _, pos in ipairs(self.POSITIONS) do
            if self:isPositionActive(pos.key) then
                local pos_settings = self.positions[pos.key]
                for _, line in ipairs(pos_settings.lines or {}) do
                    if line:find("%[if:", 1, false) then
                        table.insert(union, line)
                    end
                end
            end
        end
        paint_ctx._cond_format_union = table.concat(union, "\0")
    end
    -- Hoisted out of the per-line expand loop below: this setting is paint-
    -- invariant and reading it once per visible line was wasted work on
    -- low-power devices.
    -- Same hardcoded default as Site 1 (the inline bars rendered here
    -- have no per-bar override).
    local tick_width_multiplier = self.DEFAULT_TICK_WIDTH_MULTIPLIER
    for _, pos in ipairs(self.POSITIONS) do
        if self:isPositionActive(pos.key) then
            local pos_settings = self.positions[pos.key]
            local visible_lines = {}
            local visible_indices = {}
            for i, line in ipairs(pos_settings.lines) do
                local filter = pos_settings.line_page_filter and pos_settings.line_page_filter[i]
                if not filter
                    or (filter == "odd" and is_odd_page)
                    or (filter == "even" and not is_odd_page) then
                    table.insert(visible_lines, line)
                    table.insert(visible_indices, i)
                end
            end
            if #visible_lines > 0 then
                local session_elapsed = self:getSessionElapsed()
                local session_pages = self:getSessionPages()
                local expanded_lines = {}
                local final_indices = {}
                local position_bars = {}
                for j, line in ipairs(visible_lines) do
                    -- Only the line currently open in the editor uses legacy_literal,
                    -- so typing %c mid-word doesn't flicker. All other lines render
                    -- normally, including legacy tokens in the same preset.
                    local is_edit_line = self._live_edit_position == pos.key
                        and self._live_edit_line_idx == visible_indices[j]
                    -- Per-line tick width (#77 follow-up): line bars now carry
                    -- their own tick_width_multiplier in line_bar_colors, matching
                    -- the full-width bars. Falls back to the global default.
                    local _lc = pos_settings.line_bar_colors and pos_settings.line_bar_colors[visible_indices[j]]
                    local line_tw = (_lc and _lc.tick_width_multiplier) or tick_width_multiplier
                    local result, is_empty, line_bar = Tokens.expand(line, self.ui, session_elapsed, session_pages,
                        nil, line_tw,
                        symbol_color, paint_ctx,
                        { legacy_literal = is_edit_line, stats_cache = stats_cache,
                          marker_pages = { session = self._marker_session_page,
                                           book_open = self._marker_book_open_page,
                                           bookmarks = self._bookmark_pages,
                                           today = self._marker_today_page } })
                    if not is_empty then
                        table.insert(expanded_lines, result)
                        table.insert(final_indices, visible_indices[j])
                        if line_bar then
                            position_bars[#expanded_lines] = line_bar
                        end
                    end
                end
                if #expanded_lines > 0 then
                    -- Joined string is kept for cache-comparison only; the
                    -- per-config-line array is what flows into buildTextWidget
                    -- (joining and re-splitting on \n loses the config-line
                    -- boundary, causing bar-from-line-N to render onto the
                    -- wrap-row of line-N-1 when N-1 has an embedded \n).
                    expanded[pos.key] = table.concat(expanded_lines, "\n")
                    expanded_arrays[pos.key] = expanded_lines
                    active_line_indices[pos.key] = final_indices
                    if next(position_bars) then
                        bar_data[pos.key] = position_bars
                    end
                end
            end
        end
    end

    -- Reserve room for bookshelf's in-reader status line, which bookshelf
    -- paints itself. Read before the fill and the bars, because both need it.
    self._bs_strip_h = self:_bookshelfStatusReserve()

    -- Background fill: paint behind progress bars and text. See spec
    -- docs/superpowers/specs/2026-05-04-bookends-background-fill-design.md.
    -- Sits between Phase 1 (which determines which lines actually render) and
    -- Phase 0/2 (which paint bars and widgets on top), so the fill height
    -- excludes parity-filtered and empty-conditional lines.
    --
    -- The text band's edges for this paint: where the fill starts and ends,
    -- and what a bar positioned relative to the line text is measured from
    -- (OverlayWidget.bandBarY). Computed every paint, not only when a fill or a
    -- relative bar needs it: it is arithmetic over six positions, and the bar
    -- menu reads the last value to convert a bar's position without it jumping.
    local fill_extents
    fill_extents, self._band_extents = self:_computeBandExtents(active_line_indices, screen_h)

    -- Each section has its own colour (#102). Colour.backgroundFor resolves
    -- one: its own key, else the original shared background_color, so an older
    -- preset still fills both sections alike. Either may be nil (no fill).
    do
        local read = function(k) return self.settings:readSetting(k) end
        local is_colour = Screen:isColorEnabled()
        local top_bg = Colour.backgroundFor(read, "top")
        local bottom_bg = Colour.backgroundFor(read, "bottom")
        local top_color = top_bg and Colour.parseColorValue(top_bg, is_colour)
        local bottom_color = bottom_bg and Colour.parseColorValue(bottom_bg, is_colour)
        -- Where the fills reach, for markDirty's edge strips (_edgeStrips).
        self._top_fill_end, self._bottom_fill_start = nil, nil
        if top_color or bottom_color then
            local extents = fill_extents
            if top_color and extents.top_any_enabled and extents.top_y > 0 then
                -- Start BELOW bookshelf's strip and extend by however far
                -- the top row moved down for it. Two reasons, both real:
                -- ReaderView paints its view modules in pairs() order, so
                -- we cannot count on drawing before bookshelf does and a
                -- fill starting at y would sometimes erase the strip; and
                -- the extents come from the STORED v_offsets, which know
                -- nothing about the shift, so an unextended fill left the
                -- bottom of the row sitting on unfilled page.
                -- Content moved down by exactly strip_h, so the region
                -- to fill is the same height as before and simply starts
                -- lower. (This used to be top_y + shift - strip_h, back
                -- when shift and strip_h were two different numbers.)
                local strip_h = self._bs_strip_h or 0
                local fill_h = extents.top_y
                if fill_h > 0 then
                    OverlayWidget.bbPaintRect(bb, x, y + strip_h, screen_w, fill_h, top_color)
                    self._top_fill_end = strip_h + fill_h
                end
            end
            if bottom_color and extents.bottom_any_enabled and extents.bottom_y < screen_h then
                local h = screen_h - extents.bottom_y
                OverlayWidget.bbPaintRect(bb, x, y + extents.bottom_y, screen_w, h, bottom_color)
                self._bottom_fill_start = extents.bottom_y
            end
        end
    end

    -- Phase 0: Render full-width progress bars (drawn behind text, on top
    -- of BG fill). text_color / symbol_color are read directly above.
    --
    -- The widget cache is NOT reset here. It briefly was, to make room for a
    -- status-strip entry that no longer exists, and that broke the
    -- unchanged-frame fast path below: it repaints from widget_cache and
    -- returns, so an emptied cache meant every such frame painted nothing at
    -- all and dropped the hold rects with it. The reset belongs after that
    -- early return, in the position phase, which is where it lives again.
    self:_renderProgressBars(bb, x, y, screen_w, screen_h)

    -- Check if anything changed
    -- Bar positions depend on page number; only rebuild when page changes
    local has_any_bars = next(bar_data) ~= nil
    local bar_page_changed = has_any_bars and (self._last_bar_page ~= pageno)
    if has_any_bars then
        self._last_bar_page = pageno
    end
    if not self.dirty then
        local changed = bar_page_changed
        if not changed then
            for key, text in pairs(expanded) do
                if text ~= self.position_cache[key] then
                    changed = true
                    break
                end
            end
        end
        if not changed then
            for key in pairs(self.position_cache) do
                if not expanded[key] then
                    changed = true
                    break
                end
            end
        end
        if not changed then
            for _, pos in ipairs(self.POSITIONS) do
                local entry = self.widget_cache and self.widget_cache[pos.key]
                if entry then
                    entry.widget:paintTo(bb, x + entry.x, y + entry.y)
                end
            end
            return
        end
    end

    -- Phase 2: Build per-line rendering configs and build widgets for measurement
    local pre_built = {} -- key -> { widget, w, h, line_configs, pos_def, line_texts }
    for key, text in pairs(expanded) do
        local line_texts = expanded_arrays[key] or {}
        local pos_settings = self.positions[key]
        local default_face_name = self:getPositionSetting(key, "font_face")
        local default_font_size = self:getPositionSetting(key, "font_size")

        local line_configs = {}
        local indices = active_line_indices[key] or {}
        for _, i in ipairs(indices) do
            local face_name = (pos_settings.line_font_face and pos_settings.line_font_face[i])
                or default_face_name
            local font_size = (pos_settings.line_font_size and pos_settings.line_font_size[i])
                or default_font_size
            local style = (pos_settings.line_style and pos_settings.line_style[i])
                or "regular"
            local cfg = self:resolveLineConfig(face_name, font_size, style)
            cfg.face_name = face_name
            cfg.font_size = math.max(1, math.floor(font_size * (self.defaults.font_scale or 100) / 100 + 0.5))
            cfg.v_nudge = (pos_settings.line_v_nudge and pos_settings.line_v_nudge[i]) or 0
            cfg.h_nudge = (pos_settings.line_h_nudge and pos_settings.line_h_nudge[i]) or 0
            cfg.uppercase = (pos_settings.line_uppercase and pos_settings.line_uppercase[i]) or false
            cfg.text_color = text_color
            cfg.symbol_color = symbol_color
            -- Skim-gesture parity (#83): inline bars register their paint
            -- rect into the same list full-width bars use, so long-press
            -- finds them too. Pass the owner (not the table itself) so a
            -- fast-path repaint of a cached widget always targets whatever
            -- table is current for *this* frame, not a stale snapshot from
            -- whenever the widget was originally built.
            cfg.hold_rects_owner = self
            -- Bar data (keyed by expanded line index, same order as line_configs)
            local expanded_idx = #line_configs + 1
            if bar_data[key] and bar_data[key][expanded_idx] then
                local all_bars = bar_data[key][expanded_idx]
                local raw_type  = pos_settings.line_bar_type and pos_settings.line_bar_type[i]
                local raw_ticks = pos_settings.line_bar_chapter_ticks and pos_settings.line_bar_chapter_ticks[i]
                local bar_type, ticks_depth = Utils.resolveLineBarTypeAndTicks(raw_type, raw_ticks)
                if bar_type == "book" then
                    local book = all_bars.book
                    local filtered_ticks
                    if ticks_depth == nil then
                        filtered_ticks = {}
                    elseif ticks_depth == math.huge then
                        filtered_ticks = book.ticks
                    else
                        filtered_ticks = {}
                        for _, tick in ipairs(book.ticks) do
                            if type(tick) == "table" and tick[3] and tick[3] <= ticks_depth then
                                table.insert(filtered_ticks, tick)
                            end
                        end
                    end
                    cfg.bar = { kind = book.kind, pct = book.pct, ticks = filtered_ticks }
                else
                    local ch = all_bars.chapter
                    cfg.bar = { kind = ch.kind, pct = ch.pct, ticks = ch.ticks }
                end
                if all_bars.width  then cfg.bar.width  = all_bars.width  end
                if all_bars.height then cfg.bar.height = all_bars.height end
                -- Bar markers (#77): per-line top/bottom triangle markers. The
                -- fractions live on the chosen bar_info (book/chapter); the
                -- per-line config supplies type/size/offset/colour.
                local mk_cfg = pos_settings.line_bar_markers and pos_settings.line_bar_markers[i]
                if mk_cfg then
                    local src = (bar_type == "book") and all_bars.book or all_bars.chapter
                    cfg.bar.markers = self:buildBarMarkers(mk_cfg, src)
                end
                cfg.bar_height        = (pos_settings.line_bar_height and pos_settings.line_bar_height[i]) or nil
                cfg.bar_unread_height = (pos_settings.line_bar_unread_height and pos_settings.line_bar_unread_height[i]) or nil
                cfg.bar_style         = (pos_settings.line_bar_style and pos_settings.line_bar_style[i]) or nil
                cfg.bar_reverse       = (pos_settings.line_bar_direction and pos_settings.line_bar_direction[i]) == "rtl"
                local line_colors = pos_settings.line_bar_colors and pos_settings.line_bar_colors[i]
                if line_colors and next(line_colors) ~= nil then
                    -- Per-line colour override is now canonical. No global
                    -- to merge from — missing fields hit hardcoded defaults
                    -- in paintProgressBar's resolveColor helper.
                    cfg.bar_colors = Colour.resolveBarColors(line_colors, Screen:isColorEnabled())
                end
                -- cfg.bar_colors stays nil when no per-line override exists;
                -- the painter handles nil colors by using hardcoded defaults.
            end
            table.insert(line_configs, cfg)
        end

        local pos_def
        for _, p in ipairs(self.POSITIONS) do
            if p.key == key then pos_def = p; break end
        end

        -- Apply per-token pixel limits (markers from tokens.lua) using resolved
        -- font. Walk per-config-line so embedded \n inside one config-line
        -- doesn't shift cfg lookup onto the next line's font.
        local limited_line_texts = {}
        for ci, cfg_text in ipairs(line_texts) do
            if cfg_text:find("\x01") then
                local cfg = line_configs[ci] or line_configs[#line_configs]
                cfg_text = OverlayWidget.applyTokenLimits(cfg_text, cfg.face, cfg.bold, cfg.uppercase)
            end
            table.insert(limited_line_texts, cfg_text)
        end

        -- Build without truncation to measure natural text width.
        -- For bar positions, Phase 4 will rebuild with the correct row-aware available_w.
        local pos_available_w = screen_w
        local widget, w, h = OverlayWidget.buildTextWidget(limited_line_texts, line_configs, pos_def.h_anchor, nil, pos_available_w)
        pre_built[key] = { widget = widget, w = w, h = h, line_configs = line_configs, pos_def = pos_def, line_texts = limited_line_texts }
    end

    -- Phase 3: Calculate overlap limits per row
    local gap = self.defaults.overlap_gap

    -- Past the unchanged-frame fast path, so the cached widgets it repaints
    -- from are still intact when it runs. Anything freed above this line is
    -- freed out from under that path.
    if self.widget_cache then
        OverlayWidget.freeWidgets(self.widget_cache)
    end
    self.widget_cache = {}


    for _, row in ipairs({"top", "bottom"}) do
        local left_key = row == "top" and "tl" or "bl"
        local center_key = row == "top" and "tc" or "bc"
        local right_key = row == "top" and "tr" or "br"

        -- %bar and %spacer have no natural width, so pb.w for a position
        -- carrying either is the elastic element filling the screen, not the
        -- room the position needs. Measure the text instead. This used to test
        -- bar_data, which covered %bar and missed %spacer: a centre spacer
        -- reported 1248px, calculateRowLimits handed both neighbours a limit
        -- of 0, and the left and right positions disappeared off the row.
        local function getOverlapWidth(key)
            local pb = pre_built[key]
            if not pb then return nil end
            if OverlayWidget.hasElasticWidth(pb.line_texts) then
                return OverlayWidget.measureTextWidth(pb.line_texts, pb.line_configs)
            end
            return pb.w
        end
        local left_w = getOverlapWidth(left_key)
        local center_w = getOverlapWidth(center_key)
        local right_w = getOverlapWidth(right_key)

        local _, left_h_margin = self:getMargin(left_key)
        local _, right_h_margin = self:getMargin(right_key)
        local left_h_offset = self:getPositionSetting(left_key, "h_offset") + left_h_margin
        local right_h_offset = self:getPositionSetting(right_key, "h_offset") + right_h_margin
        local max_h_offset = math.max(left_h_offset, right_h_offset)

        local limits = OverlayWidget.calculateRowLimits(
            left_w, center_w, right_w, screen_w, gap, max_h_offset,
            self.defaults.truncation_priority, left_h_offset, right_h_offset)

        -- Phase 4: Reuse pre-built widgets or rebuild with truncation
        local row_keys = {
            { key = left_key, limit_key = "left" },
            { key = center_key, limit_key = "center" },
            { key = right_key, limit_key = "right" },
        }
        for _, rk in ipairs(row_keys) do
            local key = rk.key
            local pb = pre_built[key]
            if pb then
                local max_width = limits[rk.limit_key]
                local widget, w, h

                -- #108: a line with NO overlapping neighbour got no limit at
                -- all, so a long chapter title simply exceeded the screen.
                -- computeCoordinates then centred (or right-anchored) it to a
                -- NEGATIVE x, and the START of the text ran off the left edge
                -- and was clipped - which is what the reporter photographed:
                -- "wenty-Eight: Welcome to the Revolution" with the "Chapter T"
                -- missing. Truncation was always the intent; it was just
                -- conditional on a collision that had not happened.
                -- The room depends on the ANCHOR, which this originally did
                -- not account for: it doubled the position's own margin, and
                -- getMargin hands back margin_right for tc/tr/bc/br, so the
                -- near margin was counted twice and the far one not at all.
                -- A left-anchored line with an h_offset lost it twice over and
                -- truncated early. OverlayWidget.marginRoom has the per-anchor
                -- arithmetic, with the cases pinned in tests/_test_row_limits.
                -- Measure the TEXT, not the widget, when the position
                -- carries a bar. An auto-fill bar has no natural width - built
                -- unconstrained it takes the whole screen - so pb.w is the
                -- bar's placeholder size and says nothing about whether the
                -- text overflows. Testing pb.w meant this fired for every
                -- auto-fill bar, which then took the `if max_width` branch and
                -- skipped the row-aware bar sizing below entirely, so the bar
                -- filled the margin box and painted straight over the left and
                -- right positions. measureTextWidth is what getOverlapWidth
                -- already uses for the same reason.
                if not max_width then
                    local room = OverlayWidget.marginRoom(
                        pb.pos_def.h_anchor, screen_w,
                        self.defaults.margin_left, self.defaults.margin_right,
                        self:getPositionSetting(key, "h_offset"))
                    local natural = OverlayWidget.hasElasticWidth(pb.line_texts)
                        and OverlayWidget.measureTextWidth(pb.line_texts, pb.line_configs)
                        or pb.w
                    if natural and natural > room then max_width = room end
                end

                -- Truncation limit and bar width are INDEPENDENT. They used
                -- to be an if/elseif, so a bar position that needed truncating
                -- lost its row-aware width and fell back to the truncation
                -- limit, which is the margin box rather than the gap between
                -- the neighbours. Both are computed; whichever apply are
                -- passed together.
                local bar_avail
                if OverlayWidget.hasElasticWidth(pb.line_texts) then
                    local _, hm = self:getMargin(key)
                    local ho = self:getPositionSetting(key, "h_offset") + hm
                    if pb.pos_def.h_anchor == "center" then
                        local lw = getOverlapWidth(left_key) or 0
                        local rw = getOverlapWidth(right_key) or 0
                        local _, lhm = self:getMargin(left_key)
                        local _, rhm = self:getMargin(right_key)
                        local lho = self:getPositionSetting(left_key, "h_offset") + lhm
                        local rho = self:getPositionSetting(right_key, "h_offset") + rhm
                        local left_m = self.defaults.margin_left or 0
                        local right_m = self.defaults.margin_right or 0
                        local left_inset = lw > 0 and (lw + lho + gap) or left_m
                        local right_inset = rw > 0 and (rw + rho + gap) or right_m
                        -- Use wider inset for both sides to keep centering correct
                        local wider = math.max(left_inset, right_inset)
                        bar_avail = math.max(0, screen_w - 2 * wider)
                    else
                        -- Use the same logic as calculateRowLimits for side positions
                        local other_side_w = 0
                        if rk.limit_key == "left" then
                            other_side_w = getOverlapWidth(right_key) or 0
                        else
                            other_side_w = getOverlapWidth(left_key) or 0
                        end
                        local cw = getOverlapWidth(center_key) or 0
                        -- For bars, use actual opposite content width (not half-screen assumption)
                        local other_ho = 0
                        if rk.limit_key == "left" then
                            local _, rhm = self:getMargin(right_key)
                            other_ho = self:getPositionSetting(right_key, "h_offset") + rhm
                        else
                            local _, lhm = self:getMargin(left_key)
                            other_ho = self:getPositionSetting(left_key, "h_offset") + lhm
                        end
                        if cw > 0 then
                            bar_avail = math.max(0, math.floor((screen_w - cw) / 2) - gap - ho)
                        elseif other_side_w > 0 then
                            bar_avail = math.max(0, screen_w - other_side_w - other_ho - gap - ho)
                        else
                            -- Alone on row: fill width minus both margins
                            local left_m = self.defaults.margin_left or 0
                            local right_m = self.defaults.margin_right or 0
                            bar_avail = math.max(0, screen_w - left_m - right_m)
                        end
                    end
                end

                if max_width or bar_avail then
                    if pb.widget and pb.widget.free then pb.widget:free() end
                    widget, w, h = OverlayWidget.buildTextWidget(
                        pb.line_texts, pb.line_configs, pb.pos_def.h_anchor,
                        max_width, bar_avail or max_width)
                else
                    -- Nothing to constrain: reuse pre-built widget
                    widget, w, h = pb.widget, pb.w, pb.h
                end

                if widget then
                    local v_margin, h_margin = self:getMargin(key)
                    local v_off = self:getPositionSetting(key, "v_offset") + v_margin
                    -- Make room for bookshelf's status strip above the top
                    -- row. Same value the top-anchored bars add, so the two
                    -- keep their relative spacing.
                    if pb.pos_def.v_anchor == "top" then
                        v_off = self:_topRowOffset(
                            self:getPositionSetting(key, "v_offset"), v_margin)
                    end
                    local h_off = self:getPositionSetting(key, "h_offset") + h_margin
                    local px, py = OverlayWidget.computeCoordinates(
                        pb.pos_def.h_anchor, pb.pos_def.v_anchor,
                        w, h, screen_w, screen_h, v_off, h_off)

                    -- Apply first line's nudge for single-line widgets
                    -- (MultiLineWidget handles per-line nudges internally)
                    local cfg1 = pb.line_configs[1]
                    if cfg1 and not widget.lines then -- not a MultiLineWidget
                        px = px + (cfg1.h_nudge or 0)
                        py = py + (cfg1.v_nudge or 0)
                    end

                    self.widget_cache[key] = { widget = widget, x = px, y = py }
                    widget:paintTo(bb, x + px, y + py)
                else
                    -- Widget wasn't used (truncated to zero); free it
                    if pb.widget and pb.widget.free then pb.widget:free() end
                end
            end
        end
    end

    self.position_cache = {}
    for key, text in pairs(expanded) do
        self.position_cache[key] = text
    end

    -- Cache top/bottom-row paint regions for markOverlayDirty. Vertical bars
    -- (full-height) are folded into both rows so any value-tick refresh still
    -- covers them. Each Geom is a union of rects whose centre falls in that
    -- half of the screen.
    local function unionRect(target, r)
        if not target then return Geom:new{ x = r.x, y = r.y, w = r.w, h = r.h } end
        local x1 = math.min(target.x, r.x)
        local y1 = math.min(target.y, r.y)
        local x2 = math.max(target.x + target.w, r.x + r.w)
        local y2 = math.max(target.y + target.h, r.y + r.h)
        target.x, target.y, target.w, target.h = x1, y1, x2 - x1, y2 - y1
        return target
    end
    local top_rect, bot_rect
    for key, entry in pairs(self.widget_cache) do
        local size = entry.widget.getSize and entry.widget:getSize() or { w = 0, h = 0 }
        local rect = { x = x + entry.x, y = y + entry.y, w = size.w, h = size.h }
        if key:sub(1, 1) == "t" then top_rect = unionRect(top_rect, rect)
        else                          bot_rect = unionRect(bot_rect, rect) end
    end
    for _, r in ipairs(self._hold_rects) do
        if r.h > screen_h * 0.5 then
            top_rect = unionRect(top_rect, r)
            bot_rect = unionRect(bot_rect, r)
        elseif (r.y + r.h * 0.5) < screen_h * 0.5 then
            top_rect = unionRect(top_rect, r)
        else
            bot_rect = unionRect(bot_rect, r)
        end
    end
    self._top_paint_rect = top_rect
    self._bottom_paint_rect = bot_rect

    -- Dogear and flipping-icon halo both paint from toast overlays
    -- registered on UIManager, above the ReaderView paint pipeline.
    -- An in-paintTo repaint here would be lost if this function errored
    -- partway through, which has happened (see font.lua paintTo traces),
    -- and could also be clobbered by later view modules.

    self.dirty = false
    self:startRefreshTimer()
end

function Bookends:onCloseWidget()
    self:stopRefreshTimer()
    self:stopAutoHideTimer()
    -- The debounced autosave holds this instance, and through self.ui the whole
    -- closed book, until it fires. KOReader has sent FlushSettings by now
    -- (ReaderUI:onClose), so there is nothing left for it to write.
    self:_cancelAutosave()
    if self._gated_repaint_pending then
        UIManager:unschedule(self._gated_repaint_pending)
        self._gated_repaint_pending = nil
    end
    -- registerWidget() unregisters the InputEvent hook after this returns;
    -- clearing the guard lets the same instance re-register if it is re-inited.
    self._auto_hide_input_hook = false
    if self.widget_cache then
        OverlayWidget.freeWidgets(self.widget_cache)
        self.widget_cache = nil
    end
    self._top_paint_rect = nil
    self._bottom_paint_rect = nil
    self._top_fill_end, self._bottom_fill_start = nil, nil
    if self.settings then
        self.settings:flush()
    end
end

function Bookends:onFlushSettings()
    if self.settings then
        self.settings:flush()
        -- Autosave the active preset (no-op if _previewing or no active preset).
        local ok, err = pcall(self.autosaveActivePreset, self)
        if not ok then require("logger").warn("bookends: autosave failed:", err) end
    end
end

-- KOReader's PluginLoader calls this when the user ticks "Also delete plugin
-- settings" while deleting Bookends via Plugin management. By the time we run,
-- the koplugin folder is already purged; what remains is everything we wrote
-- into koreader/settings/, which we own and clear here.
function Bookends:deletePluginSettings()
    self:stopAutoHideTimer()
    -- Cancel before clearing self.settings: the 2 s autosave debounce can
    -- otherwise fire between our delete and the user accepting the restart
    -- prompt, recreating the file we just removed.
    self:_cancelAutosave()
    pcall(require("bookends_page_background").removeStarters, self.settings)
    self.settings = nil
    self.today_marker_settings = nil

    local DataStorage = require("datastorage")
    local ffiUtil = require("ffi/util")
    local settings_dir = DataStorage:getSettingsDir()

    os.remove(settings_dir .. "/bookends.lua")
    os.remove(settings_dir .. "/bookends.lua.old")
    os.remove(settings_dir .. "/bookends_today_marker.lua")
    os.remove(settings_dir .. "/bookends_today_marker.lua.old")
    pcall(ffiUtil.purgeDir, settings_dir .. "/bookends_cache")
    pcall(ffiUtil.purgeDir, settings_dir .. "/bookends_presets")

    -- Pre-v4 keys: the one-time migration at openSettings() moves these into
    -- bookends.lua on first boot, but a user who deletes the plugin before
    -- ever opening a book post-upgrade would never have triggered it.
    for _, key in ipairs(Config.LEGACY_GLOBAL_KEYS) do
        G_reader_settings:delSetting("bookends_" .. key)
    end
    for _, pos in ipairs(self.POSITIONS) do
        G_reader_settings:delSetting("bookends_pos_" .. pos.key)
    end
end

-- Tokens whose displayed value changes purely with wall-clock time (no event
-- fires — they need the 60s heartbeat to stay current). Battery percent is
-- here because charging/uncharging events handle the icon state change but
-- the numeric % only drifts as time passes.
local TIMER_TOKENS = {
    "time", "time_12h", "time_24h",
    "date", "date_long", "date_numeric", "weekday", "weekday_short",
    "session_time", "book_time_left", "chap_time_left",
    "book_time_left_h", "book_time_left_m", "chap_time_left_h", "chap_time_left_m",
    "book_time_left_eta", "chap_time_left_eta",
    "speed", "book_read_time",
    "batt", "batt_icon",
}

function Bookends:startRefreshTimer()
    if self.refresh_timer_active or self.disable_auto_refresh then return end
    self.refresh_timer_active = true
    self.refresh_timer_func = function()
        if not self.refresh_timer_active then return end
        if self:anyActiveLineUses(TIMER_TOKENS) then
            self:markOverlayDirty()
        end
        UIManager:scheduleIn(60, self.refresh_timer_func)
    end
    UIManager:scheduleIn(60, self.refresh_timer_func)
end

function Bookends:stopRefreshTimer()
    if self.refresh_timer_func then
        UIManager:unschedule(self.refresh_timer_func)
    end
    self.refresh_timer_active = false
    self.refresh_timer_func = nil
end

-- ─── Inactivity auto-hide ────────────────────────────────

-- While a menu/dialog is open, poll at this interval for it closing. Menu
-- close happens inside the input frame that opened the item, so there is no
-- later InputEvent guaranteed to arm the timer.
local AUTO_HIDE_RECHECK_SECONDS = 1

--- Arm (or re-arm) the auto-hide deadline. Called on every input event while
--- the overlay is visible, so each interaction pushes the deadline out.
--- No-op when the feature is off, Bookends is disabled/format-hidden, or the
--- overlay is already hidden by the timer.
function Bookends:startAutoHideTimer()
    self:stopAutoHideTimer()
    local seconds = tonumber(self.auto_hide_seconds) or 0
    if seconds <= 0 or not self.enabled or self._format_hidden or self._auto_hidden then
        return
    end
    -- Never arm the countdown while a menu or dialog covers the reader. A
    -- timer firing underneath one is the repaint-under-a-dialog case that
    -- caused the settings dialog to lock up on device.
    local top = UIManager:getTopmostVisibleWidget()
    if top and top ~= self.ui then
        -- Closing a menu is handled inside the same input frame as the menu
        -- item tap, so no later InputEvent will re-arm us. Poll briefly so
        -- the countdown starts as soon as the reader is uncovered again.
        self._auto_hide_timer = function()
            self._auto_hide_timer = nil
            self:startAutoHideTimer()
        end
        UIManager:scheduleIn(AUTO_HIDE_RECHECK_SECONDS, self._auto_hide_timer)
        return
    end
    self._auto_hide_timer = function()
        self._auto_hide_timer = nil
        self:_onAutoHideTimeout()
    end
    UIManager:scheduleIn(seconds, self._auto_hide_timer)
end

function Bookends:stopAutoHideTimer()
    if self._auto_hide_timer then
        UIManager:unschedule(self._auto_hide_timer)
        self._auto_hide_timer = nil
    end
end

function Bookends:_onAutoHideTimeout()
    if not self.enabled or self._format_hidden or self._auto_hidden then return end
    -- If a menu/dialog or the screensaver appeared after the timer was armed,
    -- do nothing. Hiding here would repaint underneath it (#114 / #73). The
    -- next interaction with the reading screen re-arms the countdown.
    local top = UIManager:getTopmostVisibleWidget()
    if Device.screen_saver_mode or (top and top ~= self.ui) then return end
    self._auto_hidden = true
    self._tick_cache = nil
    self.dirty = true
    self._deferred_overlay_repaint = nil
    self:markDirty()
end

--- What brings an auto-hidden overlay back ("Show again on"):
---   "page"     any page turn shows it and restarts the countdown, so it is
---              there briefly on each new page; no tap is taken. The default.
---   "tap"      the first tap shows it and is used up (no page turn).
---   "gesture"  only the visibility toggle gesture.
--- The toggle gesture works in all three.
local AUTO_HIDE_REVEAL_MODES = { page = true, tap = true, gesture = true }
local AUTO_HIDE_REVEAL_DEFAULT = "page"

--- The stored mode. Before this choice there was an On | Off switch, "Tap
--- shows it again" (auto_hide_tap_reveal, on unless stored false). With no
--- mode stored, that switch decides if it was ever stored: off is "gesture",
--- on is "tap". Never stored: the default. A value this version doesn't know
--- (a later version's, or a hand edit) counts as not stored.
function Bookends.resolveAutoHideReveal(settings)
    local mode = settings:readSetting("auto_hide_reveal")
    if AUTO_HIDE_REVEAL_MODES[mode] then return mode end
    local old = settings:readSetting("auto_hide_tap_reveal")
    if old == false then return "gesture" end
    if old == true then return "tap" end
    return AUTO_HIDE_REVEAL_DEFAULT
end

--- The live mode, never anything but one of the three.
function Bookends:_autoHideReveal()
    local mode = self.auto_hide_reveal
    -- No tap to wait for without a touch screen: the next page turn, then.
    if mode == "tap" and not Device:isTouchDevice() then return "page" end
    if AUTO_HIDE_REVEAL_MODES[mode] then return mode end
    return AUTO_HIDE_REVEAL_DEFAULT
end

--- The auto-hide panel's second setting, under the delay: the three-way
--- choice and a line saying what the picked one does. Saved as it is picked.
function Bookends:autoHideRevealBlocks(refresh)
    local mode = self:_autoHideReveal()
    local hint
    if mode == "tap" then
        hint = _("The first tap brings Bookends back; it doesn't turn the page. The visibility toggle gesture works too.")
    elseif mode == "gesture" then
        hint = _("Taps turn the page as usual. Only the visibility toggle gesture brings Bookends back.")
    else
        hint = _("Bookends shows on each new page, then hides again. The visibility toggle gesture works too.")
    end
    local items = { { key = "page", label = _("Page turn") } }
    if Device:isTouchDevice() then items[2] = { key = "tap", label = _("Tap") } end
    items[#items + 1] = { key = "gesture", label = _("Gesture only") }
    return {
        { type = "segmented", label = _("Show again on"),
          items = items,
          active = mode,
          on_pick = function(key)
              if not AUTO_HIDE_REVEAL_MODES[key] then return end
              self.auto_hide_reveal = key
              self.settings:saveSetting("auto_hide_reveal", key)
              refresh()
          end },
        { type = "hint", text = hint },
    }
end

--- For the panel's Cancel, X and Back: a function putting the stored mode
--- back as it is now. If none is stored it is removed again, not written,
--- so backing out never pins today's default into the settings.
function Bookends:autoHideRevealRevert()
    local stored = self.settings:readSetting("auto_hide_reveal")
    return function()
        if stored == nil then
            self.settings:delSetting("auto_hide_reveal")
        else
            self.settings:saveSetting("auto_hide_reveal", stored)
        end
        self.auto_hide_reveal = Bookends.resolveAutoHideReveal(self.settings)
    end
end

--- "Show again on: Page turn". A page turn while auto-hidden (tap, swipe or
--- key; PageUpdate in paged view, PosUpdate in scroll view) shows the overlay
--- and restarts the countdown. It asks for no repaint of its own: the handlers
--- have just set self.dirty, and the page turn's paint calls our paintTo,
--- which now draws, so the overlay arrives in the page's own refresh (a
--- setDirty here would be a second one). Both events also follow a re-render
--- or a jump made from a menu; showing then is the same as an overlay that
--- was never hidden, and startAutoHideTimer keeps the countdown waiting until
--- the reader is uncovered.
function Bookends:_revealOnPageTurn()
    if not self._auto_hidden or not self.enabled or self._format_hidden then return end
    if self:_autoHideReveal() ~= "page" then return end
    self._auto_hidden = false
    self:startAutoHideTimer()
end

--- Clear the transient hidden state and bring the overlay back. Used by the
--- toggle gesture, "set visibility: on", and a tap in "tap" mode.
function Bookends:revealOverlay()
    local was_hidden = self._auto_hidden
    self._auto_hidden = false
    if not self.enabled or self._format_hidden then
        self:stopAutoHideTimer()
        return
    end
    self:startAutoHideTimer()
    if was_hidden then self:markDirty() end
end

--- Any input frame restarts the idle clock, but does not reveal a hidden
--- overlay by itself. Taps have their own observer below, page turns
--- _revealOnPageTurn above.
function Bookends:onInputEvent()
    if not self.enabled or self._format_hidden or self._auto_hidden then return end
    self:startAutoHideTimer()
end

--- A tap while auto-hidden, in "tap" mode: bring the overlay back and take
--- the tap (true), so it doesn't also turn the page. Otherwise false: the tap
--- goes on to the page-turn, menu and link zones as usual.
function Bookends:_onAutoHideTap()
    if not self.enabled or self._format_hidden or not self._auto_hidden then return false end
    -- "page" and "gesture": the tap is a normal tap. In "page" the page turn
    -- it causes brings the overlay back; in "gesture" only the toggle does.
    if self:_autoHideReveal() ~= "tap" then return false end
    self:revealOverlay()
    return true
end

-- ─── Menu ────────────────────────────────────────────────

function Bookends:hideMenu(touchmenu_instance)
    return DialogHelpers.hideParentMenu(touchmenu_instance)
end

--- showNudgeDialog: a value over a range, as bookshelf's size pages (STYLE.md):
--- a slim panel (centred, clear of the overlay at the screen's edges), a
--- slider (tap or drag the track; grey cards step by small_step beside it and
--- by large_step outside it; the range's ends and Default ticked under it),
--- or for a wide range a stepper with the same two steps,
--- the value in the title, and Cancel | Default | Done.
---
--- Each step shows at once in the panel; on_change (the caller's preview
--- and save) runs once the taps pause, so rapid taps never queue behind
--- whole-screen repaints. Cancel, the X and Back put the opening value back;
--- a tap outside is Done (the reader can be looked at behind it). on_close
--- runs on every way out, after the menu behind is back.
---
--- @param large_step number|false|nil  the big step (nil: 10; false: none)
--- @param on_default function|nil  Default's own action (the caller resets
---   to "no value", e.g. a per-style default); the panel closes after it.
---   Without it Default sets default_val, and is greyed at it.
--- @param default_label string|nil  Default's label, with on_default
--- @param extra_button table|nil  `{ text, value | callback }`: a footer
---   button between Default and Done that sets value (or runs callback,
---   for a non-numeric choice such as transparent) and closes.
--- @param medium_step number|nil  Kept for callers; the slider has a fine and
---   a big step, and a tap on the track covers the rest.
--- @param opts table|nil  opts.blocks(refresh) -> more page blocks under the
---   value (a related setting on the same panel: auto-hide's "Show again
---   on"); refresh() redraws the panel. opts.on_revert(): Cancel, the X
---   and Back undo those too. opts.label: the stepper's label, when the
---   title names the whole panel rather than the number. opts.format(v):
---   the value as shown (0 as "Never"). opts.no_default_tick: no "Default"
---   tick under the slider (when Default has a name of its own).
function Bookends:showNudgeDialog(title, value, min_val, max_val, default_val, unit, on_change, on_close, small_step, large_step, touchmenu_instance, on_default, default_label, extra_button, medium_step, opts) -- luacheck: ignore medium_step
    opts = opts or {}
    local restoreMenu = self:hideMenu(touchmenu_instance)
    small_step = small_step or 1
    if large_step == nil then large_step = 10 end
    unit = unit or ""
    local original = value
    local current = value     -- what the panel shows
    local applied = value     -- what on_change last saw
    local dialog
    local closed = false

    local function apply()
        if current ~= applied then
            applied = current
            on_change(current)
        end
    end
    local function flush()
        UIManager:unschedule(apply)
        apply()
    end
    local function setValue(v)
        v = math.max(min_val, math.min(max_val, v))
        if v == current then return end
        current = v
        UIManager:unschedule(apply)
        UIManager:scheduleIn(0.35, apply)
        if dialog then dialog:refresh() end
    end
    local function finish()
        if closed then return end
        closed = true
        restoreMenu()
        if on_close then on_close() end
    end
    local function revert()
        UIManager:unschedule(apply)
        if opts.on_revert then opts.on_revert() end
        current = original
        if applied ~= original then
            applied = original
            on_change(original)
        end
    end
    local function show(v)
        if opts.format then return opts.format(v) end
        return tostring(v) .. unit
    end
    -- STYLE.md: an amount over a range is a slider, a number a stepper. A
    -- range of more than 50 big steps (an offset up to 999 px, a delay up to
    -- an hour) is a number: a slider across it is too coarse to aim.
    local span_steps = (max_val - min_val) / ((large_step or small_step) > 0 and (large_step or small_step) or 1)
    local use_stepper = span_steps > 50

    local footer = {
        { text = _("Cancel"), callback = function()
            revert(); UIManager:close(dialog); finish()
        end },
    }
    if on_default then
        footer[#footer + 1] = { text = default_label or _("Default"), callback = function()
            UIManager:unschedule(apply)
            on_default()
            UIManager:close(dialog); finish()
        end }
    else
        footer[#footer + 1] = { text = default_label or _("Default"),
            enabled_func = function() return current ~= default_val end,
            callback = function() setValue(default_val) end }
    end
    if extra_button then
        footer[#footer + 1] = { text = extra_button.text, callback = function()
            UIManager:unschedule(apply)
            -- callback wins over value, so a non-numeric choice (false for an
            -- explicit transparent colour) bypasses on_change's numbers.
            if extra_button.callback then
                extra_button.callback()
            else
                current = extra_button.value
                applied = current
                on_change(current)
            end
            UIManager:close(dialog); finish()
        end }
    end
    footer[#footer + 1] = { text = _("Done"), primary = true, callback = function()
        flush(); UIManager:close(dialog); finish()
    end }

    dialog = require("kit/page_dialog").show{
        -- The stepper shows the value itself; the slider's is in the title.
        title = function()
            if use_stepper then return title end
            return T(_("%1: %2"), title, show(current))
        end,
        page = function()
            local blocks
            if use_stepper then
                blocks = {
                    { type = "stepper", label = opts.label or title, value = show(current),
                      on_dec = function() setValue(current - small_step) end,
                      on_inc = function() setValue(current + small_step) end,
                      big = large_step or nil,
                      on_big_dec = large_step and function() setValue(current - large_step) end or nil,
                      on_big_inc = large_step and function() setValue(current + large_step) end or nil },
                }
            else
                blocks = {
                    { type = "slider", value = current, min = min_val, max = max_val,
                      step = small_step, big = large_step or nil,
                      default = (not opts.no_default_tick and default_val
                          and default_val >= min_val and default_val <= max_val) and default_val or nil,
                      format = show, on_change = setValue, no_value = true },
                }
            end
            if opts.blocks then
                for _i, bl in ipairs(opts.blocks(function() if dialog then dialog:refresh() end end)) do
                    blocks[#blocks + 1] = bl
                end
            end
            return { blocks = blocks }
        end,
        -- Centred, not low on the screen as bookshelf's are: bookends' preview
        -- is at the top and bottom edges, where a low panel would cover the
        -- very line being adjusted.
        footer = footer,
        on_tap_outside = function()
            flush(); UIManager:close(dialog); finish()
        end,
        -- The X and Back (closed already): put the value back.
        on_close = function() revert(); finish() end,
    }
    return dialog
end


-- showFontPicker(current_face, on_select, default_face, opts)
-- opts (optional table):
--   include_family (default true): when false, suppresses the
--     "@family:serif / sans / cursive / fantasy" sentinel rows. Callers
--     that run outside the Reader (e.g. bookshelf.koplugin's hero-line
--     editor running in the FileManager context) can't resolve those
--     sentinels because CRengine isn't loaded — picking one leaves the
--     caller with a font-id Font:getFace can't honour. Passing
--     include_family = false hides them at source so the picker only
--     shows fonts that work in the caller's runtime.
function Bookends:showFontPicker(current_face, on_select, default_face, opts)
    opts = opts or {}
    local include_family = opts.include_family ~= false  -- default true
    local Blitbuffer = require("ffi/blitbuffer")
    local Button = require("ui/widget/button")
    local ButtonTable = require("ui/widget/buttontable")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local Kit = require("kit/popup_kit")
    local key_state = {}   -- the keys' cursor, kept over a rebuild
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local LineWidget = require("ui/widget/linewidget")
    local Size = require("ui/size")
    local TextWidget = require("ui/widget/textwidget")
    local TopContainer = require("ui/widget/container/topcontainer")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local FontList = require("fontlist")
    local ffiUtil = require("ffi/util")

    -- Build font list: one entry per font family, preferring the Regular weight.
    -- Bold/italic/bolditalic variants are dropped when the family has a base
    -- (non-variant) option available — the per-line style button handles them
    -- at render time. If a family has *only* variant files (common for script
    -- fonts that are italic-by-design), keep the best variant so the font
    -- remains directly pickable.
    local fonts = {}
    local font_display_names = {} -- file → display name lookup
    local families_base = {}      -- family → best non-variant
    local families_variant = {}   -- family → best variant (used only as fallback)
    for font_file, font_info in pairs(FontList.fontinfo) do
        local info = font_info and font_info[1]
        if info then
            local lbase = (font_file:match("([^/]+)$") or ""):lower()
            local is_variant = info.bold or info.italic
                or lbase:find("bold") or lbase:find("italic") or lbase:find("oblique")
            -- Group by base family name (e.g. "Amazon Ember"), not per-weight
            -- localized name (e.g. "Amazon Ember Bold") — otherwise each weight
            -- gets its own bucket and variants survive the merge.
            local name = info.name or FontList:getLocalizedFontName(font_file, 0)
            -- Rank: lower = more "regular". Handles within-family weight variants.
            local rank = 0
            if info.bold then rank = rank + 2 end
            if info.italic then rank = rank + 2 end
            if lbase:find("regular") then
                rank = rank - 1
            elseif lbase:find("bold") or lbase:find("italic") or lbase:find("oblique") then
                rank = rank + 2
            elseif lbase:find("light") or lbase:find("thin") or lbase:find("heavy")
                or lbase:find("black") or lbase:find("medium") or lbase:find("semibold")
                or lbase:find("extrabold") or lbase:find("extralight") or lbase:find("ultralight")
                or lbase:find("demibold") or lbase:find("book") then
                rank = rank + 1
            end
            local bucket = is_variant and families_variant or families_base
            local prev = bucket[name]
            if not prev or rank < prev.rank then
                bucket[name] = { file = font_file, name = name, rank = rank }
            end
        end
    end
    -- Merge: base wins where present, variant fills in for variant-only families
    local families = {}
    for name, entry in pairs(families_base) do
        families[name] = entry
    end
    for name, entry in pairs(families_variant) do
        if not families[name] then
            families[name] = entry
        end
    end
    -- Filter out fonts that freetype can't actually load. Users with older
    -- CFF-format OTFs or damaged font files would otherwise see them in the
    -- picker, select one, and end up with a crashing overlay. Validation
    -- calls Font:getFace (which caches); subsequent picker opens are fast.
    -- Skipped fonts are tracked so we can report the count in the footer.
    local skipped_count = 0
    for _, entry in pairs(families) do
        local ok_face = Font:getFace(entry.file, 12)
        if ok_face then
            table.insert(fonts, { file = entry.file, name = entry.name, display = entry.name })
            font_display_names[entry.file] = entry.name
        else
            skipped_count = skipped_count + 1
        end
    end
    table.sort(fonts, function(a, b)
        return ffiUtil.strcoll(a.name, b.name)
    end)
    if skipped_count > 0 then
        require("logger").info(string.format(
            "bookends: font picker skipped %d font(s) that freetype couldn't load",
            skipped_count))
    end

    -- Prepend family entries (page 1 only, before the specific-font list).
    -- Suppressed when the caller passed include_family = false — those
    -- callers run outside the Reader and can't resolve "@family:" sentinels.
    local family_entries = {}
    for _, fkey in ipairs(include_family and Utils.FONT_FAMILY_ORDER or {}) do
        local sentinel = "@family:" .. fkey
        local fam_label = Utils.getFontFamilyLabel(sentinel)
        if fam_label then
            table.insert(family_entries, {
                file = sentinel,
                name = Utils.FONT_FAMILIES[fkey],
                display = fam_label.label,
                resolved_file = fam_label.resolved,
                is_family = true,
            })
            font_display_names[sentinel] = fam_label.label
        end
    end

    -- If current/default face is a variant not in the list, resolve to the family representative
    local shown_files = {}
    for _, f in ipairs(fonts) do shown_files[f.file] = true end
    for _, f in ipairs(family_entries) do shown_files[f.file] = true end
    local function resolveToVisible(face)
        if not face or shown_files[face] then return face end
        -- Family sentinels pass through as themselves (they're always "visible" on page 1)
        if type(face) == "string" and face:match("^@family:") then return face end
        local info = FontList.fontinfo[face]
        if info and info[1] then
            local name = FontList:getLocalizedFontName(face, 0) or info[1].name
            if families[name] then return families[name].file end
        end
        return face
    end

    local original_face = current_face
    current_face = resolveToVisible(current_face)
    default_face = resolveToVisible(default_face)
    local selected = current_face
    local per_page = 10
    local page = 1

    -- Page 1 shows fewer specific fonts (family rows + headers take space)
    local page1_fonts = (#family_entries > 0) and math.max(2, per_page - #family_entries - 2) or per_page
    -- Find initial page for current font (family sentinels always live on page 1)
    if type(selected) == "string" and selected:match("^@family:") then
        page = 1
    else
        for i, f in ipairs(fonts) do
            if f.file == selected then
                if i <= page1_fonts then
                    page = 1
                else
                    page = 1 + math.ceil((i - page1_fonts) / per_page)
                end
                break
            end
        end
    end
    local remaining_fonts = math.max(0, #fonts - page1_fonts)
    local total_pages = 1 + math.ceil(remaining_fonts / per_page)

    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local width = math.floor(math.min(screen_w, screen_h) * 0.9)
    local font_size = 22
    local title_font_size = 22
    local row_height = Screen:scaleBySize(42)
    local left_pad = Size.padding.large

    local picker -- forward declaration

    local function buildPage()
        -- Custom title row: "Select font — FontName" with font name in its typeface
        local selected_name = selected and font_display_names[selected] or _("Default")
        local selected_face
        if selected then
            local sel_resolved = Utils.resolveFontFace(selected, nil)
            -- Font load can fail (unsupported file, freetype errors).
            -- Fall back to cfont if the resolved face returns nil.
            if sel_resolved then
                selected_face = Font:getFace(sel_resolved, title_font_size)
                             or Font:getFace("cfont", title_font_size)
            else
                selected_face = Font:getFace("cfont", title_font_size)
            end
        else
            selected_face = Font:getFace("cfont", title_font_size)
        end
        local title_face = Font:getFace("infofont", title_font_size)
        local title_prefix = _("Select font") .. ": "
        local title_text = TextWidget:new{
            text = title_prefix,
            face = title_face,
            fgcolor = Blitbuffer.COLOR_BLACK,
            bold = true,
        }
        local title_text_width = title_text:getWidth()
        local font_name_widget = TextWidget:new{
            text = selected_name,
            face = selected_face,
            max_width = width - title_text_width - 2 * left_pad,
            fgcolor = Blitbuffer.COLOR_BLACK,
        }
        local title_row_height = Screen:scaleBySize(48)
        -- Use forced_height/baseline so both fonts share the same baseline
        title_text.forced_height = title_row_height
        title_text.forced_baseline = math.floor(title_row_height * 0.7)
        font_name_widget.forced_height = title_row_height
        font_name_widget.forced_baseline = math.floor(title_row_height * 0.7)
        local title_row = LeftContainer:new{
            dimen = Geom:new{ w = width, h = title_row_height },
            HorizontalGroup:new{
                HorizontalSpan:new{ width = left_pad },
                title_text,
                font_name_widget,
            },
        }
        local title_line = LineWidget:new{
            background = Blitbuffer.COLOR_BLACK,
            dimen = Geom:new{ w = width, h = Size.line.thick },
        }

        local list_group = VerticalGroup:new{ align = "left" }
        -- What the keys can land on, row by row, and the row they start on:
        -- the font in use, when it is on this page.
        local layout, seed_y = {}, nil
        local function row(widget, font_file, on_tap)
            -- (its own cell: a tap outside the row's box is not for it)
            local aligned = LeftContainer:new{ dimen = Geom:new{ w = width, h = row_height }, widget }
            local cell = Kit.tapCell(aligned, width, row_height, on_tap, true, nil, true)
            layout[#layout + 1] = { cell }
            if font_file == selected then seed_y = #layout end
            table.insert(list_group, cell)
        end

        -- Section headings (bookshelf STYLE.md): grey, bold, upper case, a
        -- step smaller than the rows, no rule. Upper-cased per codepoint:
        -- string.upper leaves accented letters alone ("FONTS DE FAMILLé").
        local function sectionHeading(text)
            local ok, up = pcall(function()
                return require("ffi/utf8proc").uppercase_dumb(require("util").fixUtf8(text, "?"))
            end)
            return TextWidget:new{
                text = ok and up or text,
                face = Font:getFace("cfont", math.max(10, font_size - 4)),
                bold = true,
                forced_height = row_height,
                forced_baseline = math.floor(row_height * 0.65),
                fgcolor = require("kit/popup_kit").DIM,
            }
        end

        -- Page 1: prepend "Font-family fonts" header + family rows + "Fonts" header
        if page == 1 and #family_entries > 0 then
            local baseline = math.floor(row_height * 0.65)
            -- Family section header (rendered in dark-grey so it reads as a
            -- passive label rather than a tappable row).
            local family_header = sectionHeading(_("Font-family fonts"))
            table.insert(list_group, LeftContainer:new{
                dimen = Geom:new{ w = width, h = row_height },
                HorizontalGroup:new{
                    HorizontalSpan:new{ width = left_pad },
                    family_header,
                },
            })

            -- Family rows
            for _, f in ipairs(family_entries) do
                local is_selected = (f.file == selected)
                local row_face = f.resolved_file and Font:getFace(f.resolved_file, font_size)
                                 or Font:getFace("cfont", font_size)
                local check_w = TextWidget:new{
                    text = is_selected and "\xE2\x9C\x93 " or "",
                    face = Font:getFace("cfont", font_size),
                    forced_height = row_height,
                    forced_baseline = baseline,
                    fgcolor = Blitbuffer.COLOR_BLACK,
                    bold = true,
                }
                local check_width = Screen:scaleBySize(30)
                local text_w = TextWidget:new{
                    text = f.display,
                    face = row_face,
                    forced_height = row_height,
                    forced_baseline = baseline,
                    max_width = width - 2 * left_pad - check_width,
                    fgcolor = Blitbuffer.COLOR_BLACK,
                    bold = is_selected,
                }
                local row_group = HorizontalGroup:new{
                    HorizontalSpan:new{ width = left_pad },
                    CenterContainer:new{
                        dimen = Geom:new{ w = check_width, h = row_height },
                        check_w,
                    },
                    text_w,
                }
                local sentinel = f.file
                row(row_group, sentinel, safe("fontPicker:selectFamily", function()
                    selected = sentinel
                    on_select(sentinel)
                    picker:rebuild()
                    return true
                end))
            end

            -- "Fonts" section header (separates family block from specific fonts).
            -- Dark-grey to match the family header and read as a passive label.
            local fonts_header = sectionHeading(_("Fonts"))
            table.insert(list_group, LeftContainer:new{
                dimen = Geom:new{ w = width, h = row_height },
                HorizontalGroup:new{
                    HorizontalSpan:new{ width = left_pad },
                    fonts_header,
                },
            })
        end

        local start_idx
        local rows_on_page = per_page
        if page == 1 then
            start_idx = 1
            if #family_entries > 0 then
                rows_on_page = math.max(2, per_page - #family_entries - 2)
            end
        else
            start_idx = page1_fonts + (page - 2) * per_page + 1
        end
        local end_idx = math.min(start_idx + rows_on_page - 1, #fonts)

        for i = start_idx, end_idx do
            local f = fonts[i]
            local is_selected = (f.file == selected)
            local is_default = (f.file == default_face)
            -- Font load can fail for unsupported files (e.g. some .otf files
            -- with non-Latin1 filenames, parentheses in paths, or glyph tables
            -- freetype can't handle). Fall back to cfont so the picker row
            -- still renders (just in the default font instead of its own).
            local face = Font:getFace(f.file, font_size)
                      or Font:getFace("cfont", font_size)

            local suffix = is_default and "  \xE2\x98\x85" or ""
            local label = f.display .. suffix

            -- Checkmark in a fixed-width area, then the font name
            local baseline = math.floor(row_height * 0.65)
            local check_w = TextWidget:new{
                text = is_selected and "\xE2\x9C\x93 " or "",
                face = Font:getFace("cfont", font_size),
                forced_height = row_height,
                forced_baseline = baseline,
                fgcolor = Blitbuffer.COLOR_BLACK,
                bold = true,
            }
            local check_width = Screen:scaleBySize(30)

            local text_w = TextWidget:new{
                text = label,
                face = face,
                forced_height = row_height,
                forced_baseline = baseline,
                max_width = width - 2 * left_pad - check_width,
                fgcolor = Blitbuffer.COLOR_BLACK,
                bold = is_selected,
            }

            local row_group = HorizontalGroup:new{
                HorizontalSpan:new{ width = left_pad },
                CenterContainer:new{
                    dimen = Geom:new{ w = check_width, h = row_height },
                    check_w,
                },
                text_w,
            }

            local font_file = f.file
            row(row_group, font_file, safe("fontPicker:select", function()
                selected = font_file
                on_select(font_file)
                picker:rebuild()
                return true
            end))
        end

        -- Page navigation: compact chevrons + label, matching the preset
        -- library's reduced pagination (vs. stock 40px icons).
        local chev_size = Screen:scaleBySize(32)
        local page_info_text = Button:new{
            text = T(_("Page %1 of %2"), page, total_pages),
            text_font_size = 15,
            -- Default (Button.text_font_bold = true) to match the preset
            -- library's pagination weight.
            callback = function() end,
            bordersize = 0,
            show_parent = picker,
        }
        local page_first = Button:new{
            icon = "chevron.first", icon_width = chev_size, icon_height = chev_size,
            callback = function()
                page = 1
                picker:rebuild()
            end,
            bordersize = 0,
            enabled = page > 1,
            show_parent = picker,
        }
        local page_info_left = Button:new{
            icon = "chevron.left", icon_width = chev_size, icon_height = chev_size,
            callback = function()
                page = page - 1
                picker:rebuild()
            end,
            bordersize = 0,
            enabled = page > 1,
            show_parent = picker,
        }
        local page_info_right = Button:new{
            icon = "chevron.right", icon_width = chev_size, icon_height = chev_size,
            callback = function()
                page = page + 1
                picker:rebuild()
            end,
            bordersize = 0,
            enabled = page < total_pages,
            show_parent = picker,
        }
        local page_last = Button:new{
            icon = "chevron.last", icon_width = chev_size, icon_height = chev_size,
            callback = function()
                page = total_pages
                picker:rebuild()
            end,
            bordersize = 0,
            enabled = page < total_pages,
            show_parent = picker,
        }

        -- Uniform 32px gap between every element (matches the stock Menu
        -- widget's page_info_spacer so pagination reads identically across
        -- the plugin's custom and stock paginators).
        local nav_span = Screen:scaleBySize(32)
        local page_nav = HorizontalGroup:new{
            align = "center",
            page_first,
            HorizontalSpan:new{ width = nav_span },
            page_info_left,
            HorizontalSpan:new{ width = nav_span },
            page_info_text,
            HorizontalSpan:new{ width = nav_span },
            page_info_right,
            HorizontalSpan:new{ width = nav_span },
            page_last,
        }

        -- The footer runs edge to edge under a full-width line and closes the
        -- frame; the only line inside is that one (bookshelf STYLE.md). Its
        -- labels are the guide's font picker footer: Cancel | Default | Done.
        local footer_line = LineWidget:new{
            background = Blitbuffer.COLOR_GRAY,
            dimen = Geom:new{ w = width, h = Size.line.thin },
        }

        -- Bottom action buttons
        local action_buttons = ButtonTable:new{
            width = width,
            buttons = {{
                {
                    text = _("Cancel"),
                    callback = function()
                        -- Revert to original font
                        if selected ~= original_face then
                            on_select(original_face)
                        end
                        UIManager:close(picker)
                    end,
                },
                {
                    text = _("Default"),
                    enabled = selected ~= default_face,
                    callback = function()
                        selected = default_face
                        on_select(default_face)
                        UIManager:close(picker)
                    end,
                },
                {
                    text = _("Done"),
                    is_enter_default = true,
                    callback = function()
                        UIManager:close(picker)
                    end,
                },
            }},
            zero_sep = true,
            show_parent = picker,
        }

        layout[#layout + 1] = { page_first, page_info_left, page_info_right, page_last }
        for _i, btn_row in ipairs(action_buttons.buttons_layout) do layout[#layout + 1] = btn_row end
        -- The table's own focus stands down: the picker's covers it.
        -- (without a touch screen it had already lit its first button)
        Kit.quietFocus(action_buttons)
        for _i, btn_row in ipairs(action_buttons.buttons_layout) do
            for _j, b in ipairs(btn_row) do b:onUnfocus() end
        end
        Kit.ringFocusTable(action_buttons, { Screen:scaleBySize(6), Screen:scaleBySize(4) })

        local list_height = per_page * row_height
        local content = VerticalGroup:new{
            align = "center",
            title_row,
            title_line,
            TopContainer:new{
                dimen = Geom:new{ w = width, h = list_height },
                list_group,
            },
            VerticalSpan:new{ width = Size.span.vertical_default },
            CenterContainer:new{
                dimen = Geom:new{ w = width, h = page_nav:getSize().h },
                page_nav,
            },
            VerticalSpan:new{ width = Size.span.vertical_default },
            footer_line,
            action_buttons,
        }

        local frame = FrameContainer:new{
            radius = Size.radius.window,
            bordersize = Size.border.window,
            padding = 0,
            margin = 0,
            background = Blitbuffer.COLOR_WHITE,
            content,
        }
        local fm = require("ui/widget/focusmanager"):new{ layout = layout, show_parent = picker, frame }
        Kit.keyFocus(fm, key_state, seed_y or 1, page)
        return frame, fm
    end

    picker = InputContainer:new{
        ges_events = {
            TapClose = {
                GestureRange:new{
                    ges = "tap",
                    range = Geom:new{ w = screen_w, h = screen_h },
                },
            },
            Swipe = {
                GestureRange:new{
                    ges = "swipe",
                    range = Geom:new{ w = screen_w, h = screen_h },
                },
            },
        },
    }

    function picker:rebuild()
        local ok, frame, fm = xpcall(buildPage, debug.traceback)
        if not ok then
            bookends_error("fontPicker:buildPage", frame)
            UIManager:close(self)
            return
        end
        self[1] = CenterContainer:new{
            dimen = Geom:new{ w = screen_w, h = screen_h },
            fm,
        }
        self.frame = frame
        self:_dirty()
    end

    -- Repaint and refresh the picker's own box. It spans the screen to catch
    -- taps outside, so a bare setDirty(self, "ui") refreshed the whole screen
    -- on every page and pick. Refresh functions run after the repaint, so the
    -- frame's dimen is the one just painted.
    function picker:_dirty()
        UIManager:setDirty(self, function()
            local d = self.frame and self.frame.dimen
            if d and d.w and d.w > 0 then
                self._shown = Geom:new{ x = d.x, y = d.y, w = d.w, h = d.h }
                return "ui", self._shown
            end
            return "ui"
        end)
    end

    -- Keys: Back cancels (reverting, as a tap outside does), the page keys
    -- turn pages. It had none, and a keys-only device could not leave it.
    if Device:hasKeys() then
        picker.key_events = {
            Close = { { Device.input.group.Back } },
            NextPage = { { Device.input.group.PgFwd } },
            PrevPage = { { Device.input.group.PgBack } },
        }
    end
    function picker:onClose()
        if selected ~= original_face then
            on_select(original_face)
        end
        UIManager:close(self)
        return true
    end
    function picker:onNextPage()
        if page < total_pages then page = page + 1; self:rebuild() end
        return true
    end
    function picker:onPrevPage()
        if page > 1 then page = page - 1; self:rebuild() end
        return true
    end

    function picker:onSwipe(_, ges_ev)
        local dir = ges_ev.direction
        if dir == "west" or dir == "north" then
            if page < total_pages then
                page = page + 1
                self:rebuild()
            end
        elseif dir == "east" or dir == "south" then
            if page > 1 then
                page = page - 1
                self:rebuild()
            end
        end
        return true
    end

    function picker:onTapClose(_, ges_ev)
        if self.frame and ges_ev.pos and not ges_ev.pos:intersectWith(self.frame.dimen) then
            -- Revert to original font on tap-outside
            if selected ~= original_face then
                on_select(original_face)
            end
            UIManager:close(self)
            return true
        end
        return false
    end

    function picker:onShow()
        self:_dirty()
        return true
    end

    -- KOReader's own gestures (the menu, brightness edge swipes) keep
    -- working around it, as around bookshelf's popups (kit/gesture_zones).
    function picker:handleEvent(event)
        local GZ = require("kit/gesture_zones")
        return GZ.overlayEvent(self, event, InputContainer, GZ.onWindow(event, function(pos)
            local d = self.frame and self.frame.dimen
            return not (d and d.x) or not pos:notIntersectWith(d)
        end))
    end

    -- Repaint what was under it, there only.
    function picker:onCloseWidget()
        UIManager:setDirty("all", "ui", self._shown)
    end

    picker:rebuild()
    UIManager:show(picker)
end

-- ─── Token picker ────────────────────────────────────────

function Bookends:checkForUpdates()
    local settings = self.settings
    local dev_branch = self.dev_branch or ""
    if dev_branch ~= "" then
        Updater.installBranch(dev_branch, function()
            settings:saveSetting("last_install_source", "branch:" .. dev_branch)
            settings:flush()
        end)
    else
        Updater.check(function()
            settings:saveSetting("last_install_source", "release")
            settings:flush()
        end)
    end
end

function Bookends:editDevBranch(touchmenu_instance)
    local InputDialogMod = require("ui/widget/inputdialog")
    local UIManagerMod = require("ui/uimanager")
    local dlg
    dlg = InputDialogMod:new{
        title = _("Development branch"),
        input = self.dev_branch or "",
        input_hint = _("Branch name (leave empty for stable)"),
        buttons = {{
            { text = _("Cancel"), id = "close",
              callback = function() UIManagerMod:close(dlg) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local raw = dlg:getInputText() or ""
                local trimmed = raw:gsub("^%s+", ""):gsub("%s+$", "")
                self.dev_branch = trimmed
                self.settings:saveSetting("dev_branch", trimmed)
                self.settings:flush()
                UIManagerMod:close(dlg)
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end },
        }},
    }
    UIManagerMod:show(dlg)
    dlg:onShowKeyboard()
end

function Bookends:resetToStableRelease()
    local ConfirmBoxMod = require("ui/widget/confirmbox")
    local UIManagerMod = require("ui/uimanager")
    UIManagerMod:show(ConfirmBoxMod:new{
        text = _("This will clear the development branch setting and install the latest stable release of Bookends, then restart KOReader. Continue?"),
        ok_text = _("Reset"),
        ok_callback = function()
            self.dev_branch = ""
            self.settings:saveSetting("dev_branch", "")
            self.settings:flush()
            local settings = self.settings
            Updater.installLatestStable(function()
                settings:saveSetting("last_install_source", "release")
                settings:flush()
            end)
        end,
    })
end

function Bookends:backgroundUpdateCheck()
    if not self.check_updates then return end
    Updater.checkBackground(function(ver)
        local Notification = require("ui/widget/notification")
        Notification:notify(T(_("Bookends update available: v%1"), ver),
            Notification.SOURCE_ALWAYS_SHOW)
    end)
end


function Bookends:showMarginAdjuster(touchmenu_instance)
    DialogHelpers.showNudgeGrid{
        title = _("Adjust margins"),
        rows = {
            { label = _("Top"),    field = "margin_top" },
            { label = _("Bottom"), field = "margin_bottom" },
            { label = _("Left"),   field = "margin_left" },
            { label = _("Right"),  field = "margin_right" },
        },
        get_value = function(field) return self.defaults[field] end,
        set_value = function(field, value) self.defaults[field] = value end,
        on_row_change = function() self:markDirty() end,
        on_cancel = function() self:markDirty() end,  -- originals already restored
        on_default = function()
            for k, v in pairs(Config.DEFAULT_MARGINS) do
                self.defaults[k] = v
            end
            self:markDirty()
        end,
        on_apply = function()
            for _, key in ipairs({ "margin_top", "margin_bottom", "margin_left", "margin_right" }) do
                self.settings:saveSetting(key, self.defaults[key])
            end
        end,
        parent_menu = touchmenu_instance,
    }
end

-- Exposed for tests only. The invariant worth pinning is that a top-anchored
-- BAR and a top-anchored TEXT ROW move by the same amount when bookshelf's
-- status strip appears; that lives across two call sites, so a unit test of
-- the shift value alone would not have caught them diverging - and did not.
Bookends._computeBarRect = computeBarRect

return Bookends
