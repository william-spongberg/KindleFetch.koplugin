local util = require("util")
local LogUtil = require("util.logutil")
local StringUtil = require("util.stringutil")
local HttpUtil = require("util.httputil")
local KindleFetchSettings = require("settings.settings")
local Site = require("api.site")
local Book = require("api.book")
local LanguageCodes = require("util.languagecodes")
local Errors = require("util.errors")
local T = require("ffi/util").template
local _ = require("gettext")

-- searches Project Gutenberg's free ebooks with its catalogue's search (its OPDS feed), and finds their files there
local GutenbergSearch = Site:extend {
    NAME = "Project Gutenberg",
    SOURCE = "gutenberg",
    ASKED_FOR_CHOICES = true,
}

-- constants
local SOURCE = GutenbergSearch.SOURCE
local SITE = "https://www.gutenberg.org"
local RESULTS_PER_PAGE = 25
-- each file type's files, best first, by how their addresses end (the MOBIs, not the KF8s KOReader can't open)
local FILES = {
    epub = { "%.epub3%.images$", "%.epub%.images$", "%.epub%.noimages$" },
    mobi = { "%.kindle%.images$", "%.kindle%.noimages$" },
    -- (none of which the catalogue lists, see findFile)
    txt = {},
}
-- the languages it has books in that the settings don't offer, as it names them
local OTHER_LANGUAGES = {}
for __, name in ipairs({
    "Aleut",
    "Arapaho",
    "Bodo",
    "Breton",
    "Caló",
    "Cebuano",
    "Friulian",
    "Gaelic, Scottish",
    "Gamilaraay",
    "Greek, Ancient",
    "Icelandic",
    "Iloko",
    "Interlingua",
    "Inuktitut",
    "Kashubian",
    "Khasi",
    "Maori",
    "Mayan Languages",
    "Middle English",
    "Nahuatl",
    "Napoletano-Calabrese",
    "Navajo",
    "North American Indian",
    "Occitan",
    "Ojibwa",
    "Old English",
    "Sanskrit",
    "Tagabawa",
}) do
    OTHER_LANGUAGES[name] = true
end
-- part of the picture (a loudspeaker) its search gives its recordings, e.g. audiobooks, which nothing else there tells
-- apart from books
local RECORDING_ICON = "eNq1lUtsXFcZx3/n3HMfc+dhz9gZ221tx00ndjMp"

-- whether Project Gutenberg has books in any of the file types, which it doesn't for most (e.g. PDF)
function GutenbergSearch.hasFileTypes(file_types)
    for __, file_type in ipairs(file_types) do
        if FILES[file_type] then
            return true
        end
    end
    return false
end

-- the first file type chosen that Project Gutenberg has, which its books are taken to be in, as nearly all are
local function preferredFileType(file_types)
    for __, file_type in ipairs(file_types) do
        if FILES[file_type] then
            return file_type
        end
    end
end

-- the language the catalogue adds after titles not in English, and the title without it; else English and the title
-- (one the settings don't offer has only its name, as the catalogue gives it)
local function titleLanguage(title)
    local languages = KindleFetchSettings:getAvailableLanguages()
    local name, said = title:match("^(.-)%s*%(([^()]+)%)$")
    if name and OTHER_LANGUAGES[said] then
        return { text = said }, name
    end
    -- (by its name, rather than e.g. "(No)" as the code it is too)
    local language = name and #said > 3 and said:find("^[%a ]+$") and LanguageCodes.find(said, languages)
    if language then
        return language, name
    end
    return LanguageCodes.find("en", languages), title
end

-- the search's address, in the language chosen where only one is, as the catalogue can't be asked for several at once
function GutenbergSearch.buildUrl(query, page, languages)
    local search = query
    if #languages == 1 then
        search = search .. " l." .. (LanguageCodes.SAID_AS[languages[1]] or languages[1])
    end
    local params = { "query=" .. util.urlEncode(search) }
    if page > 1 then
        table.insert(params, "start_index=" .. (page - 1) * RESULTS_PER_PAGE + 1)
    end
    return SITE .. "/ebooks/search.opds/?" .. table.concat(params, "&")
end

local function text(value)
    return value and StringUtil.trim(StringUtil.convertHtmlToText(value)) or ""
end

-- a book's authors, or "" where it only says how many times it's been downloaded there, as it does for one without any
local function authorsOf(entry)
    local said = text(entry:match("<content[^>]*>(.-)</content>"))
    return said:find("^%d+ downloads?$") and "" or said
end

-- the books in the languages and file type chosen, how many books (not authors or recordings) it lists, and if there
-- are more, or nil where it isn't a catalogue, or nil and why not where nothing it lists could be read
function GutenbergSearch.parseResults(body, languages, file_types)
    if not body:find("<feed", 1, true) then
        return nil
    end
    local file_type = preferredFileType(file_types)
    local wanted = LanguageCodes.wanted(languages)
    -- (those the settings don't offer too)
    local any_language = #languages >= #KindleFetchSettings:getAvailableLanguages()

    local books, results, unread = {}, 0, 0
    for entry in body:gmatch("<entry>(.-)</entry>") do
        local id = tonumber(entry:match("<id>https?://www%.gutenberg%.org/ebooks/(%d+)%.opds</id>"))
        local title = text(entry:match("<title>(.-)</title>"))
        -- (but for what leads to authors or subjects, or says there are no books)
        if not (id and title ~= "") and not entry:find("<id>https?://www%.gutenberg%.org/ebooks[%./]%a") then
            unread = unread + 1
        end
        if id and title ~= "" and not entry:find(RECORDING_ICON, 1, true) then
            results = results + 1
            local language, name = titleLanguage(title)
            if (any_language or wanted[language.code]) and file_type then
                -- (named after its id where there's nothing in its title to name its file after)
                local book_id = SOURCE .. "_" .. id
                table.insert(
                    books,
                    Book.new(SOURCE, {
                        id = book_id,
                        gutenberg_id = id,
                        title = name,
                        authors = authorsOf(entry),
                        language = language.text,
                        file_type = file_type,
                        image_url = string.format("%s/cache/epub/%d/pg%d.cover.medium.jpg", SITE, id, id),
                    }, book_id)
                )
            end
        end
    end
    if results == 0 and unread > 0 then
        LogUtil.warn("couldn't read any of", unread, "entries")
        return nil, Errors.UNREADABLE
    end
    return books, results, body:find('rel="next"', 1, true) ~= nil
end

-- the search's address, or nil and why not where none of the file types chosen are Project Gutenberg's
function GutenbergSearch:searchUrl(search)
    if not GutenbergSearch.hasFileTypes(search.file_types) then
        LogUtil.warn(self.NAME, "has none of the file types chosen")
        return nil, Errors.NO_FILE_TYPES
    end
    return GutenbergSearch.buildUrl(search.query, search.page, search.languages)
end

-- the books on a page of the catalogue's results, how many it lists and the page after, or nil (see parseResults)
function GutenbergSearch:parsePage(body, __, search)
    local books, results, more = GutenbergSearch.parseResults(body, search.languages, search.file_types)
    return books, results, more and search.page + 1 or nil
end

-- the address and size of the best of a book's files in file_type (see FILES), from its catalogue entry, or nil
function GutenbergSearch.findFile(body, file_type, id)
    local files = {}
    for link in body:gmatch("<link [^>]*>") do
        if link:find('rel="http://opds%-spec%.org/acquisition"') then
            local href = link:match('href="([^"]+)"')
            if href then
                table.insert(files, { url = href, bytes = tonumber(link:match('length="(%d+)"')) })
            end
        end
    end
    if file_type == "txt" and #files > 0 then
        -- which books in the others have too, unlike e.g. sheet music, though only their pages on the site say so
        return string.format("%s/ebooks/%d.txt.utf-8", SITE, id)
    end
    for __, pattern in ipairs(FILES[file_type] or {}) do
        for __, file in ipairs(files) do
            if file.url:find(pattern) and StringUtil.isSafeUrl(file.url) then
                return file.url, file.bytes
            end
        end
    end
end

-- the book's download link and listed size (see Site), or nil and why not
function GutenbergSearch:findDownloadLink(book)
    local entry_url = string.format("%s/ebooks/%d.opds", SITE, book.gutenberg_id)
    local body, err, status, final_url = HttpUtil.getBody(entry_url)
    if err == HttpUtil.CANCELLED then
        return nil, err
    end
    -- (or a page asking if you're a person in its place)
    if not body or (status and status >= 400) or not body:find("<feed", 1, true) then
        return nil, self:explainFailure(body, err, status, entry_url, final_url)
    end
    -- (one its search didn't tell apart from books, see RECORDING_ICON)
    if body:find('<category [^>]*term="Sound"') then
        LogUtil.warn(self.NAME, "says", book.gutenberg_id, "is a recording")
        return nil, Errors.AUDIOBOOK
    end
    local file_type = book.file_type
    local url, bytes = GutenbergSearch.findFile(body, file_type, book.gutenberg_id)
    if url then
        return url, nil, nil, { bytes = bytes }
    end
    LogUtil.warn(self.NAME, "lists no", file_type, "file for", book.gutenberg_id)
    for __, other in ipairs(KindleFetchSettings:getPreferredFileTypes()) do
        if GutenbergSearch.findFile(body, other, book.gutenberg_id) then
            -- which it's in from now on, so that trying again shows what it would be saved as
            book.file_type = other
            return nil,
                T(
                    _("%1 doesn't have this book as %2, but trying again will download it as %3"),
                    self.NAME,
                    file_type:upper(),
                    other:upper()
                )
        end
    end
    return nil, T(_("%1 doesn't have this book as %2"), self.NAME, file_type:upper())
end

return GutenbergSearch
