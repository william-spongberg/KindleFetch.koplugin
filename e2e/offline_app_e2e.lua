local H = require("helpers")
local StandIn = require("standin")
local fixtures = require("fixtures")
local ffi = require("ffi")
local JSON = require("json")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local Device = require("device")
local Event = require("ui/event")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local time = require("ui/time")
local CurlVersion = require("util.curlversion")
local KoreaderHttp = require("util.koreaderhttp")
local Settings = require("settings.settings")

local Screen = Device.screen
local FEEDBACK_URL = "https://kindlefetch-feedback.william-spongberg.workers.dev"
local ARCHIVE_SEARCH = "https://archive.org/advancedsearch.php"

-- the settings as they're read from storage once KOReader restarts
local function settingsAfterRestart()
    package.loaded["settings.settings"] = nil
    local settings = require("settings.settings")
    package.loaded["settings.settings"] = Settings
    return settings
end

-- how many times Library Genesis was searched
local function countSearches()
    return #StandIn.requests(StandIn.LIBGEN .. "/index.php")
end

StandIn.describe("the settings", function()
    it("keep the languages, file types and book types ticked, and searches go by them", function()
        local settings = H.openSettings()
        H.tapEntry(settings, "Preferred Languages")
        local languages = H.waitForWindow("Preferred Languages")
        H.tapEntry(languages, "☐ Spanish")
        H.tapIcon(languages, "close")
        H.eq("English, Spanish", H.valueOf(settings, "Preferred Languages"), "languages shown")

        -- with none ticked, there's nothing to search for, so the list stays open until one is
        H.tapEntry(settings, "Preferred File Types")
        local file_types = H.waitForWindow("Preferred File Types")
        H.tapEntry(file_types, "Untick all")
        local since = #H.notifications
        H.tapIcon(file_types, "close")
        H.waitForNotification("Choose at least one file type", 10, since)
        assert(H.isShown(file_types), "closed with no file types ticked")
        H.tapEntry(file_types, "☐ epub")
        H.tapIcon(file_types, "close")
        H.eq("epub", H.valueOf(settings, "Preferred File Types"), "file types shown")

        H.tapEntry(settings, "Preferred Book Types")
        local book_types = H.waitForWindow("Preferred Book Types")
        H.tapEntry(book_types, "☑ Comics")
        H.tapIcon(book_types, "close")
        H.eq("All but Comics", H.valueOf(settings, "Preferred Book Types"), "book types shown")

        local restarted = settingsAfterRestart()
        H.eq("en es", table.concat(restarted:getPreferredLanguages(), " "), "languages")
        H.eq("epub", table.concat(restarted:getPreferredFileTypes(), " "), "file types")
        H.leavesOut(table.concat(restarted:getPreferredBookTypes(), " "), "comics")

        StandIn.serveLibgen(StandIn.book("Dune"), StandIn.book("Dune in French", { language = "French" }))
        StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({}))
        H.startSearch("dune", { "Library Genesis", "Internet Archive" })
        H.waitForBooks("Dune")
        local query = StandIn.requests(StandIn.LIBGEN .. "/index.php")[1].query
        H.includes(query, "topics%5B%5D=f&")
        H.leavesOut(query, "topics%5B%5D=c&")
        local archive_search = H.waitUnlessError("Internet Archive to be searched", function()
            return StandIn.requests(ARCHIVE_SEARCH)[1]
        end)
        query = util.urlDecode(archive_search.query)
        H.includes(query, 'format:("EPUB")')
        H.includes(query, '"Spanish"')
    end)

    it("keep how long searches and mirrors are saved for, and encrypted DNS", function()
        local settings = H.openSettings()
        H.tapEntry(settings, "Keep Searches For")
        H.tapEntry(H.waitForWindow("Keep Searches For"), "○ 30 days")
        H.eq("30 days", H.valueOf(settings, "Keep Searches For"), "how long searches are kept")

        H.tapEntry(settings, "Advanced")
        local advanced = H.waitForWindow("Advanced")
        H.tapEntry(advanced, "Keep Mirrors For")
        H.tapEntry(H.waitForWindow("Keep Mirrors For"), "○ 1 day")
        H.tapEntry(advanced, "Encrypted DNS")
        H.eq("1 day", H.valueOf(advanced, "Keep Mirrors For"), "how long mirrors are kept")
        H.eq("☑", H.valueOf(advanced, "Encrypted DNS"), "encrypted DNS")

        local restarted = settingsAfterRestart()
        H.eq(30, restarted:getSearchCacheExpiryDays(), "days searches are kept")
        H.eq(1, restarted:getMirrorCacheExpiryDays(), "days mirrors are kept")
        H.eq(true, restarted:getEncryptedDns(), "encrypted DNS")
    end)

    it("say what one is for once it's held", function()
        local settings = H.openSettings()
        H.hold(H.find(function(widget)
            return widget.onHoldSelect and widget.entry.text == "Preferred Languages"
        end, settings))
        H.waitForMessage("The languages to look for books in.")
    end)

    it("save books in the folder chosen, and say when it's gone, as with an SD card", function()
        local folder, dune = H.books_dir .. "/Novels", StandIn.book("Dune")
        lfs.mkdir(folder)
        local settings = H.openSettings()
        H.tapEntry(settings, "Download Folder")
        H.chooseFolder(folder)
        H.includes(H.valueOf(settings, "Download Folder"), "/Novels")
        H.eq(folder, settingsAfterRestart():getDownloadDir(), "download folder")
        H.closeAll()

        StandIn.serveLibgen(dune)
        H.download(H.search("dune"), "Dune")
        H.waitForDownload(folder .. "/Dune.epub", dune.md5)
        H.closeAll()

        os.remove(folder .. "/Dune.epub")
        lfs.rmdir(folder)
        H.includes(H.valueOf(H.openSettings(), "Download Folder"), "Not found: ")
        assert(settingsAfterRestart():getDownloadDir() ~= folder, "books go to a folder that isn't there")
    end)

    it("clear what's saved, so that a search asks the site again", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        H.search("dune")
        H.closeAll()
        H.search("dune")
        H.closeAll()
        H.eq(1, countSearches(), "searches sent, as one was saved")

        H.tapEntry(H.openSettings(), "Clear Cache")
        H.tapButton("Clear")
        H.closeAll()
        H.openMainMenu({ "Kindle Fetch", "Search" })
        H.eq(false, H.waitForButton("Recent").enabled, "whether there are recent searches")
        H.closeAll()
        H.search("dune")
        H.eq(2, countSearches(), "searches sent once they were cleared")
    end)
end)

StandIn.describe("KOReader's proxy", function()
    after_each(function()
        NetworkMgr:setHTTPProxy(nil)
        G_reader_settings:delSetting("http_proxy")
    end)

    -- close the message or notification saying text
    local function closeMessage(text)
        for _, window in ipairs(H.windows()) do
            if type(window.text) == "string" and window.text:find(text, 1, true) then
                UIManager:close(window)
                return
            end
        end
        error("nothing says " .. text)
    end

    it("is only turned on at an address that can be one, and changed from the error where it's down", function()
        H.tapEntry(H.openSettings(), "Advanced")
        local advanced = H.waitForWindow("Advanced")
        H.tapEntry(advanced, "HTTP Proxy")
        for _, wrong in ipairs({
            { "http://", "Enter the proxy's address" },
            { "socks5://127.0.0.1:1", "Only a proxy whose address starts with http:// can be used" },
            { "http://127.0.0.1", "End the proxy's address with its port" },
        }) do
            H.typeAndTap(wrong[1], "Turn on")
            closeMessage(wrong[2])
        end
        H.eq("Off", H.valueOf(advanced, "HTTP Proxy"), "proxy")

        -- (at a port nothing answers at)
        H.typeAndTap("http://reader:s3cret@127.0.0.1:1", "Turn on")
        H.eq("http://127.0.0.1:1", H.valueOf(advanced, "HTTP Proxy"), "proxy")
        H.closeAll()

        StandIn.serveLibgen(StandIn.book("Dune"))
        H.startSearch("dune")
        H.waitForError("through the proxy http://127.0.0.1:1")
        H.leavesOut(H.errorShown(), "s3cret")
        H.eq(0, countSearches(), "searches sent without the proxy")

        H.tapButton("HTTP Proxy…")
        H.eq("http://reader:s3cret@127.0.0.1:1", H.frontWindow():getInputText(), "address to change")
        H.tapButton("Turn off")
        H.tapButton("Search")
        H.waitForBooks("Dune")
    end)
end)

StandIn.describe("the diagnostics", function()
    local saved = H.work_dir .. "/koreader/kindlefetch-diagnostics.txt"
    after_each(function()
        os.remove(saved)
    end)

    it("say which sites answer, without what logs in to them, to copy or save", function()
        Settings:setZlibAccount({ email = "reader@example.com", user_id = 4242, user_key = "z1ibk3y" })
        Settings:setLibraries({
            {
                id = "a1",
                name = "Books at home",
                url = "https://books.library.test/opds",
                search_url = "https://books.library.test/search/{searchTerms}",
                kind = "calibre",
                username = "bookworm",
                password = "s3cret",
            },
        })
        StandIn.listSites({})
        StandIn.serve("https://en.wikipedia.org/wiki/Library_Genesis", { status = 503, body = "try later" })
        StandIn.serve("https://libgen.vg/", fixtures.libgenNoResults())
        StandIn.serve("https://libgen.la/", { silent = true })
        StandIn.serve("https://libgen.gl/", { status = 302, headers = { Location = "https://www.gutenberg.org/" } })
        -- (whose address curl's errors have in them)
        StandIn.serve("https://books.library.test/opds", { silent = true })

        H.openMainMenu({ "Kindle Fetch", "Diagnostics" })
        local version = "Kindle Fetch " .. require("updater.installedversion").running .. " on KOReader "
        H.includes(H.waitForWindow("Kindle Fetch diagnostics").text, version)
        H.tapButton("Test connection")
        local text = H.waitUnlessError("the test to finish", function()
            local window = H.frontWindow()
            return window.title == "Kindle Fetch diagnostics" and window.text:find(" answered ") and window.text
        end)
        H.shot("diagnostics")
        H.includes(text, version)
        H.includes(text, "  open-slum.org answered (HTTP 200)\n")
        H.includes(text, "  en.wikipedia.org answered (HTTP 503)\n")
        H.includes(text, "  libgen.vg answered (HTTP 200)\n")
        H.includes(text, "  libgen.la didn't answer: ")
        H.includes(text, "  libgen.gl didn't answer: it was redirected to www.gutenberg.org")
        H.includes(text, "  Books at home didn't answer: ")
        H.includes(text, "Z-Library: logged in")
        for _, private in ipairs({ "reader@", "4242", "z1ibk3y", "books.library.test", "bookworm", "s3cret" }) do
            H.leavesOut(text, private)
        end

        H.tapButton("Copy")
        H.eq(text, Device.input.getClipboardText(), "what's copied")
        H.tapButton("Save")
        H.eq(text, H.readFile(saved), "what's saved")
    end)
end)

StandIn.describe("feedback", function()
    after_each(function()
        Settings:setUnsentFeedback("problem", nil)
    end)

    -- the reports sent, each with its fields by name
    local function reports()
        local sent = {}
        for _, request in ipairs(StandIn.requests(FEEDBACK_URL)) do
            local fields = {}
            for name, value in request.form:gmatch("([^&=]+)=([^&]*)") do
                fields[name] = util.urlDecode(value):gsub("\r\n", "\n")
            end
            table.insert(sent, fields)
        end
        return sent
    end

    -- open the box to report a problem in
    local function reportProblem()
        H.openMainMenu({ "Kindle Fetch", "Send feedback" })
        H.tapButton("Report a problem")
        return H.waitForWindow("Report a problem")
    end

    it("is sent with the latest errors, but not what was searched for", function()
        StandIn.serve(FEEDBACK_URL, '{"number":12}')
        StandIn.serve(ARCHIVE_SEARCH, { status = 500, body = "<html>Sorry</html>" })
        H.startSearch("a secret book", "Internet Archive")
        H.waitForError("HTTP 500")
        H.closeAll()

        local box = reportProblem()
        H.tapButton("Send")
        assert(H.isShown(box), "sent with nothing typed")
        H.typeAndTap(" It broke\nas I searched & read ", "Send")
        H.waitForMessage("Thank you! It's issue #12")

        local report = reports()[1]
        H.eq("problem", report.kind, "kind")
        H.eq("It broke\nas I searched & read", report.text, "text")
        H.includes(report.details, "Kindle Fetch " .. require("updater.installedversion").running .. " on KOReader ")
        H.includes(report.details, "WARN search of Internet Archive for ")
        H.leavesOut(report.details, "secret")
        H.closeAll()
        H.eq("", reportProblem():getInputText(), "feedback once it's been sent")
    end)

    it("is kept when it can't be sent, with the log where that's ticked, and is the same when sent again", function()
        local function tapLog(box)
            H.tap(H.find(function(widget)
                return widget.text == "Include settings and log (names books you looked for)"
                    and widget.onTapCheckButton
            end, box))
        end
        StandIn.serve(FEEDBACK_URL, { silent = true })
        tapLog(reportProblem())
        H.typeAndTap("It broke", "Send")
        H.waitForError("Your feedback couldn't be sent")
        local kept = settingsAfterRestart():getUnsentFeedback("problem")
        H.eq("It broke", kept and kept.text, "feedback kept")
        H.tapButton("Try again")
        H.waitForError("Your feedback couldn't be sent")
        H.closeAll()

        -- later, without the log
        StandIn.serve(FEEDBACK_URL, '{"number":13}')
        local box = reportProblem()
        H.eq("It broke", box:getInputText(), "feedback to send")
        tapLog(box)
        H.tapButton("Send")
        H.waitForMessage("Thank you! It's issue #13")
        H.eq(nil, settingsAfterRestart():getUnsentFeedback("problem"), "feedback once it's been sent")

        local first, again, later = unpack(reports())
        H.includes(again.details, "Languages: en\n")
        H.includes(again.details, "Recent log")
        -- (which can have the name of whoever it's sent by)
        H.leavesOut(again.details, os.getenv("HOME") .. "/")
        H.leavesOut(later.details, "Recent log")
        -- (so that it isn't taken for another, as its answer may be all that didn't arrive)
        H.eq(first.id, again.id, "id when tried again")
        H.eq(first.id, later.id, "id when sent later")
    end)

    it("is offered for a mistake in Kindle Fetch itself, with where that happened", function()
        StandIn.serve(FEEDBACK_URL, '{"number":14}')
        local Trapper = require("ui/trapper")
        local popen = Trapper.dismissablePopen
        H.openMainMenu({ "Kindle Fetch", "Diagnostics" })
        Trapper.dismissablePopen = function()
            error("made to fail")
        end
        local ok, err = pcall(function()
            H.tapButton("Test connection")
            H.waitForError("something went wrong")
        end)
        Trapper.dismissablePopen = popen
        assert(ok, err)

        H.tapButton("Report it")
        H.waitForWindow("Report a problem")
        H.typeAndTap("I tested the connection", "Send")
        H.waitForMessage("issue #14")
        local details = reports()[1].details
        H.includes(details, "ERROR testing the connection went wrong: ")
        H.includes(details, "made to fail")
    end)
end)

StandIn.describe("what's offered with an error", function()
    local getVersion = CurlVersion.getVersion
    after_each(function()
        CurlVersion.getVersion = getVersion
    end)

    it("updates curl only on a Kindle whose curl is too old to log in with, where KOReader's HTTP can't", function()
        -- (as before KOReader v2026.07)
        KoreaderHttp.AUTHORITIES = {}
        StandIn.withoutCurl()
        function CurlVersion.getVersion()
            return "7.68.0"
        end
        Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "z1ibk3y" })
        local err = "this KOReader is too old to check that the site is the real one"
        H.startSearch("dune", "Z-Library")
        H.waitForError(err)
        H.asDevice(function()
            H.tapButton("Try again")
            H.waitForError(err)
            H.eq(H.profile.kindle == true, H.findButton("Update curl") ~= nil, "whether updating curl is offered")
            if H.profile.kindle then
                H.tapButton("Update curl")
                H.includes(H.waitForWindow("Update curl?"):getInputText(), "curl v7.68.0 is installed")
            end
        end)
    end)

    it("only turns encrypted DNS on where it can be reached, and off again where it's in the way", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        StandIn.blockHosts()
        H.startSearch("dune")
        H.waitForError("this network is blocking the sites")
        H.tapButton("Use encrypted DNS")
        H.waitForError("Encrypted DNS can't be reached on this network either")
        H.eq(false, Settings:getEncryptedDns(), "encrypted DNS")
        H.closeAll()

        Settings:setEncryptedDns(true)
        H.startSearch("dune")
        H.waitForError("this network is blocking the sites")
        -- (whose own DNS finds them)
        StandIn.unblockHosts()
        H.tapButton("Turn off encrypted DNS")
        H.waitForBooks("Dune")
        H.eq(false, Settings:getEncryptedDns(), "encrypted DNS")
    end)

    it("checks for updates, where a site's pages can't be read any more", function()
        StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({ { book = "Dune" } }))
        StandIn.serve("https://api.github.com/*", JSON.encode({ tag_name = "v0.4", body = "Older" }))
        H.startSearch("dune", "Internet Archive")
        H.waitForError("the site's results couldn't be read")
        local since = #H.notifications
        H.asDevice(function()
            H.tapButton("Check for updates")
        end)
        H.waitForNotification("Kindle Fetch is up to date", 30, since)
        H.eq(1, #StandIn.requests("https://api.github.com"), "times GitHub was asked")
    end)
end)

StandIn.describe("a gesture", function()
    local Dispatcher = require("dispatcher")

    it("opens the search box for its site alone, without changing the sites ticked", function()
        -- (what KOReader says once it starts would take the gesture)
        H.closeAll()
        H.tickSites("Library Genesis")
        StandIn.serve(ARCHIVE_SEARCH, fixtures.archiveResults({ fixtures.ARCHIVE_EMMA }))
        Dispatcher:execute({ kindlefetch_archive_action = true })
        H.waitForButton("Sites: Internet Archive")
        -- (nor by ticking others in it)
        H.tapButton("Sites: Internet Archive")
        H.tapButton("Project Gutenberg")
        H.tapButton("✓ Project Gutenberg")
        H.tapAt(20, 20)
        H.typeAndTap("emma", "Search")
        H.waitForBooks("Emma : a novel")
        local others = #StandIn.requests(StandIn.LIBGEN) + #StandIn.requests("https://www.gutenberg.org")
        H.eq(0, others, "requests of other sites")
        H.closeAll()

        Dispatcher:execute({ kindlefetch_zlib_action = true })
        H.waitForButton("Sites: Z-Library")
        H.typeAndTap("emma", "Search")
        H.waitForWindow("Log in to Z-Library")
        H.closeAll()

        Dispatcher:execute({ kindlefetch_action = true })
        H.waitForButton("Sites: Library Genesis")
    end)
end)

StandIn.describe("where Wi-Fi is off", function()
    after_each(function()
        G_reader_settings:delSetting("wifi_enable_action")
    end)

    it("offers to turn it on before searching, unless the search has been given up on by then", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        -- when KOReader waits without a word, then gives up
        G_reader_settings:saveSetting("wifi_enable_action", "ignore")
        StandIn.setWifi(false)
        local _, box = H.startSearch("dune")
        H.waitForError("There's no internet connection.")
        H.tapButton("Turn on Wi-Fi")
        UIManager:close(box)
        H.waitUnlessError("Wi-Fi", function()
            return not H.messageSaying("Connecting to Wi-Fi…")
        end)
        -- (rather than what says it's searching)
        H.eq(H.fileManager(), H.frontWindow(), "window in front, as the search was given up on")

        StandIn.setWifi(false)
        H.startSearch("dune")
        H.tapButton("Turn on Wi-Fi")
        H.waitForBooks("Dune")
    end)
end)

StandIn.describe("turning the screen", function()
    -- as a phone does, or its split screen, telling every window (see KOReader's Android device)
    local function turnPhone(mode)
        Screen:setRotationMode(mode)
        UIManager:broadcastEvent(Event:new("SetDimensions", Screen:getSize()))
        UIManager:broadcastEvent(Event:new("ScreenResize", Screen:getSize()))
        H.fileManager():reinit()
        UIManager:setDirty("all", "ui")
        H.pump()
    end
    -- as an e-reader's sensor does, telling only the window in front
    local function turnReader(mode)
        UIManager:sendEvent(Event:new("SetRotationMode", mode))
        H.pump()
        H.eq(mode, Screen:getRotationMode(), "which way up the screen is")
    end

    -- check that a dialog is in the middle of the screen, going by its buttons furthest left and right
    local function assertInMiddle(left, right)
        local first = assert(H.findButton(left), "no button saying " .. left).dimen
        local last = assert(H.findButton(right), "no button saying " .. right).dimen
        assert(first.x >= 0 and last.y + last.h <= Screen:getHeight(), left .. " is off the screen")
        local off_by = math.abs(first.x + last.x + last.w - Screen:getWidth())
        assert(off_by <= 4, string.format("%s and %s are %d pixels from the middle", left, right, off_by))
    end
    -- and that a menu goes from one side of the screen to the other, going by its X
    local function assertFillsScreen(menu)
        local x = menu.title_bar.right_button.dimen
        H.eq(Screen:getWidth(), x.x + x.w, "where the menu ends")
    end

    before_each(function()
        StandIn.serveLibgen(StandIn.book("Dune"), StandIn.book("Emma"))
        -- (so that they're still downloading as the screen's turned)
        StandIn.serve(StandIn.LIBGEN .. "/get.php", { body = ("x"):rep(100000), rate = 1000 })
    end)
    after_each(function()
        H.fileManager():onSetRotationMode(Screen.DEVICE_ROTATED_UPRIGHT)
    end)

    it("lays out again what's open on a phone, from the search box to the downloads, which goes on working", function()
        H.tickSites()
        H.openMainMenu({ "Kindle Fetch", "Search" })
        turnPhone(Screen.DEVICE_ROTATED_CLOCKWISE)
        assertInMiddle("Cancel", "Search")
        H.shot("turned-search")

        H.typeAndTap("dune", "Search")
        local menu = H.waitForBooks("Dune", "Emma")
        turnPhone(Screen.DEVICE_ROTATED_UPRIGHT)
        assertFillsScreen(menu)
        H.eq("dune · 2 books", H.plain(menu.title_bar.title), "title")

        H.chooseBook(menu, "Dune")
        turnPhone(Screen.DEVICE_ROTATED_CLOCKWISE)
        assertInMiddle("Cancel", "Download")
        H.shot("turned-prompt")
        H.tapButton("Download")
        H.waitForButton("Hide")
        turnPhone(Screen.DEVICE_ROTATED_UPRIGHT)
        assertInMiddle("Cancel", "Hide")
        H.shot("turned-progress")
        H.tapButton("Hide")
        H.download(menu, "Emma")
        H.waitForButton("Hide")
        H.tapButton("Hide")
        H.closeAll()

        H.openMainMenu({ "Kindle Fetch", "Downloads (2)" })
        turnPhone(Screen.DEVICE_ROTATED_CLOCKWISE)
        local emma = H.find(function(widget)
            return widget.onTapSelectButton and widget.text and widget.text:find("Emma", 1, true)
        end).text
        assertInMiddle(emma, emma)
        H.shot("turned-downloads")
        H.tapButton(emma)
        assertInMiddle("Cancel", "Hide")
    end)

    it("turns the results and a download with an e-reader, along with what's behind them", function()
        local menu = H.search("dune")
        turnReader(Screen.DEVICE_ROTATED_CLOCKWISE)
        assertFillsScreen(menu)
        H.eq(Screen:getWidth(), H.fileManager().dimen.w, "width of the file browser")
        H.shot("turned-results")

        H.download(menu, "Dune")
        H.waitForButton("Hide")
        turnReader(Screen.DEVICE_ROTATED_UPRIGHT)
        assertInMiddle("Cancel", "Hide")
        H.tapButton("Hide")
        assertFillsScreen(menu)
        H.tapIcon(menu, "close")
        assertInMiddle("Cancel", "Search")
    end)
end)

StandIn.describe("a second tap", function()
    -- touch the screen as a finger does, as KOReader ignores those while it's told to, but not H.tapAt's taps
    local function touch(x, y)
        local C = ffi.C
        for _, event in ipairs({
            { C.EV_ABS, C.ABS_MT_TRACKING_ID, 1 },
            { C.EV_ABS, C.ABS_MT_POSITION_X, x },
            { C.EV_ABS, C.ABS_MT_POSITION_Y, y },
            { C.EV_SYN, C.SYN_REPORT, 0 },
            { C.EV_ABS, C.ABS_MT_TRACKING_ID, -1 },
            { C.EV_SYN, C.SYN_REPORT, 0 },
        }) do
            local now = time.now()
            local gestures = Device.input:handleTouchEv({
                type = event[1],
                code = event[2],
                value = event[3],
                time = { sec = math.floor(time.to_s(now)), usec = time.to_us(now) % 1000000 },
            })
            for _, gesture in ipairs(gestures or {}) do
                UIManager:sendEvent(gesture)
            end
        end
    end

    -- tap the screen this many times in a row, once taps aren't ignored any more
    local function tapTimes(times, x, y)
        H.waitFor("taps not to be ignored", 10, function()
            return Device.input.handleTouchEv ~= Device.input.voidEv
        end)
        for _ = 1, times do
            touch(x, y)
        end
        H.pump()
    end

    it("right after the first is ignored, rather than landing on what that opened or was over", function()
        -- enough books to fill the screen
        local books = {}
        for i = 1, 25 do
            table.insert(books, StandIn.book("Dune " .. i))
        end
        StandIn.serveLibgen(unpack(books))
        local menu = H.search("dune")
        local function promptShown()
            return H.findButton("Download") ~= nil
        end

        -- on a book above the prompt that opens, which a tap beside it closes
        tapTimes(2, math.floor(Screen:getWidth() / 2), menu.title_bar.dimen.h + 5)
        H.eq(true, promptShown(), "whether a book is still open")

        -- and on its Cancel, which is over another book
        local cancel = H.findButton("Cancel").dimen
        tapTimes(2, cancel.x + 5, cancel.y + 5)
        H.eq(false, promptShown(), "whether another book opened")
        tapTimes(1, cancel.x + 5, cancel.y + 5)
        H.eq(true, promptShown(), "whether the other book opened later")
        H.closeAll()

        -- and on that of a dialog like most, which is over a setting
        local settings = H.openSettings()
        H.tapEntry(settings, "Clear Cache")
        cancel = H.findButton("Cancel").dimen
        tapTimes(2, cancel.x + 5, cancel.y + 5)
        H.eq(settings, H.frontWindow(), "window in front")
    end)
end)
