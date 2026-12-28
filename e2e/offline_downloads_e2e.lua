local ffi = require("ffi")
local Blitbuffer = require("ffi/blitbuffer")
local Event = require("ui/event")
local MD5 = require("ffi/MD5")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local fixtures = require("fixtures")
local H = require("helpers")
local StandIn = require("standin")
local CurlVersion = require("util.curlversion")
local Settings = require("settings.settings")

StandIn.describe("downloading", function()
    local PATH = os.getenv("PATH")

    -- put back what some of these change
    after_each(function()
        G_reader_settings:delSetting("wifi_enable_action")
        ffi.C.setenv("PATH", PATH, 1)
        CurlVersion.forgetVersion()
        H.fileManager().file_chooser:changeToPath(H.books_dir)
    end)

    -- have a shell script be run in place of the command called name, returning the file with all it's given
    local function standInFor(name, script)
        local folder = H.work_dir .. "/" .. name
        local given = folder .. "/given"
        lfs.mkdir(folder)
        H.writeFile(given, "")
        H.writeFile(folder .. "/" .. name, string.format('#!/bin/sh\necho "$*" >>"%s"\n%s\n', given, script))
        os.execute("chmod +x '" .. folder .. "/" .. name .. "'")
        ffi.C.setenv("PATH", folder .. ":" .. PATH, 1)
        return given
    end

    -- a book that takes a while to download where it's sent slowly (see sendSlowly)
    local function longBook(title)
        return StandIn.book(title, { paragraphs = 2000 })
    end

    -- have the book sent as answer says (see StandIn.serve), or at once and whole
    local function send(book, answer)
        answer = answer or {}
        answer.containing = answer.containing or book.md5
        answer.file = not answer.body and book.path or nil
        StandIn.serve(StandIn.LIBGEN .. "/get.php", answer)
    end
    -- have it take a minute to send, or until send is called for the rest of it
    local function sendSlowly(book)
        send(book, { rate = math.floor(lfs.attributes(book.path, "size") / 60) })
    end

    -- the requests made of the mirror so far for links to the book, or for the book
    local function linkRequests()
        return StandIn.requests(StandIn.LIBGEN .. "/ads.php")
    end
    local function bookRequests()
        return StandIn.requests(StandIn.LIBGEN .. "/get.php")
    end

    -- have only these books be found, searching for them
    local function search(...)
        StandIn.serveLibgen(...)
        return H.search("dune")
    end

    -- download again from the message saying that it failed
    local function tryAgain()
        H.tapButton("Try again")
        H.waitForDownloadPrompt()
        H.tapButton("Download")
    end

    local function findText(text)
        return H.find(function(widget)
            return type(widget.text) == "string" and widget.text:find(text, 1, true)
        end)
    end
    local function waitForText(text)
        H.waitUnlessError(text, function()
            return findText(text)
        end)
    end

    -- wait for some of the book to arrive, as its progress says
    local function waitForSome()
        waitForText("% · ")
    end

    -- wait for a notification like "Downloaded “Dune”", after the first `since` of them
    local function waitForNotification(what, title, since)
        H.eq(what .. " “" .. title .. "”", H.plain(H.waitForNotification(what, 30, since)), "notification")
    end

    local function partsLeft()
        local find = io.popen("find '" .. H.books_dir .. "' -name '*.part'")
        local parts = find:read("*a")
        find:close()
        return parts
    end

    -- wait for curl to stop downloading the book, checking that it leaves nothing of it
    local function isCurlRunning()
        -- (looked for in a way that doesn't find the command that's looking)
        return os.execute("grep -qs '" .. H.books_dir .. "/.*[D]une.epub.part' /proc/[0-9]*/cmdline") == 0
    end
    local function assertCurlStops()
        H.waitFor("curl to stop", 30, function()
            return not isCurlRunning()
        end)
        H.eq("", partsLeft(), "parts of books left behind")
        assert(not lfs.attributes(H.pathOf("Dune")), "half a book was kept")
    end

    -- a book in the list of downloads, by its title and how it's going
    local function listed(title, progress)
        return H.find(function(widget)
            return widget.onTapSelectButton
                and H.plain(widget.text or ""):find("^" .. title .. " ·\u{00A0}" .. progress)
        end)
    end
    local function waitForListed(title, progress)
        return H.waitUnlessError(title .. " to be listed as " .. progress, function()
            return listed(title, progress)
        end)
    end

    it("says when a book isn't the one listed, and gets it from another mirror when tried again", function()
        local dune, other = StandIn.book("Dune"), "other.libgen.test"
        StandIn.serveLibgen(dune)
        send(dune, { body = fixtures.bookFile("epub", 5000) })
        StandIn.listSites({ libgen = { StandIn.LIBGEN:match("//(.*)"), other } })
        StandIn.serve("https://" .. other .. "/ads.php", fixtures.libgenAds(dune.md5))
        StandIn.serve("https://" .. other .. "/get.php", { file = dune.path })

        H.download(H.search("dune"), "Dune")
        H.waitForError("doesn't match the one listed")
        H.shot("downloads-not-the-book")
        assert(not lfs.attributes(H.pathOf("Dune")), "kept what isn't the book")
        H.eq("", partsLeft(), "parts of books left behind")

        tryAgain()
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
        H.eq(1, #bookRequests(), "times the first mirror was asked for the book")
    end)

    it("says in Downloads why a hidden one failed, as with a web page in place of the book, to try it again", function()
        local dune = StandIn.book("Dune")
        local menu = search(dune)
        send(dune, { body = "<html><head><title>Come back later</title></head></html>", delay = 1 })
        local since = #H.notifications
        H.download(menu, "Dune")
        H.tapButton("Hide")
        waitForNotification("Couldn't download", "Dune", since)
        assert(not H.errorShown(), "the message covers what's being done meanwhile")
        H.eq("", partsLeft(), "parts of books left behind")

        H.openMainMenu({ "Kindle Fetch", "Downloads" })
        H.tap(waitForListed("Dune", "Failed"))
        H.waitForError("Library Genesis sent a web page rather than the book")

        send(dune)
        tryAgain()
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
        H.tapButton("Not now")

        H.openMainMenu({ "Kindle Fetch", "Downloads" })
        waitForListed("Dune", "Downloaded")
        assert(not listed("Dune", "Failed"), "still listed as failed")
    end)

    it("says when every mirror answers with an error, and gets the book once one has it", function()
        local dune, mirrors = StandIn.book("Dune"), { StandIn.LIBGEN, "https://other.libgen.test" }
        StandIn.serveLibgen(dune)
        StandIn.listSites({ libgen = { mirrors[1]:match("//(.*)"), mirrors[2]:match("//(.*)") } })
        StandIn.serve("https://*/ads.php", { status = 503, body = "down for maintenance" })
        H.download(H.search("dune"), "Dune")
        H.waitForError("Library Genesis answered with an error (HTTP 503), try again later")
        for _, mirror in ipairs(mirrors) do
            assert(#StandIn.requests(mirror .. "/ads.php") > 0, mirror .. " wasn't asked")
        end

        StandIn.serve(mirrors[2] .. "/ads.php", fixtures.libgenAds(dune.md5))
        StandIn.serve(mirrors[2] .. "/get.php", { file = dune.path })
        tryAgain()
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
    end)

    it("says what the site answers in place of the book, until it sends it", function()
        local dune = StandIn.book("Dune")
        local menu = search(dune)
        local function download()
            H.download(menu, "Dune")
        end
        for _, answer in ipairs({
            { 403, "Library Genesis answered with an error (HTTP 403)" },
            { 404, "Library Genesis no longer has this book, so search for it again" },
            { 503, "Library Genesis is too busy to send books right now" },
        }) do
            send(dune, { status = answer[1], body = "not the book" })
            download()
            H.waitForError(answer[2])
            H.eq("", partsLeft(), "parts of books left behind")
            download = tryAgain
        end
        send(dune)
        tryAgain()
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
    end)

    it("stops at once where there isn't room for the book, and gets it once there is", function()
        local dune = longBook("Dune")
        local menu = search(dune)
        -- (more than any storage has)
        send(dune, { claims = "999999999999999", rate = 1000 })
        H.download(menu, "Dune")
        H.waitForError("there isn't enough room for it in ")
        H.shot("downloads-no-room")
        assertCurlStops()

        send(dune)
        tryAgain()
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
    end)

    it("says when its folder has gone, as with an SD card, and saves the book there once it's back", function()
        local dune, card, taken_out = longBook("Dune"), H.books_dir .. "/Card", H.work_dir .. "/card"
        lfs.mkdir(card)
        Settings:setDownloadDir(card)
        local menu = search(dune)
        sendSlowly(dune)
        H.download(menu, "Dune")
        waitForSome()
        assert(os.rename(card, taken_out))
        H.waitForError("as it doesn't exist, so choose another folder")
        H.includes(H.plain(H.errorShown()), "books can't be saved in " .. card)
        assertCurlStops()

        assert(os.rename(taken_out, card))
        send(dune)
        tryAgain()
        H.waitForDownload(card .. "/Dune.epub", dune.md5)
        H.eq("", partsLeft(), "parts of books left behind")
    end)

    it("carries on from where it stopped when the connection drops", function()
        local dune = StandIn.book("Dune")
        local menu = search(dune)
        local half = math.floor(lfs.attributes(dune.path, "size") / 2)
        send(dune, { stop_after = half })
        H.download(menu, "Dune")
        waitForText("The connection dropped, trying again...")

        send(dune)
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
        H.eq("bytes=" .. half .. "-", bookRequests()[2].headers.range, "what was asked for next")
    end)

    it("waits when Wi-Fi goes off, and carries on once it's back", function()
        local dune = longBook("Dune")
        local menu = search(dune)
        sendSlowly(dune)
        H.download(menu, "Dune")
        waitForSome()

        StandIn.setWifi(false)
        waitForText("Waiting for Wi-Fi...")
        H.shot("downloads-waiting-for-wifi")

        send(dune)
        StandIn.setWifi(true)
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
        H.eq(1, #linkRequests(), "links asked for")
        local range = bookRequests()[2].headers.range or ""
        assert(range:find("^bytes=[1-9]"), "it started again from the beginning")
    end)

    it("offers to turn Wi-Fi on where it's off, then downloads", function()
        local dune = StandIn.book("Dune")
        local menu = search(dune)
        StandIn.setWifi(false)
        H.download(menu, "Dune")
        H.waitForMessage("Do you want to turn on Wi-Fi?")
        H.tapButton("Turn on")
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
    end)

    it("waits for Wi-Fi where KOReader is set to do nothing about it being off, then downloads", function()
        G_reader_settings:saveSetting("wifi_enable_action", "ignore")
        local dune = StandIn.book("Dune")
        local menu = search(dune)
        StandIn.setWifi(false)
        H.download(menu, "Dune")
        waitForText("Waiting for Wi-Fi...")
        assert(not H.poll(3, function()
            return not findText("Waiting for Wi-Fi...")
        end), "it has stopped waiting")
        H.eq(0, #linkRequests(), "links asked for")

        -- (without a word from KOReader, as on some devices)
        StandIn.setWifi(true, true)
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
    end)

    -- as links only work for a while, and a device can sleep for longer
    it("waits while the device sleeps, then gets another link if its own has stopped working", function()
        local dune = longBook("Dune")
        local menu = search(dune)
        sendSlowly(dune)
        H.download(menu, "Dune")
        waitForSome()

        StandIn.setWifi(false, true)
        UIManager:broadcastEvent(Event:new("Suspend"))
        waitForText("Waiting for Wi-Fi...")
        send(dune, { status = 403, body = "this link has expired" })
        StandIn.serve(StandIn.LIBGEN .. "/ads.php", (fixtures.libgenAds(dune.md5):gsub("ABC123", "NEW456")))
        send(dune, { containing = "NEW456" })

        -- awake, with Wi-Fi a moment behind
        UIManager:broadcastEvent(Event:new("Resume"))
        H.pump()
        assert(findText("Waiting for Wi-Fi..."), "it doesn't wait for Wi-Fi")
        StandIn.setWifi(true, true)
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
    end)

    it("lists several as they download, and opens one that has finished while another carries on", function()
        local dune, messiah = longBook("Dune"), longBook("Dune Messiah")
        local menu = search(dune, messiah)
        for _, book in ipairs({ messiah, dune }) do
            sendSlowly(book)
            H.download(menu, book.title)
            H.tapButton("Hide")
        end

        local since = #H.notifications
        H.openMainMenu({ "Kindle Fetch", "Downloads (2)" })
        waitForListed("Dune", "%d+%%")
        local progress = waitForListed("Dune Messiah", "%d+%%").text
        H.shot("downloads-list")
        H.waitUnlessError("its progress to change", function()
            return waitForListed("Dune Messiah", "%d+%%").text ~= progress
        end)
        send(dune)
        H.tap(waitForListed("Dune", "Downloaded"))
        H.eq(since, #H.notifications, "notifications shown over the list")
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
        H.readNow(H.pathOf("Dune"))

        send(messiah)
        waitForNotification("Downloaded", "Dune Messiah", since)
        H.eq(messiah.md5, MD5.sumFile(H.pathOf("Dune Messiah")), "md5 of the other book")
    end)

    it("asks before downloading over a book that's there", function()
        local dune = StandIn.book("Dune")
        H.writeFile(H.pathOf("Dune"), "mine")
        local menu = search(dune)
        H.chooseBook(menu, "Dune")
        H.tapButton("Download again")
        waitForText("already exists.")
        H.tapButton("Cancel")
        H.eq("mine", H.readFile(H.pathOf("Dune")), "the file there")
        H.eq(0, #linkRequests(), "links asked for")

        H.chooseBook(menu, "Dune")
        H.tapButton("Download again")
        waitForText("already exists.")
        H.tapButton("Overwrite")
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
    end)

    it("keeps both when a file with its name appears while it downloads", function()
        local dune = longBook("Dune")
        local menu = search(dune)
        sendSlowly(dune)
        H.download(menu, "Dune")
        waitForSome()
        H.writeFile(H.pathOf("Dune"), "mine")
        send(dune)
        H.waitForDownload(H.pathOf("Dune (2)"), dune.md5)
        H.eq("mine", H.readFile(H.pathOf("Dune")), "the file there")
        assert(findText("Dune (2).epub"), "it isn't said what it's saved as")
    end)

    it("saves a book in another folder, and offers to read it from there", function()
        local dune, folder = StandIn.book("Dune"), H.books_dir .. "/Science Fiction"
        lfs.mkdir(folder)
        local menu = search(dune)
        H.chooseBook(menu, "Dune")

        local function folderButton(path)
            return H.find(function(widget)
                return widget.onTapSelectButton and H.plain(widget.text or "") == path
            end)
        end
        H.tap(folderButton(H.books_dir))
        H.chooseFolder(folder)
        assert(folderButton(folder), "the prompt doesn't say the folder chosen")
        H.shot("downloads-other-folder")
        H.tapButton("Download")
        H.waitForDownload(folder .. "/Dune.epub", dune.md5)
        H.tapButton("Show folder")
        H.eq(H.fileManager(), H.frontWindow(), "window in front")
        H.eq(folder, H.fileManager().file_chooser.path, "folder shown")

        -- as it isn't in the folder in the settings, which stays as it was
        H.eq(H.books_dir, Settings:getDownloadDir(), "folder in the settings")
        H.chooseBook(H.search("dune"), "Dune")
        assert(folderButton(folder), "the prompt doesn't say where it is")
        H.readNow(folder .. "/Dune.epub")
    end)

    it("shows a book's cover over the whole screen, larger once that arrives, and closes it", function()
        local function cover(width)
            local path = H.work_dir .. "/standin/cover" .. width .. ".png"
            local image = Blitbuffer.new(width, width * 1.5, Blitbuffer.TYPE_BB8)
            image:fill(Blitbuffer.COLOR_DARK_GRAY)
            image:writePNG(path)
            image:free()
            return path
        end
        local function coverShown()
            return H.find(function(widget)
                return widget.file and widget.file:find("kindlefetch_covers", 1, true)
            end, H.frontWindow())
        end
        StandIn.serve(StandIn.LIBGEN .. "/covers/dune_small.jpg", { file = cover(60) })
        StandIn.serve(StandIn.LIBGEN .. "/covers/dune.jpg", { file = cover(600), delay = 1 })

        H.chooseBook(search(StandIn.book("Dune", { cover = "/covers/dune_small.jpg" })), "Dune")
        local prompt = H.frontWindow()
        local small = H.waitUnlessError("the cover", coverShown)
        H.tap(small)
        waitForText("Loading full-size cover...")
        H.waitUnlessError("the larger cover", function()
            local shown = coverShown()
            return shown and shown.file ~= small.file
        end)
        assert(not findText("Loading full-size cover..."), "it still says the cover's loading")
        H.eq(require("device").screen:getWidth(), coverShown().dimen.w, "width of the cover")
        H.shot("downloads-cover")

        H.tapAt(20, 20)
        H.eq(prompt, H.frontWindow(), "window in front")
        assert(H.findButton("Download", prompt), "the prompt has no Download")
    end)

    it("stops as KOReader closes, leaving nothing behind", function()
        local dune = longBook("Dune")
        local menu = search(dune)
        sendSlowly(dune)
        H.download(menu, "Dune")
        waitForSome()
        H.tapButton("Hide")
        assert(isCurlRunning(), "curl isn't downloading")

        -- as Exit in KOReader's menu does, which the tests then need open again
        local since = #H.notifications
        UIManager:broadcastEvent(Event:new("Exit"))
        local left = partsLeft()
        require("apps/filemanager/filemanager"):showFiles(H.books_dir)
        H.eq("", left, "parts of books left behind")
        waitForNotification("Cancelled", "Dune", since)
        assertCurlStops()
    end)

    -- which can't carry on from where it stopped
    it("uses KOReader's own HTTP where curl can't, starting again when the connection drops", function()
        StandIn.withoutCurl()
        local dune = longBook("Dune")
        local menu = search(dune)
        send(dune, { stop_after = 50000 })
        H.download(menu, "Dune")
        waitForText("The connection dropped, trying again...")

        send(dune)
        H.waitForDownload(H.pathOf("Dune"), dune.md5)
        for _, request in ipairs(bookRequests()) do
            assert(request.headers.te, "it was curl that asked for the book")
            assert(not request.headers.range, "it carried on from where it stopped")
        end
    end)

    for _, way in ipairs({
        { "can't read its certificates, as it searches", 77, "/index.php" },
        { "crashes, as it downloads", 139, "/get.php" },
    }) do
        it("uses KOReader's own HTTP for good once curl " .. way[1], function()
            local dune, messiah = StandIn.book("Dune"), StandIn.book("Dune Messiah")
            local script = 'case "$*" in *%s*) exit %d ;; esac\nPATH="%s" exec curl "$@"'
            local asked = standInFor("curl", string.format(script, way[3], way[2], PATH))
            H.download(search(dune, messiah), "Dune")
            H.waitForDownload(H.pathOf("Dune"), dune.md5)
            H.closeAll()

            local asked_before = H.readFile(asked)
            H.includes(asked_before, way[3])
            H.download(H.search("herbert"), "Dune Messiah")
            H.waitForDownload(H.pathOf("Dune Messiah"), messiah.md5)
            H.eq(asked_before, H.readFile(asked), "what curl was asked for")
        end)
    end

    if H.profile.kindle then
        it("keeps a Kindle awake until the book's there", function()
            local told = standInFor("lipc-set-prop", "")
            local dune = longBook("Dune")
            local menu = search(dune)
            sendSlowly(dune)
            H.asDevice(function()
                H.download(menu, "Dune")
                waitForSome()
                H.eq("com.lab126.powerd preventScreenSaver 1\n", H.readFile(told), "what the Kindle's told")
                send(dune)
                H.waitForDownload(H.pathOf("Dune"), dune.md5)
                H.includes(H.readFile(told), "1\ncom.lab126.powerd preventScreenSaver 0\n")
            end)
        end)
    end
end)
