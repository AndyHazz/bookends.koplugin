-- Tokens.expand asks about some 110 token names a line, every paint. Each
-- question searched the format string again with two patterns built for it,
-- which was most of what painting the overlay cost. The names are read off
-- the string once; the answers must be what the search gave.
-- Run: cd into the plugin dir, then `lua tests/_test_token_names.lua`.
local src = assert(io.open("bookends_tokens.lua")):read("*a")
local body = assert(src:match("\n(    local named = {}\n.-\n    local function needs%(%.%.%.%)\n.-\n    end\n)"),
    "needs() is not built from the names read once")
local build = assert((loadstring or load)("local format_str = ...\n" .. body .. "return needs", "needs"))

local function searched(s, name)
    return (s:find("%%" .. name .. "[^%w_]") or s:match("%%" .. name .. "$")) and true or false
end

local names = { "page", "page_num", "page_num_foo", "title", "a", "time", "session_time", "bar", "x1" }
local lines = { "", "%", "%%", "%page", "%page_num", "%page_num_foo", "%page_num of %title", "%title%page",
    "%%page", "100%page_num", "%time{%H:%M}", "[if:page_num>3]%bar{200}[/if]", "%a%a%time.", "%session_time",
    "page_num", "%x1,%bar", "% title", "%title_", "%titl\195\169", "caf\195\169%title\226\128\166" }
local checks = 0
for _i, s in ipairs(lines) do
    local needs = build(s)
    for _j, n in ipairs(names) do
        checks = checks + 1
        assert(needs(n) == searched(s, n), string.format("%q in %q: %s", n, s, tostring(needs(n))))
    end
    assert(needs("title", "bar") == (searched(s, "title") or searched(s, "bar")))
end
print(checks .. " passed, 0 failed")
