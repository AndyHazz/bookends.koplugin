--- Top-level Bookends menu (entry point from KOReader main menu).
local Font = require("ui/font")
local Tokens = require("bookends_tokens")
local Updater = require("bookends_updater")
local Utils = require("bookends_utils")
local _ = require("bookends_i18n").gettext

return function(Bookends)

function Bookends:addToMainMenu(menu_items)
    -- Anchor under the typeset (Style) tab, which is only registered for
    -- reflowable documents. Paged documents (PDF/CBZ/DjVu) have no typeset
    -- module, so referencing "typeset" there leaves an orphaned sorting_hint
    -- and crashes KOReader's menu sorter -- fall back to the settings tab,
    -- which is present for every document type.
    local anchor = self.ui.typeset and "typeset" or "setting"
    menu_items.bookends = {
        text = _("Bookends"),
        sorting_hint = anchor,
        sub_item_table_func = function()
            return self:buildMainMenu()
        end,
    }
end

--- Close the menu that fired a callback. A real KOReader TouchMenu has
--- :onClose; a third-party host (e.g. zen_ui's app launcher) hosts our items in
--- a plain Menu and passes an instance WITHOUT onClose -- a bare :onClose()
--- crashed there (Reddit report). Prefer onClose (full TouchMenu teardown);
--- otherwise close the shown widget via UIManager so the menu still dismisses
--- rather than lingering behind the modal. Both paths guarded so no host can
--- crash the callback.
local function closeMenuInstance(touchmenu_instance)
    if not touchmenu_instance then return end
    if touchmenu_instance.onClose then
        touchmenu_instance:onClose()
    else
        local ok, UIManager = pcall(require, "ui/uimanager")
        if ok then pcall(function() UIManager:close(touchmenu_instance) end) end
    end
end

--- Compact label for the auto-hide delay. Values step in tens of seconds, so
--- exact minutes get the friendlier form and everything else stays in seconds.
local function formatAutoHideDelay(seconds)
    seconds = tonumber(seconds) or 0
    if seconds <= 0 then return _("off") end
    if seconds % 60 == 0 then
        return (seconds / 60) .. " " .. _("min")
    end
    return seconds .. " s"
end

--- Save current overlay as a new preset — opens an input dialog.
--- Extracted so the top-level Bookends menu and any future entry point
--- can share the flow.
local function saveAsNewPresetDialog(self)
    local InputDialog = require("ui/widget/inputdialog")
    local UIManager = require("ui/uimanager")
    local dlg
    dlg = InputDialog:new{
        title = _("Save preset"),
        input = "",
        input_hint = _("Preset name"),
        buttons = {{
            { text = _("Cancel"), id = "close",
              callback = function() UIManager:close(dlg) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local name = dlg:getInputText()
                if name and name ~= "" then
                    local preset = self:buildPreset()
                    preset.name = name
                    local filename = self:writePresetFile(name, preset)
                    self:setManualActivePreset(filename)
                    local cycle = self.settings:readSetting("preset_cycle") or {}
                    table.insert(cycle, filename)
                    self.settings:saveSetting("preset_cycle", cycle)
                    local Notification = require("ui/widget/notification")
                    Notification:notify(_("Saved preset:") .. " " .. name)
                end
                UIManager:close(dlg)
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

--- Rename the currently-active preset. Prompts for a new name and uses
--- renamePresetFile to rewrite the on-disk file; cycle entries and the
--- active-preset setting are patched to point at the new filename. When
--- invoked from a TouchMenu, `touchmenu_instance:updateItems()` is called
--- after a successful rename so the item's text_func re-renders with the
--- new name without having to close and re-open the menu.
local function renameActivePresetDialog(self, touchmenu_instance)
    local InputDialog = require("ui/widget/inputdialog")
    local UIManager = require("ui/uimanager")
    local old_filename = self:getActivePresetFilename()
    if not old_filename then return end
    local old_name = self:getActivePresetName() or ""
    local dlg
    dlg = InputDialog:new{
        title = _("Rename preset"),
        input = old_name,
        buttons = {{
            { text = _("Cancel"), id = "close",
              callback = function() UIManager:close(dlg) end },
            { text = _("Rename"), is_enter_default = true, callback = function()
                local new_name = dlg:getInputText()
                local renamed = false
                if new_name and new_name ~= "" and new_name ~= old_name then
                    local new_filename = self:renamePresetFile(old_filename, new_name)
                    if new_filename then
                        local cycle = self.settings:readSetting("preset_cycle") or {}
                        for i, f in ipairs(cycle) do
                            if f == old_filename then cycle[i] = new_filename; break end
                        end
                        self.settings:saveSetting("preset_cycle", cycle)
                        self:setActivePresetFilename(new_filename)
                        renamed = true
                    end
                end
                UIManager:close(dlg)
                if renamed and touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

--- Prompt for a file extension, then a target, and save the new rule.
local function addFormatRuleDialog(self, touchmenu_instance)
    local InputDialog = require("ui/widget/inputdialog")
    local UIManager = require("ui/uimanager")
    local dlg
    dlg = InputDialog:new{
        title = _("File extension"),
        input = "",
        input_hint = _("e.g. CBZ"),
        buttons = {{
            { text = _("Cancel"), id = "close",
              callback = function() UIManager:close(dlg) end },
            { text = _("Next"), is_enter_default = true, callback = function()
                local raw = dlg:getInputText()
                UIManager:close(dlg)
                local ext = raw and raw:gsub("^%.", ""):gsub("^%s+", ""):gsub("%s+$", ""):upper()
                if not ext or ext == "" then return end
                local PresetManagerModal = require("menu/preset_manager_modal")
                PresetManagerModal.showFormatRulePicker(self, ext, function()
                    if touchmenu_instance then
                        touchmenu_instance.item_table = self:buildFormatPresetRulesMenu()
                        touchmenu_instance:updateItems()
                    end
                end)
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

--- Human-readable label for a format_preset_rules value: "Hidden" or the
--- matching preset's display name (falls back to the raw filename if the
--- preset can no longer be found; the next document-open will prune it).
local function formatRuleTargetLabel(self, target)
    if target == "HIDDEN" then return _("Hidden") end
    for _i, p in ipairs(self:readPresetFiles()) do
        if p.filename == target then return p.name end
    end
    return target
end

function Bookends:buildMainMenu()
    local menu = {}

    -- Bookends settings: global preferences (never saved with presets).
    table.insert(menu, {
        text_func = function()
            if Updater.getAvailableUpdate() then
                return _("Bookends settings") .. " (" .. _("plugin update available") .. ")"
            end
            return _("Bookends settings")
        end,
        separator = true,
        sub_item_table_func = function()
            return self:buildBookendsSettingsMenu()
        end,
    })

    -- Preset submenu: styling settings that ARE saved with the current
    -- preset. Title includes the active preset name so the user can see at
    -- a glance which preset these tweaks will affect.
    table.insert(menu, {
        text_func = function()
            local name = self:getActivePresetName()
            if name then
                return _("Preset") .. " (" .. name .. ")"
            end
            return _("Preset")
        end,
        enabled_func = function() return self.enabled end,
        sub_item_table_func = function()
            return self:buildPresetAdjustmentsMenu()
        end,
    })

    -- Per-position submenus with inline previews.
    for _, pos in ipairs(self.POSITIONS) do
        table.insert(menu, {
            text_func = function()
                local lines = self.positions[pos.key].lines
                if #lines == 0 then
                    return pos.label
                end
                local session_elapsed = self:getSessionElapsed()
                local session_pages = self:getSessionPages()
                local previews = {}
                for _, line in ipairs(lines) do
                    table.insert(previews, (Tokens.expandPreview(line, self.ui, session_elapsed, session_pages,
                        self.DEFAULT_TICK_WIDTH_MULTIPLIER)))
                end
                local preview = table.concat(previews, " \xC2\xB7 ")
                preview = preview:gsub("%s+", " "):match("^%s*(.-)%s*$")
                if #preview > 38 then
                    preview = Utils.truncateUtf8(preview, 35)
                end
                return pos.label .. " \xE2\x80\x94 " .. preview
            end,
            enabled_func = function() return self.enabled end,
            checked_func = function()
                return #self.positions[pos.key].lines > 0 and not self.positions[pos.key].disabled
            end,
            hold_callback = function(touchmenu_instance)
                if #self.positions[pos.key].lines == 0 then return end
                self.positions[pos.key].disabled = not self.positions[pos.key].disabled or nil
                self:savePositionSetting(pos.key)
                self:markDirty()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
            sub_item_table_func = function()
                return self:buildPositionMenu(pos)
            end,
        })
    end

    -- Full width progress bars — last item of the preset-content block.
    -- Separator here visually closes the block before Save as new preset.
    table.insert(menu, {
        text = _("Full width progress bars"),
        enabled_func = function() return self.enabled end,
        sub_item_table_func = function()
            return self:buildProgressBarMenu()
        end,
        separator = true,
    })

    -- Save current as new preset — duplicates the live overlay state into a
    -- separate preset file. Keep the text explicit about the duplication so
    -- users don't confuse it with saving in-progress edits (those autosave).
    table.insert(menu, {
        text = _("Save current as new preset…"),
        enabled_func = function() return self.enabled end,
        keep_menu_open = false,
        callback = function(touchmenu_instance)
            closeMenuInstance(touchmenu_instance)
            saveAsNewPresetDialog(self)
        end,
    })

    return menu
end

--- Global Bookends settings (never saved with presets).
function Bookends:buildBookendsSettingsMenu()
    return {
        {
            text = _("Enable bookends"),
            checked_func = function() return self.enabled end,
            callback = function()
                -- Route through the event handler so re-enabling also clears
                -- any transient auto-hidden state left from before.
                self:onSetBookends(not self.enabled)
            end,
        },
        {
            text_func = function()
                local seconds = tonumber(self.auto_hide_seconds) or 0
                local label = _("Auto-hide overlay after inactivity")
                return label .. " (" .. formatAutoHideDelay(seconds) .. ")"
            end,
            help_text = _("Hides the Bookends overlay after this many seconds without screen input. A tap brings it back (unless Tap shows it again is off), as does the visibility toggle gesture; swipes and page-turn buttons leave it hidden."),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                -- Stop the timer while the dialog is open. Restarting it from
                -- the nudge callback used to start a countdown under the
                -- dialog, and some devices froze when it fired mid-edit.
                self:stopAutoHideTimer()
                -- A slider over 0 to 5 minutes (maintainer): an hour's range
                -- was a stepper, a slider across it too coarse to aim. A
                -- longer delay saved before opens at the slider's end.
                local MAX_S = 300
                self:showNudgeDialog(
                    _("Auto-hide overlay after inactivity"),
                    math.min(tonumber(self.auto_hide_seconds) or 0, MAX_S),
                    0, MAX_S, 0, " s",
                    function(val)
                        self.auto_hide_seconds = val
                        self.settings:saveSetting("auto_hide_seconds", val)
                    end,
                    function()
                        if (tonumber(self.auto_hide_seconds) or 0) > 0 then
                            self:startAutoHideTimer()
                        else
                            self:stopAutoHideTimer()
                        end
                    end,
                    -- 1 s beside the track (a second or two is a common
                    -- choice, maintainer), 10 s outside it.
                    1, 10, touchmenu_instance,
                    -- 0 never hides: Default is called Never, and 0 reads
                    -- Never ("Off" would clash with the switch's On | Off).
                    nil, _("Never"), nil, nil,
                    {
                        label = _("Hide after"),
                        format = function(v)
                            if v == 0 then return _("Never") end
                            return v .. " s"
                        end,
                        no_default_tick = true,
                        -- How it comes back, on the same panel: a tap
                        -- anywhere (taken, so it doesn't turn the page), or
                        -- only the visibility toggle. Saved as it is picked;
                        -- Cancel, the X and Back put it back.
                        blocks = function(refresh)
                            return {
                                { type = "segmented", label = _("Tap shows it again"),
                                  items = { { key = "on", label = _("On") }, { key = "off", label = _("Off") } },
                                  active = (self.auto_hide_tap_reveal ~= false) and "on" or "off",
                                  on_pick = function(key)
                                      local on = key == "on"
                                      self.auto_hide_tap_reveal = on
                                      self.settings:saveSetting("auto_hide_tap_reveal", on)
                                      refresh()
                                  end },
                                { type = "hint", text = self.auto_hide_tap_reveal ~= false
                                    and _("The first tap brings Bookends back; it doesn't turn the page. The visibility toggle gesture works too.")
                                    or _("Taps turn the page as usual. Only the visibility toggle gesture brings Bookends back.") },
                            }
                        end,
                        on_revert = (function()
                            local was = self.auto_hide_tap_reveal ~= false
                            return function()
                                self.auto_hide_tap_reveal = was
                                self.settings:saveSetting("auto_hide_tap_reveal", was)
                            end
                        end)(),
                    }
                )
            end,
        },
        {
            text_func = function()
                if not self.stock_bar_disabled then
                    return _("Disable stock status bar") .. " (" .. _("recommended") .. ")"
                end
                return _("Disable stock status bar")
            end,
            keep_menu_open = true,
            help_text = _("Hides KOReader's built-in status bar. This simplifies the render pipeline and can reduce e-ink flicker on some devices. All status bar features are available as Bookends tokens."),
            checked_func = function()
                return self.stock_bar_disabled
            end,
            callback = function()
                local footer = self.ui.view.footer
                self.stock_bar_disabled = not self.stock_bar_disabled
                self.settings:saveSetting("stock_bar_disabled", self.stock_bar_disabled)
                if self.stock_bar_disabled then
                    footer:applyFooterMode(footer.mode_list.off)
                else
                    footer:applyFooterMode(footer.mode_list.page_progress)
                end
                self:markDirty()
            end,
            separator = true,
        },
        {
            text_func = function()
                local fam = Utils.getFontFamilyLabel(self.defaults.font_face)
                if fam then
                    return _("Default font") .. " (" .. fam.label .. ")"
                end
                local ok, FontChooser = pcall(require, "ui/widget/fontchooser")
                local name
                if ok and FontChooser and FontChooser.getFontNameText then
                    name = FontChooser.getFontNameText(self.defaults.font_face)
                end
                if not name then
                    name = self.defaults.font_face:match("([^/]+)$"):gsub("%.%w+$", "")
                end
                return _("Default font") .. " (" .. name .. ")"
            end,
            callback = function()
                local inheriting = {}
                for _, p in ipairs(self.POSITIONS) do
                    local ps = self.positions[p.key]
                    if ps.font_face == nil or ps.font_face == self.defaults.font_face then
                        inheriting[p.key] = true
                    end
                end
                self:showFontPicker(self.defaults.font_face, function(face)
                    self.defaults.font_face = face
                    self.settings:saveSetting("font_face", face)
                    for _, p in ipairs(self.POSITIONS) do
                        if inheriting[p.key] then
                            self.positions[p.key].font_face = nil
                            self:savePositionSetting(p.key)
                        end
                    end
                    self:markDirty()
                end, Font.fontmap["ffont"])
            end,
        },
        self:pageBackgroundMenuItem(),
        {
            text_func = function()
                local action = self.settings:readSetting("bottom_center_tap_action")
                local label = _("Bottom center tap gesture")
                if action == "toggle" then
                    return label .. " (" .. _("toggle bookends") .. ")"
                elseif action == "cycle" then
                    return label .. " (" .. _("cycle presets") .. ")"
                elseif action == "library" then
                    return label .. " (" .. _("preset library") .. ")"
                end
                return label
            end,
            help_text = _("Configure what happens when you tap the centre of the status bar area, and whether long-pressing the status bar opens the skim dialog."),
            sub_item_table_func = function()
                local function setTapAction(val)
                    if val == nil then
                        self.settings:delSetting("bottom_center_tap_action")
                    else
                        self.settings:saveSetting("bottom_center_tap_action", val)
                    end
                end
                return {
                    {
                        text = _("Pass through"),
                        checked_func = function()
                            return not self.settings:readSetting("bottom_center_tap_action")
                        end,
                        callback = function() setTapAction(nil) end,
                        radio = true,
                    },
                    {
                        text = _("Toggle bookends"),
                        checked_func = function()
                            return self.settings:readSetting("bottom_center_tap_action") == "toggle"
                        end,
                        callback = function()
                            if self.settings:readSetting("bottom_center_tap_action") == "toggle" then
                                setTapAction(nil)
                            else
                                setTapAction("toggle")
                            end
                        end,
                        radio = true,
                    },
                    {
                        text = _("Cycle starred presets"),
                        checked_func = function()
                            return self.settings:readSetting("bottom_center_tap_action") == "cycle"
                        end,
                        callback = function()
                            if self.settings:readSetting("bottom_center_tap_action") == "cycle" then
                                setTapAction(nil)
                            else
                                setTapAction("cycle")
                            end
                        end,
                        radio = true,
                    },
                    {
                        text = _("Open preset library"),
                        checked_func = function()
                            return self.settings:readSetting("bottom_center_tap_action") == "library"
                        end,
                        callback = function()
                            if self.settings:readSetting("bottom_center_tap_action") == "library" then
                                setTapAction(nil)
                            else
                                setTapAction("library")
                            end
                        end,
                        radio = true,
                        separator = true,
                    },
                    {
                        text = _("Long-press the status bar to skim document"),
                        checked_func = function()
                            return self.skim_on_hold
                        end,
                        callback = function()
                            self.skim_on_hold = not self.skim_on_hold
                            self.settings:saveSetting("skim_on_hold", self.skim_on_hold)
                        end,
                        help_text = _("Opens the skim dialog when you long-press below the text at the bottom of the page, or on a progress bar anywhere. Replaces the stock status bar's long-press to skim feature."),
                    },
                }
            end,
            separator = true,
        },
        {
            text = _("Include current page in pages-left tokens"),
            help_text = _("Affects %L (pages left in book) and %l (pages left in chapter). Off (default): 'n−1 → 0'. On: 'n → 1'."),
            checked_func = function()
                return self.settings:isTrue("pages_left_includes_current")
            end,
            callback = function()
                local val = not self.settings:isTrue("pages_left_includes_current")
                self.settings:saveSetting("pages_left_includes_current", val)
                Tokens.pages_left_includes_current = val
                self:markDirty()
            end,
            separator = true,
        },
        {
            text = _("Disable automatic clock/battery refresh"),
            checked_func = function()
                return self.disable_auto_refresh
            end,
            callback = function()
                self.disable_auto_refresh = not self.disable_auto_refresh
                self.settings:saveSetting("disable_auto_refresh", self.disable_auto_refresh)
                if self.disable_auto_refresh then
                    self:stopRefreshTimer()
                else
                    self:startRefreshTimer()
                end
            end,
            help_text = _("Stops the 60-second background timer that keeps the clock, battery, and time-left tokens updating without a page turn. Useful on devices where this timer interferes with sleep/wake (e.g. some Pocketbook models)."),
        },
        {
            text = _("Notify on wake when update available"),
            checked_func = function()
                return self.check_updates
            end,
            callback = function()
                self.check_updates = not self.check_updates
                self.settings:saveSetting("check_updates", self.check_updates)
            end,
        },
        {
            text_func = function()
                local current = Updater.getInstalledVersion()
                local available = Updater.getAvailableUpdate()
                local source = self.last_install_source or "release"
                local source_suffix = ""
                if source ~= "release" then
                    local branch = source:match("^branch:(.+)$") or source
                    source_suffix = " (branch: " .. branch .. ")"
                end
                if available then
                    return _("Update available") .. ": v" .. current .. source_suffix .. " \xE2\x86\x92 v" .. available
                end
                return _("Installed version") .. ": v" .. current .. source_suffix
            end,
            keep_menu_open = true,
            callback = function()
                self:checkForUpdates()
            end,
        },
        {
            text = _("Auto preset by file type"),
            help_text = _("Automatically hide Bookends, or switch to a specific preset, based on the document's file extension (e.g. hide for comic archives, use a plainer preset for PDFs)."),
            sub_item_table_func = function()
                return self:buildFormatPresetRulesMenu()
            end,
        },
        {
            text = _("Advanced"),
            sub_item_table = {
                {
                    text_func = function()
                        local b = self.dev_branch or ""
                        if b == "" then
                            return _("Development branch")
                        end
                        return _("Development branch") .. ": " .. b
                    end,
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        self:editDevBranch(touchmenu_instance)
                    end,
                },
                {
                    text_func = function()
                        local b = self.dev_branch or ""
                        if b == "" then
                            return _("Check for updates")
                        end
                        return _("Install branch") .. ": " .. b
                    end,
                    keep_menu_open = true,
                    callback = function()
                        self:checkForUpdates()
                    end,
                },
                {
                    text = _("Reset to latest stable release"),
                    keep_menu_open = true,
                    callback = function()
                        self:resetToStableRelease()
                    end,
                },
                {
                    text_func = function()
                        local current = Updater.getInstalledVersion()
                        local source = self.last_install_source or "release"
                        if source == "release" then
                            return _("Installed: v") .. current .. " (release)"
                        end
                        local branch = source:match("^branch:(.+)$") or source
                        return _("Installed: v") .. current .. " (branch: " .. branch .. ")"
                    end,
                    enabled_func = function() return false end,
                    keep_menu_open = true,
                },
            },
        },
    }
end

--- "Auto preset by file type" settings submenu (#87): one row per existing
--- rule (tap to change target or remove), plus an "Add rule" entry.
function Bookends:buildFormatPresetRulesMenu()
    local rules = self.settings:readSetting("format_preset_rules") or {}
    local exts = {}
    for ext in pairs(rules) do table.insert(exts, ext) end
    table.sort(exts)

    local menu = {}
    for _i, ext in ipairs(exts) do
        local target = rules[ext]
        table.insert(menu, {
            text = ext .. " \xE2\x86\x92 " .. formatRuleTargetLabel(self, target), -- "->"
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local ButtonDialog = require("ui/widget/buttondialog")
                local UIManager = require("ui/uimanager")
                local dlg
                dlg = ButtonDialog:new(require("bookends_dialog_helpers").withClose{
                    title = ext,
                    buttons = {
                        {{ text = _("Change"), callback = function()
                            UIManager:close(dlg)
                            local PresetManagerModal = require("menu/preset_manager_modal")
                            PresetManagerModal.showFormatRulePicker(self, ext, function()
                                if touchmenu_instance then
                                    touchmenu_instance.item_table = self:buildFormatPresetRulesMenu()
                                    touchmenu_instance:updateItems()
                                end
                            end)
                        end }},
                        {{ text = _("Remove rule"), callback = function()
                            UIManager:close(dlg)
                            local r = self.settings:readSetting("format_preset_rules") or {}
                            r[ext] = nil
                            self.settings:saveSetting("format_preset_rules", r)
                            if touchmenu_instance then
                                touchmenu_instance.item_table = self:buildFormatPresetRulesMenu()
                                touchmenu_instance:updateItems()
                            end
                        end }},
                    },
                })
                UIManager:show(dlg)
            end,
        })
    end

    table.insert(menu, {
        text = _("Add rule…"),
        keep_menu_open = true,
        separator = #exts > 0,
        callback = function(touchmenu_instance)
            addFormatRuleDialog(self, touchmenu_instance)
        end,
    })

    return menu
end

--- Preset submenu: styling tweaks that ARE saved into the active preset.
--- Opens the preset library as its first item so users can pick/manage
--- presets from the same menu that tweaks the current one.
function Bookends:buildPresetAdjustmentsMenu()
    local items = {}

    table.insert(items, {
        text = _("Preset library…"),
        keep_menu_open = false,
        callback = function(touchmenu_instance)
            closeMenuInstance(touchmenu_instance)
            local PresetManagerModal = require("menu/preset_manager_modal")
            PresetManagerModal.show(self)
        end,
    })

    table.insert(items, {
        text = _("Build on a phone or computer…"),
        help_text = _("Shows an address and a QR code. Open it on a phone or computer on the same Wi-Fi to lay out a preset there with a live preview, then send it to this device."),
        keep_menu_open = false,
        callback = function(touchmenu_instance)
            closeMenuInstance(touchmenu_instance)
            require("bookends_builder_link").start(self)
        end,
        separator = true,
    })

    -- Rename row doubles as the "which preset am I editing?" indicator —
    -- its text shows the active preset name in parens, and tapping opens
    -- an inline rename dialog that updates the row on success (menu stays
    -- open). Uses the same (name) convention as the parent "Preset (…)"
    -- label so the two read as a matched pair.
    table.insert(items, {
        text_func = function()
            local name = self:getActivePresetName() or ""
            return _("Rename") .. " (" .. name .. ")…"
        end,
        enabled_func = function()
            return self.enabled and self:getActivePresetFilename() ~= nil
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            renameActivePresetDialog(self, touchmenu_instance)
        end,
        separator = true,
    })

    table.insert(items, {
        text_func = function()
            return _("Font scale") .. " (" .. self.defaults.font_scale .. "%)"
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            self:showNudgeDialog(_("Font scale"), self.defaults.font_scale, 25, 300, 100, "%",
                function(val)
                    self.defaults.font_scale = val
                    self:markDirty()
                end,
                function()
                    self.settings:saveSetting("font_scale", self.defaults.font_scale)
                end, nil, nil, touchmenu_instance)
        end,
    })

    table.insert(items, {
        text_func = function()
            local m = self.defaults
            return _("Adjust margins") .. " (" .. m.margin_top .. "/" .. m.margin_bottom .. "/" .. m.margin_left .. "/" .. m.margin_right .. ")"
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            self:showMarginAdjuster(touchmenu_instance)
        end,
    })

    -- One-shot resize of every pixel value in the preset (margins, bar sizes
    -- and offsets, nudges, inline bar widths), for a preset made on a screen of
    -- another size that predates presets recording their scale. Each step
    -- rescales the snapshot taken on open, never the previous step, so stepping
    -- up and back down returns exactly to where it started.
    table.insert(items, {
        text = _("Scale spacing…"),
        enabled_func = function() return self.enabled end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            local PresetScale = require("bookends_preset_scale")
            local snapshot = self:buildPreset()
            self:showNudgeDialog(_("Scale spacing"), 100, 50, 250, 100, "%",
                function(val)
                    -- loadPreset keeps references into the table it is given,
                    -- so hand it a copy and keep the snapshot pristine.
                    local p = val == 100 and require("util").tableDeepCopy(snapshot)
                        or PresetScale.rescale(snapshot, val / 100)
                    self:loadPreset(p)
                    self:markDirty()
                end,
                function()
                    pcall(self.autosaveActivePreset, self)
                end, 5, 25, touchmenu_instance)
        end,
    })

    table.insert(items, {
        text_func = function()
            return _("Truncation gap between regions") .. " (" .. self.defaults.overlap_gap .. ")"
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            self:showNudgeDialog(_("Truncation gap"), self.defaults.overlap_gap, 0, 999, 50, "px",
                function(val)
                    self.defaults.overlap_gap = val
                    self.settings:saveSetting("overlap_gap", val)
                    self:markDirty()
                end,
                nil, nil, nil, touchmenu_instance)
        end,
    })

    table.insert(items, {
        text = _("Prioritise left/right and truncate long center text"),
        keep_menu_open = true,
        checked_func = function()
            return self.defaults.truncation_priority == "sides"
        end,
        callback = function()
            if self.defaults.truncation_priority == "sides" then
                self.defaults.truncation_priority = "center"
            else
                self.defaults.truncation_priority = "sides"
            end
            self.settings:saveSetting("truncation_priority", self.defaults.truncation_priority)
            self:markDirty()
        end,
        separator = true,
    })

    -- Text colour + Symbol colour flattened one level up for easier access.
    for _, item in ipairs(self:buildTextColourMenu()) do
        table.insert(items, item)
    end

    return items
end

end
