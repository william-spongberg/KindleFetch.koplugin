local H = require("helpers")

describe("Internet Archive", function()
    after_each(H.closeAll)
    -- the book downloaded, removed once read, as other tests find the book they download by looking in the folder
    local downloaded
    after_each(function()
        if downloaded then
            H.removeBook(downloaded)
            downloaded = nil
        end
    end)

    -- Project Gutenberg's Pride and Prejudice, a small epub, not one from a scan, which can be hundreds of megabytes
    local function isGutenbergEpub(book)
        return book.file_type == "epub"
            and book.identifier:find("gut$") ~= nil
            and book.title:lower() == "pride and prejudice"
            and book.authors:lower():find("austen", 1, true) ~= nil
    end

    it("finds books that anyone can download, and shows their covers", function()
        local menu = H.search(H.BOOK_QUERY, "Internet Archive")

        local books = H.books(menu)
        assert(#books >= 10, "only found " .. #books .. " books")
        local preferred = {}
        for _, file_type in ipairs(require("settings.settings"):getPreferredFileTypes()) do
            preferred[file_type] = true
        end
        for _, book in ipairs(books) do
            H.eq("archive", book.source, "source")
            assert(book.id == "archive_" .. book.identifier, "bad id " .. tostring(book.id))
            assert(book.title ~= "", "book without a title")
            assert(preferred[book.file_type], book.title .. " is a " .. book.file_type)
        end
        H.eq(H.BOOK_QUERY .. " · " .. #books .. "+ books", H.plain(menu.title), "title")

        -- covers download in the background, then the menu is redrawn with them
        H.waitFor("covers to be shown", 90, function()
            return H.find(function(widget)
                return widget.file and widget.file:find("kindlefetch_covers", 1, true)
            end, menu)
        end)
        H.shot("archive-search-results")
    end)

    -- rather than once both have answered, as Library Genesis can take a minute or more when its mirrors never answer
    it("is searched at once with Library Genesis, each one's books shown as soon as they're found", function()
        local MultiSearch = require("api.multisearch")
        local plugin = H.startSearch(H.BOOK_QUERY, { "Library Genesis", "Internet Archive" })
        local function booksFrom(menu, source)
            local count = 0
            for _, book in ipairs(H.books(menu)) do
                count = count + (book.source == source and 1 or 0)
            end
            return count
        end
        local menu = H.waitFor("the first site's books", 240, function()
            assert(not H.errorShown(), H.errorShown())
            return plugin.books_menu and H.isShown(plugin.books_menu) and plugin.books_menu
        end)
        -- each with the site it was found on, as several were searched
        assert(menu.source_name, "the books don't say which site they're from")
        -- whichever site was first, the end of the list says the other is still being searched
        local pending = plugin.search:pendingSources()
        if #pending > 0 then
            local last = menu.item_table[#menu.item_table]
            H.eq("Still searching " .. MultiSearch.sitesName(pending) .. "…", last.text, "the end of the list")
            H.eq(0, booksFrom(menu, pending[1]), "books from a site still being searched")
            H.shot("archive-searched-with-libgen")
        end

        -- then the other's books are added, or it says why it couldn't be searched, over the books found
        H.waitFor("both searches to finish", 240, function()
            return plugin.search:isDone()
        end)
        H.pump()
        menu = plugin.books_menu
        local last = menu.item_table[#menu.item_table]
        assert(not last.still_searching, "still says it's searching once it has finished")
        assert(booksFrom(menu, "archive") > 0, "none of the books are from Internet Archive")
    end)

    it("downloads a book and opens it", function()
        local menu = H.search(H.BOOK_QUERY, "Internet Archive")
        local book
        for _, found in ipairs(H.books(menu)) do
            if isGutenbergEpub(found) then
                book = found
                break
            end
        end
        assert(book, "Project Gutenberg's Pride and Prejudice wasn't found")

        H.tapBook(menu, book)
        H.waitForDownloadPrompt()
        H.shot("archive-download-prompt")
        H.confirmDownload()

        H.waitFor("the download to finish", 300, function()
            local failure = H.errorShown()
            if failure then
                error(failure, 0)
            end
            return H.findButton("Read now")
        end)

        local path = H.books_dir .. "/" .. book.title .. ".epub"
        downloaded = path
        local file = io.open(path, "rb")
        assert(file, "no book at " .. path)
        -- an epub is a zip file
        H.eq("PK", file:read(2), "start of the book")
        file:close()

        H.tapButton("Read now")
        local ReaderUI = require("apps/reader/readerui")
        local reader = H.waitFor("the book to open", 120, function()
            return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance
        end)
        H.eq(path, reader.document.file, "book opened")
        assert(reader.document:getPageCount() > 0, "the book has no pages")
        H.shot("archive-reading")
    end)
end)
