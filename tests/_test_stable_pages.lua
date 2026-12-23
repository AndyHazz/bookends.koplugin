-- Stable page numbers (KOReader's pagemap / "reference pages") must give the
-- same numbers to a token, its [if:] condition and its depth variants.
--
-- Before this, with stable pages on:
--   * [if:page_num / page_count / pages_left] counted screen pages while the
--     tokens of the same name showed stable pages, so
--     [if:pages_left<10]... %pages_left ...[/if] fired at the wrong time.
--   * %chap_read_N / %chap_pages_N / %chap_pages_left_N counted screen pages
--     while %chap_read / %chap_pages / %chap_pages_left counted stable ones,
--     and %chap_pages_left_N ignored "include current page in pages left".
--   * chap_time_left (#134) is covered in _test_time_left_conditionals.lua.
--
-- The fake book: 500 screen pages, three screens per printed page, so screen
-- page p is on stable page ceil(p/3) and the book has 167 stable pages.
-- TOC: Part 1 (p1) > Ch 1 (p31), Part 2 (p100) > Ch 2 (p200).
-- The fake ReaderToc copies KOReader's own pagemap formulas
-- (readertoc.lua getChapterPagesDone / getChapterPageCount /
-- getChapterPagesLeft), which is what the flat tokens call.
--
-- Usage: lua tests/_test_stable_pages.lua

package.loaded["device"] = {
    getPowerDevice = function() return nil end,
    isKindle = function() return false end,
    hasNaturalLight = function() return false end,
    home_dir = "/",
}
-- secondsToHour echoes its epoch (and the clock setting) so the ETA tests
-- can see which moment reached KOReader's default clock formatter.
package.loaded["datetime"] = {
    secondsToClockDuration = function() return "" end,
    secondsToHour = function(epoch, twelve) return (twelve and "12h@" or "24h@") .. epoch end,
}
package.loaded["bookends_overlay_widget"] = { BAR_PLACEHOLDER = "\x00BAR\x00" }
package.loaded["bookends_i18n"] = { gettext = function(str) return str end }
_G.G_reader_settings = setmetatable({}, {
    __index = function() return function() return false end end,
})

local Tokens = dofile("bookends_tokens.lua")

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

local SCREENS, PER = 500, 3
local STABLE_COUNT = math.ceil(SCREENS / PER)               -- 167
local function idxOf(p) return math.ceil(p / PER) end
local function labelPn(i) return PER * i - (PER - 1) end    -- first screen of stable page i

local TOC = {
    { page = 1,   depth = 1, title = "Part 1" },
    { page = 31,  depth = 2, title = "Ch 1" },
    { page = 100, depth = 1, title = "Part 2" },
    { page = 200, depth = 2, title = "Ch 2" },
}

local function readerAt(pageno, stable_on)
    local ui = {}
    local function prevChapter(p)
        local best
        for _i, e in ipairs(TOC) do if e.page < p then best = e.page end end
        return best
    end
    local function nextChapter(p)
        for _i, e in ipairs(TOC) do if e.page > p then return e.page end end
    end
    local function isStart(p)
        for _i, e in ipairs(TOC) do if e.page == p then return true end end
        return false
    end
    local function wants() return stable_on end

    local toc = { toc = TOC }
    function toc:isChapterStart(p) return isStart(p) end
    function toc:getPreviousChapter(p) return prevChapter(p) end
    function toc:getNextChapter(p) return nextChapter(p) end
    function toc:getMaxDepth() return 2 end
    function toc:getTocTitleByPage(p)
        local t = ""
        for _i, e in ipairs(TOC) do if e.page <= p then t = e.title end end
        return t
    end
    -- KOReader readertoc.lua, verbatim in shape.
    function toc:getPagePagemapIndex(p)
        if p then
            local i = idxOf(p)
            return i, labelPn(i) == p
        end
    end
    function toc:getPreviousChapterPagemapIndex(p)
        local chapter_pn = self:isChapterStart(p) and p or self:getPreviousChapter(p)
        return self:getPagePagemapIndex(chapter_pn) or 1
    end
    function toc:getNextChapterPagemapIndex(p)
        local chapter_pn = self:getNextChapter(p)
        if chapter_pn then return self:getPagePagemapIndex(chapter_pn) end
        return ui.pagemap:getPageLabelProps()
    end
    function toc:getChapterPageCount(p)
        if wants() then
            local prev_idx = self:getPreviousChapterPagemapIndex(p)
            local next_idx, starts_new = self:getNextChapterPagemapIndex(p)
            if prev_idx and next_idx then
                return next_idx - prev_idx + (starts_new and 0 or 1)
            end
        end
        local nxt = self:getNextChapter(p) or SCREENS + 1
        local prev = self:isChapterStart(p) and p or self:getPreviousChapter(p) or 1
        return nxt - prev
    end
    function toc:getChapterPagesDone(p)
        if self:isChapterStart(p) then return 0 end
        if wants() then
            local page_idx = self:getPagePagemapIndex(p)
            local prev_idx = self:getPreviousChapterPagemapIndex(p)
            if page_idx and prev_idx then return page_idx - prev_idx end
        end
        local prev = self:getPreviousChapter(p)
        return prev and (p - prev)
    end
    function toc:getChapterPagesLeft(p, screen_pages)
        if not screen_pages and wants() then
            local page_idx = self:getPagePagemapIndex(p)
            local next_idx, starts_new = self:getNextChapterPagemapIndex(p)
            if page_idx and next_idx then
                return next_idx - page_idx - (starts_new and 1 or 0)
            end
        end
        local nxt = self:getNextChapter(p)
        return nxt and (nxt - p - 1)
    end

    ui.toc = toc
    ui.pagemap = {
        wantsPageLabels = function() return stable_on end,
        getCurrentPageLabel = function()
            local i = idxOf(pageno)
            return tostring(i), i, STABLE_COUNT
        end,
        getPageLabelProps = function() return STABLE_COUNT, labelPn(STABLE_COUNT) end,
    }
    ui.document = {
        file              = "/library/book.epub",
        getProps          = function() return {} end,
        getCurrentPage    = function() return pageno end,
        hasHiddenFlows    = function() return false end,
        getPageCount      = function() return SCREENS end,
        getTotalPagesLeft = function() return SCREENS - pageno end,
    }
    -- getTimeForPages echoes the page count it was given, so a test can
    -- see which count reached it.
    ui.statistics = { avg_time = 30, getTimeForPages = function(_self, n) return "t" .. n end }
    ui.view = { state = { page = pageno } }
    return ui
end

local function expand(fmt, pageno, stable_on)
    return Tokens.expand(fmt, readerAt(pageno, stable_on), pageno, 5, false, 2, nil)
end

-- ============================================================================
-- Page conditions follow the page tokens
-- ============================================================================

test("page tokens show stable pages (unchanged)", function()
    eq(expand("%page_num/%page_count/%pages_left", 50, true), "17/167/150")
end)

test("[if:page_num / page_count / pages_left] match the tokens", function()
    eq(expand("[if:page_num=17]Y[else]N[/if]", 50, true), "Y")
    eq(expand("[if:page_count=167]Y[else]N[/if]", 50, true), "Y")
    eq(expand("[if:pages_left=150]Y[else]N[/if]", 50, true), "Y")
    eq(expand("[if:pages_left=@pages_left]Y[/if]", 50, true), "Y")
end)

test("last-page test holds on every screen of the final stable page", function()
    local LAST = "[if:page_num=@page_count]last[else]-[/if]"
    -- Stable page 167 covers screens 499 and 500 (and would cover 501).
    eq(expand(LAST, 500, true), "last")
    eq(expand(LAST, 499, true), "last")
    eq(expand(LAST, 498, true), "-")
end)

test("page conditions without stable pages still use screen pages", function()
    eq(expand("[if:page_num=50]Y[else]N[/if]", 50, false), "Y")
    eq(expand("[if:pages_left=450]Y[else]N[/if]", 50, false), "Y")
    eq(expand("[if:page_num=@page_count]last[else]-[/if]", 500, false), "last")
    eq(expand("[if:page_num=@page_count]last[else]-[/if]", 499, false), "-")
end)

test("book_pct stays on screen pages in both token and condition", function()
    eq(expand("%book_pct", 50, true), "10%")
    eq(expand("[if:book_pct=10]Y[else]N[/if]", 50, true), "Y")
end)

-- ============================================================================
-- Depth tokens follow the flat chapter tokens
-- ============================================================================

local FLAT  = "%chap_read/%chap_pages/%chap_pages_left"
local DEEP  = "%chap_read_2/%chap_pages_2/%chap_pages_left_2"
local SHALL = "%chap_read_1/%chap_pages_1/%chap_pages_left_1"

test("deepest-level depth tokens equal the flat tokens with stable pages", function()
    for _i, p in ipairs({ 31, 32, 50, 99, 100, 101, 150, 200, 250, 500 }) do
        eq(expand(DEEP, p, true), expand(FLAT, p, true), "page " .. p)
    end
end)

test("deepest-level depth tokens equal the flat tokens without stable pages", function()
    for _i, p in ipairs({ 31, 32, 50, 99, 100, 101, 150, 200, 250, 500 }) do
        eq(expand(DEEP, p, false), expand(FLAT, p, false), "page " .. p)
    end
end)

test("a shallower level counts its own range in stable pages", function()
    -- Screen 50 is in Part 1 (screens 1-99 = stable 1-33): page 17 of 33,
    -- 16 left after this one. In screen pages it would be 50 of 99.
    eq(expand(SHALL, 50, true), "17/33/16")
    eq(expand(SHALL, 50, false), "50/99/49")
end)

test("depth pct stays on screen pages, like %chap_pct", function()
    eq(expand("%chap_pct_2", 50, true), expand("%chap_pct_2", 50, false))
    eq(expand("%chap_pct_2", 50, true), expand("%chap_pct", 50, true))
end)

test("depth pages-left honours include-current-page like the flat token", function()
    Tokens.pages_left_includes_current = true
    local ok, err = pcall(function()
        eq(expand("%chap_pages_left_2", 50, true), expand("%chap_pages_left", 50, true), "stable")
        eq(expand("%chap_pages_left_2", 50, false), expand("%chap_pages_left", 50, false), "screen")
    end)
    Tokens.pages_left_includes_current = false
    assert(ok, err)
end)

test("depth time-left counts screen pages, not stable ones (#134)", function()
    -- Screen 50 in Ch 1 (screens 31-99): 49 screen pages left, 16 stable.
    eq(expand("%chap_time_left", 50, true), "t49")
    eq(expand("%chap_time_left_2", 50, true), "t49")
    eq(expand("%chap_time_left_1", 50, true), "t49")
end)

-- ============================================================================
-- %chap_time_left_N_eta without a {spec}
-- ============================================================================
-- The depth pattern required a brace, so the bare form fell through to the
-- %chap_time_left_N pass and rendered the duration followed by "_eta".

-- Freeze the clock so two expands cannot straddle a second.
local function frozen(fn)
    local real_time = os.time
    local NOW = real_time()
    os.time = function(t) if t then return real_time(t) end return NOW end -- luacheck: ignore
    local ok, err = pcall(fn, NOW)
    os.time = real_time -- luacheck: ignore
    assert(ok, err)
end

test("bare %chap_time_left_N_eta uses the default clock format", function()
    frozen(function(NOW)
        -- Screen 50 in Ch 1: 49 screen pages left x 30 s.
        eq(expand("%chap_time_left_2_eta", 50, true), "24h@" .. (NOW + 49 * 30))
        -- Depth 1 at screen 150 is Part 2 (screens 100-500): 350 pages left.
        eq(expand("%chap_time_left_1_eta", 150, true), "24h@" .. (NOW + 350 * 30))
    end)
end)

test("bare depth eta matches the bare flat eta at the deepest level", function()
    frozen(function()
        local flat = expand("%chap_time_left_eta", 50, true)
        assert(flat:match("^24h@%d+$"), "flat eta: " .. flat)
        eq(expand("%chap_time_left_2_eta", 50, true), flat)
    end)
end)

test("bare depth eta leaves surrounding text alone", function()
    frozen(function(NOW)
        local e = "24h@" .. (NOW + 49 * 30)
        eq(expand("done by %chap_time_left_2_eta.", 50, true), "done by " .. e .. ".")
        eq(expand("%chap_time_left_2_eta (%chap_time_left_2)", 50, true), e .. " (t49)")
    end)
end)

test("braced depth eta still takes its strftime spec", function()
    frozen(function(NOW)
        eq(expand("%chap_time_left_2_eta{%Y}", 50, true), os.date("%Y", NOW + 49 * 30))
    end)
end)

test("bare depth eta is empty, and hides the line, without statistics", function()
    local ui = readerAt(50, true)
    ui.statistics = nil
    local r, is_empty = Tokens.expand("%chap_time_left_2_eta", ui, 50, 5, false, 2, nil)
    eq(r, "")
    eq(is_empty, true)
end)

test("bare depth eta previews as the eta placeholder", function()
    local flat = Tokens.expandPreview("%chap_time_left_eta", { view = {} }, nil, nil, 2, nil)
    eq(Tokens.expandPreview("%chap_time_left_1_eta", { view = {} }, nil, nil, 2, nil), flat)
end)

io.write(string.format("\n%d passed, %d failed\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
