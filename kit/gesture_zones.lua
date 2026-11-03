-- kit/gesture_zones.lua: bookends shim for bookshelf's
-- lib/bookshelf_gesture_zones (NOT synced). Over the shelf, bookshelf lets
-- KOReader's own gestures (the menu, brightness) through around a popup. In
-- the reader, bookends' popups take events as any KOReader widget does: the
-- widget's own handleEvent, unchanged.
local M = {}
function M.overlayEvent(self, event, Base, _inside)
    return Base.handleEvent(self, event)
end
function M.onWindow(_event, on_frame) return on_frame end
function M.passSwipesOn(spec) return spec end
return M
