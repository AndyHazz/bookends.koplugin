-- The vendored kit (kit/, bookshelf's popup kit) must match bookshelf's
-- lib/ after tools/sync_kit.sh's mechanical require rewrite, and every shim
-- must exist. Without a bookshelf checkout beside this repo the script
-- reports SKIP and this passes (contributors clone one repo).
--
-- Usage: lua tests/_test_kit_sync.lua
local p = io.popen("sh tools/sync_kit.sh --check 2>&1; echo \"rc=$?\"")
local out = p:read("*a"); p:close()
local rc = tonumber(out:match("rc=(%d+)%s*$"))
if rc ~= 0 then
    io.stderr:write("FAIL  kit/ has drifted from bookshelf or a shim is missing\n" .. out)
    print("0 passed, 1 failed")
    os.exit(1)
end

-- Every module the kit requires is here. Most are required inside a function,
-- so one bookshelf has newly started to use loads fine and then crashes on the
-- tap that reaches it (closing any page dialog, kit/anti_ghost). This needs no
-- bookshelf checkout.
local missing = {}
local ls = io.popen("ls kit/*.lua")
for path in ls:lines() do
    local f = assert(io.open(path)); local src = f:read("*a"); f:close()
    for name in src:gmatch('require%("kit/([%w_]+)"%)') do
        local m = io.open("kit/" .. name .. ".lua")
        if m then m:close() else missing[#missing + 1] = path .. " requires kit/" .. name end
    end
    if not path:find("gesture_zones", 1, true) and src:find('require%("lib/bookshelf_') then
        missing[#missing + 1] = path .. " still requires a bookshelf module"
    end
end
ls:close()
if #missing > 0 then
    io.stderr:write("FAIL  " .. table.concat(missing, "\nFAIL  ") .. "\n")
    print("1 passed, 1 failed")
    os.exit(1)
end
print("2 passed, 0 failed")
