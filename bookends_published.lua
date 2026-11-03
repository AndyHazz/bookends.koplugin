-- bookends_published.lua
-- %published: the open book's publication year, from the best source it has.
-- Same order bookshelf uses (its lib/bookshelf_published), so the token reads
-- the same year in both plugins:
--
--   1. a date the reader set in bookshelf (book menu > Publication date)
--   2. calibre's pubdate (metadata.calibre, as %calibre{pubdate} reads it)
--   3. a date bookshelf already stored: an OPDS catalogue's, kept at download
--      (calibre-web serves the file as it was added, so the file has none),
--      or the one bookshelf read out of the file
--   4. the file itself (bookends_pubdate, vendored from bookshelf): EPUB
--      dc:date, FB2, ComicInfo.xml, MOBI/AZW3 EXTH 106; PDF CreationDate from
--      the open document, so a PDF is never opened a second time
--
-- Bookshelf's Hardcover year is left out: bookends has no Hardcover client.
--
-- Nothing here runs unless a template names %published. One lookup per book
-- per document open (forget() on open and close), so a date corrected in
-- bookshelf shows the next time the book is opened.

local Pubdate = require("bookends_pubdate")

local M = {}

-- Bookshelf's marker for a date the reader set (its USER_MTIME).
local USER_MTIME = -1

local _cache = {}   -- fp -> "YYYY" or "" (looked, nothing)

-- bookshelfRow(fp) -> { pd = date|"", pdm = number|nil } | nil
-- Read-only look at bookshelf's book facts database, when bookshelf is (or
-- was) installed. A seam for the tests.
function M._bookshelfRow(fp)
    local ok_ds, DataStorage = pcall(require, "datastorage")
    local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok_ds and ok_lfs) then return nil end
    local path = DataStorage:getSettingsDir() .. "/bookshelf/book_facts.sqlite3"
    if lfs.attributes(path, "mode") ~= "file" then return nil end
    local ok_sq, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not ok_sq then return nil end
    local row
    pcall(function()
        local db = SQ3.open(path, "ro")
        local ok = pcall(function()
            -- The pubdate columns came with bookshelf 6.3; an older database
            -- has none, and the prepare fails into the pcall.
            local st = db:prepare("SELECT pubdate, pubdate_mtime FROM book_facts WHERE fp=?")
            local r = st:reset():bind(fp):step()
            if r and r[1] ~= nil then
                row = { pd = tostring(r[1]), pdm = tonumber(r[2]) }
            end
            st:close()
        end)
        db:close()
        return ok
    end)
    return row
end

-- calibreYear(fp) -> "YYYY" | nil
function M._calibreYear(fp)
    local ok, CalibreMeta = pcall(require, "calibre_metadata")
    if not ok then return nil end
    local fields = CalibreMeta.fieldsFor(fp, true)
    return fields and Pubdate.year(fields.pubdate) or nil
end

-- fileDate(doc) -> date | nil
function M._fileDate(doc)
    local fp = doc.file
    if type(fp) == "string" and fp:lower():match("%.pdf$") then
        local ok, props = pcall(doc.getProps, doc)
        return ok and Pubdate.fromPdfInfo(props) or nil
    end
    return Pubdate.read(fp)
end

local function lookup(doc)
    local fp = doc.file
    local row = M._bookshelfRow(fp)
    if row and row.pdm == USER_MTIME and row.pd ~= "" then
        return Pubdate.year(row.pd)
    end
    local cal = M._calibreYear(fp)
    if cal then return cal end
    if row and row.pdm ~= USER_MTIME and row.pd ~= "" then
        return Pubdate.year(row.pd)
    end
    return Pubdate.year(M._fileDate(doc))
end

-- forDocument(doc) -> "YYYY" | ""
function M.forDocument(doc)
    local fp = doc and doc.file
    if type(fp) ~= "string" or fp == "" then return "" end
    local hit = _cache[fp]
    if hit == nil then
        local ok, year = pcall(lookup, doc)
        hit = ok and year or ""
        _cache[fp] = hit
    end
    return hit
end

function M.forget()
    _cache = {}
end

return M
