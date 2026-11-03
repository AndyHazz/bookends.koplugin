-- %published (bookends_published): source order, the PDF path, the per-open
-- cache, and that nothing is looked up unless a template names the token.
-- The file parsers are bookshelf's, vendored byte-identically
-- (bookends_pubdate.lua), and tested in bookshelf's tests/_test_pubdate.lua.
--
-- Usage: lua tests/_test_published.lua

package.loaded["device"] = {
    getPowerDevice = function() return nil end,
    isKindle = function() return false end,
    hasNaturalLight = function() return false end,
    home_dir = "/",
}
package.loaded["datetime"] = { secondsToClockDuration = function() return "" end }
package.loaded["bookends_overlay_widget"] = {
    BAR_PLACEHOLDER = "\xEF\xBF\xBC", SPACER_PLACEHOLDER = "\xEF\xBF\xB9",
}
package.loaded["bookends_i18n"] = { gettext = function(str) return str end }
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(_path, what)
        if what == "modification" then return 1710000000 end
        if what == "size" then return 2048 end
        return { modification = 1710000000, size = 2048, mode = "file" }
    end,
}
package.loaded["readhistory"] = {
    hist = { { file = "/library/dune.epub", time = 1720000000 } },
}
package.loaded["readcollection"] = {
    coll = { favorites = { ["/library/dune.epub"] = true } },
}
_G.G_reader_settings = setmetatable({}, {
    __index = function() return function() return false end end,
    readSetting = function() return "classic" end,
    isTrue = function() return false end,
})

local Tokens = dofile("bookends_tokens.lua")

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
end
local function eq(a, e, msg)
    if a ~= e then
        error((msg or "") .. " expected=" .. string.format("%q", tostring(e))
              .. " got=" .. string.format("%q", tostring(a)), 2)
    end
end

local function mkUI(overrides)
    overrides = overrides or {}
    local ui = {
        document = {
            file = "/library/dune.epub",
            getCurrentPage = function() return 100 end,
            hasHiddenFlows = function() return false end,
            getPageCount = function() return 500 end,
            getTotalPagesLeft = function() return 400 end,
            getProps = function()
                return {
                    title = "Dune",
                    authors = "Frank Herbert\nBrian Herbert\nKevin Anderson",
                    description = "A desert planet and a great deal of spice.",
                }
            end,
        },
        doc_settings = {
            readSetting = function(_self, key)
                if key == "summary" then
                    return { status = "complete", rating = 4 }
                end
                return nil
            end,
        },
        annotation = {
            annotations = {
                { text = "The spice must flow.", drawer = "lighten" },
                { text = "Fear is the mind-killer.", drawer = "lighten" },
            },
            getNumberOfHighlightsAndNotes = function() return 2, 0 end,
            getNumberOfAnnotations = function() return 2 end,
        },
        toc = {
            toc = { { page = 1, title = "One", depth = 1 } },
            getPreviousChapter = function() return 1 end,
            isChapterStart = function() return false end,
            getNextChapter = function() return 200 end,
            getChapterPagesLeft = function() return 100 end,
            getChapterPagesDone = function() return 50 end,
            getChapterPageCount = function() return 150 end,
            getTocTitleByPage = function() return "One" end,
            getMaxDepth = function() return 1 end,
            getTocTicks = function() return { [1] = { 1, 200 } } end,
        },
        view = { state = { page = 100 } },
        statistics = { avg_time = 30 },
    }
    for k, v in pairs(overrides) do ui[k] = v end
    return ui
end

local function ex(fmt, ui) return Tokens.expand(fmt, ui or mkUI(), 0, 0, false, 2, nil) end

local Published = require("bookends_published")
local Pubdate = require("bookends_pubdate")

local calls
local function sources(row, cal, file)
    calls = { row = 0, cal = 0, file = 0 }
    Published.forget()
    Published._bookshelfRow = function() calls.row = calls.row + 1 return row end
    Published._calibreYear = function() calls.cal = calls.cal + 1 return cal end
    Published._fileDate = function() calls.file = calls.file + 1 return file end
end

test("the file's date when nothing else has one", function()
    sources(nil, nil, "1965-08-01")
    eq(ex("%published"), "1965")
end)

test("calibre wins over the file", function()
    sources(nil, "1966", "1965-08-01")
    eq(ex("%published"), "1966")
end)

test("a date set in bookshelf wins over calibre", function()
    sources({ pd = "1959-03", pdm = -1 }, "1966", "1965")
    eq(ex("%published"), "1959")
end)

test("a date bookshelf stored (OPDS, file) comes after calibre, before the file", function()
    sources({ pd = "1970", pdm = 1700000000 }, "1966", "1965")
    eq(ex("%published"), "1966")
    sources({ pd = "1970", pdm = 1700000000 }, nil, "1965")
    eq(ex("%published"), "1970")
end)

test("bookshelf's 'looked, found none' still lets bookends read the file", function()
    sources({ pd = "", pdm = 1700000000 }, nil, "1965")
    eq(ex("%published"), "1965")
end)

test("no date anywhere: empty, and the line auto-hides like any empty token", function()
    sources(nil, nil, nil)
    eq(ex("%published"), "")
end)

test("looked up once per open, again after forget()", function()
    sources(nil, nil, "1965")
    ex("%published"); ex("%published"); ex("Year %published")
    eq(calls.file, 1, "one file read")
    Published.forget()
    ex("%published")
    eq(calls.file, 2, "read again after forget")
end)

test("not looked up when no template names it", function()
    sources(nil, nil, "1965")
    ex("%title %added %page_num")
    eq(calls.row + calls.cal + calls.file, 0, "no lookups")
end)

test("[if:published] sees the year", function()
    sources(nil, nil, "1965")
    eq(ex("[if:published]Y[/if]"), "Y")
    eq(ex("[if:published<1970]old[/if]"), "old")
    sources(nil, nil, nil)
    eq(ex("[if:not published]none[/if]"), "none")
end)

test("a PDF's date comes from the open document, not a second open", function()
    package.loaded["bookends_published"] = nil
    local P = dofile("bookends_published.lua")
    P._bookshelfRow = function() return nil end
    P._calibreYear = function() return nil end
    local doc = {
        file = "/library/paper.PDF",
        getProps = function() return { creationDate = "D:20100504120000Z" } end,
    }
    eq(P.forDocument(doc), "2010")
end)

test("vendored parser sanity: calibre's 0101 means no date", function()
    eq(Pubdate.parseDate("0101-01-01T00:00:00+00:00"), nil)
    eq(Pubdate.year(Pubdate.parseDate("1 Jan 1869")), "1869")
end)

print(pass .. " passed, " .. fail .. " failed")
os.exit(fail == 0 and 0 or 1)
