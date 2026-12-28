local Event = require("ui/event")
local Geom = require("ui/geometry")
local ReaderUI = require("apps/reader/readerui")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local time = require("ui/time")
local H = require("helpers")
local StandIn = require("standin")
local fixtures = require("fixtures")
local Settings = require("settings.settings")

-- where the mirrors are looked up, and the other sites searched
local SLUM = "https://open-slum.org/status.json"
local WIKIPEDIA = "https://en.wikipedia.org/wiki/Library_Genesis"
local ARCHIVE = "https://archive.org"
local ARCHIVE_SEARCH = ARCHIVE .. "/advancedsearch.php"
local GUTENBERG = "https://www.gutenberg.org"
local GUTENBERG_SEARCH = GUTENBERG .. "/ebooks/search.opds/"
-- books there (see gutenbergResults)
local LADY_SUSAN = { 946, "Lady Susan", "Jane Austen" }
local EMMA_IN_GERMAN = { 20002, "Emma: Roman (German)", "Jane Austen" }

-- the searches so far of Library Genesis, at the mirror called host, or the test's own
local function searches(host)
    return StandIn.requests((host and "https://" .. host or StandIn.LIBGEN) .. "/index.php")
end

-- have Library Genesis be at these mirrors, each finding the books
local function serveMirrors(hosts, ...)
    StandIn.listSites({ libgen = hosts })
    for _, host in ipairs(hosts) do
        StandIn.serve("https://" .. host .. "/index.php", fixtures.libgenResults({ ... }))
    end
end

-- Project Gutenberg's answer to a search: each book's number, title and author, and its picture unless it's a book's,
-- and whether it has more after them
local function gutenbergResults(books, has_more)
    local entries = {}
    for _, found in ipairs(books) do
        table.insert(
            entries,
            string.format(
                "<entry><id>%s/ebooks/%d.opds</id><title>%s</title>"
                    .. '<content type="text">%s</content><link type="image/png" '
                    .. 'rel="http://opds-spec.org/image/thumbnail" href="data:image/png;base64,%s"/></entry>',
                GUTENBERG,
                found[1],
                found[2],
                found[3],
                found[4] or fixtures.GUTENBERG_BOOK_ICON
            )
        )
    end
    if has_more then
        table.insert(entries, '<link rel="next" href="/ebooks/search.opds/?start_index=26"/>')
    end
    return '<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom">' .. table.concat(entries) .. "</feed>"
end

-- have Internet Archive find one book on each page of its results, called as given
local function serveArchivePages(...)
    local titles = { ... }
    for page, title in ipairs(titles) do
        local book = { identifier = "e2e" .. page, title = title, format = { "EPUB" } }
        StandIn.serve(ARCHIVE_SEARCH, {
            containing = "page=" .. page .. "&",
            -- (there being 50 books on each)
            body = fixtures.archiveResults({ book }, #titles * 50),
        })
    end
end

-- and Project Gutenberg, with each book as gutenbergResults is given them
local function serveGutenbergPages(...)
    local books = { ... }
    for page, book in ipairs(books) do
        StandIn.serve(GUTENBERG_SEARCH, {
            -- (which its first page's address doesn't say, and there are 25 on each)
            containing = page > 1 and "start_index=" .. (page - 1) * 25 + 1 or nil,
            body = gutenbergResults({ book }, page < #books),
        })
    end
end

-- search Internet Archive and Project Gutenberg, each with more to load after its first book, returning the results
local function searchTwoSites()
    serveArchivePages("Emma", "Persuasion")
    local lady_susan = gutenbergResults({ LADY_SUSAN }, true)
    StandIn.serve(GUTENBERG_SEARCH, { rate = 1, body = lady_susan })
    H.startSearch("austen", { "Internet Archive", "Project Gutenberg" })
    H.waitForBooks("Emma")
    -- (and the rest of it at once)
    StandIn.serve(GUTENBERG_SEARCH, lady_susan)
    return H.waitForBooks("Emma", "Lady Susan")
end

-- search for something else in the search box gone back to, which has what was searched for before in it to change
local function changeSearch(before, query)
    local search_box = H.plugin().search_box
    H.waitUnlessError("the keyboard", function()
        return search_box:isKeyboardVisible()
    end)
    H.eq(before, search_box:getInputText(), "in the search box")
    -- (closing the keyboard, as only one that shows with the box has the box's buttons above it)
    H.tapAt(20, 20)
    H.typeAndTap(query, "Search")
end

-- tap the button that says text in the menu at the results' top left
local function tapInResultsMenu(menu, text)
    H.tapIcon(menu, "appbar.menu")
    H.tap(H.find(function(widget)
        return widget.onTapSelectButton and type(widget.text) == "string" and H.plain(widget.text) == text
    end))
end

-- put a book in the folder, as if downloaded before, returning its path
local function addBook(title, changes)
    ffiUtil.copyFile(StandIn.book(title, changes).path, H.pathOf(title))
    return H.pathOf(title)
end

StandIn.describe("searching", function()
    it("still finds Library Genesis when Open Slum is down, and when Wikipedia is too", function()
        StandIn.serve("https://*/index.php", fixtures.libgenResults({ StandIn.book("Dune") }))
        StandIn.serve(SLUM, { status = 503 })
        StandIn.serve(WIKIPEDIA, fixtures.wikipediaLibgen({ "libgen.bz" }))
        H.startSearch("dune")
        H.waitForBooks("Dune")
        H.eq(1, #searches("libgen.bz"), "searches of the mirror on Wikipedia")

        -- on the mirrors Kindle Fetch came with
        H.closeAll()
        H.clearCaches()
        StandIn.serve(SLUM, { silent = true })
        StandIn.serve(WIKIPEDIA, { silent = true })
        H.startSearch("dune")
        H.waitForBooks("Dune")
    end)

    it("asks a mirror that didn't answer after the others from then on, even once they're looked up again", function()
        serveMirrors({ "quiet.libgen.test", "good.libgen.test" }, StandIn.book("Dune"))
        StandIn.serve("https://quiet.libgen.test/index.php", { silent = true })
        H.startSearch("dune")
        H.waitForBooks("Dune")
        H.eq(1, #searches("quiet.libgen.test"), "searches of the mirror that didn't answer")

        H.closeAll()
        H.startSearch("frank herbert")
        H.waitForBooks("Dune")
        H.eq(1, #searches("quiet.libgen.test"), "searches of the mirror that hadn't answered")

        H.closeAll()
        H.clearCaches()
        H.startSearch("dune")
        H.waitForBooks("Dune")
        H.eq(2, #StandIn.requests(SLUM), "times the mirrors were looked up")
        H.eq(1, #searches("quiet.libgen.test"), "searches of the mirror that hadn't answered")
        H.eq(3, #searches("good.libgen.test"), "searches of the other")
    end)

    it("says when no mirror answers, finding where they've moved to once told to try again", function()
        serveMirrors({ "gone.libgen.test" })
        StandIn.serve("https://gone.libgen.test/index.php", { silent = true })
        H.startSearch("dune")
        H.waitForError("Library Genesis didn't answer")
        H.shot("search-failed")

        serveMirrors({ "moved.libgen.test" }, StandIn.book("Dune"))
        H.tapButton("Try again")
        H.waitForBooks("Dune")
    end)

    it("offers to search another site while Library Genesis is too busy", function()
        StandIn.serveLibgen()
        StandIn.serve(StandIn.LIBGEN .. "/index.php", { status = 500, body = fixtures.LIBGEN_BUSY })
        StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({ fixtures.ARCHIVE_EMMA }))
        H.startSearch("emma")
        H.waitForError("Library Genesis is too busy to search right now")

        H.tapButton("Choose sites…")
        H.tapButton("Internet Archive")
        H.tapButton("✓ Library Genesis")
        H.shot("search-choose-sites")
        H.tapButton("Search")
        H.waitForBooks("Emma : a novel")
        H.eq(1, #searches(), "searches of Library Genesis")
    end)

    -- (which asks them one after another)
    for _, way in ipairs({ { "" }, { ", with KOReader's own HTTP", without_curl = true } }) do
        it("shows the books of sites that answer, and why one couldn't be searched, to try again" .. way[1], function()
            if way.without_curl then
                StandIn.withoutCurl()
            end
            StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({ fixtures.ARCHIVE_EMMA }))
            StandIn.serve(GUTENBERG_SEARCH, { status = 503, body = "<html>Unavailable</html>" })
            local since = #H.notifications
            H.startSearch("emma", { "Internet Archive", "Project Gutenberg" })
            local menu = H.waitForBooks("Emma : a novel")
            H.waitForNotification("Project Gutenberg couldn't be searched", 30, since)
            H.shot("search-one-site-failed")

            H.tapEntry(menu, "Project Gutenberg couldn't be searched")
            H.waitForError("Project Gutenberg answered with an error (HTTP 503)")
            StandIn.serve(GUTENBERG_SEARCH, gutenbergResults({ { 158, "Emma", "Jane Austen" } }))
            H.tapButton("Try again")
            menu = H.waitForBooks("Emma : a novel", "Emma")
            H.eq(2, #menu.item_table, "entries, with nothing after the books")
            H.eq(1, #StandIn.requests(ARCHIVE_SEARCH), "searches of Internet Archive")
        end)
    end

    it("says why each site failed when they all do, offering what fixes one, or that none answered", function()
        StandIn.serve(GUTENBERG_SEARCH, { status = 503, body = "<html>Unavailable</html>" })
        -- (after the one nothing fixes)
        StandIn.serve(ARCHIVE_SEARCH, { delay = 1, body = fixtures.archiveResults({ { book = "Emma" } }) })
        H.startSearch("emma", { "Internet Archive", "Project Gutenberg" })
        H.waitForError("Search failed:\n")
        local text = H.errorShown()
        H.includes(text, "\nProject Gutenberg answered with an error (HTTP 503)")
        H.includes(text, "\nInternet Archive: the site's results couldn't be read")
        assert(H.findButton("Check for updates"), "what fixes Internet Archive's error isn't offered")
        H.shot("search-every-site-failed")

        StandIn.serve(GUTENBERG_SEARCH, { silent = true })
        StandIn.serve(ARCHIVE_SEARCH, { silent = true })
        H.tapButton("Try again")
        H.waitForError("Search failed: none of the sites answered (")
        StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({ fixtures.ARCHIVE_EMMA }))
        H.tapButton("Try again")
        H.waitForBooks("Emma : a novel")
    end)

    it("goes back to the search box to change a search that found nothing, or from the results", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        local index = StandIn.LIBGEN .. "/index.php"
        StandIn.serve(index, { containing = "req=dnue&", body = fixtures.libgenNoResults() })
        StandIn.serve(index, { containing = "req=emma&", body = fixtures.libgenResults({ StandIn.book("Emma") }) })
        H.startSearch("dnue")
        H.includes(H.plain(H.waitForMessage("Library Genesis found no books for")), "“dnue”. Check the spelling")
        H.shot("search-found-nothing")
        H.tapButton("Change the search")
        changeSearch("dnue", "dune")
        tapInResultsMenu(H.waitForBooks("Dune"), "Search for something else…")
        changeSearch("dune", "emma")
        H.waitForBooks("Emma")
    end)

    it("says when what's found is in other languages, to look through more or choose those", function()
        serveGutenbergPages(EMMA_IN_GERMAN, LADY_SUSAN)
        H.startSearch("austen", "Project Gutenberg")
        H.waitForMessage("Project Gutenberg listed 1 result, but it isn't in the languages and file types you've")
        H.tapButton("Keep searching")
        H.tapIcon(H.waitForBooks("Lady Susan"), "close")

        H.tapButton("Search")
        H.waitForMessage("but it isn't in the languages")
        H.tapButton("Languages…")
        local list = H.waitForWindow("Preferred Languages")
        H.tapEntry(list, "☐ German")
        H.tapIcon(list, "close")
        H.waitForBooks("Emma: Roman")
    end)

    it("goes back to what was there once a search is called off, or loading more is", function()
        local function callOff(back_to)
            H.tapButton("Cancel")
            H.waitUnlessError("what was there before", function()
                return H.frontWindow() == back_to
            end)
        end
        StandIn.serve(ARCHIVE_SEARCH, { delay = 2, body = fixtures.archiveResults({ fixtures.ARCHIVE_EMMA }) })
        local _, search_box = H.startSearch("austen", "Internet Archive")
        callOff(search_box)
        -- (nor is what it would have found shown later)
        assert(not H.poll(4, function()
            return H.frontWindow() ~= search_box
        end), "something was shown once the search was called off")

        serveArchivePages("Emma", "Persuasion")
        StandIn.serve(ARCHIVE_SEARCH, { containing = "page=2&", delay = 60 })
        H.tapButton("Search")
        local menu = H.waitForBooks("Emma")
        H.tapEntry(menu, "Load more")
        H.waitForWindow("Loading more books...")
        callOff(menu)
        serveArchivePages("Emma", "Persuasion")
        H.tapEntry(menu, "Load more")
        H.waitForBooks("Emma", "Persuasion")
    end)

    it("says when more can't be loaded, then loads what comes after the books shown once told to try again", function()
        serveArchivePages("Emma", "Persuasion", "Sanditon")
        StandIn.serve(ARCHIVE_SEARCH, { containing = "page=2&", status = 503, body = "<html>Unavailable</html>" })
        H.startSearch("austen", "Internet Archive")
        local menu = H.waitForBooks("Emma")
        H.tapEntry(menu, "Load more")
        H.waitForError("Loading more books failed: Internet Archive answered with an error (HTTP 503)")
        H.shot("search-load-more-failed")
        H.tapButton("Close")

        -- (that page again, rather than the one after it)
        H.tapEntry(menu, "Load more")
        H.waitForError("HTTP 503")
        serveArchivePages("Emma", "Persuasion", "Sanditon")
        H.tapButton("Try again")
        H.waitForBooks("Emma", "Persuasion")
        H.tapEntry(menu, "Load more")
        H.waitForBooks("Emma", "Persuasion", "Sanditon")
        H.eq(3, #menu.item_table, "entries, with nothing after the books")
    end)

    it("says when what's loaded is in other languages, then loads what comes after that", function()
        serveGutenbergPages(LADY_SUSAN, EMMA_IN_GERMAN, { 158, "Emma", "Jane Austen" })
        H.startSearch("austen", "Project Gutenberg")
        local menu = H.waitForBooks("Lady Susan")
        H.tapEntry(menu, "Load more")
        H.waitForMessage("The next result isn't in the languages and file types chosen. Load more to keep looking.")
        H.tapAt(20, 20)
        H.tapEntry(menu, "Load more")
        H.waitForBooks("Lady Susan", "Emma")
    end)

    it("shows more of the sites whose next books load, and which site's didn't, to try it again", function()
        local menu = searchTwoSites()
        StandIn.serve(GUTENBERG_SEARCH, { containing = "start_index=26", status = 503, body = "<html>Busy</html>" })
        local since = #H.notifications
        H.tapEntry(menu, "Load more")
        H.waitForNotification("Project Gutenberg couldn't be searched", 30, since)
        H.waitForBooks("Emma", "Lady Susan", "Persuasion")

        H.tapEntry(menu, "Project Gutenberg couldn't be searched")
        H.waitForError("Project Gutenberg answered with an error (HTTP 503)")
        serveGutenbergPages(LADY_SUSAN, { 161, "Sense and Sensibility", "Jane Austen" })
        H.tapButton("Try again")
        H.waitForBooks("Emma", "Lady Susan", "Persuasion", "Sense and Sensibility")
    end)

    it("shows a recent search again without asking the site again", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        H.startSearch("dune herbert")
        H.tapIcon(H.waitForBooks("Dune"), "close")
        local search_box = H.waitForWindow("Search for books")

        search_box:setInputText("something else")
        H.tapButton("Recent")
        H.tapButton("dune herbert")
        H.waitForBooks("Dune")
        H.eq("dune herbert", search_box:getInputText(), "in the search box")
        H.eq(1, #searches(), "searches of Library Genesis")
    end)

    it("shows what was found before without a connection, and searches the other sites once Wi-Fi is on", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({ fixtures.ARCHIVE_EMMA }))
        H.startSearch("dune")
        H.waitForBooks("Dune")
        H.closeAll()

        StandIn.setWifi(false)
        H.startSearch("dune", { "Library Genesis", "Internet Archive" })
        H.tapEntry(H.waitForBooks("Dune"), "Internet Archive couldn't be searched")
        H.waitForError("no internet connection")
        H.shot("search-offline")
        H.eq(0, #StandIn.requests(ARCHIVE_SEARCH), "searches of Internet Archive")

        H.tapButton("Turn on Wi-Fi")
        H.waitForBooks("Dune", "Emma : a novel")
        H.eq(1, #searches(), "searches of Library Genesis")
    end)

    it("shows only the books of a file type, or that have been downloaded, without searching again", function()
        addBook("Dune")
        StandIn.serveLibgen(
            StandIn.book("Children of Dune"),
            StandIn.book("Dune"),
            StandIn.book("Dune Messiah", { file_type = "pdf" })
        )
        H.startSearch("dune")
        local menu = H.waitForBooks("Children of Dune", "Dune", "Dune Messiah")

        tapInResultsMenu(menu, "File types: All")
        local list = H.waitForWindow("File types")
        H.tapEntry(list, "☑ PDF (1)")
        H.tapIcon(list, "close")
        H.waitForBooks("Children of Dune", "Dune")
        H.eq("dune · 2 of 3 books", H.plain(menu.title_bar.title), "title")

        tapInResultsMenu(menu, "Downloaded: All")
        list = H.waitForWindow("Downloaded")
        H.tapEntry(list, "☑ No (1)")
        H.tapIcon(list, "close")
        H.waitForBooks("Dune")

        tapInResultsMenu(menu, "Show all 3 books")
        H.waitForBooks("Children of Dune", "Dune", "Dune Messiah")
        H.eq(1, #searches(), "searches")
    end)

    it("shows only one site's books, and loads more of them alone", function()
        local menu = searchTwoSites()
        tapInResultsMenu(menu, "Sites: All")
        local list = H.waitForWindow("Sites")
        H.tapEntry(list, "☑ Project Gutenberg (1)")
        H.tapIcon(list, "close")
        H.tapEntry(H.waitForBooks("Emma"), "Load more")
        H.waitForBooks("Emma", "Persuasion")
        H.eq(1, #StandIn.requests(GUTENBERG_SEARCH), "searches of Project Gutenberg")

        tapInResultsMenu(menu, "Show all 3 books")
        H.waitForBooks("Emma", "Lady Susan", "Persuasion")
    end)

    it("looks through the books found for a title or author, unless none have it", function()
        -- enough for several pages, whose number can be tapped to look through them too
        local books = { StandIn.book("Emma", { authors = "Jane Austen" }) }
        for i = 1, 25 do
            table.insert(books, StandIn.book("Dune " .. i))
        end
        StandIn.serveLibgen(unpack(books))
        local menu = H.search("classics")
        H.tap(menu.page_info_text)
        H.typeAndTap("dune 25", "Search…")
        H.waitForBooks("Dune 25")

        tapInResultsMenu(menu, "Looking for “dune 25”…")
        H.typeAndTap("austen", "Look through")
        H.waitForBooks("Emma")

        tapInResultsMenu(menu, "Looking for “austen”…")
        H.typeAndTap("dickens", "Look through")
        H.waitForMessage("None of the books found have")
        H.waitForBooks("Emma")
    end)

    it("finds more once other file types are chosen from the results", function()
        Settings:setPreferredFileTypes({ "epub" })
        StandIn.serveLibgen(StandIn.book("Dune"), StandIn.book("Dune Messiah", { file_type = "pdf" }))
        H.startSearch("dune")
        local menu = H.waitForBooks("Dune")

        tapInResultsMenu(menu, "Change sites, languages or file types…")
        H.tapButton("File types…")
        local list = H.waitForWindow("Preferred File Types")
        H.tapEntry(list, "☐ pdf")
        H.tapIcon(list, "close")
        H.waitForBooks("Dune", "Dune Messiah")
    end)

    it("leaves the results and the sites ticked as they were when choosing other sites is called off", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        H.startSearch("dune")
        tapInResultsMenu(H.waitForBooks("Dune"), "Change sites, languages or file types…")
        H.tapButton("Choose sites…")
        H.tapButton("Internet Archive")
        H.tapButton("✓ Library Genesis")
        H.tapButton("Cancel")
        H.tapIcon(H.waitForBooks("Dune"), "close")
        H.waitForButton("Sites: Library Genesis")
    end)

    it("looks for the text selected in a book", function()
        StandIn.serveLibgen(StandIn.book("Emma"))
        H.tickSites()
        H.fileManager():openFile(addBook("Emma"))
        -- (with nothing over it, such as what KOReader says once it starts)
        local document = H.waitUnlessError("the book to open", function()
            local reader = ReaderUI.instance
            return reader and H.windows()[1] == reader and reader.document
        end)
        local text = document:findText("Emma, paragraph", 0, 0, true, nil, false, 1)[1]
        local box = document:getScreenBoxesFromPositions(text.start, text["end"])[1]
        -- (from near one end of it to near the other)
        for _, touch in ipairs({ { "hold", 0.1 }, { "hold_pan", 0.9 }, { "hold_release", 0.9 } }) do
            UIManager:sendEvent(Event:new("Gesture", {
                ges = touch[1],
                pos = Geom:new { x = box.x + box.w * touch[2], y = box.y + box.h / 2, w = 0, h = 0 },
                time = time.now(),
            }))
            H.pump()
        end
        H.tapButton("Search Kindle Fetch")
        H.eq("Emma, paragraph", H.waitForWindow("Search for books"):getInputText(), "in the search box")
        H.shot("search-selected-text")

        H.tapButton("Search")
        H.waitForBooks("Emma")
        H.includes(searches()[1].query, "req=Emma%2C%20paragraph&")
    end)

    it("looks for more by the author of a book held in the file browser", function()
        local path = addBook("Persuasion", { authors = "Jane Austen" })
        H.fileManager():onRefresh()
        -- (once KOReader has looked up who it's by, in the background)
        H.waitUnlessError("the author in the book's menu", function()
            H.closeAll()
            H.hold(H.find(function(widget)
                return widget.onHoldSelect and widget.entry.path == path
            end))
            return H.findButton("More by this author")
        end)
        H.tapButton("More by this author")
        H.eq("Jane Austen", H.waitForWindow("Search for books"):getInputText(), "in the search box")
    end)

    it("asks which of several books in one on Internet Archive to download", function()
        local second = StandIn.book("Emma Vol 2")
        StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({ fixtures.ARCHIVE_EMMA }))
        StandIn.serve(
            ARCHIVE .. "/metadata/emma00aust/files",
            fixtures.archiveFiles({
                { name = "Emma_Vol_1.epub", format = "EPUB", size = "900000" },
                { name = "Emma_Vol_2.epub", format = "EPUB", md5 = second.md5 },
                { name = "Emma.pdf", format = "Text PDF" },
            })
        )
        StandIn.serve(ARCHIVE .. "/download/emma00aust/Emma_Vol_2.epub", { file = second.path })
        H.startSearch("emma", "Internet Archive")
        H.download(H.waitForBooks("Emma : a novel"), "Emma : a novel")
        -- rather than those that are only lent
        H.includes(StandIn.requests(ARCHIVE_SEARCH)[1].query, "NOT%20access-restricted-item%3Atrue")

        H.tapEntry(H.waitForWindow("Choose one of these 2 to download"), "Emma Vol 2")
        H.waitForDownloadPrompt()
        H.tapButton("Download")
        H.waitForDownload(H.pathOf("Emma Vol 2"), second.md5)
    end)

    it("finds books on Project Gutenberg, but not recordings or other languages, and downloads one", function()
        local emma = StandIn.book("Emma")
        StandIn.serve(
            GUTENBERG_SEARCH,
            gutenbergResults({
                { 158, "Emma", "Jane Austen" },
                { 20001, "Emma, read aloud", "Jane Austen", fixtures.GUTENBERG_RECORDING_ICON },
                EMMA_IN_GERMAN,
            })
        )
        StandIn.serve(
            GUTENBERG .. "/ebooks/158.opds",
            '<feed xmlns="http://www.w3.org/2005/Atom"><entry><link type="application/epub+zip" '
                .. 'rel="http://opds-spec.org/acquisition" href="'
                .. GUTENBERG
                .. '/ebooks/158.epub3.images"/></entry></feed>'
        )
        StandIn.serve(GUTENBERG .. "/ebooks/158.epub3.images", { file = emma.path })
        H.startSearch("emma", "Project Gutenberg")
        H.download(H.waitForBooks("Emma"), "Emma")
        H.waitForDownload(H.pathOf("Emma"), emma.md5)
    end)
end)
