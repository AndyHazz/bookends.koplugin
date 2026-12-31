-- bookshelf_author_name.lua
-- Extracts surname / given name from an author string. Handles the
-- three main Calibre conventions:
--   "Forename Surname"          -> surname = last word
--   "Surname, Forename"         -> surname = part before the comma
--   "Author1 & Author2"         -> uses Author1 only
--                                  (separators: " & ", " and ", ";",
--                                  newline); formatted() shows them all
--   "Forename Surname, Jr."     -> the suffix is neither name
--   "Dorling Kindersley, Inc."  -> a company, kept whole
-- Compound surnames with particles ("Le Guin", "van der Berg",
-- "de la Cruz", "Nikki St. Crowe") are kept whole when the preceding
-- word is a known particle. Used as a fallback only -- when Calibre
-- author_sort metadata is available we read that directly (see
-- cachedSurname in bookshelf_sort_engine.lua); this parser only runs
-- on non-Calibre libraries OR when KOReader's calibre.koplugin sync
-- has stripped author_sort from the device-side metadata (which it
-- currently does as of 2026.03 -- see GitHub issue #43).

local AuthorName = {}

-- Words that bind to the next word as part of the surname. All lowercase
-- (comparison lowercases input). Periods are literal -- "St." matches
-- exactly, "St" without period matches separately.
local PARTICLES = {
    -- Romance / Germanic / Slavic
    le  = true, la  = true, de  = true, del = true, di  = true,
    da  = true, du  = true, of  = true,
    van = true, von = true, der = true, den = true,
    ten = true, ter = true, dos = true, das = true,
    -- Religious / English (Saint)
    st  = true, ["st."] = true, saint = true,
    -- Arabic
    el  = true, al  = true, bin = true, ibn  = true,
}

-- What can follow a name without being part of it, lowercase, no periods.
local SUFFIXES = {
    jr = true, sr = true, junior = true, iii = true,
    ["p\xC3\xA8re"] = true, fils = true,  -- Dumas, father and son
    phd = true, md = true, esq = true, edd = true, psyd = true,
    dphil = true, mba = true, msc = true, bsc = true,
}
-- These are also names or initials ("Pere" is Catalan for Peter, "van der
-- Berg, M.A."), so they count only after a full "Surname, Forename, ".
local LATE_SUFFIXES = {
    pere = true, v = true, ma = true, ba = true, jd = true, rn = true,
    dds = true, dvm = true, cpa = true, sj = true, mbe = true, obe = true,
    cbe = true,
}
-- Words that end a company's name, which is never turned round.
local COMPANY = {
    inc = true, incorporated = true, ltd = true, limited = true, llc = true,
    llp = true, plc = true, corp = true, corporation = true, company = true,
    pty = true, gmbh = true, kg = true,
}

local function trim(s)
    return (s:match("^%s*(.-)%s*$"))
end

local function bare(word)
    return (word:lower():gsub("%.", ""))
end

local function isSuffix(word)
    -- Numerals only in capitals and without periods: "Ii" and "Vi" are
    -- names, "I.V." is initials.
    return SUFFIXES[bare(word)] == true or word:match("^[IVX][IVX]+%.?$") ~= nil
end

-- isCommaSuffix(word, rest): is `word` a suffix, standing after "rest, "?
-- After a lone word the comma is the surname's ("Rahman, Md"), so it is a
-- forename.
local function isCommaSuffix(word, rest)
    if rest:find(",", 1, true) then
        return isSuffix(word) or bare(word) == "senior"
            or LATE_SUFFIXES[bare(word)] == true
    end
    return rest:find("%S%s+%S") ~= nil
        and (isSuffix(word) or bare(word) == "senior")
end

local function wordsOf(s)
    local words = {}
    for w in s:gmatch("%S+") do words[#words + 1] = w end
    return words
end

-- Several authors in one string: multiple <dc:creator> elements arrive
-- NEWLINE-separated from BIM, others are written " & ", " and " or ";".
local SEPARATORS = { "%s*[\r\n]+%s*", "%s*&%s*", "%s+and%s+", "%s*;%s*" }

-- nextAuthor(s, pos) -> the author starting at pos, the separator after it
-- ("" at the end), and where the next one starts (nil at the end).
local function nextAuthor(s, pos)
    local from, to
    for _i, sep in ipairs(SEPARATORS) do
        local a, b = s:find(sep, pos)
        if a and (not from or a < from) then from, to = a, b end
    end
    if not from then return s:sub(pos), "", nil end
    return s:sub(pos, from - 1), s:sub(from, to), to + 1
end

-- firstOf(raw): the first author of the string, as written.
function AuthorName.firstOf(raw)
    if type(raw) ~= "string" then return "" end
    local pos = 1
    while pos do
        local name, _sep, after = nextAuthor(raw, pos)
        if name ~= "" then return name end
        pos = after
    end
    return raw
end

-- "Dorling Kindersley, Inc." -> "Dorling Kindersley", { "Inc." }, or nil when
-- the name is not a company's. "Co" is also a surname, so it needs its period.
local function splitCompany(s)
    local found = {}
    while true do
        local rest, last = s:match("^(.-)[%s,]+([^%s,]+)$")
        if not rest or rest == "" then break end
        if not (COMPANY[bare(last)] or last:lower() == "co.") then break end
        table.insert(found, 1, last)
        s = rest
    end
    if #found > 0 then return s, found end
end

-- Take trailing suffix words off a word list, leaving at least `keep` words.
local function popSuffixes(words, keep, found)
    while #words > keep and isSuffix(words[#words]) do
        table.insert(found, 1, (table.remove(words):gsub(",$", "")))
    end
    return table.concat(words, " ")
end

-- parse(name) -> surname, given, suffixes (a list, usually empty). `name` is
-- ONE author. A single-word author (a folder named after a surname, or a
-- handle like "AndyHazz") has no split to make, so the word is returned as
-- both: sorting on either key then places it alphabetically rather than
-- tying every such author at the empty string.
local function parse(name)
    local s, suffixes = trim((name:gsub("^[%s,]+", ""))), {}
    -- A company has no forename: its whole name serves as both, like a
    -- single-word author's.
    local company, endings = splitCompany(s)
    if company then return company, company, endings end
    -- "Forename Surname, Jr." and "Surname, Forename, Jr.".
    while true do
        local rest, last = s:match("^(.+),%s*([^,%s]+)$")
        if not rest or not isCommaSuffix(last, rest) then break end
        table.insert(suffixes, 1, last)
        s = trim(rest)
    end
    -- "Surname, Forename", with a suffix possible on either part.
    local before, after = s:match("^([^,]+),%s*(.*)$")
    if before then
        local on_given, on_surname = {}, {}
        local given   = popSuffixes(wordsOf(after), 1, on_given)
        local surname = popSuffixes(wordsOf(before), 1, on_surname)
        for i = #on_given, 1, -1 do table.insert(suffixes, 1, on_given[i]) end
        for i = #on_surname, 1, -1 do table.insert(suffixes, 1, on_surname[i]) end
        if given == "" and not surname:find(" ", 1, true) then given = surname end
        return surname, given, suffixes
    end
    -- "Forename Surname". Two words are always forename and surname, so
    -- "Naosuke Ii" keeps the surname that looks like a numeral.
    local words = wordsOf(s)
    popSuffixes(words, 2, suffixes)
    if #words == 0 then return "", "", suffixes end
    if #words == 1 then return words[1], words[1], suffixes end
    -- Walk back from the end picking up known particles.
    local idx = #words - 1
    while idx >= 1 and PARTICLES[words[idx]:lower()] do idx = idx - 1 end
    return table.concat(words, " ", idx + 1), table.concat(words, " ", 1, idx), suffixes
end

function AuthorName.surnameOf(raw)
    if type(raw) ~= "string" or raw == "" then return "" end
    return (parse(AuthorName.firstOf(raw)))
end

function AuthorName.givenOf(raw)
    if type(raw) ~= "string" or raw == "" then return "" end
    local _surname, given = parse(AuthorName.firstOf(raw))
    return given
end

-- suffixOf(raw): "Jr." or "" - what surnameOf and givenOf leave out, for a
-- caller that has to tell a father from a son.
function AuthorName.suffixOf(raw)
    if type(raw) ~= "string" or raw == "" then return "" end
    local _surname, _given, suffixes = parse(AuthorName.firstOf(raw))
    return table.concat(suffixes, " ")
end

-- surnameSortKey(raw): canonical lowercase surname for SORT + alpha-jump
-- purposes. Strips leading particle words ("de Maupassant" -> "maupassant",
-- "van der Berg" -> "berg") so the sort order matches the user's mental
-- model of where a particle-prefixed surname belongs in the alphabet.
-- surnameOf KEEPS the particle for display (e.g. the Authors chip card
-- still reads "de Maupassant"), this is a separate key for ordering.
function AuthorName.surnameSortKey(raw)
    local s = AuthorName.surnameOf(raw)
    if not s or s == "" then return "" end
    local words = {}
    for w in s:gmatch("%S+") do words[#words + 1] = w end
    if #words == 0 then return s:lower() end
    local i = 1
    while i < #words and PARTICLES[words[i]:lower()] do
        i = i + 1
    end
    local out = words[i]
    for j = i + 1, #words do out = out .. " " .. words[j] end
    return out:lower()
end

-- formatted(raw, mode): convert a stored author string into the user's
-- preferred display form. Modes:
--   "auto"       — return raw unchanged. Mirrors the pre-setting
--                  behaviour: whichever form the first-walked book used
--                  is what the user sees.
--   "first_last" — always "Forename Surname" (e.g. "Richard Osman").
--   "last_first" — always "Surname, Forename" (e.g. "Osman, Richard").
--
-- Several authors are each converted, keeping the text between them. A suffix
-- goes last: "Martin Luther King Jr.", "King, Martin Luther, Jr.".
--
-- An author the parser can't split into a given name and a surname
-- (single-word "AndyHazz"-style names, etc.) is left as stored, so the user
-- never sees a stripped-down version of a name we couldn't parse confidently.
local function formatOne(name, mode)
    local surname, given, suffixes = parse(name)
    if surname == "" or given == "" or given:lower() == surname:lower() then
        return name
    end
    if mode == "first_last" then
        table.insert(suffixes, 1, given .. " " .. surname)
        return table.concat(suffixes, " ")
    end
    table.insert(suffixes, 1, surname .. ", " .. given)
    return table.concat(suffixes, ", ")
end

function AuthorName.formatted(raw, mode)
    if type(raw) ~= "string" or raw == "" then return raw end
    if mode ~= "first_last" and mode ~= "last_first" then return raw end
    local out, pos, between = {}, 1, nil
    while pos do
        local name, sep, after = nextAuthor(raw, pos)
        -- A separator with no name on one side ("King, Stephen;") is dropped.
        if name:find("%S") then
            if between then out[#out + 1] = between end
            out[#out + 1] = formatOne(name, mode)
            between = sep
        end
        pos = after
    end
    return #out > 0 and table.concat(out) or raw
end

return AuthorName
