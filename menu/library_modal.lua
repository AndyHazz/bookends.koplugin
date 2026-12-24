--- BookendsLibraryModal — shared chrome widget for the preset, icons, and
--- tokens libraries. Renders header, optional tabs, search input, chip strip
--- (with two-row wrap), paginated list-or-grid result area, and footer.
--- Domain-specific data and per-row rendering are supplied by the caller via
--- a config table. See docs/superpowers/specs/2026-04-27-bookends-library-modal-design.md
--- for the full config shape.

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FocusManager = require("ui/widget/focusmanager")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("bookends_i18n").gettext

-- Uniform gap applied everywhere below the title bar separator.
local MARGIN = Device.screen:scaleBySize(10)

-- Extend InputContainer (rather than WidgetContainer) so we can register a
-- modal-level tap handler that dismisses the on-screen keyboard. Child
-- gestures (button/chip/tile taps) still get first crack via WidgetContainer's
-- propagateEvent; our handler only fires on uncaught taps.
local LibraryModal = FocusManager:extend{
    name = "library_modal",
    config = nil,           -- domain config table (see spec)
    -- KOReader's UIManager:sendEvent only dispatches gestures to the topmost
    -- non-toast widget by default; when the on-screen keyboard is shown it
    -- becomes the top widget and our modal stops receiving taps. Marking the
    -- modal is_always_active opts it into the secondary dispatch loop so taps
    -- that fall through the keyboard reach our onTapDismissKeyboard handler.
    is_always_active = true,
    -- runtime state
    active_tab = nil,       -- key of active tab, or nil if no tabs
    active_chip = nil,      -- key of active chip, or nil
    page = 1,
    search_query = nil,     -- current submitted query, or nil
}

--- Multi-term substring AND match. Public for unit testing.
--- Empty or 1-char query returns false (avoids surfacing thousands of matches
--- on a single keystroke).
function LibraryModal._matchesQuery(text, query)
    if not query or #query < 2 then return false end
    local lc = (text or ""):lower()
    for term in query:lower():gmatch("%S+") do
        if not lc:find(term, 1, true) then return false end
    end
    return true
end

--- Assemble a FocusManager `self.layout` from an ordered list of focus-rows.
--- Each row is a flat array of focusable widgets (top→bottom, left→right in
--- screen order). Empty rows are dropped so FocusManager never lands on a
--- blank line. Public for unit testing.
function LibraryModal._buildLayout(rows)
    local layout = {}
    for _i = 1, #rows do
        local row = rows[_i]
        if row and #row > 0 then
            layout[#layout + 1] = row
        end
    end
    return layout
end

--- Clamp a {x,y} cursor onto a layout grid, returning a position that always
--- points at a real cell (or {1,1} when the grid is empty). Public for testing.
function LibraryModal._clampSelected(layout, sel)
    if not layout or #layout == 0 then return { x = 1, y = 1 } end
    local y = (sel and sel.y) or 1
    if y < 1 then y = 1 elseif y > #layout then y = #layout end
    local row = layout[y]
    local x = (sel and sel.x) or 1
    if x < 1 then x = 1 elseif x > #row then x = #row end
    return { x = x, y = y }
end

-- Focus indicator: 2px on e-ink reads clearly without dominating. Tunable in
-- the desktop-verification task.
local FOCUS_BORDER = Device.screen:scaleBySize(2)
-- Exposed so external renderers (e.g. preset_manager_modal's star column) can
-- build a matching reserved focus-border slot that _attachFocus toggles.
LibraryModal.FOCUS_BORDER = FOCUS_BORDER

--- Show the keys' focus on `ic`, a focusable wrapper, over `frame` (the
--- FrameContainer it renders through). FocusManager repaints after sending
--- Focus and Unfocus, so only fields are set here. `ic.focusable = true`
--- marks it for FocusManager.
--- `card`: one of the kit's cards. One black border, no second line round or
--- inside it (maintainer): a grey card's shadow turned black and carried all
--- the way round, a white one's own border made heavier; the shape stays the
--- size it was. Anything else (a tab, a star) gets the kit's ring, inverted,
--- so it shows on a black tab too.
function LibraryModal._attachFocus(ic, frame, card)
    ic.focusable = true
    local paint = frame.paintTo
    function frame:paintTo(bb, x, y)
        local bg = self.background
        -- A white card goes grey too: the preset in use has a heavy border.
        if self._focus_ring and card == "white" and bg then
            self.background = require("kit/popup_kit").STRIP_BG
        end
        paint(self, bb, x, y)
        self.background = bg
        if not self._focus_ring then return end
        local Kit = require("kit/popup_kit")
        local sz = self:getSize()
        local w, h = self.width or sz.w, self.height or sz.h
        if card == "grey" then
            local s = Kit.shadowSize()
            bb:paintBorder(x, y, w + s, h + s, s, Blitbuffer.COLOR_BLACK, Kit.RADIUS)
        elseif card then
            bb:paintBorder(x, y, w, h, Kit.focusWidth(), Blitbuffer.COLOR_BLACK, Kit.RADIUS)
        else
            local t = Kit.focusWidth()
            local i = math.ceil(t / 4)
            Kit.invertRing(bb, x + i, y + i, w - 2 * i, h - 2 * i, t, math.max(0, (self.radius or 0) - i))
        end
    end
    function ic:onFocus() frame._focus_ring = true; return true end
    function ic:onUnfocus() frame._focus_ring = false; return true end
end

--- Append one focus-row (a flat array of focusable widgets, left→right) to the
--- accumulator built during refresh(). No-op for empty/nil rows.
function LibraryModal:_pushFocusRow(widgets)
    if not self._focus_rows then return end
    if widgets and #widgets > 0 then
        self._focus_rows[#self._focus_rows + 1] = widgets
    end
end

function LibraryModal:init()
    assert(self.config, "LibraryModal requires a config table")
    -- Pre-populate runtime state from config defaults
    if self.config.tabs and #self.config.tabs > 0 then
        self.active_tab = self.config.tabs[1].key
    end
    -- Default chip = the explicit is_active=true winner. When chips
    -- advertise explicit is_active values but none is true (e.g. gallery
    -- cold state where neither Latest nor Popular has been engaged yet),
    -- treat that as a deliberate "no active chip" and leave self.active_chip
    -- nil — otherwise the chips[1] fallback would make _onChipTap's
    -- "already-active, return" branch silently swallow the user's first tap
    -- on whatever chips[1] happens to be.
    local chips = self.config.chip_strip and self.config.chip_strip(self.active_tab) or {}
    local any_explicit = false
    for _i, chip in ipairs(chips) do
        if chip.is_active ~= nil then any_explicit = true end
        if chip.is_active then self.active_chip = chip.key; break end
    end
    if not self.active_chip and not any_explicit and chips[1] then
        self.active_chip = chips[1].key
    end
    -- Modal-wide tap fallback: if a tap isn't consumed by a child widget AND
    -- the keyboard is up, dismiss the keyboard. Children's TapSelect handlers
    -- run first via WidgetContainer.propagateEvent; this only fires for taps
    -- that fall through (e.g. on empty modal area or when InputText has
    -- focused-state precedence over downstream widgets).
    self.ges_events = {
        TapDismissKeyboard = {
            GestureRange:new{
                ges = "tap",
                range = Geom:new{
                    x = 0, y = 0,
                    w = Device.screen:getWidth(),
                    h = Device.screen:getHeight(),
                },
            },
        },
        -- Swipe to page (west = next, east = prev), as bookshelf's port of
        -- this modal and bookends' own font picker do.
        SwipeNextPage = {
            GestureRange:new{ ges = "swipe", direction = "west",
                range = Geom:new{ x = 0, y = 0, w = Device.screen:getWidth(), h = Device.screen:getHeight() } },
        },
        SwipePrevPage = {
            GestureRange:new{ ges = "swipe", direction = "east",
                range = Geom:new{ x = 0, y = 0, w = Device.screen:getWidth(), h = Device.screen:getHeight() } },
        },
    }
    -- Physical Back closes the modal (issue #61 — non-touch users were trapped
    -- with no dismiss path). Guard on hasKeys (not hasDPad) so ANY device with
    -- hardware keys can escape — including keyed-but-no-dpad devices like the
    -- Kindle Keyboard, which would otherwise stay trapped. Arrow/Press grid
    -- navigation is separately gated: FocusManager only populates those
    -- mappings when hasDPad is true. FocusManager has already populated
    -- self.key_events during _init; we only add Close here.
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
        -- The page buttons turn the list's pages, as a side swipe does.
        self.key_events.NextPage = { { Device.input.group.PgFwd } }
        self.key_events.PrevPage = { { Device.input.group.PgBack } }
    end
    -- Build the modal frame on init; populated lazily via :refresh()
    self:_buildFrame()
end

--- Dismiss the on-screen keyboard if any, and clear the input's focused
--- visual state so the thick focused-border doesn't linger after the
--- keyboard hides. Called from tab/chip handlers, the search-row button
--- callbacks, the tap-outside fallback, and from preset_manager_modal's
--- card/star/preview/apply paths via self.modal_widget:_dismissKeyboard().
-- Force a fullscreen UI refresh from inside the close path. UIManager fires
-- CloseWidget before the widget is removed from the window stack and before
-- the caller's Button:onTapSelectButton drains the refresh queue with
-- forceRePaint(). Stock Button-feedback flow runs:
--    highlight → forceRePaint → callback → forceRePaint
-- so the second forceRePaint drains everything queued *during* the callback —
-- but UIManager:close() with no refresh args enqueues nothing, and a deferred
-- markDirty (e.g. via Bookends:markDirty → nextTick) doesn't land in the
-- queue until *after* that drain. Result on Kobo / kodev emulator: only the
-- button's own ~80px fast refresh lands, the rest of the modal area never
-- gets refreshed, and the modal pixels linger until the next user-triggered
-- repaint. Issue #34.
--
-- setDirty("all", "ui") here marks every window-stack widget dirty and
-- enqueues a fullscreen "ui" refresh — both *before* the close finishes
-- removing us — so the trailing forceRePaint drains a refresh that actually
-- covers the modal area. The closing widget gets unmarked again by
-- UIManager:close itself a few lines later (self._dirty[w] = nil during
-- removal), so we don't paint a corpse.
--
-- Close the keyboard too. InputText:onCloseWidget frees its keyboard but never
-- takes it off the window stack (stock InputDialog closes it itself), so any
-- path that closed the modal with the keyboard up - a token card tap or Close
-- after typing in the search box - left a modal VirtualKeyboard on top. It
-- swallowed every tap and KOReader looked frozen until restarted. Doing it
-- here covers every close path at once (card/footer taps, Back, the icons
-- library and the preset manager).
function LibraryModal:onCloseWidget()
    local input = self._search_input
    if input and input:isKeyboardVisible() then
        input:onCloseKeyboard()
    end
    -- Bounded to where the modal was: the windows underneath are repainted
    -- there, and nowhere else needs it (bookshelf STYLE.md, Refresh).
    local r = self._shown_rect
    UIManager:setDirty("all", "ui", r and Geom:new{ x = r.x, y = r.y, w = r.w, h = r.h } or nil)
end

-- _dirty(): repaint the modal and refresh only its own box. Naming the window
-- limits what is painted, not what is refreshed: with no region a "ui"
-- refresh covers the whole screen. Ported from bookshelf's LibraryModal.
function LibraryModal:_dirty()
    UIManager:setDirty(self, function()
        local r = self._shown_rect
        return "ui", r and Geom:new{ x = r.x, y = r.y, w = r.w, h = r.h } or nil
    end)
end

-- _recordShownRect(): where the frame sits now, centred as the
-- CenterContainer centres it. frame.dimen will not do: FrameContainer sizes it
-- once at its first paint and only moves it after. When the size changed, the
-- part of the old box the new one leaves uncovered is repainted from the
-- windows underneath, and frame.dimen is dropped so taps outside are judged
-- by the new size. From bookshelf's LibraryModal:_repaintIfResized.
function LibraryModal:_recordShownRect()
    local old = self._shown_rect
    local size = self.frame:getSize()
    local Screen = Device.screen
    self._shown_rect = { x = math.floor((Screen:getWidth() - size.w) / 2),
                         y = math.floor((Screen:getHeight() - size.h) / 2),
                         w = size.w, h = size.h }
    if not old or (size.w == old.w and size.h == old.h) then return end
    self.frame.dimen = nil
    UIManager:setDirty("all", "ui", Geom:new{ x = old.x, y = old.y, w = old.w, h = old.h })
end

function LibraryModal:onClose()
    UIManager:close(self)
    return true
end


function LibraryModal:_dismissKeyboard()
    local input = self._search_input
    if not input then return end
    if input.isKeyboardVisible and input:isKeyboardVisible() then
        input:onCloseKeyboard()
    end
    if input.focused then
        -- :unfocus() also flips _frame_textwidget.color from BLACK→DARK_GRAY,
        -- which is the visible "focus border" the user is asking for.
        -- Setting input.focused = false alone wouldn't update the colour.
        input:unfocus()
        self:_dirtyInput()
    end
end

-- _dirtyInput(): refresh only the search field (its border goes black or
-- grey as it takes or loses the keyboard). The keyboard flashes its own box
-- as it opens and closes; a refresh of the whole modal at the same moment
-- overlapped it, and UIManager merged the two into one flash over the modal
-- and the keyboard together (maintainer, PW5).
function LibraryModal:_dirtyInput()
    local input = self._search_input
    UIManager:setDirty(self, function()
        local d = input and input.dimen
        if d and d.x then return "ui", Geom:new{ x = d.x, y = d.y, w = d.w, h = d.h } end
        local r = self._shown_rect
        return "ui", r and Geom:new{ x = r.x, y = r.y, w = r.w, h = r.h } or nil
    end)
end

function LibraryModal:onTapDismissKeyboard(_arg, ges)
    -- This handler only fires for taps that no deeper widget consumed (per
    -- WidgetContainer's propagateEvent). For child-consumed taps (chip/tab/
    -- button/tile/keyboard-key) the deeper handler runs and dismisses the
    -- keyboard explicitly via :_dismissKeyboard(). This catches the
    -- empty-modal-area case.
    --
    -- We also gate dismissal on the tap being OUTSIDE the keyboard's bounds
    -- so that taps on keyboard keys (which propagate up unconsumed in some
    -- KOReader gesture paths) don't accidentally dismiss the keyboard before
    -- the user's keystroke registers. Pattern lifted from bookends_line_editor.
    if self._search_input and self._search_input.isKeyboardVisible
            and self._search_input:isKeyboardVisible() then
        local kb = self._search_input.keyboard
        if kb and kb.dimen and ges and ges.pos
                and ges.pos:notIntersectWith(kb.dimen) then
            self:_dismissKeyboard()
        end
        return false
    end
    -- Keyboard not up: a tap that missed every child AND lands outside the
    -- visible modal frame is treated as "dismiss the modal". Issue #39.
    -- Hit-testing uses self.frame.dimen so accidental taps in the empty
    -- gap *inside* the frame (e.g. between pagination buttons) don't close.
    if self.frame and self.frame.dimen and ges and ges.pos
            and ges.pos:notIntersectWith(self.frame.dimen) then
        UIManager:close(self)
        return true
    end
    return false
end

function LibraryModal:_buildFrame()
    local Screen = Device.screen
    -- Modal width: 85% of screen. Less wide than the 90% it was — visible
    -- breathing room around the dialog for context.
    self.modal_w = math.floor(Screen:getWidth() * 0.85)
    -- Width of inner content (search box, chip strip, cards, etc.) once the
    -- per-section MARGIN insets are applied in refresh().
    self.content_w = self.modal_w - 2 * MARGIN

    -- Frame has zero left/right padding so the title bar separator can run
    -- edge-to-edge. Each non-title section wraps itself in MARGIN padding
    -- via the padHorizontal helper inside refresh().
    self.frame = FrameContainer:new{
        bordersize = Size.border.window,
        padding = 0,
        padding_top = 0,
        padding_bottom = MARGIN,
        padding_left = 0,
        padding_right = 0,
        margin = 0,
        radius = Screen:scaleBySize(8),
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{ align = "left" },
    }
    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = Screen:getWidth(), h = Screen:getHeight() },
        self.frame,
    }
    self:refresh()
end

-- _splitActions() -> close, help, footer
-- bookshelf STYLE.md: "Close alone is not a footer: it is the X at the right
-- of the title", and a footer "holds only the way out". So the footer action
-- keyed "close" or "done" (the way out of a picker that applies as you go)
-- becomes the title's X, "help" (a screen action, not a way out) an info icon
-- beside it, and only the rest stay in the footer.
local TITLE_CLOSE_KEYS = { close = true, done = true }
function LibraryModal:_splitActions()
    local close_a, help_a, rest = nil, nil, {}
    for _i, a in ipairs(self.config.footer_actions or {}) do
        if not close_a and TITLE_CLOSE_KEYS[a.key] then
            close_a = a
        elseif not help_a and a.key == "help" then
            help_a = a
        else
            rest[#rest + 1] = a
        end
    end
    return close_a, help_a, rest
end

function LibraryModal:_renderTitleBar(content_width, modal_w)
    local Font = require("ui/font")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local LineWidget = require("ui/widget/linewidget")
    local TextWidget = require("ui/widget/textwidget")
    local Screen = Device.screen
    -- Equal top/bottom padding so the title text reads as vertically centred.
    local bar_pad = Screen:scaleBySize(8)

    local title_w = TextWidget:new{
        text = self.config.title,
        face = Font:getFace("cfont", 22),
        bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }

    -- Title bar height = text height + equal top/bottom padding.
    -- Passed to _renderTabSegments so each segment can fill the full bar height.
    local title_bar_h = title_w:getSize().h + 2 * bar_pad

    local right_widget
    if self.config.tabs then
        -- Build segmented [Tab1 | Tab2] pill row; active tab is filled black,
        -- inactive is outlined. Tap on an inactive tab fires on_tab_change.
        right_widget = self:_renderTabSegments(title_bar_h)
    else
        right_widget = HorizontalSpan:new{ width = 0 }
    end

    -- The X (and Help) at the right end, after any tabs.
    local close_a, help_a = self:_splitActions()
    local icons = HorizontalGroup:new{ align = "center" }
    local icon_sz = title_w:getSize().h
    local IconButton = require("ui/widget/iconbutton")
    if help_a then
        table.insert(icons, HorizontalSpan:new{ width = bar_pad })
        local help_btn = IconButton:new{ icon = "info", width = icon_sz, height = icon_sz,
            callback = function() help_a.on_tap() end, show_parent = self }
        table.insert(icons, help_btn)
        -- The keys reach it; the X beside it is their Back.
        self:_pushFocusRow({ help_btn })
    end
    if close_a then
        table.insert(icons, HorizontalSpan:new{ width = bar_pad })
        table.insert(icons, IconButton:new{ icon = "close", width = icon_sz, height = icon_sz,
            callback = function() close_a.on_tap() end, show_parent = self })
    end

    -- Title left, tab segments right, with the gap absorbed by a flexible spacer.
    local row = HorizontalGroup:new{
        align = "center",
        LeftContainer:new{
            dimen = Geom:new{ w = content_width - right_widget:getSize().w - icons:getSize().w, h = title_bar_h },
            title_w,
        },
        right_widget,
        icons,
    }

    -- Separator runs the full frame width (modal_w) so it spans edge-to-edge,
    -- ignoring the frame's content_pad side insets. Thicker than line.thin so
    -- the separator reads as a deliberate structural divider, not a hairline.
    return VerticalGroup:new{
        row,
        LineWidget:new{
            background = Blitbuffer.COLOR_BLACK,
            dimen = Geom:new{ w = modal_w, h = Device.screen:scaleBySize(3) },
        },
    }
end

function LibraryModal:_showHelp()
    local TextViewer = require("ui/widget/textviewer")
    UIManager:show(TextViewer:new{
        title = self.config.help_title or self.config.title or "",
        text = self.config.help_text or "",
        justified = false,
    })
end

function LibraryModal:_renderTabSegments(title_bar_h)
    -- Returns a HorizontalGroup of tap-able segment widgets. Active segment
    -- has black bg + white text; inactive has white bg + black text. On tap,
    -- :_onTabSelect(key) is called, which updates active_tab + invokes
    -- self.config.on_tab_change + self:refresh().
    local Font = require("ui/font")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local TextWidget = require("ui/widget/textwidget")
    local Screen = Device.screen
    local seg_pad_h = Screen:scaleBySize(12)

    local function seg(label, is_active, on_tap)
        local fg = is_active and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        local bg = is_active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
        local tw = TextWidget:new{
            text = label, face = Font:getFace("cfont", 14), bold = is_active, fgcolor = fg,
        }
        local pill_w = tw:getSize().w + 2 * seg_pad_h
        -- No border on either state — the active fill alone signals selection,
        -- which reads cleaner than a black-bordered inactive pill next to a
        -- black-filled active pill.
        local fc = FrameContainer:new{
            bordersize = 0,
            padding = 0,
            padding_left = seg_pad_h, padding_right = seg_pad_h,
            padding_top = 0, padding_bottom = 0,
            margin = 0, background = bg,
            dimen = Geom:new{ w = pill_w, h = title_bar_h },
            CenterContainer:new{
                dimen = Geom:new{ w = pill_w - 2 * seg_pad_h, h = title_bar_h },
                tw,
            },
        }
        local ic = InputContainer:new{ dimen = Geom:new{ w = pill_w, h = title_bar_h }, fc }
        ic.ges_events = { TapSelect = { GestureRange:new{ ges = "tap", range = ic.dimen } } }
        ic.onTapSelect = function() on_tap(); return true end
        LibraryModal._attachFocus(ic, fc)
        return ic
    end

    -- Tabs butt together so they read as one segmented control rather than two
    -- floating pills (no HorizontalSpan between segments).
    local hg = HorizontalGroup:new{ align = "center" }
    local focus_row = {}
    for _i, tab in ipairs(self.config.tabs) do
        local is_active = tab.key == self.active_tab
        local ic = seg(tab.label, is_active, function() self:_onTabSelect(tab.key) end)
        table.insert(hg, ic)
        focus_row[#focus_row + 1] = ic
    end
    self:_pushFocusRow(focus_row)
    return hg
end

function LibraryModal:_onTabSelect(tab_key)
    if self.active_tab == tab_key then return end
    self.active_tab = tab_key
    self.search_query = nil
    self.page = 1
    -- Default chip on the new tab: same logic as init() at line 64. Honour
    -- explicit is_active=true; when chips advertise explicit is_active but
    -- none is true (gallery cold state), leave active_chip nil so the first
    -- chip tap on the new tab actually fires _onChipTap rather than being
    -- swallowed by the same-key short-circuit.
    local chips = self.config.chip_strip and self.config.chip_strip(self.active_tab) or {}
    local any_explicit = false
    self.active_chip = nil
    for _i, chip in ipairs(chips) do
        if chip.is_active ~= nil then any_explicit = true end
        if chip.is_active then self.active_chip = chip.key; break end
    end
    if not self.active_chip and not any_explicit and chips[1] then
        self.active_chip = chips[1].key
    end
    -- The search placeholder may differ per tab. Dismiss any open keyboard,
    -- then release the persisted InputText so _renderSearchInput rebuilds
    -- it with the new hint.
    self:_dismissKeyboard()
    self._search_input = nil
    if self.config.on_tab_change then self.config.on_tab_change(tab_key) end
    self:refresh()
end

function LibraryModal:_renderSearchInput(content_width)
    local Font = require("ui/font")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local TextWidget = require("ui/widget/textwidget")
    local Screen = Device.screen

    local placeholder = self.config.search_placeholder
        and self.config.search_placeholder(self.active_tab)
        or _("Search…")

    -- Button labels match the tab pill font (cfont/14) so the row reads as
    -- one family. The input itself stays at cfont/16 for typing legibility.
    local btn_face = Font:getFace("cfont", 14)
    local input_face = Font:getFace("cfont", 16)
    local btn_pad_h = Screen:scaleBySize(12)
    local gap = Screen:scaleBySize(6)
    -- InputText wraps its TextWidget in a FrameContainer with bordersize +
    -- padding, so its rendered outer width is `width + 2 * (border + padding)`.
    -- Subtract that overhead from input_w so the search row totals exactly
    -- content_width, otherwise the row pushes the modal frame wider than
    -- modal_w and asymmetric right-edge gaps appear.
    --
    -- Input + button borders. Use Size.border.default (thicker than thin)
    -- so the focused-black border reads as a strong outline rather than a
    -- hairline that could pass for unfocused-gray on glance.
    local input_border = require("kit/popup_kit").BORDER
    local input_padding = Size.padding.default
    local input_overhead = 2 * (input_border + input_padding)

    -- Pre-measure button labels so we can size the input first and then
    -- build buttons whose outer height matches the input's. Both Search and
    -- × are kept: Enter on the keyboard ALSO submits, but tapping outside
    -- only dismisses the keyboard without submitting, so an explicit Search
    -- button is the natural way to commit a query without a keystroke.
    -- Chip-style buttons share the input's border thickness so the row
    -- reads as one unit. input_border is set above.
    local function measureLabel(label, opts)
        local tw = TextWidget:new{
            text = label, face = btn_face,
            fgcolor = Blitbuffer.COLOR_BLACK,
            bold = opts and opts.bold or false,
        }
        return tw, tw:getSize().w + 2 * btn_pad_h + 2 * input_border
    end
    local _search_tw, search_btn_w = measureLabel(_("Search"))
    -- ✕ (U+2715 MULTIPLICATION X) reads as a deliberate close/clear glyph,
    -- where × (U+00D7 MULTIPLICATION SIGN) reads as math typography.
    -- Bold weight balances the visual mass against the longer Search label.
    local _clear_tw, clear_btn_w = measureLabel("\xE2\x9C\x95")
    local input_w = content_width - search_btn_w - clear_btn_w - 2 * gap - input_overhead

    -- Persist the InputText across refreshes so the keyboard's reference to
    -- it stays valid. Rebuilding it on every refresh leaves the keyboard
    -- pointing at a destroyed widget, which crashes on the next keystroke.
    if not self._search_input then
        local InputText = require("ui/widget/inputtext")
        self._search_input = InputText:new{
            text       = self.search_query or "",
            hint       = placeholder,
            parent     = self,
            width      = input_w,
            face       = input_face,
            bordersize = input_border,
            padding    = input_padding,
            margin     = 0,
            scroll     = false,
            focused    = false,
            enter_callback = function()
                local q = self._search_input:getText()
                self:_dismissKeyboard()
                self:_onSearchSubmit(q)
            end,
        }
        -- onTapTextBox in KOReader's InputText sets self.focused = true but
        -- never calls :focus() — the latter is what flips
        -- self._frame_textwidget.color from DARK_GRAY → BLACK (the visible
        -- "focused border"). Without :focus(), the colour stays gray until
        -- some other path triggers the update (typing the first character).
        -- Wrap onTapTextBox to call :focus() ourselves and mark the modal
        -- dirty so the colour change shows up immediately.
        local input = self._search_input
        local orig_onTapTextBox = input.onTapTextBox
        input.onTapTextBox = function(this, arg, ges)
            local r = orig_onTapTextBox(this, arg, ges)
            if not this.focused or this._frame_textwidget.color ~= Blitbuffer.COLOR_BLACK then
                this:focus()
            end
            self:_dirtyInput()
            return r
        end
        -- The kit's corner on the field (the inner FrameContainer is what
        -- InputText draws its border through, inputtext.lua:569), and white:
        -- it sits on the grey strip.
        -- InputText builds a new frame on every keystroke (initTextBox), so
        -- set them again after each: once only, typing left the field square
        -- with the grey strip round a white text box (maintainer, PW5).
        local function styleField(this)
            this._frame_textwidget.radius = require("kit/popup_kit").RADIUS
            this._frame_textwidget.background = Blitbuffer.COLOR_WHITE
        end
        local orig_initTextBox = input.initTextBox
        input.initTextBox = function(this, ...)
            local r = orig_initTextBox(this, ...)
            styleField(this)
            return r
        end
        styleField(input)
    else
        local desired = self.search_query or ""
        if self._search_input:getText() ~= desired then
            self._search_input:setText(desired)
        end
    end

    -- Match the buttons' outer height to the InputText's so the row reads
    -- as one unit. FrameContainer.getSize adds 2*bordersize to its inner
    -- content size, so we shrink the inner CenterContainer.dimen.h by that
    -- amount to keep the button's outer rendered height == row_h.
    local row_h = self._search_input:getSize().h
    local Kit = require("kit/popup_kit")
    local function chipButton(label, _w, on_tap)
        return Kit.button{ text = label, face = btn_face, height = row_h,
            pad_h = btn_pad_h, on_tap = on_tap }
    end

    local search_btn = chipButton(_("Search"), search_btn_w, function()
        local q = self._search_input and self._search_input:getText() or ""
        self:_dismissKeyboard()
        self:_onSearchSubmit(q)
    end)
    local clear_btn = chipButton("\xE2\x9C\x95", clear_btn_w, function()
        self:_dismissKeyboard()
        if self._search_input then self._search_input:setText("") end
        self:_onSearchSubmit("")
    end)

    -- self._search_input (an InputText) supplies its own onFocus/onUnfocus via
    -- KOReader's initDPadEvents, so it is NOT run through _attachFocus — doing
    -- so would double up the focus border. FocusManager lands on it regardless
    -- (it dispatches to any non-nil layout cell), and Press opens the keyboard.
    self:_pushFocusRow({ self._search_input, search_btn, clear_btn })
    return HorizontalGroup:new{
        align = "center",
        self._search_input,
        HorizontalSpan:new{ width = gap },
        search_btn,
        HorizontalSpan:new{ width = gap },
        clear_btn,
    }
end

function LibraryModal:_onSearchSubmit(q)
    if not q or #q < 2 then
        self.search_query = nil
    else
        self.search_query = q
    end
    self.page = 1
    if self.config.on_search_submit then self.config.on_search_submit(self.search_query) end
    self:refresh()
end

function LibraryModal:_renderChipStrip(content_width)
    local Font = require("ui/font")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local TextWidget = require("ui/widget/textwidget")
    local Kit = require("kit/popup_kit")
    local Screen = Device.screen

    if not self.config.chip_strip then return nil end
    local chips = self.config.chip_strip(self.active_tab)
    if not chips or #chips == 0 then return nil end

    -- chip.is_active from the config callback wins when present (lets the
    -- domain show NO chip as selected, e.g. the cold gallery state);
    -- otherwise the widget-tracked active_chip.
    local items, active = {}, nil
    for _i, chip in ipairs(chips) do
        items[#items + 1] = { key = chip.key, label = chip.label }
        local on
        if chip.is_active ~= nil then on = chip.is_active else on = chip.key == self.active_chip end
        if on then active = chip.key end
    end
    -- The kit's segmented control (bookshelf STYLE.md, Controls): rounded,
    -- the active cell black, wrapped to at most two rows joined as one.
    local strip, strip_rows = Kit.segmentedWrap{
        items = items, active = active, face = Font:getFace("cfont", 14),
        pad_h = Screen:scaleBySize(12), pad_v = Screen:scaleBySize(6),
        max_w = content_width, max_rows = 2,
        on_pick = function(key) self:_onChipTap(key) end,
        -- Past two rows (a narrow screen) the last cell is More, a list; the
        -- chip picked from it then takes the last place shown.
        more_label = _("More\xE2\x80\xA6"),
        on_more = function(hidden) self:_showMoreChips(hidden) end,
    }
    for _i, r in ipairs(strip_rows or {}) do self._strip_focus[#self._strip_focus + 1] = r end

    -- Optional status text beside the chips (config.chip_strip_status), for
    -- transient feedback like "Loading gallery…", so it reads as part of the
    -- modal rather than a separate popup. Its grey is the kit's
    -- one text grey, Kit.DIM.
    local status_text = self.config.chip_strip_status
        and self.config.chip_strip_status(self.active_tab) or nil
    if status_text and #status_text > 0 then
        local status_gap = Screen:scaleBySize(12)
        local status_max = content_width - strip:getSize().w - status_gap
        if status_max > 0 then
            strip = HorizontalGroup:new{ align = "center", strip,
                HorizontalSpan:new{ width = status_gap },
                TextWidget:new{ text = status_text, face = Font:getFace("cfont", 13),
                    max_width = status_max, fgcolor = Kit.DIM } }
        end
    end
    return strip
end

-- _renderHeaderButtons() -> the screen's own actions, or nil.
-- config.header_actions(active_tab) -> { { text, icon, on_tap, enabled_when } }
-- (bookshelf STYLE.md: Kit.headerButton, label then icon, greyed when they
-- can't act), at the right end of the strip. Not in the footer, which holds
-- only the way out.
function LibraryModal:_renderHeaderButtons()
    local header = self.config.header_actions and self.config.header_actions(self.active_tab)
    if not header or #header == 0 then return nil end
    local Kit = require("kit/popup_kit")
    local btns = {}
    for _i, a in ipairs(header) do
        local enabled = true
        if a.enabled_when then enabled = a.enabled_when() end
        btns[#btns + 1] = Kit.headerButton{ text = a.text, icon = a.icon, font_size = 16,
            enabled = enabled, on_tap = function()
                if not enabled then return end
                self:_dismissKeyboard()
                a.on_tap()
            end }
    end
    return btns
end

-- _renderStrip(cw) -> bookshelf's grey strip under the title (STYLE.md,
-- Strips): edge to edge, the search box on top, the chips at the left inset,
-- the header buttons at the right end (stacked under the chips when they
-- don't fit), and a hairline shadow under it. Pushes the keys' rows in
-- screen order: the search row, the chips' rows, then the buttons (on the
-- chips' first row when they share a line).
function LibraryModal:_renderStrip(cw)
    local Kit = require("kit/popup_kit")
    self._strip_focus = {}
    local search = not self.config.no_search and self:_renderSearchInput(cw) or nil
    local chips = self:_renderChipStrip(cw)
    local buttons = self:_renderHeaderButtons()
    if buttons then
        local bw = 0
        for i, b in ipairs(buttons) do bw = bw + b:getSize().w + (i > 1 and Device.screen:scaleBySize(10) or 0) end
        local side_by_side = chips and chips:getSize().w + Device.screen:scaleBySize(10) + bw <= cw
        local keys = {}
        for _i, b in ipairs(buttons) do if b.enabled ~= false then keys[#keys + 1] = b end end
        if side_by_side and self._strip_focus[1] then
            for _i, b in ipairs(keys) do table.insert(self._strip_focus[1], b) end
        elseif #keys > 0 then
            self._strip_focus[#self._strip_focus + 1] = keys
        end
    end
    for _i, r in ipairs(self._strip_focus) do self:_pushFocusRow(r) end
    -- A modal with header buttons on some tabs only (Manage... on My
    -- presets, none on Gallery) keeps the chips' row at the buttons' height
    -- on every tab: the taller button made the strip, and so the whole
    -- window, change height on a tab switch, and on e-ink the jump shows
    -- (maintainer, PW5).
    if chips and self.config.header_actions then
        local LeftContainer = require("ui/widget/container/leftcontainer")
        local probe = Kit.headerButton{ text = "Hg", font_size = 16 }
        local h = math.max(chips:getSize().h, probe:getSize().h)
        if chips:getSize().h < h then
            chips = LeftContainer:new{
                dimen = Geom:new{ w = chips:getSize().w, h = h }, chips }
        end
    end
    return Kit.headerRow{ width = self.modal_w, inset = MARGIN,
        top = search, left = chips, buttons = buttons,
        pad_top = MARGIN, pad_bottom = MARGIN }
end

-- _showMoreChips(hidden): the chips past the strip's two rows, as a list
-- sized to its labels.
function LibraryModal:_showMoreChips(hidden)
    local ButtonDialog = require("ui/widget/buttondialog")
    local d
    local buttons = {}
    for _i, it in ipairs(hidden) do
        local key = it.key
        buttons[#buttons + 1] = { { text = it.label, callback = function()
            UIManager:close(d)
            self:_onChipTap(key)
        end } }
    end
    d = ButtonDialog:new{ buttons = buttons, shrink_unneeded_width = true }
    UIManager:show(d)
end

function LibraryModal:_onChipTap(chip_key)
    if self.active_chip == chip_key then return end
    -- Dismiss the keyboard before refreshing so the user isn't trapped under
    -- it after applying a chip filter.
    self:_dismissKeyboard()
    self.active_chip = chip_key
    self.page = 1
    if self.config.on_chip_tap then self.config.on_chip_tap(chip_key) end
    self:refresh()
end

function LibraryModal:_renderListArea(content_width, area_height)
    -- rows_per_page may be a function so callers can vary it per orientation
    -- (mirrors the grid_cols/cells_per_page contract for the grid mode).
    local rows_per_page = self.config.rows_per_page or 5
    if type(rows_per_page) == "function" then
        rows_per_page = rows_per_page()
    end
    local total = self.config.item_count and self.config.item_count() or 0

    if total == 0 and self.config.empty_state then
        local panel = self.config.empty_state(content_width, area_height)
        if panel then return panel end
    end

    local total_pages = math.max(1, math.ceil(total / rows_per_page))
    if self.page > total_pages then self.page = total_pages end

    local start_idx = (self.page - 1) * rows_per_page + 1
    local end_idx = math.min(start_idx + rows_per_page - 1, total)

    -- Stack: rows × card + (rows-1) × MARGIN inter-row gap, no top/bottom inset.
    -- The MARGIN above the first card and below the last card is supplied by
    -- refresh()'s inter-section gap so the spacing matches the search box's.
    local row_height = math.floor(
        (area_height - (rows_per_page - 1) * MARGIN) / rows_per_page)
    local vg = VerticalGroup:new{ align = "left" }
    for idx = start_idx, end_idx do
        local item = self.config.item_at(idx)
        if item then
            if idx > start_idx then table.insert(vg, VerticalSpan:new{ width = MARGIN }) end
            local slot_dimen = Geom:new{ w = content_width, h = row_height }
            local row = self.config.row_renderer(item, slot_dimen)
            table.insert(vg, row)
            -- A renderer signals its focusable cell(s) one of three ways:
            --   _focus_row   = { w1, w2, ... }  multiple left→right cells in
            --                  this row (e.g. a preset card + its star toggle),
            --   _focus_target = <widget>        a single focusable inner widget
            --                  when the returned widget is a non-focusable
            --                  wrapper, or
            --   the returned widget is itself .focusable (e.g. token cards).
            if row._focus_row then
                self:_pushFocusRow(row._focus_row)
            else
                local focus_target = row._focus_target or (row.focusable and row) or nil
                if focus_target then self:_pushFocusRow({ focus_target }) end
            end
        end
    end
    local rendered = end_idx - start_idx + 1
    if rendered < rows_per_page then
        for _i = rendered + 1, rows_per_page do
            table.insert(vg, VerticalSpan:new{ width = MARGIN })
            table.insert(vg, VerticalSpan:new{ width = row_height })
        end
    end
    return CenterContainer:new{
        dimen = Geom:new{ w = content_width, h = area_height },
        vg,
    }
end

function LibraryModal:_renderGridArea(content_width, area_height)
    local cells_per_page = self.config.cells_per_page(content_width)
    local total = self.config.item_count and self.config.item_count() or 0
    local total_pages = math.max(1, math.ceil(total / cells_per_page))
    if self.page > total_pages then self.page = total_pages end

    if total == 0 and self.config.empty_state then
        local panel = self.config.empty_state(content_width, area_height)
        if panel then return panel end
    end

    -- Cols: prefer explicit config.grid_cols (avoids the scaleBySize-driven
    -- heuristic, which gets fooled by KOReader's display scale factor and
    -- silently drops to 3 cols when the caller wanted 4). Fall back to a
    -- target-width heuristic for callers that don't declare cols.
    -- grid_cols may be a function so consumers can vary it per active chip.
    local cols
    if self.config.grid_cols then
        cols = type(self.config.grid_cols) == "function"
            and self.config.grid_cols()
            or self.config.grid_cols
    else
        local target_cell_w = Device.screen:scaleBySize(220)
        cols = math.max(3, math.floor(content_width / target_cell_w))
    end
    local rows = math.ceil(cells_per_page / cols)
    -- Cell height divides the area after subtracting inter-row MARGIN gaps.
    -- Columns are MARGIN apart, as rows are: cards side by side with no gap
    -- ran their shadows into each other (maintainer, PW5).
    local cell_w = math.floor((content_width - (cols - 1) * MARGIN) / cols)
    local cell_h = math.floor((area_height - (rows - 1) * MARGIN) / rows)

    local start_idx = (self.page - 1) * cells_per_page + 1
    local end_idx = math.min(start_idx + cells_per_page - 1, total)

    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local vg = VerticalGroup:new{ align = "left" }
    local hg = HorizontalGroup:new{ align = "top" }
    local focus_row = {}
    local in_row = 0
    for idx = start_idx, end_idx do
        local item = self.config.item_at(idx)
        if item then
            local cell_dimen = Geom:new{ w = cell_w, h = cell_h }
            local cell_widget = self.config.cell_renderer(item, cell_dimen)
            -- Always wrap cells in an InputContainer so tap (and optional
            -- long-tap) gestures route through to the domain handlers.
            -- on_cell_tap fires the action (insert glyph, etc.); cell_long_tap
            -- is optional (e.g. show name tooltip on long-press).
            if self.config.on_cell_tap or self.config.cell_long_tap then
                local GestureRange = require("ui/gesturerange")
                local ic = InputContainer:new{
                    dimen = Geom:new{ w = cell_w, h = cell_h },
                    cell_widget,
                }
                ic.ges_events = {}
                if self.config.on_cell_tap then
                    ic.ges_events.TapSelect = {
                        GestureRange:new{ ges = "tap", range = ic.dimen }
                    }
                    ic.onTapSelect = function()
                        self.config.on_cell_tap(item)
                        return true
                    end
                end
                if self.config.cell_long_tap then
                    ic.ges_events.Hold = {
                        GestureRange:new{ ges = "hold", range = ic.dimen }
                    }
                    ic.onHold = function()
                        self.config.cell_long_tap(item)
                        return true
                    end
                end
                LibraryModal._attachFocus(ic, ic[1], "grey")
                cell_widget = ic
                focus_row[#focus_row + 1] = ic
            end
            if in_row > 0 then
                table.insert(hg, require("ui/widget/horizontalspan"):new{ width = MARGIN })
            end
            table.insert(hg, cell_widget)
            in_row = in_row + 1
            if in_row >= cols then
                if #vg > 0 then table.insert(vg, VerticalSpan:new{ width = MARGIN }) end
                table.insert(vg, hg)
                self:_pushFocusRow(focus_row)
                hg = HorizontalGroup:new{ align = "top" }
                focus_row = {}
                in_row = 0
            end
        end
    end
    if in_row > 0 then
        if #vg > 0 then table.insert(vg, VerticalSpan:new{ width = MARGIN }) end
        table.insert(vg, hg)
        self:_pushFocusRow(focus_row)
    end
    -- Top-align the grid: a partially-filled page (e.g. Dynamic with 4
    -- entries in a 9-cell grid) shouldn't float in the vertical centre
    -- of the area; users expect the content to start at the top.
    local TopContainer = require("ui/widget/container/topcontainer")
    return TopContainer:new{
        dimen = Geom:new{ w = content_width, h = area_height },
        vg,
    }
end

function LibraryModal:_renderPagination(content_width)
    local Button = require("ui/widget/button")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local LineWidget = require("ui/widget/linewidget")
    local T = require("ffi/util").template
    local Screen = Device.screen

    local total = self.config.item_count and self.config.item_count() or 0
    local per_page = self.config.rows_per_page
        or (self.config.cells_per_page and self.config.cells_per_page(content_width))
        or 1
    if type(per_page) == "function" then
        per_page = per_page()
    end
    local total_pages = math.max(1, math.ceil(total / per_page))
    self._total_pages = total_pages

    local chev_size = Screen:scaleBySize(32)

    -- show_parent is required for icon buttons to resolve their icon atlas path.
    local function chev(icon_name, enabled, cb)
        return Button:new{
            icon = icon_name, icon_width = chev_size, icon_height = chev_size,
            bordersize = 0, enabled = enabled,
            callback = enabled and cb or function() end,
            show_parent = self,
        }
    end
    -- Fresh span per slot — sharing one widget across HGroup positions
    -- corrupts paint geometry.
    local pn_span = Screen:scaleBySize(32)
    local function gap() return HorizontalSpan:new{ width = pn_span } end

    local first_btn = chev("chevron.first", self.page > 1,          function() self.page = 1;              self:refresh() end)
    local prev_btn  = chev("chevron.left",  self.page > 1,          function() self.page = self.page - 1;  self:refresh() end)
    -- A label, not a button that does nothing (bookshelf STYLE.md).
    local page_btn  = require("ui/widget/textwidget"):new{
        text = T(_("Page %1 of %2"), self.page, total_pages),
        face = require("ui/font"):getFace("cfont", 15), bold = true,
    }
    local next_btn  = chev("chevron.right", self.page < total_pages, function() self.page = self.page + 1; self:refresh() end)
    local last_btn  = chev("chevron.last",  self.page < total_pages, function() self.page = total_pages;   self:refresh() end)
    local page_nav = HorizontalGroup:new{
        align = "center", first_btn, gap(), prev_btn, gap(), page_btn, gap(), next_btn, gap(), last_btn,
    }
    if self.page > 1 or self.page < total_pages then
        -- page_btn ("Page X of Y") is a non-interactive label, so it's omitted
        -- from the focus row — d-pad skips straight between the chevrons.
        self:_pushFocusRow({ first_btn, prev_btn, next_btn, last_btn })
    end

    -- No rules around the pager: lines belong to the frame (the title's, the
    -- footer's), and space separates the rest (bookshelf STYLE.md). A single
    -- page keeps the pager's height so the modal does not change size.
    if total_pages <= 1 then
        return VerticalSpan:new{ width = page_nav:getSize().h }
    end
    return CenterContainer:new{
        dimen = Geom:new{ w = content_width, h = page_nav:getSize().h },
        page_nav,
    }
end

function LibraryModal:_renderFooter(content_width)
    local _close, _help, actions = self:_splitActions()
    if #actions == 0 then return nil end
    -- The kit's footer (bookshelf STYLE.md, Lines and edges): edge to edge
    -- under its own full-width line, the UI font at 20 bold with the kit's
    -- padding, full-height separators, and the end buttons' corners rounded
    -- as the frame's. A stock Button with square corners painted its white
    -- over the frame's rounded bottom corners, and its padding was thinner.
    local items = {}
    for _i, action in ipairs(actions) do
        local enabled = true
        if action.enabled_when then enabled = action.enabled_when() end
        -- Dynamic label needed for Apply/Install switching in preset modal;
        -- label_func() takes precedence over the static label fallback.
        items[#items + 1] = {
            text = action.label_func and action.label_func() or action.label,
            enabled = enabled,
            callback = action.on_tap,
        }
    end
    local row, btns = require("kit/popup_kit").footerRow(items, content_width,
        { radius = self.frame.radius, show_parent = self })
    self:_pushFocusRow(btns)
    return row
end

-- A swipe at either end is a no-op; true consumes it either way, so it does
-- not fall through to the reader behind and turn its page.
function LibraryModal:onSwipeNextPage()
    if self.page < (self._total_pages or 1) then
        self.page = self.page + 1
        self:refresh()
    end
    return true
end

function LibraryModal:onSwipePrevPage()
    if self.page > 1 then
        self.page = self.page - 1
        self:refresh()
    end
    return true
end

function LibraryModal:onNextPage() return self:onSwipeNextPage() end
function LibraryModal:onPrevPage() return self:onSwipePrevPage() end

function LibraryModal:refresh()
    local Screen = Device.screen
    -- ORDERING CONTRACT: the section render calls below each push their
    -- focusable widgets into self._focus_rows as a side-effect, so they MUST
    -- run in top→bottom visual order for d-pad navigation to feel right.
    -- Note pagination/footer are deliberately rendered AFTER result_area
    -- (content) for this reason, even though every section's *visible* slot is
    -- fixed by the body assembly lower down. Do not reorder these calls.
    self._focus_rows = {}
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local cw = self.content_w
    -- modal_w is passed so _renderTitleBar can draw an edge-to-edge separator.
    local title = self:_renderTitleBar(cw, self.modal_w)
    local strip = self:_renderStrip(cw)

    -- Sized to fit content rather than a screen fraction, so the dialog isn't
    -- bigger than necessary. Uses the row renderer's intrinsic card height
    -- (matches preset_manager's Screen:scaleBySize(64)) so the area accommodates
    -- exactly rows_per_page cards plus inter/outer MARGIN gaps.
    local rows_per_page = self.config.rows_per_page
    if type(rows_per_page) == "function" then
        rows_per_page = rows_per_page()
    end
    -- Grid mode (cell_renderer) doesn't set rows_per_page; default it to a
    -- comfortable 5-rows-of-card-height area in portrait, one row less in
    -- landscape so the modal doesn't dominate the shorter dimension. Same
    -- shave applies to list-mode if its config returned the same value in
    -- both orientations (no-op when the caller already varies by orientation).
    -- grid_area_rows: for a grid that needs a taller or shorter area.
    rows_per_page = rows_per_page or self.config.grid_area_rows or 5
    local landscape = Screen:getWidth() > Screen:getHeight()
    if landscape and self.config.cell_renderer then
        rows_per_page = math.max(2, rows_per_page - 1)
    end
    local intrinsic_card_h = Screen:scaleBySize(64)
    -- area_height = card stack + inter-row gaps. The MARGIN above the first
    -- card and below the last card is the refresh() inter-section gap.
    local area_height = rows_per_page * intrinsic_card_h
        + (rows_per_page - 1) * MARGIN

    -- Frame's padding_left/right are 0 so the title bar separator runs edge-
    -- to-edge. Each non-title section is padded with HorizontalSpan(MARGIN)
    -- on either side so its content sits inside the same MARGIN inset.
    local function padded(widget)
        if not widget then return nil end
        return HorizontalGroup:new{
            align = "center",
            HorizontalSpan:new{ width = MARGIN },
            widget,
            HorizontalSpan:new{ width = MARGIN },
        }
    end

    local result_area
    local above = #self._focus_rows
    if self.config.cell_renderer then
        result_area = self:_renderGridArea(cw, area_height)
    else
        result_area = self:_renderListArea(cw, area_height)
    end
    self._results_row = #self._focus_rows > above and above + 1 or nil
    -- Rendered after the content area so their focus-rows are collected in
    -- top→bottom screen order (content sits above pagination/footer). The
    -- visible body assembly below still places them in the same spots.
    local pagination = self:_renderPagination(cw)
    -- The footer spans the frame (edge to edge), not the inset content.
    local footer = self:_renderFooter(self.modal_w)

    local body = VerticalGroup:new{
        align = "left",
        title,                                       -- spans full modal_w (separator inside)
        strip,                                       -- spans full modal_w (grey, shadow under)
        VerticalSpan:new{ width = MARGIN },
    }
    table.insert(body, padded(result_area))
    table.insert(body, VerticalSpan:new{ width = MARGIN })
    table.insert(body, padded(pagination))
    if footer then
        -- A full-width line above the footer, which closes the frame: no
        -- bottom padding under it (bookshelf STYLE.md, Lines and edges).
        -- (Kit.footerRow draws the full-width line over it.)
        table.insert(body, VerticalSpan:new{ width = MARGIN })
        table.insert(body, footer)
        self.frame.padding_bottom = 0
    else
        self.frame.padding_bottom = MARGIN
    end

    self.frame[1] = body
    -- D-pad: assemble the focus grid from the rows collected during this
    -- rebuild, and re-anchor the cursor so it never points at a now-missing
    -- cell (page/tab/chip/search all rebuild the tree and shift the rows).
    self.layout = LibraryModal._buildLayout(self._focus_rows)
    -- The cursor: hidden until the first key, then kept in its place and
    -- showing through every rebuild (a page, tab, chip or pick rebuilds).
    -- It starts on the first result, or at the top when there is none.
    self.selected = LibraryModal._clampSelected(self.layout, self.selected)
    self._key_state = self._key_state or {}
    self.onFocusMove = nil   -- keyFocus wraps the class's, afresh each time
    require("kit/popup_kit").keyFocus(self, self._key_state, self._results_row or 1)
    -- Refresh the modal's own box only. setDirty(self, "ui") with no region
    -- still refreshed the whole screen (it bounds what is painted, not what is
    -- refreshed), and setDirty(nil, ...) before it repainted everything.
    self:_recordShownRect()
    self:_dirty()
end

-- KOReader's own gestures (the menu, brightness edge swipes) keep working
-- around it, as around bookshelf's library modal (kit/gesture_zones).
function LibraryModal:handleEvent(event)
    return require("kit/gesture_zones").overlayEvent(self, event, FocusManager,
        function(pos)
            -- The keyboard up: every tap is the search box's business.
            local input = self._search_input
            if input and input.isKeyboardVisible and input:isKeyboardVisible() then return true end
            local d = self.frame and self.frame.dimen
            return not (d and d.x) or not pos:notIntersectWith(d)
        end)
end

return LibraryModal
