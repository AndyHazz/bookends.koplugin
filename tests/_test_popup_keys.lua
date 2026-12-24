-- A key pressed in one of bookends' popups stays there: passed on to the
-- book, the page buttons turned its pages under the popup. Anything that is
-- not a key (what a gesture triggers) still goes on to the reader.
-- Usage: lua tests/_test_popup_keys.lua
local reached = {}
local rui = { handleEvent = function(_self, ev) reached[#reached + 1] = ev.handler; return true end }
package.loaded["apps/reader/readerui"] = { instance = rui }
local stack = {}
package.loaded["ui/uimanager"] = { _window_stack = stack, broadcastEvent = function() end }
package.loaded["device"] = { screen = { getHeight = function() return 1000 end } }

local GZ = dofile("kit/gesture_zones.lua")
local pass, fail = 0, 0
local function eq(a, b, msg)
    if a == b then pass = pass + 1 else fail = fail + 1; print(("FAIL %s: expected %s, got %s"):format(msg, tostring(b), tostring(a))) end
end

-- base: a window that turns a key into an event of its own, as InputContainer does
local answers = {}
local base = {}
function base.handleEvent(w, ev)
    if ev.handler == "onKeyPress" and ev.means then
        return w:handleEvent({ handler = ev.means, args = {} })
    end
    if ev.handler == "onGesture" then
        w:handleEvent({ handler = "onToggleNightMode", args = {} })
        return true
    end
    return answers[ev.handler] or false
end
local popup = {}
function popup:handleEvent(ev) return GZ.overlayEvent(self, ev, base) end
stack[1] = { widget = rui }; stack[2] = { widget = popup }

for _i, h in ipairs{ "onKeyPress", "onKeyRepeat", "onKeyRelease" } do
    eq(popup:handleEvent({ handler = h, args = { {} } }), false, h .. " is not claimed")
end
eq(#reached, 0, "no key reaches the book")

popup:handleEvent({ handler = "onKeyPress", means = "onHold", args = { {} } })
eq(#reached, 0, "nor what an unused key means (Hold)")
answers.onNextPage = true
eq(popup:handleEvent({ handler = "onKeyPress", means = "onNextPage", args = { {} } }), true, "a key the popup uses is claimed")
eq(popup._handling_key, nil, "and the key is over")

popup:handleEvent({ handler = "onIncreaseFlIntensity", args = {} })
eq(reached[1], "onIncreaseFlIntensity", "an action that is no key goes on to the reader")
popup:handleEvent({ handler = "onGesture", args = { { ges = "tap" } } })
eq(reached[2], "onToggleNightMode", "as does what a tap triggers")

-- an error in the window still ends the key
base.handleEvent = function() error("boom") end
eq(pcall(popup.handleEvent, popup, { handler = "onKeyPress", args = { {} } }), false, "an error is not hidden")
eq(popup._handling_key, nil, "and does not leave the popup deaf")

print(pass .. " passed, " .. fail .. " failed")
os.exit(fail == 0 and 0 or 1)
