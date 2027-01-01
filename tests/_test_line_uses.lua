-- anyActiveLineUses decides whether a clock, battery or Wi-Fi change needs a
-- repaint. It reads the names off each line; the answers must be those of the
-- search per name it replaced.
-- Run: cd into the plugin dir, then `lua tests/_test_line_uses.lua`.
local src = assert(io.open("main.lua")):read("*a")
local body = assert(src:match("\n(function Bookends:anyActiveLineUses%(.-\nend\n)"))
local Bookends = {}
assert((loadstring or load)("local Bookends = ...\n" .. body))(Bookends)

local function searched(line, names)
    for _i, name in ipairs(names) do
        if line:find("%%" .. name .. "[^%w_]") or line:match("%%" .. name .. "$") then return true end
    end
    for cond in line:gmatch("%[if:([^%]]+)%]") do
        for _i, name in ipairs(names) do
            if (" " .. cond .. " "):find("[^%w_]" .. name .. "[^%w_]") then return true end
        end
    end
    return false
end
local function uses(line, names, enabled, active)
    return Bookends.anyActiveLineUses({
        enabled = enabled ~= false, POSITIONS = { { key = "tl" } }, positions = { tl = { lines = { "", line } } },
        isPositionActive = function() return active ~= false end,
    }, names)
end
local checks = 0
local sets = { { "light", "warmth" }, { "time", "time_12h" }, { "batt" }, { "wifi", "connected" }, { "plugin_content" } }
for _i, line in ipairs{ "", "%time", "%time_12h", "%time_left", "x%batt%", "%light_pct", "[if:light=on]L[/if]", "[if:light_pct>5]L[/if]",
    "[if:warmth_pct>1 and warmth]W[/if]", "[if:not (batt<20)]b[/if]", "[if:x=@batt]b[/if]", "time batt", "[if:batt", "%plugin_content{a}",
    "%%wifi", "[if:connected=yes]%title[/if]", "%datetime{%H:%M}" } do
    for _j, names in ipairs(sets) do
        checks = checks + 1
        assert(uses(line, names) == searched(line, names), line .. " / " .. names[1])
    end
end
assert(uses("%time", sets[2], false) == false and uses("%time", sets[2], true, false) == false)
print(checks + 1 .. " passed, 0 failed")
