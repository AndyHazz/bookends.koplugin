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
print("1 passed, 0 failed")
