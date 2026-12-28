local Blitbuffer = require("ffi/blitbuffer")
local H = require("helpers")
local StandIn = require("standin")
local Settings = require("settings.settings")
local KoreaderHttp = require("util.koreaderhttp")

-- a library on the internet and one at home, and what they're logged in to with, where they need it
local KITCHEN, NAS = "https://kitchen.library.test", "http://nas.local"
local USERNAME, PASSWORD = "reader", "open sesame"
local LOGIN = USERNAME .. ":" .. PASSWORD

-- a catalogue's feed, with its links and entries
local function feed(title, ...)
    return '<?xml version="1.0" encoding="UTF-8"?><feed xmlns="http://www.w3.org/2005/Atom"><title>'
        .. title
        .. "</title>"
        .. table.concat({ ... })
        .. "</feed>"
end

-- a book in a feed, with the address of its file of each type, and of its cover, where it has one
local function entry(title, files, cover)
    local links = {}
    for file_type, href in pairs(files) do
        table.insert(
            links,
            string.format('<link rel="http://opds-spec.org/acquisition" type="%s" href="%s"/>', file_type, href)
        )
    end
    if cover then
        table.insert(links, string.format('<link rel="http://opds-spec.org/image" href="%s"/>', cover))
    end
    return "<entry><title>" .. title .. "</title><id>" .. title .. "</id>" .. table.concat(links) .. "</entry>"
end

-- how most catalogues say they're searched, and what one that finds a book answers
local SEARCH = '<link rel="search" type="application/atom+xml" href="/opds/search?q={searchTerms}"/>'
local EMMA = feed("Found", entry("Emma", { ["application/epub+zip"] = "/emma.epub" }))

-- a library listed in the settings, by its name and kind, e.g. "Shelf · OPDS", or nil
local function listed(library)
    return H.find(function(widget)
        return widget.onTapSelect and type(widget.text) == "string" and widget.text:find(library, 1, true)
    end)
end
local function waitForListed(library)
    return H.waitUnlessError(library .. " to be listed", function()
        return listed(library)
    end)
end

local function openLibraries()
    H.tapEntry(H.openSettings(), "Your Libraries")
    return H.waitForWindow("Your Libraries")
end

-- ask to add the library at an address
local function add(address, username, password)
    H.tapEntry(openLibraries(), "Add a library…")
    H.typeAndTap({ address, username, password }, "Add")
end

-- add the library listed as given, closing the settings once it has been
local function addLibrary(library, ...)
    add(...)
    waitForListed(library)
    H.closeAll()
end

StandIn.describe("your libraries", function()
    it("finds a library's catalogue and search from its address, and searches it a page at a time", function()
        StandIn.serve(NAS, "<html><title>Welcome to the NAS</title></html>")
        StandIn.serve(
            NAS .. "/opds",
            feed("Shelf", '<link rel="search" type="application/opensearchdescription+xml" href="/opds/search.xml"/>')
        )
        StandIn.serve(
            NAS .. "/opds/search.xml",
            '<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">'
                .. '<Url type="text/html" template="/search?q={searchTerms}"/>'
                .. '<Url type="application/atom+xml" template="/opds/search?q={searchTerms}&amp;page={startPage?}"/>'
                .. "</OpenSearchDescription>"
        )
        StandIn.serve(
            NAS .. "/opds/search",
            feed(
                "Found",
                '<link rel="next" type="application/atom+xml" href="/opds/search?q=tea&amp;page=2"/>',
                entry("Tea for Two", { ["application/epub+zip"] = "/2.epub" })
            )
        )
        StandIn.serve(NAS .. "/opds/search", {
            containing = "page=2",
            body = feed("Found", entry("Tea for Three", { ["application/epub+zip"] = "/3.epub" })),
        })
        addLibrary("Shelf · OPDS", "nas.local")

        H.startSearch("tea & cake", "Shelf")
        local menu = H.waitForBooks("Tea for Two")
        H.eq("q=tea%20%26%20cake&page=", StandIn.requests(NAS .. "/opds/search")[1].query, "search sent")
        H.tapEntry(menu, "Load more")
        H.waitForBooks("Tea for Two", "Tea for Three")
        H.eq(2, #menu.item_table, "entries, with no Load more after the last page")
    end)

    it("asks for the login a library needs until it's right", function()
        StandIn.serve(KITCHEN .. "/opds", { login = LOGIN, body = feed("Kitchen", SEARCH) })
        add(KITCHEN .. "/opds")
        H.waitForError("it needs a username and password")
        H.dismissError()

        -- each time with what was typed
        H.typeAndTap({ [2] = USERNAME, [3] = "password" }, "Add")
        H.waitForError("it didn't accept the username and password")
        H.dismissError()
        H.typeAndTap({ [3] = PASSWORD }, "Add")
        waitForListed("Kitchen · OPDS")
    end)

    it("says what's wrong with an address until it's right", function()
        local https_port, http_port = StandIn.ports()
        StandIn.serve(NAS, "<html><title>Welcome to the NAS</title></html>")
        StandIn.serve("http://127.0.0.1/opds", feed("Shelf", SEARCH))
        add("nas.local")
        -- each with the address to try next (nothing listens at the first)
        for _, wrong in ipairs({
            { "there's no OPDS catalogue at that address", "127.0.0.1:1" },
            { "nothing answered at 127.0.0.1:1. Check the address", "127.0.0.1:" .. https_port .. "/opds" },
            -- (http unless typed otherwise)
            { "Try its address with https:// in front", "https://127.0.0.1:" .. http_port .. "/opds" },
            { "Try its address with http:// in front", "http://127.0.0.1:" .. http_port .. "/opds" },
        }) do
            local err, next_address = unpack(wrong)
            H.waitForError(err)
            H.dismissError()
            H.typeAndTap({ next_address }, "Add")
        end
        waitForListed("Shelf · OPDS")
        H.closeAll()

        -- and that it's been added already
        add("127.0.0.1:" .. http_port .. "/opds")
        H.waitForMessage("Shelf has been added already.")
        H.eq(1, #Settings:getLibraries(), "libraries added")
    end)

    it("logs in to a library over https alone where its http address leads there", function()
        StandIn.serve(KITCHEN, { status = 301, headers = { Location = KITCHEN .. "/opds" } })
        StandIn.serve(KITCHEN .. "/opds", { login = LOGIN, body = feed("Kitchen", SEARCH) })
        StandIn.serve(KITCHEN .. "/opds/search", { login = LOGIN, body = EMMA })
        addLibrary("Kitchen · OPDS", "http://kitchen.library.test", USERNAME, PASSWORD)
        H.startSearch("emma", "Kitchen")
        H.waitForBooks("Emma")
        for _, request in ipairs(StandIn.requests(KITCHEN)) do
            assert(request.scheme == "https" or not request.headers.authorization, "sent the login over http")
        end
    end)

    it("adds those chosen of a Calibre server's libraries, each searched on its own", function()
        local function libraryEntry(name)
            return string.format(
                "<entry><title>Library: %s</title><id>calibre-library:%s</id>"
                    .. '<link type="application/atom+xml" href="/opds?library_id=%s"/></entry>',
                name,
                name,
                name
            )
        end
        StandIn.serve(
            NAS .. "/opds",
            feed(
                "calibre Library",
                "<author><name>calibre</name><uri>https://calibre-ebook.com</uri></author>",
                '<link rel="search" type="application/atom+xml" href="/opds/search/{searchTerms}?library_id=Books"/>',
                libraryEntry("Books"),
                libraryEntry("Comics")
            )
        )
        add("nas.local")
        H.tap(H.waitForButton("Comics"))
        waitForListed("Comics · Calibre")
        assert(not listed("Books · Calibre"), "added the other library too")
        H.closeAll()

        -- and the rest later, without that one again
        add("nas.local")
        H.tap(H.waitForButton("All 2"))
        waitForListed("Books · Calibre")
        H.eq(2, #Settings:getLibraries(), "libraries added")
        H.closeAll()

        -- (Calibre answers with an error where it finds nothing, as the stand-in does)
        H.startSearch("tintin", "Comics")
        H.waitForMessage("Comics found no books for")
        local requests = StandIn.requests(NAS)
        local search = requests[#requests]
        assert(search.path:find("^/opds/search/.*tintin"), search.path .. " isn't a search")
        H.eq("library_id=Comics", search.query, "library searched")
    end)

    it("renames a library that has moved, then removes it", function()
        StandIn.serve(NAS .. "/opds", feed("Shelf", SEARCH))
        addLibrary("Shelf · OPDS", "nas.local")

        StandIn.serve("http://attic.local/opds", feed("Shelf", SEARCH))
        StandIn.serve("http://attic.local/opds/search", EMMA)
        openLibraries()
        H.tap(listed("Shelf · OPDS"))
        H.tapButton("Edit…")
        -- (keeping what was typed, to put it right)
        H.typeAndTap({ "Attic", "atic.local" }, "Save")
        H.waitForError("The library couldn't be changed: there's no OPDS catalogue at that address")
        H.dismissError()
        H.typeAndTap({ [2] = "attic.local" }, "Save")
        waitForListed("Attic · OPDS")
        assert(not listed("Shelf · OPDS"), "it's still listed by its old name too")
        H.closeAll()
        H.startSearch("emma", "Attic")
        H.waitForBooks("Emma")
        H.closeAll()

        openLibraries()
        H.tap(listed("Attic · OPDS"))
        H.tapButton("Remove")
        H.waitForMessage("Remove Attic from Kindle Fetch?")
        H.tapButton("Remove")
        H.waitUnlessError("the library to be removed", function()
            return not listed("Attic · OPDS")
        end)
        H.eq(0, #Settings:getLibraries(), "libraries left")
    end)

    it("says only once that a library can't be reached, as away from home, but lists it each time", function()
        StandIn.serve(NAS .. "/opds", feed("Shelf", SEARCH))
        addLibrary("Shelf · OPDS", "nas.local")
        StandIn.serveLibgen(StandIn.book("Emma"))
        StandIn.blockHosts("nas.local")
        local said = 0
        for _, query in ipairs({ "emma", "austen" }) do
            local since = #H.notifications
            H.startSearch(query, { "Library Genesis", "Shelf" })
            local menu = H.waitForBooks("Emma")
            H.waitUnlessError("the library to be listed after the books", function()
                local last = menu.item_table[#menu.item_table]
                return last.text == "Shelf couldn't be searched"
            end)
            for i = since + 1, #H.notifications do
                said = said + (H.notifications[i] == "Shelf couldn't be searched" and 1 or 0)
            end
            H.eq(1, said, "times it was said by the search for " .. query)
            H.tapEntry(menu, "Shelf couldn't be searched")
            H.waitForError("the library can't be reached. Check it's running")
            H.closeAll()
        end
    end)

    it("offers to change a library's password once it no longer accepts it", function()
        StandIn.serve(KITCHEN .. "/opds", { login = LOGIN, body = feed("Kitchen", SEARCH) })
        addLibrary("Kitchen · OPDS", KITCHEN, USERNAME, PASSWORD)

        StandIn.serve(KITCHEN .. "/opds", { login = USERNAME .. ":new", body = feed("Kitchen", SEARCH) })
        StandIn.serve(KITCHEN .. "/opds/search", { login = USERNAME .. ":new", body = EMMA })
        H.startSearch("emma", "Kitchen")
        H.waitForError("the library didn't accept the username and password")
        H.tapButton("Your Libraries…")
        H.tap(waitForListed("Kitchen · OPDS"))
        H.tapButton("Edit…")
        H.typeAndTap({ [4] = "new" }, "Save")
        H.waitUnlessError("the password to be saved", function()
            return Settings:getLibraries()[1].password == "new"
        end)
        H.closeAll()
        H.startSearch("emma", "Kitchen")
        H.waitForBooks("Emma")
    end)

    -- (at home as Calibre is, which has logins sent the Digest way without https, as KOReader's HTTP can't itself)
    for _, way in ipairs({
        { "", site = KITCHEN },
        { ", with KOReader's own HTTP", site = NAS, digest = true, without_curl = true },
    }) do
        it("downloads a library's book, sending its login to no other site" .. way[1], function()
            if way.without_curl then
                StandIn.withoutCurl()
            end
            local emma, elsewhere = StandIn.book("Emma"), "https://elsewhere.library.test"
            local cover = H.work_dir .. "/standin/cover.png"
            Blitbuffer.new(60, 80):writePNG(cover)
            local function serve(path, answer)
                answer.login, answer.digest = LOGIN, way.digest
                StandIn.serve(way.site .. path, answer)
            end
            serve("/opds", { body = feed("Kitchen", SEARCH) })
            serve("/opds/search", {
                body = feed(
                    "Found",
                    entry("Emma", {
                        ["application/x-mobipocket-ebook"] = "/emma.mobi",
                        ["application/epub+zip"] = "/emma.epub",
                    }, "/emma.png"),
                    -- whose covers are at another site, or lead there, which asks for a login too
                    entry("Persuasion", { ["application/pdf"] = "/persuasion.pdf" }, "/persuasion.png"),
                    entry("Sanditon", { ["application/pdf"] = "/sanditon.pdf" }, elsewhere .. "/sanditon.png"),
                    entry("Emma, read aloud", { ["audio/mpeg"] = "/emma.mp3" })
                ),
            })
            serve("/emma.png", { file = cover })
            serve("/emma.epub", { file = emma.path })
            serve("/persuasion.png", { status = 302, headers = { Location = elsewhere .. "/persuasion.png" } })
            StandIn.serve(elsewhere .. "/*", { login = LOGIN, file = cover })
            addLibrary("Kitchen · OPDS", way.site, USERNAME, PASSWORD)

            H.startSearch("austen", "Kitchen")
            local menu = H.waitForBooks("Emma", "Persuasion", "Sanditon")
            H.waitUnlessError("a cover to be shown, and the others asked for", function()
                return H.find(function(widget)
                    return widget.file and widget.file:find("kindlefetch_covers", 1, true)
                end, menu) and #StandIn.requests(elsewhere) >= 2
            end)

            -- (as an epub, which is before mobi in the settings)
            H.download(menu, "Emma")
            H.waitForDownload(H.pathOf("Emma"), emma.md5)
            H.readNow(H.pathOf("Emma"))
            for _, request in ipairs(StandIn.requests(elsewhere)) do
                H.eq(nil, request.headers.authorization, "login sent to the other site")
            end
        end)
    end

    -- as whoever has the network the device is on could answer in its place
    for _, way in ipairs({ { "" }, { ", with KOReader's own HTTP", without_curl = true } }) do
        it("only logs in to a library whose certificate is its own, and trusted" .. way[1], function()
            local function assertRefused(site)
                StandIn.serve(site .. "/opds", feed("Kitchen", SEARCH))
                add(site .. "/opds", USERNAME, PASSWORD)
                H.waitForError("TLS certificate")
                H.eq(0, #StandIn.requests(site), "requests it was sent")
                H.closeAll()
            end
            if way.without_curl then
                StandIn.withoutCurl()
                -- (going by KOReader's authorities, rather than the stand-in's own)
                local authorities = KoreaderHttp.AUTHORITIES
                KoreaderHttp.AUTHORITIES = { unpack(authorities, 2) }
                assertRefused(KITCHEN)
                KoreaderHttp.AUTHORITIES = authorities
            end
            assertRefused("https://kitchen.example")

            StandIn.serve(KITCHEN .. "/opds", { login = LOGIN, body = feed("Kitchen", SEARCH) })
            addLibrary("Kitchen · OPDS", KITCHEN .. "/opds", USERNAME, PASSWORD)
        end)
    end
end)
