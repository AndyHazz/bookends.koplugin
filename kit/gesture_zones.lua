-- kit/gesture_zones.lua: bookends' own version of bookshelf's
-- lib/bookshelf_gesture_zones (NOT synced: bookshelf's walks FileManager or a
-- parked book; bookends' windows only ever sit over the book being read).
--
-- KOReader's UIManager:sendEvent delivers an event to the topmost window
-- only, so while one of bookends' popups is up KOReader's own gestures go
-- dead: the top tap or swipe for the menu, the edge swipes for brightness
-- and warmth, the reader's own Gestures bindings. Bookshelf lets them
-- through around its popups (maintainer); this does the same over a book.
--
-- overlayEvent(widget, event, base, on_window) is the window's handleEvent:
--   * a gesture off the window (on_window(pos) false) goes to the reader's
--     zones first: the menu's (readermenu_*), a gesture the reader has given
--     an action in KOReader's Gestures settings, LiveLight's edge slides.
--     Page turns, highlights, links and bookends' own zones are never
--     tried, so nothing changes under the popup unseen. No zone there: the
--     window's own handlers (its tap outside closes it).
--   * on_window nil (a window over the whole screen): the window first,
--     then the reader's zones.
--   * anything not a gesture the window leaves (the action a gesture
--     triggers: brightness, night mode) goes on to the reader, with
--     bookshelf's guards: never a lifecycle event, never one already
--     broadcast to every window, never a teardown of the book by accident.
--   * a key stays with the window, taken or not, as with KOReader's own
--     dialogs: passed on, the page buttons turned the book's pages under the
--     popup and Home left the book.
local M = {}

local function reader()
    local ok, RUI = pcall(require, "apps/reader/readerui")
    return ok and RUI and RUI.instance or nil
end

-- KOReader's own gestures that may act under a popup: the menu's zones,
-- LiveLight's edge slides (they start anywhere along the edge, including
-- the menu's strip), and any gesture the reader configured.
local PREFIXES = { "^readermenu_", "^livelight_" }
local function allowed(rui)
    local user = (rui.gestures and rui.gestures.gestures) or {}
    return function(id)
        for _i, p in ipairs(PREFIXES) do if id:find(p) then return true end end
        return user[id] ~= nil
    end
end

-- tryReaderZones(ev) -> boolean: the reader's allowed zones, in its order.
function M.tryReaderZones(ev)
    local rui = reader()
    if not (rui and ev) then return false end
    local ok_id = allowed(rui)
    local lists = { rui._ordered_touch_zones }
    for _i, child in ipairs(rui) do
        if type(child) == "table" and child._ordered_touch_zones then
            lists[#lists + 1] = child._ordered_touch_zones
        end
    end
    for _i, zones in ipairs(lists) do
        for _j, z in ipairs(zones) do
            local id = z.def and z.def.id
            if id and ok_id(id) and z.gs_range:match(ev) and z.handler(ev) then
                return true
            end
        end
    end
    return false
end

-- Events broadcast to every window already reach the reader: forwarding
-- them again would run a toggle twice (night mode flipped back). Tagged as
-- they are broadcast, as bookshelf tags them (either tag will do).
local function installBroadcastTag()
    local UIManager = require("ui/uimanager")
    if UIManager._bookends_broadcast_wrapped then return end
    UIManager._bookends_broadcast_wrapped = true
    local orig = UIManager.broadcastEvent
    UIManager.broadcastEvent = function(um, event, ...)
        if type(event) == "table" then event._bookends_from_broadcast = true end
        return orig(um, event, ...)
    end
end
M.installBroadcastTag = installBroadcastTag

local NEVER_FORWARD = { onCloseWidget = true, onFlushSettings = true, onShow = true, onClose = true }
local ALLOW_TEARDOWN = { onExit = true, onRestart = true }
local function carriesGesture(event)
    local args = event.args
    if type(args) ~= "table" then return false end
    for i = 1, 3 do
        if type(args[i]) == "table" and args[i].ges then return true end
    end
    return false
end

-- forwardToReader(event, widget) -> boolean
function M.forwardToReader(event, widget)
    local rui = reader()
    if NEVER_FORWARD[event.handler] then return false end
    if event._bookends_from_broadcast or event._bookshelf_from_broadcast then return false end
    if not (rui and rui ~= widget) then return false end
    if ALLOW_TEARDOWN[event.handler] and not carriesGesture(event) then
        local ok, consumed = pcall(rui.handleEvent, rui, event)
        return (ok and consumed) and true or false
    end
    -- A forwarded event must not close the book as a side effect (bookshelf
    -- #225: a swipe reaching an open menu ran its close callback).
    local saved = rawget(rui, "onClose")
    rui.onClose = function() return true end
    local ok, consumed = pcall(rui.handleEvent, rui, event)
    rui.onClose = saved
    return (ok and consumed) and true or false
end

-- menuBandSwipe(ev): a swipe that starts in KOReader's top menu band
-- (DTAP_ZONE_MENU, the top eighth by default). A window over that band
-- still lets a swipe from it open the menu; taps there reach the window.
function M.menuBandSwipe(ev)
    if not (ev and ev.ges == "swipe" and ev.pos) then return false end
    local zone
    pcall(function() zone = G_defaults:readSetting("DTAP_ZONE_MENU") end)
    local ratio = (type(zone) == "table" and tonumber(zone.h)) or (1 / 8)
    return ev.pos.y < require("device").screen:getHeight() * ratio
end

-- onWindow(event, inside) -> inside, but a swipe from the menu band counts
-- as off the window.
function M.onWindow(event, inside)
    local ev = event.handler == "onGesture" and event.args and event.args[1]
    local band = M.menuBandSwipe(ev)
    return function(pos)
        if band then return false end
        return inside(pos)
    end
end

-- isTop(widget): the topmost window that takes input (toasts, such as the
-- dogear and bookends' halo, never stop an event, so they don't count).
-- UIManager offers an event the top window leaves to the windows below it
-- too; one reaching the popup that way is not its to pass on.
local function isTop(widget)
    local stack = require("ui/uimanager")._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.toast then return w == widget end
    end
    return false
end

local KEYS = { onKeyPress = true, onKeyRepeat = true, onKeyRelease = true }

function M.overlayEvent(widget, event, base, on_window)
    installBroadcastTag()
    if KEYS[event.handler] then
        -- What a key means (FocusMove, Hold...) comes back here as an event of
        -- its own while the key is being handled: that stays here too. A press
        -- that taps a button is a Gesture, and what the button does is not
        -- held back.
        local outer = widget._handling_key
        widget._handling_key = true
        local ok, used = xpcall(base.handleEvent, debug.traceback, widget, event)
        widget._handling_key = outer
        if not ok then error(used, 0) end
        return used and true or false
    end
    if event.handler == "onGesture" then
        widget._handling_key = nil   -- a key's press arrives as a tap: a tap from here on
        local ev = event.args and event.args[1]
        -- Not the top window: a gesture the window above left. A swipe down
        -- from the top comes as a pan then a swipe; the pan opened KOReader's
        -- menu over the popup, the menu left the swipe, it reached the popup
        -- underneath and opened a second menu, and the first was left open
        -- with nothing to close it (maintainer, PW5).
        if not isTop(widget) then
            return base.handleEvent(widget, event) and true or false
        end
        if on_window then
            local off = ev and ev.pos and not on_window(ev.pos)
            if off and M.tryReaderZones(ev) then return true end
            return base.handleEvent(widget, event) and true or false
        end
        if base.handleEvent(widget, event) then return true end
        return M.tryReaderZones(ev) and true or false
    end
    local from_key = widget._handling_key
    if base.handleEvent(widget, event) then return true end
    if from_key then return false end
    return M.forwardToReader(event, widget)
end

-- passSwipesOn(dialog): bookshelf turns the shelf's page on a side swipe off
-- a stock dialog. Over a book a stray swipe must not turn its page unseen,
-- so nothing changes here.
function M.passSwipesOn(spec) return spec end

return M
