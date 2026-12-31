-- The "Author name formatting" setting (#141): how every author token shows a
-- name. The parser is bookshelf's (bookends_author_name, a byte-identical copy
-- with tests of its own there); this covers what Bookends does with it.
-- Usage: cd into the plugin dir, then `lua tests/_test_author_format.lua`.
local src = assert(io.open("tests/_test_metadata_tokens.lua")):read("a")
-- That file's KOReader stubs and mkUI, without its tests.
local setup = src:sub(1, src:find("\ntest(", 1, true))
local chunk = assert((loadstring or load)(setup .. "\nreturn Tokens, mkUI, eq"))
local Tokens, mkUI, eq = chunk()

local pass, fail = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then pass = pass + 1
    else fail = fail + 1; io.stderr:write("FAIL  " .. name .. "\n  " .. tostring(err) .. "\n") end
    Tokens.author_format = "auto"
end
local function show(fmt, authors)
    local ui = mkUI{ doc_props = { authors = authors, display_title = "It" } }
    return (Tokens.expand(fmt, ui, 0, 0, false, 2, nil))
end

test("auto leaves a name as the book stores it", function()
    eq(Tokens.author_format, "auto")
    eq(show("%author", "King, Stephen"), "King, Stephen")
    eq(show("%author", "Stephen King"), "Stephen King")
end)

test("First Last and Last, First turn a name either way", function()
    Tokens.author_format = "first_last"
    eq(show("%author", "King, Stephen"), "Stephen King")
    eq(show("%author", "Stephen King"), "Stephen King")
    eq(show("%author", "Le Guin, Ursula K."), "Ursula K. Le Guin")
    eq(show("%author", "Homer"), "Homer")
    Tokens.author_format = "last_first"
    eq(show("%author", "Stephen King"), "King, Stephen")
    eq(show("%author", "Jan van der Berg"), "van der Berg, Jan")
end)

test("every author token follows it", function()
    Tokens.author_format = "first_last"
    local three = "Preston, Douglas\nChild, Lincoln\nKing, Stephen"
    eq(show("%authors", three), "Douglas Preston, Lincoln Child, Stephen King")
    eq(show("%authors_short", three), "Douglas Preston, Lincoln Child, et al.")
    eq(show("%authors_short", "Gaiman, Neil\nPratchett, Terry"), "Neil Gaiman and Terry Pratchett")
    eq(show("%author_2 / %author_3", three), "Lincoln Child / Stephen King")
    eq(show("%author_count", three), "3")
    eq(show("%quote_source", "King, Stephen"), "It, Stephen King")
end)

test("a condition sees the name on screen", function()
    Tokens.author_format = "first_last"
    eq(show('[if:author="Stephen King"]yes[else]no[/if]', "King, Stephen"), "yes")
    eq(show("[if:authors>1]many[else]one[/if]", "King, Stephen\nStraub, Peter"), "many")
end)

-- The parser alone answers with the first name of several.
test("several authors stored as one name all stay", function()
    Tokens.author_format = "first_last"
    eq(show("%author", "King, Stephen & Straub, Peter"), "Stephen King & Peter Straub")
    eq(show("%author", "King, Stephen; Straub, Peter"), "Stephen King; Peter Straub")
    eq(show("%author", "Stephen King and Peter Straub"), "Stephen King and Peter Straub")
    Tokens.author_format = "last_first"
    eq(show("%author", "Stephen King & Peter Straub"), "King, Stephen & Straub, Peter")
end)

-- The parser alone takes "Jr." for a first name.
test("Jr. and the like stay at the end", function()
    Tokens.author_format = "first_last"
    eq(show("%author", "Martin Luther King, Jr."), "Martin Luther King, Jr.")
    eq(show("%author", "King, Martin Luther, Jr."), "Martin Luther King, Jr.")
    eq(show("%author", "Smith, John, III"), "John Smith, III")
    Tokens.author_format = "last_first"
    eq(show("%author", "Martin Luther King, Jr."), "King, Martin Luther, Jr.")
end)

test("no author stays empty", function()
    Tokens.author_format = "first_last"
    eq(show("%author", ""), "")
    eq(show("[if:author]yes[else]no[/if]", ""), "no")
end)

io.write(string.format("\n%d passed, %d failed\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
