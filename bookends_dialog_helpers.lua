--- Reusable ButtonDialog shapes for nudge-style adjusters.
-- Keeps callers free to decide when to persist (live vs on-apply).
local UIManager = require("ui/uimanager")
local _ = require("bookends_i18n").gettext

local DialogHelpers = {}

--- watchMenu(container) -> stillOurs(), called before hiding a KOReader menu
--- that is to be shown again. KOReader's ReaderMenu (and FileManagerMenu)
--- closes only the menu in its menu_container. KOReader's own gestures work
--- around bookends' popups, so the reader can swipe down for a menu while ours
--- is hidden: that one takes over menu_container, and closing it clears it.
--- Showing ours after that leaves a menu on screen that nothing can close.
--- stillOurs() is false then: the reader has moved on, leave ours hidden.
function DialogHelpers.watchMenu(container)
    local owner
    for _i, name in ipairs{ "apps/reader/readerui", "apps/filemanager/filemanager" } do
        local module = package.loaded[name]
        local instance = type(module) == "table" and module.instance
        local menu = instance and instance.menu
        if menu and menu.menu_container == container then owner = menu break end
    end
    return function()
        return owner == nil or owner.menu_container == container
    end
end

--- Hide the parent touch menu while a transient dialog is open so the
--- user can see live visual changes, returning a function that re-shows it.
---
--- `touchmenu_instance` is only a real TouchMenu when KOReader drew the menu.
--- A third-party menu host can render our items in its own widget and pass a
--- plain-table proxy instead - ZenOS does exactly that, handing callbacks a
--- table with just updateItems/closeMenu/onClose/handleEvent. Re-showing that
--- proxy puts a non-widget on UIManager._window_stack, which `show` accepts
--- (it only needs handleEvent) and the next repaint dies on, taking KOReader
--- with it: "attempt to call method 'paintTo' (a nil value)" (#112). So only
--- hide what we can prove is paintable; against any other host the dialog just
--- opens over the menu instead of in place of it.
function DialogHelpers.hideParentMenu(touchmenu_instance)
    if not touchmenu_instance then return function() end end
    local function refresh()
        if type(touchmenu_instance.updateItems) == "function" then
            touchmenu_instance:updateItems()
        end
    end
    -- The UIManager stack holds show_parent (a CenterContainer), not the TouchMenu itself.
    local container = touchmenu_instance.show_parent or touchmenu_instance
    if type(container.paintTo) ~= "function" then return refresh end
    local stillOurs = DialogHelpers.watchMenu(container)
    -- Step the menu aside without a flash. TouchMenu:onCloseWidget asks for
    -- a whole-screen flashui (against ghosting, as the menu closes for good),
    -- and with this close's own refresh that was a whole-screen flash every
    -- time a slider, picker or colour opened from the menu (maintainer,
    -- PW5); bookshelf does the same. The menu is coming back over the same
    -- place, so its own box, "ui", is all that needs refreshing: the dialog
    -- refreshes its own. KOReader's flash when the menu really closes stays.
    local d = touchmenu_instance.dimen
    local region
    if d and d.w then
        local Screen = require("device").screen
        local Geom = require("ui/geometry")
        local m = Screen:scaleBySize(8)
        local x0, y0 = math.max(0, d.x - m), math.max(0, d.y - m)
        region = Geom:new{ x = x0, y = y0,
            w = math.min(Screen:getWidth(), d.x + d.w + m) - x0,
            h = math.min(Screen:getHeight(), d.y + d.h + m) - y0 }
    end
    if region then
        local setDirty = UIManager.setDirty
        UIManager.setDirty = function(um, widget, mode, r, ...)
            if widget == nil and mode == "flashui" and r == nil then return end
            return setDirty(um, widget, mode, r, ...)
        end
        local ok, err = pcall(UIManager.close, UIManager, container, "ui", region)
        UIManager.setDirty = setDirty
        if not ok then error(err, 0) end
    else
        UIManager:close(container, "ui")
    end
    return function()
        if not stillOurs() then return end
        UIManager:show(container)
        refresh()
    end
end

--- withClose(spec, on_back) -> a ButtonDialog spec with an X at the right of
--- its title, and with on_back a back chevron at the left, in place of a
--- Close, Cancel or Back row at its foot (bookshelf STYLE.md: "Close alone is
--- not a footer"; a menu inside a menu has a back chevron and an X). Adapted
--- from bookshelf's ModuleKit.withClose.
---
--- The X does what a tap outside does (onClose). ButtonDialog has no place
--- for either button, so the spec's own init (Widget:new calls it in place
--- of the class's) builds the dialog as usual, then lays them over the title
--- line, the same height, so nothing below moves. With no title there is no
--- line to put them on, and the spec is returned as it was given.
function DialogHelpers.withClose(spec, on_back)
    if not spec.title then return spec end
    -- ButtonDialog left-aligns a title by default, under where the chevron
    -- goes; centred, a short title clears both buttons.
    if on_back and not spec.title_align then spec.title_align = "center" end
    function spec:init()
        require("ui/widget/buttondialog").init(self)
        local group = self.title_group and self.title_group[1]
        local title = group and group[1]
        if not (title and title.getSize) then return end
        local sz = title:getSize()
        local Geom = require("ui/geometry")
        local IconButton = require("ui/widget/iconbutton")
        local dimen = Geom:new{ w = sz.w, h = sz.h }
        local overlay = require("ui/widget/overlapgroup"):new{ dimen = dimen, title,
            require("ui/widget/container/rightcontainer"):new{ dimen = dimen,
                IconButton:new{ icon = "close", width = sz.h, height = sz.h,
                    callback = function() self:onClose() end } } }
        if on_back then
            table.insert(overlay, require("ui/widget/container/leftcontainer"):new{ dimen = dimen,
                IconButton:new{ icon = "chevron.left", width = sz.h, height = sz.h,
                    callback = function()
                        UIManager:close(self)
                        on_back()
                    end } })
        end
        group[1] = overlay
    end
    return spec
end

--- Show a page of steppers, one per field, with Cancel | Default | Done
--- (bookshelf STYLE.md: a number is a stepper; - and + step by steps[1],
--- -N and +N cards outside by steps[2]). Built on the vendored kit's
--- PageDialog, as showNudgeDialog is.
-- opts (required unless noted):
--   title            (string)
--   rows             list of { label = _("Top"), field = "margin_top", min_val = n? }
--   get_value        function(field) -> number
--   set_value        function(field, value)
--   on_row_change    function?                called after set_value
--   on_cancel        function?                called after revert, before the dialog closes
--   on_default       function?                Default's handler; the page is laid out again after it
--   on_apply         function?                Done's handler
--   on_close         function?                called on every way out, after the menu is back
--   default_text     string?                  Default's label (defaults to _("Default"))
--   steps            {small, big}?            default {1, 10}
--   min_val          number?                  clamp floor (default 0); a row's own min_val wins
--   parent_menu      touchmenu_instance?      hidden while the page is up
-- Returns the dialog. Cancel, the X and Back revert every field; a tap
-- outside is Done.
function DialogHelpers.showNudgeGrid(opts)
    local steps = opts.steps or { 1, 10 }
    local small, big = steps[1], steps[2]
    local min_val = opts.min_val or 0
    local restoreMenu = DialogHelpers.hideParentMenu(opts.parent_menu)

    -- Snapshot originals so Cancel / the X / Back can revert.
    local originals = {}
    for _i, row in ipairs(opts.rows) do
        originals[row.field] = opts.get_value(row.field)
    end
    local function revert()
        for field, value in pairs(originals) do
            opts.set_value(field, value)
        end
    end

    local dialog
    local closed = false
    local function finish()
        if closed then return end
        closed = true
        restoreMenu()
        if opts.on_close then opts.on_close() end
    end

    local function nudge(row, delta)
        local floor = row.min_val
        if floor == nil then floor = min_val end
        local new_val = math.max(floor, (opts.get_value(row.field) or 0) + delta)
        opts.set_value(row.field, new_val)
        if opts.on_row_change then opts.on_row_change() end
        if dialog then dialog:refresh() end
    end

    local function page()
        local blocks = {}
        for _i, row in ipairs(opts.rows) do
            blocks[#blocks + 1] = { type = "stepper", label = row.label,
                value = tostring(opts.get_value(row.field) or 0),
                on_dec = function() nudge(row, -small) end,
                on_inc = function() nudge(row, small) end,
                big = big,
                on_big_dec = big and function() nudge(row, -big) end or nil,
                on_big_inc = big and function() nudge(row, big) end or nil }
        end
        return { blocks = blocks }
    end

    local function cancel()
        revert()
        if opts.on_cancel then opts.on_cancel() end
    end
    local function done()
        if opts.on_apply then opts.on_apply() end
        UIManager:close(dialog)
        finish()
    end

    dialog = require("kit/page_dialog").show{
        title = opts.title,
        page = page,
        footer = {
            { text = _("Cancel"), callback = function()
                cancel(); UIManager:close(dialog); finish()
            end },
            { text = opts.default_text or _("Default"), callback = function()
                if opts.on_default then opts.on_default() end
                dialog:refresh()
            end },
            { text = _("Done"), primary = true, callback = done },
        },
        on_tap_outside = done,
        -- The X and Back (closed already): put every field back.
        on_close = function() cancel(); finish() end,
    }
    return dialog
end

--- Draw a ButtonTable's lone chevrons the way the kit draws them in its own
--- buttons (kit/chip_button.lua), in place of the symbols font's. The label
--- keeps its size, so the font size alone decides the row's height.
---
--- It paints through the label the Button already has, reading its fgcolor:
--- Button flashes a tap by inverting that colour and its background.
function DialogHelpers.drawChevrons(button_table)
    local ChipButton = require("kit/chip_button")
    local Color = require("kit/color")
    local Blitbuffer = require("ffi/blitbuffer")
    for _i, row in ipairs(button_table.buttons_layout) do
        for _j, button in ipairs(row) do
            local chevron = button.text and ChipButton.CHEVRONS[button.text]
            local label = button.label_widget
            if chevron and label then
                -- The kit's proportions: ChipButton's loneMark.
                local sign = math.floor(button:getSize().h * ChipButton.SIGN_SHARE)
                local stroke = math.max(2, math.floor(sign / 6.5 + 0.5)) * ChipButton.CHEVRON_STROKE
                local len = math.floor(sign * ChipButton.CHEVRON_SHARE + 0.5)
                local pixels = ChipButton.chevronPixels(chevron[1], chevron[2], len, stroke)
                function label:paintTo(bb, x, y)
                    local size = self:getSize()
                    self.dimen = size:copy()
                    self.dimen.x, self.dimen.y = x, y
                    local ink = self.fgcolor and self.fgcolor:getColor8().a or 0
                    local paper = 255 - ink
                    local cx = x + math.floor(size.w / 2)
                    local cy = y + math.floor(size.h / 2)
                    for _k, p in ipairs(pixels) do
                        Color.paintRect(bb, cx + p[1], cy + p[2], 1, 1,
                            Blitbuffer.Color8(math.floor(paper + (ink - paper) * p[3] + 0.5)))
                    end
                end
            end
        end
    end
end

return DialogHelpers
