-- Dev-box tests: a preset file that still carries the old top-level
-- bar_colors / tick_height_pct / tick_width_multiplier has them moved onto its
-- bars whenever it is read, not only by the one-off startup migration.
-- Usage: lua tests/_test_preset_legacy_bar_colours.lua

local PresetManager = dofile("preset_manager.lua")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end
local function eq(actual, expected, msg)
    if actual ~= expected then
        error((msg or "")
            .. " expected=" .. string.format("%q", tostring(expected))
            .. " got=" .. string.format("%q", tostring(actual)), 2)
    end
end

test("old top-level colours reach every enabled bar", function()
    local data = PresetManager.validatePreset({
        name = "Old",
        bar_colors = { bg = 242, tick = 76 },
        tick_height_pct = 70,
        tick_width_multiplier = 1,
        progress_bars = {
            { enabled = true, style = "metro" },
            { enabled = false, style = "solid" },
        },
    })
    assert(data, "preset should validate")
    local c = data.progress_bars[1].colors
    assert(c, "enabled bar should gain a colors table")
    eq(c.bg, 242); eq(c.tick, 76)
    eq(c.tick_height_pct, 70); eq(c.tick_width_multiplier, 1)
    eq(data.progress_bars[2].colors, nil, "disabled bar is left alone")
    eq(data.bar_colors, nil); eq(data.tick_height_pct, nil); eq(data.tick_width_multiplier, nil)
end)

test("a bar's own colour wins over the old top-level one", function()
    local data = PresetManager.validatePreset({
        bar_colors = { bg = 242, tick = 76 },
        progress_bars = { { enabled = true, colors = { bg = 10 } } },
    })
    eq(data.progress_bars[1].colors.bg, 10)
    eq(data.progress_bars[1].colors.tick, 76)
end)

test("a preset without the old keys is untouched", function()
    local bar = { enabled = true, style = "solid" }
    local data = PresetManager.validatePreset({ name = "New", progress_bars = { bar } })
    eq(data.progress_bars[1].colors, nil)
end)

test("validating twice changes nothing more", function()
    local data = PresetManager.validatePreset({
        tick_height_pct = 70,
        progress_bars = { { enabled = true } },
    })
    data = PresetManager.validatePreset(data)
    eq(data.progress_bars[1].colors.tick_height_pct, 70)
    eq(data.tick_height_pct, nil)
end)

test("a wrongly typed old key is still rejected", function()
    local data, err = PresetManager.validatePreset({ bar_colors = "red" })
    eq(data, nil)
    assert(err and err:find("bar_colors", 1, true), "error should name the field")
end)

test("a bar whose colors is not a table is refused, not raised on", function()
    local ok, data, err = pcall(PresetManager.validatePreset, {
        bar_colors = { tick = 76 },
        progress_bars = { { enabled = true, colors = "red" } },
    })
    assert(ok, "validatePreset must not raise")
    eq(data, nil)
    assert(err and err:find("colors", 1, true), "error should name the field")
end)

test("junk in the bar list is skipped", function()
    local data = PresetManager.validatePreset({
        bar_colors = { tick = 76 },
        progress_bars = { "nope", { enabled = true } },
    })
    assert(data, "preset should validate")
    eq(data.progress_bars[2].colors.tick, 76)
end)

io.write(string.format("\n%d passed, %d failed\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
