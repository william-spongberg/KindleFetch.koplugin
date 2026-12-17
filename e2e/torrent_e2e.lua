local H = require("helpers")

-- a torrent of a Calibre-like folder holding Pride and Prejudice, seeded with Transmission by e2e/run.sh where it's
-- installed, from this computer
local torrent_path = os.getenv("E2E_TORRENT_FILE")
local magnet = os.getenv("E2E_TORRENT_MAGNET")
local peer = os.getenv("E2E_TORRENT_PEER")
local seeded_book = os.getenv("E2E_TORRENT_BOOK")
-- the same book named by its md5, as Library Genesis' and Anna's Archive's torrents name theirs, and the torrent's
-- tracker, also on this computer, where Python's installed to run it (see e2e/tracker.py)
local md5_book = os.getenv("E2E_TORRENT_MD5_BOOK")
local tracker = os.getenv("E2E_TORRENT_TRACKER")

describe("Torrent libraries", function()
    after_each(H.closeAll)
    -- the book downloaded, removed once read, as other tests find the book they download by looking in the folder
    local downloaded
    after_each(function()
        if downloaded then
            H.removeBook(downloaded)
            downloaded = nil
        end
    end)

    if not (torrent_path and magnet and peer and seeded_book and md5_book) then
        pending("needs Transmission installed, for e2e/run.sh to seed a torrent")
        return
    end

    local Settings = require("settings.settings")
    local Libraries = require("api.libraries")
    local md5 = require("ffi/sha2").md5
    -- starting with no libraries, and leaving none behind
    local function removeLibraries()
        for _, library in ipairs(Settings:getLibraries()) do
            Libraries.remove(library.id)
        end
    end
    before_each(removeLibraries)
    after_each(removeLibraries)

    -- the bytes of the file at path
    local function readFile(path)
        local file = assert(io.open(path, "rb"), "no file at " .. path)
        local data = file:read("*a")
        file:close()
        return data
    end

    -- type into the boxes of the dialog showing with them, and tap one of its buttons
    local function typeAndTap(texts, button)
        local dialog = H.waitFor("a dialog to type in", 10, function()
            return H.find(function(widget)
                return widget.input_fields and widget.getFields
            end)
        end)
        for i, text in pairs(texts) do
            dialog.input_fields[i]:setText(text)
        end
        H.tapButton(button, dialog)
    end

    -- open Your Libraries in the settings: its menu
    local function openLibraries()
        H.openMainMenu({ "Kindle Fetch", "Settings" })
        local settings = H.waitFor("the settings", 10, function()
            return H.find(function(widget)
                return widget.title == "Kindle Fetch Settings" and widget.item_table
            end)
        end)
        H.tapMenuEntry(settings, function(item)
            return item.text and item.text:find("^Your Libraries:")
        end)
        return H.waitFor("the libraries", 10, function()
            return H.find(function(widget)
                return widget.title == "Your Libraries" and widget.item_table
            end)
        end)
    end

    -- open Your Libraries in the settings, then Add a library…, then say it's a torrent
    local function openAdding()
        local libraries = openLibraries()
        H.tapMenuEntry(libraries, function(item)
            return item.text == "Add a library…"
        end)
        H.waitFor("being asked what kind of library", 10, function()
            return H.findButton("A torrent from your computer")
        end)
        H.tapButton("A torrent from your computer")
    end

    -- add the torrent (its .torrent file, or magnet link) seeded from address
    local function addTorrent(source, address)
        openAdding()
        local since = #H.notifications
        typeAndTap({ source, address, "" }, "Add")
        H.waitForNotification("Added ", 60, since)
        return assert(Settings:getLibraries()[1], "the library wasn't added")
    end

    -- search the library for Pride and Prejudice (or what's searched for, as title), and start downloading it,
    -- returning the book
    local function startDownload(library, query, title)
        local menu = H.search(query or "pride", { library.name })
        local books = H.books(menu)
        -- (and nothing else, as the folder's metadata.opf isn't a book)
        H.eq(1, #books, "books found")
        local book = books[1]
        H.eq(title or "Pride and Prejudice", book.display_title, "book found")
        H.eq("Jane Austen", book.authors, "its author")
        H.eq("epub", book.file_type, "its file type")
        H.shot("torrent-search-" .. (query or "pride"):gsub("%s+", "-"))

        H.tapBook(menu, book)
        H.waitFor("the download prompt", 60, function()
            return H.findButton("Download")
        end)
        H.tapButton("Download")
        if H.poll(2, function()
            return H.findButton("Overwrite")
        end) then
            H.tapButton("Overwrite")
        end
        return book
    end

    -- download Pride and Prejudice from the library (or what's searched for, as title, the book seeded as path),
    -- checking it's the book seeded, and open it
    local function downloadAndRead(library, query, title, path)
        local book = startDownload(library, query, title)
        -- (as Transmission takes turns unchoking its peers, every 10 seconds)
        H.waitFor("the download to finish", 120, function()
            local failure = H.errorShown()
            if failure then
                error(failure, 0)
            end
            return H.findButton("Read now")
        end)
        local downloaded_path = H.books_dir .. "/" .. book.title .. "." .. book.file_type
        downloaded = downloaded_path
        H.eq(md5(readFile(path or seeded_book)), md5(readFile(downloaded_path)), "md5 of the book, as the one seeded")

        H.tapButton("Read now")
        local ReaderUI = require("apps/reader/readerui")
        local reader = H.waitFor("the book to open", 120, function()
            return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance
        end)
        H.eq(downloaded_path, reader.document.file, "book opened")
        assert(reader.document:getPageCount() > 0, "the book has no pages")
    end

    it("adds a torrent from your computer, searches it, and downloads and opens a book from it", function()
        local library = addTorrent(torrent_path, peer)
        H.eq("torrent", library.kind, "its kind")
        H.eq("Books", library.name, "its name, the torrent's")
        downloadAndRead(library)
    end)

    it("adds a torrent from a magnet link, fetching its details from the computer", function()
        local library = addTorrent(magnet, peer)
        H.eq("Books", library.name, "its name, as the link has it")
        H.eq(magnet:match("btih:(%x+)"):lower(), library.info_hash, "its info hash")
        downloadAndRead(library)
    end)

    it("finds the computer with the torrent's trackers, where it's given no address", function()
        if not tracker then
            pending("needs Python, for e2e/run.sh to run the torrent's tracker")
            return
        end
        openAdding()
        local since = #H.notifications
        typeAndTap({ torrent_path, "", "" }, "Use the torrent's trackers: off")
        -- (in a message that stays until it's tapped away, as it mustn't be missed)
        local notice = H.waitFor("being told others will see the e-reader", 10, function()
            return H.find(function(widget)
                return type(widget.text) == "string"
                    and widget.text:find("will see this e-reader's internet address", 1, true)
            end)
        end)
        H.shot("torrent-trackers-on")
        H.tap(notice)
        H.pump()
        H.waitFor("the trackers turned on", 10, function()
            return H.findButton("Use the torrent's trackers: on")
        end)
        typeAndTap({}, "Add")
        H.waitForNotification("Added ", 60, since)
        local library = assert(Settings:getLibraries()[1], "the library wasn't added")
        H.eq(true, library.trackers, "its trackers used")
        H.eq(0, #library.peers, "its addresses")
        downloadAndRead(library)
    end)

    -- as Anna's Archive's metadata gives the titles of its torrents' books, which are named by their AACIDs or md5s
    it("imports titles for the books named by md5, then downloads and opens one found by its title", function()
        local library = addTorrent(torrent_path, peer)
        local records = torrent_path:match("^(.*)/") .. "/records.jsonl"
        local file = assert(io.open(records, "w"))
        file:write(
            string.format('{"md5":"%s","title":"A Copy of Pride","author":"Jane Austen"}\n', md5(readFile(md5_book)))
        )
        file:close()

        H.tapMenuEntry(openLibraries(), function(item)
            return item.text and item.text:find("^Books")
        end)
        H.waitFor("the library's choices", 10, function()
            return H.findButton("Edit…")
        end)
        H.tapButton("Edit…")
        H.waitFor("the library's details", 10, function()
            return H.findButton("Import titles…")
        end)
        H.shot("torrent-edit")
        H.tapButton("Import titles…")
        local chooser = H.waitFor("the file chooser", 10, function()
            return H.find(function(widget)
                return widget.onConfirm and widget.file_filter
            end)
        end)
        assert(chooser.file_filter("records.jsonl"), "the chooser doesn't offer the metadata file")
        local since = #H.notifications
        chooser.onConfirm(records)
        H.waitForNotification("1 of the 3 files of Books have titles now", 60, since)
        H.closeAll()

        downloadAndRead(library, "copy of pride", "A Copy of Pride", md5_book)
    end)

    it("says when the computer doesn't answer", function()
        -- (a port nothing listens on)
        local library = addTorrent(torrent_path, peer:gsub(":%d+$", ":1"))
        startDownload(library)
        local failure = H.waitFor("the download to fail", 60, function()
            return H.errorShown()
        end)
        assert(failure:find("your computer didn't answer", 1, true), failure)
        H.shot("torrent-unreachable")
        H.dismissError()
    end)
end)
