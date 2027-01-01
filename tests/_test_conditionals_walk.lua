-- [if:] blocks are read in one pass (walkConditionals), with the older
-- innermost-first peeling kept for strings where the order could matter.
-- Whatever the string, the answer must be the one peeling gives.
-- Run: cd into the plugin dir, then `lua tests/_test_conditionals_walk.lua`.
package.loaded["device"] = { getPowerDevice = function() end, isKindle = function() return false end }
package.loaded["datetime"] = { secondsToClockDuration = function() return "" end }
package.loaded["bookends_overlay_widget"] = { BAR_PLACEHOLDER = "\0BAR\0" }
_G.G_reader_settings = setmetatable({}, { __index = function() return function() return false end end })
local Tokens = dofile("bookends_tokens.lua")
local peel, walk, process = Tokens._peelConditionals, Tokens._walkConditionals, Tokens._processConditionals

local checks = 0
local function same(s, state)
    checks = checks + 1
    local want, got = peel(s, state), process(s, state)
    assert(got == want, string.format("%q\n  peeled %q\n  got    %q", s, want, got))
end
local state = { a = "yes", b = "no", n = 7, day = "Sat" }

-- Well-formed blocks take the one pass...
for _i, s in ipairs{ "", "plain", "[if:a]x[/if]", "[if:b]x[else]y[/if] z", "[b]%title[/b] [if:a][c=#f00]x[/c][/if]",
    "[if:a][if:b]1[else]2[/if][else]3[/if]", "[else] outside", "[if:n>5 and (b or a)]x[/if][if:]y[else]z[/if]" } do
    assert(walk(s, state), "not walked: " .. s)
    same(s, state)
end
-- ...and anything where order matters is handed back to be peeled.
for _i, s in ipairs{ "[if:n>[if:day=Sat]5[else]9[/if]]late[/if]", "[if:a]x", "x[/if][if:a]y[/if]",
    "[if:a]1[else]2[else]3[/if]", "[[if:a]if:b]x[/if][/if]", "[if:a", "[i[if:a]f:a]x[/if][/if]" } do
    assert(walk(s, state) == nil, "walked: " .. s)
    same(s, state)
end

-- Hidden branches are not evaluated at all.
local asked = {}
walk("[if:b][if:n>1]x[/if][else][if:a]y[/if][/if]", setmetatable({}, { __index = function(_, k) asked[k] = true return state[k] end }))
assert(asked.a and asked.b and not asked.n, "a hidden branch was evaluated")

math.randomseed(20270101)
local conds = { "a", "b", "not a", "n>5", "n=@n", "a and b", "a or b", "missing", "missing!=1", 'day="Sat"' }
local texts = { "x", "%page", " ", "[b]y[/b]", "\226\150\160", "" }
local function pick(t) return t[math.random(#t)] end
local function block(depth)
    local parts = {}
    for i = 1, math.random(1, 3) do
        if depth > 0 and math.random() < 0.6 then
            parts[i] = "[if:" .. pick(conds) .. "]" .. block(depth - 1)
                .. (math.random() < 0.6 and "[else]" .. block(depth - 1) or "") .. "[/if]"
        else parts[i] = pick(texts) end
    end
    return table.concat(parts)
end
local function random_state()
    return { a = pick{ "yes", "no" }, b = pick{ "x", "" }, n = math.random(0, 10), day = pick{ "Sat", "Sun" } }
end
for _i = 1, 4000 do
    local s = block(4)
    assert(walk(s, state), "not walked: " .. s)
    same(s, random_state())
end
local soup = { "[if:a]", "[if:b]", "[if:n>5]", "[if:n>", "[else]", "[else]", "[/if]", "[/if]", "x", "5", "[", "]", "[i", "f:a]", "[/", "if]", "[el", "se]", "[b]" }
for _i = 1, 20000 do
    local t = {}
    for j = 1, math.random(1, 14) do t[j] = pick(soup) end
    same(table.concat(t), random_state())
end
print(checks .. " passed, 0 failed")
