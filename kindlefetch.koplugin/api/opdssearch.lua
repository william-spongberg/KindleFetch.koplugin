local util = require("util")
local LogUtil = require("util.logutil")
local StringUtil = require("util.stringutil")
local HttpUtil = require("util.httputil")
local CurlUtil = require("util.curlutil")
local OpdsFeed = require("util.opdsfeed")
local LanguageCodes = require("util.languagecodes")
local LibrarySites = require("util.librarysites")
local KindleFetchSettings = require("settings.settings")
local Site = require("api.site")
local Book = require("api.book")
local Errors = require("util.errors")
local T = require("ffi/util").template
local _ = require("gettext")

-- searches the OPDS catalogue of a library the user has added (see Libraries) with its own search, and finds its files
local OpdsSearch = Site:extend {
    -- as a library's books change, and they can only be downloaded once connected to it anyway
    SAVES_SEARCHES = false,
}

-- the kinds of catalogue, each searched its own way (see kindOf): Calibre's, Calibre-Web's (Automated's too), others
OpdsSearch.CALIBRE = "calibre"
OpdsSearch.CALIBRE_WEB = "calibre-web"
OpdsSearch.OPDS = "opds"

-- constants: the file types of the files a catalogue links to, by their MIME types, as KOReader opens them
local MIME_TYPES = {
    ["application/epub+zip"] = "epub",
    ["application/epub"] = "epub",
    ["application/x-mobipocket-ebook"] = "mobi",
    -- (and an AZW3, which KOReader opens saved as an AZW, see FILE_TYPE_NAMES)
    ["application/x-mobi8-ebook"] = "azw",
    ["application/vnd.amazon.mobi8-ebook"] = "azw",
    ["application/vnd.amazon.ebook"] = "azw",
    ["application/pdf"] = "pdf",
    ["application/x-fictionbook+xml"] = "fb2",
    ["application/fb2"] = "fb2",
    ["text/fb2+xml"] = "fb2",
    -- (which KOReader opens zipped too)
    ["application/fb2+zip"] = "fb2",
    ["application/x-cbz"] = "cbz",
    ["application/vnd.comicbook+zip"] = "cbz",
    ["application/x-cbr"] = "cbr",
    ["application/vnd.comicbook-rar"] = "cbr",
    ["text/plain"] = "txt",
    ["application/rtf"] = "rtf",
    ["text/rtf"] = "rtf",
    ["application/msword"] = "doc",
    ["application/vnd.openxmlformats-officedocument.wordprocessingml.document"] = "docx",
    ["application/vnd.oasis.opendocument.text"] = "odt",
    ["image/vnd.djvu"] = "djvu",
    ["image/x-djvu"] = "djvu",
    ["application/vnd.ms-htmlhelp"] = "chm",
    ["application/x-chm"] = "chm",
    ["text/html"] = "html",
    ["application/html+zip"] = "htmlz",
    ["application/vnd.palm"] = "pdb",
    ["application/x-palm-database"] = "pdb",
}
-- the settings' file types for formats Calibre names otherwise: an AZW3 (KF8), which KOReader opens saved as an AZW
local FILE_TYPE_NAMES = { azw3 = "azw" }
-- and the formats each of those file types is to Calibre, for searching for books in them (see calibreSearch)
local CALIBRE_FORMATS = { azw = { "AZW", "AZW3" } }
-- what a link to a book's file is (rather than to buying or borrowing it, which can't be done here)
local ACQUISITIONS = {
    ["http://opds-spec.org/acquisition"] = true,
    ["http://opds-spec.org/acquisition/open-access"] = true,
}
-- what a link to a book's cover is, the thumbnail and the cover itself, as the specification and others say
local THUMBNAILS = {
    ["http://opds-spec.org/image/thumbnail"] = true,
    ["http://opds-spec.org/thumbnail"] = true,
    ["x-stanza-cover-image-thumbnail"] = true,
}
local IMAGES = {
    ["http://opds-spec.org/image"] = true,
    ["http://opds-spec.org/cover"] = true,
    ["x-stanza-cover-image"] = true,
}
-- how big a thumbnail to ask Calibre's content server for (whose own are 60 by 80), for the covers in the results
local CALIBRE_THUMBNAIL_SIZE = "200x300"

-- a library's site as source, from its name, url, kind and search_url (see discover)
function OpdsSearch.new(source, library)
    local site = setmetatable({
        NAME = library.name,
        SOURCE = source,
        ASKED_FOR_CHOICES = library.kind == OpdsSearch.CALIBRE,
        library = library,
        -- the addresses of later pages of results, by search (see searchKey), as each page links to the next
        next_urls = {},
    }, OpdsSearch)
    return site
end

-- what kind of catalogue a feed is from (see CALIBRE), by who it says wrote it
function OpdsSearch.kindOf(feed)
    local uri = (feed.author_uri or ""):lower()
    if uri:find("calibre-ebook.com", 1, true) then
        return OpdsSearch.CALIBRE
    elseif uri:find("calibre-web", 1, true) then
        return OpdsSearch.CALIBRE_WEB
    end
    return OpdsSearch.OPDS
end

-- a word as Calibre's search takes it, in quotes, as it is (rather than e.g. "1984:" searching a field of that name)
local function calibreQuoted(word)
    return '"' .. word:gsub('[\\"]', "\\%0") .. '"'
end

-- add a term to terms for each word in text, to be in field, e.g. "title:", or anywhere where that's empty
local function addWords(terms, text, field)
    for word in text:gmatch("%S+") do
        table.insert(terms, field .. calibreQuoted(word))
    end
end

-- the Calibre search for query, in the file types and languages chosen (or unknown), or nil
function OpdsSearch.calibreSearch(query, languages, file_types)
    local words = {}
    addWords(words, query, "")
    if #words == 0 then
        return nil
    end
    local search = table.concat(words, " and ")
    -- for "Emma by Jane Austen", also that title by that author, as few books have the "by" anywhere
    local title, author = StringUtil.titleAndAuthor(query)
    if author then
        local by_author = {}
        addWords(by_author, title, "title:")
        addWords(by_author, author, "authors:")
        search = "(" .. search .. ") or (" .. table.concat(by_author, " and ") .. ")"
    end
    local clauses = { "(" .. search .. ")" }

    local formats = {}
    for __, file_type in ipairs(file_types) do
        for __, format in ipairs(CALIBRE_FORMATS[file_type] or { file_type:upper() }) do
            table.insert(formats, string.format('formats:"=%s"', format))
        end
    end
    table.insert(clauses, "(" .. table.concat(formats, " or ") .. ")")
    if #languages < #KindleFetchSettings:getAvailableLanguages() then
        local terms = {}
        for __, code in ipairs(languages) do
            for __, marc_code in ipairs(LanguageCodes.CODES[code] or {}) do
                table.insert(terms, string.format('languages:"=%s"', marc_code))
            end
        end
        table.insert(terms, "languages:false")
        table.insert(clauses, "(" .. table.concat(terms, " or ") .. ")")
    end
    return table.concat(clauses, " and ")
end

-- what's searched for, for the address of the page after (see next_urls in new)
local function searchKey(search, page)
    return table.concat({ search.query, tostring(page) }, "\n")
end

-- the search's address from its OpenSearch template (words and first page filled in, the rest empty), or nil
function OpdsSearch:searchUrl(search)
    if search.page > 1 then
        local url = self.next_urls[searchKey(search, search.page)]
        if not url then
            LogUtil.warn("there's no address for page", search.page, "of", self.NAME .. "'s results")
            return nil, Errors.LIBRARY_CHANGED
        end
        return url
    end
    local terms
    if self.library.kind == OpdsSearch.CALIBRE then
        terms = OpdsSearch.calibreSearch(search.query, search.languages, search.file_types)
    else
        terms = StringUtil.trim(search.query)
    end
    if not terms or terms == "" then
        return nil
    end
    return (
        self.library.search_url:gsub("{([^}]*)}", function(param)
            local optional = param:find("%?$") ~= nil
            local name = param:gsub("%?$", ""):gsub("^.*:", "")
            if name == "searchTerms" then
                return util.urlEncode(terms)
            elseif (name == "startPage" or name == "startIndex") and not optional then
                return "1"
            end
            return ""
        end)
    )
end

-- the file type chosen that a catalogue calls name, e.g. "EPUB", or nil
local function namedFileType(name)
    local file_type = type(name) == "string" and name:lower():match("^%s*(%w+)%s*$")
    file_type = FILE_TYPE_NAMES[file_type] or file_type
    for __, known in ipairs(KindleFetchSettings:getPreferredFileTypes()) do
        if known == file_type then
            return file_type
        end
    end
end

-- the file type of the file a link is to, by its MIME type, or its title where that doesn't say, as Calibre-Web's can;
-- Calibre's by its format in its address, as it gives some MIME types of their own, and PRCs MOBI's
local function linkFileType(kind, link)
    local calibre_format = kind == OpdsSearch.CALIBRE and link.href:match("/get/([^/]+)/%d+")
    return namedFileType(calibre_format)
        or MIME_TYPES[(link.type or ""):match("^[^;%s]+") or ""]
        or namedFileType(link.title)
end

-- the year a book was published: its issued date, or published date (not Calibre's, which is when it was added)
local function yearOf(kind, entry)
    local date = entry.issued or (kind ~= OpdsSearch.CALIBRE and entry.published) or ""
    local year = tonumber(date:match("^(%d%d%d%d)"))
    -- (rather than the year 101, as Calibre-Web says when it isn't known)
    return year and year >= 1000 and tostring(year) or nil
end

-- the book in a feed entry, in the first file type chosen it's in and a language wanted, where it says, or nil
function OpdsSearch:parseBook(entry, base_url, wanted, file_types)
    local kind = self.library.kind
    local files, thumbnail, image = {}, nil, nil
    for __, link in ipairs(entry.links) do
        local url = StringUtil.absoluteUrl(base_url, link.href)
        if url and StringUtil.isSafeUrl(url) then
            if ACQUISITIONS[link.rel] then
                local file_type = linkFileType(kind, link)
                if file_type and not files[file_type] then
                    files[file_type] = { url = url, bytes = link.length }
                end
            elseif THUMBNAILS[link.rel] then
                thumbnail = thumbnail or url
            elseif IMAGES[link.rel] then
                image = image or url
            end
        end
    end
    local file_type
    for __, chosen in ipairs(file_types) do
        if files[chosen] then
            file_type = chosen
            break
        end
    end
    if not (file_type and entry.title) then
        return nil
    end

    -- leaving out a book only in other languages, where it says (Calibre's search does so, see calibreSearch)
    local languages, seen, in_chosen = {}, {}, false
    for __, value in ipairs(entry.languages) do
        local language = LanguageCodes.find(value, KindleFetchSettings:getAvailableLanguages())
        if language and not seen[language.text] then
            seen[language.text] = true
            table.insert(languages, language.text)
            in_chosen = in_chosen or wanted[language.code] == true
        end
    end
    if #languages > 0 and not in_chosen then
        return nil
    end

    if thumbnail and kind == OpdsSearch.CALIBRE and thumbnail:find("/get/thumb/", 1, true) then
        thumbnail = thumbnail .. (thumbnail:find("?", 1, true) and "&" or "?") .. "sz=" .. CALIBRE_THUMBNAIL_SIZE
    end
    local file = files[file_type]
    -- named after its entry's id, as its cover is (see CoverCache), or its file's address, where it has none
    local id = self.SOURCE .. "_" .. (entry.id or file.url):gsub("[^%w%-]", "_"):sub(1, 100)
    return Book.new(self.SOURCE, {
        id = id,
        title = entry.title,
        -- (Calibre gives them as one, e.g. "Terry Pratchett & Neil Gaiman", where any could have an & of their own)
        authors = table.concat(entry.authors, ", "),
        year = yearOf(kind, entry),
        language = #languages > 0 and table.concat(languages, ", ") or nil,
        file_type = file_type,
        file_size = Book.formatSize(file.bytes),
        bytes = file.bytes,
        download_url = file.url,
        -- to tell when it has moved since (see movedUrl)
        library_url = self.library.url,
        image_url = thumbnail or image,
        full_image_url = image,
    }, id)
end

-- whether a feed only has entries that open another, e.g. each series a search found, and none with a file (even one
-- that can't be downloaded here, see ACQUISITIONS)
local function hasOnlyFolders(feed)
    local has_folder = false
    for __, entry in ipairs(feed.entries) do
        for __, link in ipairs(entry.links) do
            if (link.rel or ""):find("http://opds-spec.org/acquisition", 1, true) then
                return false
            end
            has_folder = has_folder or (link.type or ""):find("application/atom+xml", 1, true) ~= nil
        end
    end
    return has_folder
end

-- the feed's books in the file types and languages chosen, its number of entries and next page's address, or nil (and
-- why not, where it's a feed)
function OpdsSearch:parseResults(body, url, languages, file_types)
    local feed = OpdsFeed.parse(body)
    if not feed then
        return nil
    end
    if hasOnlyFolders(feed) then
        return nil, Errors.LIBRARY_SERIES
    end
    local wanted = LanguageCodes.wanted(languages)
    local books = {}
    for __, entry in ipairs(feed.entries) do
        local book = self:parseBook(entry, url, wanted, file_types)
        if book then
            table.insert(books, book)
        end
    end
    local next_url
    for __, link in ipairs(feed.links) do
        if link.rel == "next" and not next_url then
            next_url = StringUtil.absoluteUrl(url, link.href)
        end
    end
    return books, #feed.entries, StringUtil.isSafeUrl(next_url) and next_url or nil
end

-- whether curl's err means the library's site couldn't be reached at all, as when the device isn't on its network
local function isUnreachable(err)
    for __, exit_code in ipairs({ 6, 7, 28 }) do
        if err == CurlUtil.getErrorMeaning(exit_code) then
            return true
        end
    end
    return false
end

-- what went wrong when the library answered with body, or didn't answer (err)
local function explainFailure(name, body, err, status)
    if Errors.isRefusal(err) then
        return err
    elseif status == 401 then
        return Errors.LIBRARY_LOGIN
    elseif status == 403 and body and body:find("Too many login attempts", 1, true) then
        -- as Calibre's content server says, once it's set up to
        return Errors.LIBRARY_LOCKED_OUT
    elseif status and status >= 400 then
        return T(_("%1 answered with an error (HTTP %2)"), name, status)
    elseif body or status then
        -- (or an empty one)
        return T(_("unexpected response from %1"), name)
    elseif isUnreachable(err) then
        return Errors.LIBRARY_UNREACHABLE
    end
    return Errors.noAnswer(name, err)
end

-- what went wrong when the library answered with body (and status), or didn't answer at all (err)
function OpdsSearch:explainFailure(body, err, status)
    if status == 401 and not StringUtil.assertValidString(self.library.username) then
        return Errors.LIBRARY_NEEDS_LOGIN
    end
    return explainFailure(self.NAME, body, err, status)
end

-- which Calibre's content server answers a search that finds nothing with, as it does one it can't make sense of
function OpdsSearch:foundNothing(status)
    return status == 404 and self.library.kind == OpdsSearch.CALIBRE
end

-- the books on a page of the library's results, how many entries it had and the page after, or nil (see parseResults)
function OpdsSearch:parsePage(body, url, search)
    local books, results, next_url = self:parseResults(body, url, search.languages, search.file_types)
    if not books then
        return nil, results
    end
    local next_page
    if next_url then
        next_page = search.page + 1
        self.next_urls[searchKey(search, next_page)] = next_url
    end
    return books, results, next_page
end

-- the book's download link from its catalogue entry, not its size, as Calibre puts its details in the file as it's sent
-- the address of a book's file, on the library's site now, where that has another address since the book was found, as
-- once the router has given a computer at home another
function OpdsSearch:movedUrl(book)
    local from, to = StringUtil.siteOf(book.library_url), StringUtil.siteOf(self.library.url)
    if not from or not to or from == to or StringUtil.siteOf(book.download_url) ~= from then
        return book.download_url
    end
    LogUtil.info(self.NAME, "has moved since the book was found, so downloading it from there")
    return to .. book.download_url:match("^%a+://[^/?#]*(.*)$")
end

function OpdsSearch:findDownloadLink(book)
    if not StringUtil.isSafeUrl(book.download_url) then
        return nil, T(_("%1 doesn't have this book as %2"), self.NAME, tostring(book.file_type):upper())
    end
    LogUtil.info(
        string.format(
            "downloading %q's %s file from %s, %s bytes",
            book.title,
            book.file_type,
            self.NAME,
            tostring(book.bytes or "unknown")
        )
    )
    return self:movedUrl(book)
end

-- url over https, where asking for it ended up at final_url, on the same host over https, otherwise nil
local function secureUrl(url, final_url)
    local host = (StringUtil.siteOf(url) or ""):match("^http://(.*):%d+$")
    local site = StringUtil.siteOf(final_url) or ""
    if host and site:match("^https://(.*):%d+$") == host then
        return site:gsub(":443$", "") .. url:match("^http://[^/?#]*(.*)$")
    end
end

-- whether what's at an http address may only answer over https, as it's there but didn't answer, or said so
local function mayNeedHttps(url, body, err, status)
    if not url:find("^http://") then
        return false
    end
    if not (body or status) then
        return not isUnreachable(err)
    end
    local said = status == 400 and body and body:upper() or ""
    return (said:find("HTTPS", 1, true) or said:find("SSL", 1, true) or said:find("TLS", 1, true)) ~= nil
end

-- whether what's at an https address may only answer over http, as most of those at home do
local function mayNeedHttp(url, err)
    return url:find("^https://") ~= nil and err == CurlUtil.getErrorMeaning(35)
end

-- the feed at url, or nil and why not where known, then its address, maybe https's now, but where nothing else at its
-- site would answer either, as it turned the login down or didn't answer
local function fetchFeed(url)
    local body, err, status, final_url = HttpUtil.getBody(url)
    local secure_url = secureUrl(url, final_url)
    if secure_url then
        -- asked again there, as a login isn't sent on with a redirect
        LogUtil.info(LogUtil.site(url), "redirects to https, so using", LogUtil.site(secure_url))
        LibrarySites.add(secure_url, LibrarySites.loginFor(url))
        url = secure_url
        body, err, status = HttpUtil.getBody(url)
    end
    if err == HttpUtil.CANCELLED then
        return nil, err
    end
    if status == 401 then
        -- (without where to put them right, unlike a search's, as it's asked for where they're typed in)
        return nil,
            LibrarySites.loginFor(url) and _("it didn't accept the username and password") or _(
                "it needs a username and password"
            )
    end
    local feed = body and not (status and status >= 400) and OpdsFeed.parse(body)
    if feed then
        return feed, nil, url
    end
    local why = explainFailure((body or status) and _("The library") or LogUtil.site(url), body, err, status)
    if mayNeedHttps(url, body, err, status) then
        why = T(_("%1. Try its address with https:// in front"), why)
    elseif mayNeedHttp(url, err) then
        why = T(_("%1. Try its address with http:// in front"), why)
    elseif why == Errors.LIBRARY_UNREACHABLE then
        -- (which may be the address typed in, unlike a search's, as that has been found before)
        why = T(
            _(
                "nothing answered at %1. Check the address, that the library is running, and that this device is on "
                    .. "its network"
            ),
            LogUtil.site(url)
        )
    end
    if not (body or status) or why == Errors.LIBRARY_LOCKED_OUT then
        return nil, why
    end
    LogUtil.info(LogUtil.site(url), "answered with something other than an OPDS catalogue: HTTP", status)
    return nil, status and status >= 400 and status ~= 404 and why or nil, url
end

-- the catalogue's search address: the template its feed gives, or failing that, its OpenSearch description's, or nil
local function findSearch(feed, url)
    for __, link in ipairs(feed.links) do
        if
            link.rel == "search"
            and link.href:find("{searchTerms}", 1, true)
            and (link.type or ""):find("application/atom+xml", 1, true)
        then
            return StringUtil.absoluteUrl(url, link.href)
        end
    end
    for __, link in ipairs(feed.links) do
        if link.rel == "search" and (link.type or ""):find("opensearchdescription", 1, true) then
            local description_url = StringUtil.absoluteUrl(url, link.href)
            local body = description_url and HttpUtil.getBody(description_url)
            local template = OpdsFeed.searchTemplate(body)
            if template then
                return StringUtil.absoluteUrl(description_url, template)
            end
        end
    end
end

-- the catalogue at url (or its /opds) as it's searched, or nil and why not, logging in as LibrarySites says
function OpdsSearch.discover(url)
    local feed, err, feed_url = fetchFeed(url)
    if not feed and feed_url and not url:find("/opds", 1, true) then
        local path, asked = feed_url:match("^([^?]*)(.*)$")
        feed, err, feed_url = fetchFeed(path:gsub("/*$", "") .. "/opds" .. asked)
    end
    if not feed then
        return nil, err or _("there's no OPDS catalogue at that address")
    end
    url = feed_url
    local search_url = findSearch(feed, url)
    if not search_url or not StringUtil.isSafeUrl((search_url:gsub("[{}]", ""))) then
        return nil, _("the OPDS catalogue at that address can't be searched")
    end

    local kind = OpdsSearch.kindOf(feed)
    local found = {
        url = url,
        name = feed.title or LogUtil.site(url),
        kind = kind,
        search_url = search_url,
        libraries = {},
    }
    -- each library Calibre's content server lists, even when there's only one, by the name it's given there
    if kind == OpdsSearch.CALIBRE then
        for __, entry in ipairs(feed.entries) do
            local library_id = entry.id and entry.id:match("^calibre%-library:(.+)$")
            local library_url = entry.links[1] and StringUtil.absoluteUrl(url, entry.links[1].href)
            if library_id and StringUtil.isSafeUrl(library_url) then
                table.insert(found.libraries, {
                    name = entry.title and entry.title:match(":%s*(.-)%s*$") or library_id,
                    url = library_url,
                })
            end
        end
        if #found.libraries == 1 then
            found.name = found.libraries[1].name
        end
    end
    LogUtil.info(
        string.format(
            "found %s's %s catalogue at %s, searched at %s",
            found.name,
            kind,
            LogUtil.site(url),
            LogUtil.site(search_url)
        )
    )
    return found
end

return OpdsSearch
