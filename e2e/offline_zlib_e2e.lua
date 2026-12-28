local H = require("helpers")
local StandIn = require("standin")
local fixtures = require("fixtures")
local lfs = require("libs/libkoreader-lfs")
local Settings = require("settings.settings")

local SITE = "https://z-lib.sk"
-- what its API answers at
local LOGIN, SEARCH, PROFILE = "/eapi/user/login", "/eapi/book/search", "/eapi/user/profile"
local EMAIL = "reader@example.com"
-- (sent in a form otherwise than it's typed)
local PASSWORD = "zl1b & word"
local KEY = "e2ekey0123456789abcdef"

local LOGGED_OUT = { status = 400, body = fixtures.zlibError("Please login") }

-- a book as Z-Library describes it
local function zlibBook(id, title)
    local book = {}
    for name, value in pairs(fixtures.ZLIB_1984) do
        book[name] = value
    end
    book.id, book.title, book.cover = id, title, nil
    return book
end
local BOOK = zlibBook(1984, "1984")

-- have an address answer as Z-Library's API does, logging in with key, or KEY, and finding BOOK
local function serveApi(site, key)
    StandIn.serve(site .. LOGIN, fixtures.zlibLogin(42, key or KEY))
    StandIn.serve(site .. SEARCH, fixtures.zlibResults({ BOOK }))
end

-- where it's asked for a book's link, which counts as one of those the account can download a day
local function linkUrl(book)
    return string.format("%s/eapi/book/%d/%s/file", SITE, book.id, book.hash)
end

-- have it say how many of its 10 books a day the account has downloaded, and send BOOK, returning its md5
local function serveDownload(downloaded)
    local epub = StandIn.book(BOOK.title)
    local profile = string.format('{"success":1,"user":{"downloads_today":%d,"downloads_limit":10}}', downloaded)
    StandIn.serve(SITE .. PROFILE, profile)
    StandIn.serve(linkUrl(BOOK), '{"success":1,"file":{"downloadLink":"https://dl.z-lib.test/book.epub?token=abc"}}')
    StandIn.serve("https://dl.z-lib.test/book.epub", { containing = "token=abc", file = epub.path })
    return epub.md5
end

-- as if logged in to before
local function haveAccount()
    assert(Settings:setZlibAccount({ email = EMAIL, user_id = 42, user_key = KEY }))
end

-- type the password, and the email where given or else check it's there from before, and log in
local function logIn(password, email)
    local email_field, password_field = unpack(H.waitForWindow("Log in to Z-Library").input_fields)
    if not email then
        H.eq(EMAIL, email_field:getText(), "email to log in with again")
        H.eq("", password_field:getText(), "password to log in with again")
    end
    H.typeAndTap({ email or EMAIL, password }, "Log in")
end

-- what the last search was sent to log in with
local function keySent()
    local searches = StandIn.requests(SITE .. SEARCH)
    return searches[#searches].headers.cookie
end

StandIn.describe("Z-Library", function()
    before_each(function()
        StandIn.listSites({ zlibrary = { "z-lib.sk" } })
        serveApi(SITE)
    end)

    -- (first, as any email typed before would be there to log in with again, whoever was logged out)
    it("asks to log in again once Z-Library has logged the account out, then searches", function()
        haveAccount()
        StandIn.serve(SITE .. SEARCH, LOGGED_OUT)
        H.startSearch("orwell", "Z-Library")
        H.waitForError("Z-Library has logged Kindle Fetch out")

        serveApi(SITE, "newkey")
        H.tapButton("Log in")
        logIn(PASSWORD)
        H.waitForBooks("1984")
        H.eq("remix_userid=42; remix_userkey=newkey", keySent(), "account searched as")
    end)

    it("logs in once it's ticked in the search box, then searches it as the account", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        StandIn.listSites({ libgen = { StandIn.LIBGEN:match("//(.*)") }, zlibrary = { "z-lib.sk" } })
        H.tickSites("Library Genesis")
        H.openMainMenu({ "Kindle Fetch", "Search" })
        H.tapButton("Sites: Library Genesis")
        H.tapButton("Z-Library (log in)")
        logIn(PASSWORD, "  " .. EMAIL .. " ")
        H.waitForButton("Sites: Z-Library and Library Genesis")
        H.eq(
            "email=reader%40example.com&password=zl1b%20%26%20word",
            StandIn.requests(SITE .. LOGIN)[1].form,
            "login sent"
        )

        -- and it alone
        H.tapButton("Sites: Z-Library and Library Genesis")
        H.tapButton("✓ Library Genesis")
        H.tapAt(20, 20)
        H.typeAndTap("orwell", "Search")
        H.waitForBooks("1984")
        H.eq("remix_userid=42; remix_userkey=" .. KEY, keySent(), "account searched as")
        H.includes(
            StandIn.requests(SITE .. SEARCH)[1].form,
            "message=orwell&languages%5B%5D=english&extensions%5B%5D=epub"
        )

        -- from now on too
        H.closeAll()
        H.openMainMenu({ "Kindle Fetch", "Search" })
        H.waitForButton("Sites: Z-Library")
    end)

    it("says when the password is wrong, keeping the email, then searches once it's right", function()
        local refusal = { containing = "wr0ng", status = 400, body = fixtures.zlibError("Incorrect email or password") }
        StandIn.serve(SITE .. LOGIN, refusal)
        H.startSearch("orwell", "Z-Library")
        logIn("wr0ng", EMAIL)
        H.waitForError("Incorrect email or password")
        H.shot("zlib-wrong-password")
        H.dismissError()
        logIn(PASSWORD)
        H.waitForBooks("1984")
    end)

    -- KOReader's files with text in them, such as the settings, and any left of those curl is given
    local function filesWith(text)
        local grep = io.popen(string.format("grep -rlF '%s' '%s/koreader'", text, H.work_dir))
        local files = grep:read("*a")
        grep:close()
        return files
    end

    it("writes the password nowhere, and the key it's given for it only in the settings", function()
        -- (another than the tests before were given, as nothing logged from then on has that in it)
        local key = "0therkey9876543210fedcba"
        -- answering with both at first, as an error page could
        StandIn.serve(SITE .. LOGIN, { status = 500, body = "<html>" .. PASSWORD .. key .. "</html>" })
        H.startSearch("orwell", "Z-Library")
        logIn(PASSWORD, EMAIL)
        H.waitForError("HTTP 500")
        serveApi(SITE, key)
        H.dismissError()
        logIn(PASSWORD)
        H.waitForBooks("1984")

        -- (once all there is to is written to it)
        print("the end of the log so far")
        io.stdout:flush()
        local log = H.waitUnlessError("the log", function()
            local text = H.readFile(H.work_dir .. "/koreader.log")
            return text:find("the end of the log so far", 1, true) and text
        end)
        assert(not log:find("zl1b", 1, true), "the password is in the log")
        assert(not log:find(key, 1, true), "the key is in the log")
        H.eq("", filesWith("zl1b"), "files with the password in them")
        local others = filesWith(key):gsub("[^\n]+/kindlefetch_settings%.lua[^\n]*\n", "")
        H.eq("", others, "other files with the key in them")
    end)

    it("tries each address Open Slum lists, its own names first, but nowhere one redirects to", function()
        StandIn.listSites({ zlibrary = { "library.z-lib.test", "z-lib.gl", "z-library.sk" } })
        serveApi("https://library.z-lib.test")
        StandIn.serve("https://z-lib.gl" .. LOGIN, { status = 503, body = "<html>Checking your browser</html>" })
        -- (with the status that has the password sent again)
        local elsewhere = "https://elsewhere.z-lib.test"
        StandIn.serve("https://z-library.sk" .. LOGIN, { status = 307, headers = { Location = elsewhere .. LOGIN } })
        serveApi(elsewhere)

        H.startSearch("orwell", "Z-Library")
        logIn(PASSWORD, EMAIL)
        H.waitForBooks("1984")
        for _, site in ipairs({ "https://z-lib.gl", "https://z-library.sk", "https://library.z-lib.test" }) do
            assert(#StandIn.requests(site) > 0, site .. " wasn't tried")
        end
        H.eq(0, #StandIn.requests(elsewhere), "requests of where one redirects to")
    end)

    it("uses the addresses built in when they can't be looked up", function()
        StandIn.serve("https://open-slum.org/status.json", { silent = true })
        StandIn.serve("https://en.wikipedia.org/wiki/Z-Library", { silent = true })
        StandIn.serve(SITE .. SEARCH, { status = 503, body = "<html>Moved</html>" })
        serveApi("https://z-lib.gd")
        haveAccount()
        H.startSearch("orwell", "Z-Library")
        H.waitForBooks("1984")
    end)

    it("offers encrypted DNS when the network blocks its addresses, then searches again with it", function()
        StandIn.listSites({ zlibrary = { "blocked.z-lib.test", "too.z-lib.test" } })
        serveApi("https://blocked.z-lib.test")
        StandIn.blockHosts("blocked.z-lib.test", "too.z-lib.test")
        haveAccount()
        H.startSearch("orwell", "Z-Library")
        H.waitForError("none of Z-Library's addresses can be found on this network")
        H.shot("zlib-blocked")

        -- which finds them
        StandIn.unblockHosts()
        StandIn.serve("https://1.1.1.1/dns-query", { status = 400, body = "no name to look up" })
        H.tapButton("Use encrypted DNS")
        H.waitForBooks("1984")
        H.eq(true, Settings:getEncryptedDns(), "encrypted DNS")
    end)

    it("says when none of its addresses answer, and tries again when asked", function()
        StandIn.listSites({ zlibrary = { "quiet.z-lib.test", "silent.z-lib.test" } })
        StandIn.serve("https://quiet.z-lib.test" .. SEARCH, { silent = true })
        StandIn.serve("https://silent.z-lib.test" .. SEARCH, { silent = true })
        haveAccount()
        H.startSearch("orwell", "Z-Library")
        H.waitForError("Z-Library didn't answer")

        serveApi("https://quiet.z-lib.test")
        H.tapButton("Try again")
        H.waitForBooks("1984")
    end)

    it("loads more books, downloads one and opens it", function()
        haveAccount()
        local md5 = serveDownload(9)
        StandIn.serve(SITE .. SEARCH, fixtures.zlibResults({ zlibBook(1, "Essays") }, 2))
        StandIn.serve(SITE .. SEARCH, { containing = "page=2", body = fixtures.zlibResults({ BOOK }) })

        H.startSearch("orwell", "Z-Library")
        H.tapEntry(H.waitForBooks("Essays"), "Load more")
        H.download(H.waitForBooks("Essays", "1984"), "1984")
        H.waitForDownload(H.pathOf("1984"), md5)
        -- which is on a server that isn't one of the addresses
        H.eq(nil, StandIn.requests("https://dl.z-lib.test")[1].headers.cookie, "key sent with the download")
        H.readNow(H.pathOf("1984"))
    end)

    it("asks to log in again once Z-Library has logged the account out, then downloads", function()
        haveAccount()
        local menu = H.search("orwell", "Z-Library")
        StandIn.serve(SITE .. PROFILE, LOGGED_OUT)
        H.download(menu, "1984")
        H.waitForError("Z-Library has logged Kindle Fetch out")

        local md5 = serveDownload(0)
        H.tapButton("Log in")
        logIn(PASSWORD)
        H.waitForDownloadPrompt()
        H.tapButton("Download")
        H.waitForDownload(H.pathOf("1984"), md5)
    end)

    it("asks to log in when a book is chosen once logged out, then goes on with that book", function()
        haveAccount()
        StandIn.serve(SITE .. SEARCH, fixtures.zlibResults({ zlibBook(1945, "Animal Farm"), BOOK }))
        local menu = H.search("orwell", "Z-Library")
        StandIn.serve(SITE .. PROFILE, LOGGED_OUT)
        H.download(menu, "Animal Farm")
        H.waitForError("Z-Library has logged Kindle Fetch out")
        H.tapButton("Close")

        local md5 = serveDownload(0)
        H.tapBook(menu, H.books(menu)[2])
        logIn(PASSWORD)
        H.waitForDownloadPrompt()
        H.tapButton("Download")
        H.waitForDownload(H.pathOf("1984"), md5)
    end)

    it("says when the account has had its books for the day, without asking for another", function()
        haveAccount()
        serveDownload(10)
        -- (one not downloaded today, as those that have been can be again)
        local book = zlibBook(1945, "Animal Farm")
        StandIn.serve(SITE .. SEARCH, fixtures.zlibResults({ book }))
        H.download(H.search("orwell", "Z-Library"), "Animal Farm")
        H.waitForError("Z-Library lets this account download 10 books a day")
        H.eq(0, #StandIn.requests(linkUrl(book)), "links asked for")
    end)

    it("logs in from the settings, then searches as the account", function()
        local settings = H.openSettings()
        H.tapEntry(settings, "Z-Library Account")
        logIn(PASSWORD, EMAIL)
        H.waitUnlessError("the account to be shown", function()
            return H.valueOf(settings, "Z-Library Account") == EMAIL
        end)
        H.closeAll()
        H.startSearch("orwell", "Z-Library")
        H.waitForBooks("1984")
        H.eq("remix_userid=42; remix_userkey=" .. KEY, keySent(), "account searched as")
    end)

    it("logs out in the settings, leaving nothing that logs in", function()
        -- also in the settings from before, which KOReader keeps where they were last saved over a minute ago
        haveAccount()
        assert(lfs.touch(H.work_dir .. "/koreader/settings/kindlefetch_settings.lua", os.time() - 120))
        haveAccount()
        H.includes(filesWith(KEY), "kindlefetch_settings.lua.old")

        local settings = H.openSettings()
        H.eq(EMAIL, H.valueOf(settings, "Z-Library Account"), "account shown")
        H.tapEntry(settings, "Z-Library Account")
        H.tapButton("Log out")
        H.eq("Not logged in", H.valueOf(settings, "Z-Library Account"), "account shown")
        H.eq("", filesWith(KEY), "files with the key in them")
    end)
end)
