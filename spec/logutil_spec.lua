local helper = require("helper")

describe("LogUtil", function()
    before_each(helper.reset)

    it("prefixes messages with the plugin name", function()
        local LogUtil = require("util.logutil")
        LogUtil.warn("download failed", 22)
        LogUtil.debug("searching")

        assert.are.same({ "warn", "KindleFetch:", "download failed", 22 }, helper.state.logs[1])
        assert.are.same({ "dbg", "KindleFetch:", "searching" }, helper.state.logs[2])

        LogUtil.info("found 12 books")
        LogUtil.err("crashed")
        assert.are.same({ "info", "KindleFetch:", "found 12 books" }, helper.state.logs[3])
        assert.are.same({ "err", "KindleFetch:", "crashed" }, helper.state.logs[4])
    end)

    -- for the diagnostics, as crash.log can be hard to get at on a device
    it("keeps the last 200 lines logged at info and above, with when", function()
        local LogUtil = require("util.logutil")
        helper.state.time = os.time({ year = 2026, month = 10, day = 15, hour = 16, min = 5, sec = 9 })
        LogUtil.debug("fetching a page")
        LogUtil.err("crashed", nil, 3)
        assert.are.same({ "16:05:09 ERROR crashed nil 3" }, LogUtil.recent())

        for i = 1, 200 do
            LogUtil.info("line", i)
        end
        local recent = LogUtil.recent()
        assert.are.equal(200, #recent)
        assert.are.equal("16:05:09 INFO line 1", recent[1])
        assert.are.equal("16:05:09 INFO line 200", recent[200])
    end)

    -- download links carry a temporary key, which isn't worth logging
    it("gives the site a url is on", function()
        local LogUtil = require("util.logutil")
        assert.are.equal("libgen.li", LogUtil.site("https://libgen.li/get.php?md5=abc&key=SECRET"))
        assert.are.equal("libgen.li", LogUtil.site("https://libgen.li"))
        assert.are.equal("nas:8080", LogUtil.site("http://will:p4ssword@nas:8080/opds"))
        assert.are.equal("nil", LogUtil.site(nil))
    end)

    -- e.g. a library's password, wherever it turns up in what's logged
    it("never logs what's hidden, in crash.log or the lines kept for the diagnostics", function()
        local LogUtil = require("util.logutil")
        LogUtil.hide("p4ss.w(rd")
        LogUtil.warn("could not fetch http://will:p4ss.w(rd@nas/opds", 401)
        LogUtil.debug("logging in with p4ss.w(rd")

        assert.are.same(
            { "warn", "KindleFetch:", "could not fetch http://will:***@nas/opds", 401 },
            helper.state.logs[1]
        )
        assert.are.same({ "dbg", "KindleFetch:", "logging in with ***" }, helper.state.logs[2])
        assert.is_nil(LogUtil.recent()[1]:find("p4ss", 1, true))
    end)

    it("hides it where a page's excerpt is cut short in the middle of it", function()
        local LogUtil = require("util.logutil")
        LogUtil.hide("0123456789abcdef")
        local excerpt = LogUtil.excerpt("<p>" .. string.rep("x", 190) .. "0123456789abcdef</p>")
        assert.is_nil(excerpt:find("0123", 1, true))
    end)

    -- which would be found in the words of nearly everything logged
    it("hides nothing shorter than a few characters", function()
        local LogUtil = require("util.logutil")
        LogUtil.hide("abc")
        LogUtil.info("abcdef")
        assert.are.same({ "info", "KindleFetch:", "abcdef" }, helper.state.logs[1])
    end)
end)

describe("NotifyUtil", function()
    before_each(helper.reset)

    it("shows a notification", function()
        local NotifyUtil = require("util.notifyutil")
        NotifyUtil.info("Searching...")
        assert.are.same({ "Searching..." }, helper.state.notifications)
        assert.are.equal(0, #helper.state.shown)
    end)

    -- which KOReader's notifications cut off, being a line long
    it("shows what's too long for a notification in a message instead, for a while", function()
        local NotifyUtil = require("util.notifyutil")
        local text = "Added Club Library and Attic Library to the sites ticked in the search box"
        NotifyUtil.info(text)
        assert.are.same({}, helper.state.notifications)
        assert.are.equal(text, helper.lastShown().text)
        assert.are.equal(8, helper.lastShown().timeout)
    end)

    -- as the message took the next tap, such as one to turn a page
    it("cuts a title short where there isn't room for it", function()
        local NotifyUtil = require("util.notifyutil")
        NotifyUtil.info("Downloaded “%1”", "Dune")
        NotifyUtil.info("Downloaded “%1”", "Frankenstein; or, The Modern Prometheus, the Revised Edition")
        NotifyUtil.info("Downloaded “%1”", ("é"):rep(100))
        assert.are.same({}, helper.state.shown)
        -- (each byte being 10 wide, on a screen of 600)
        assert.are.same({
            "Downloaded “Dune”",
            "Downloaded “Frankenstein; or, The Modern Prometheu…”",
            "Downloaded “" .. ("é"):rep(19) .. "…”",
        }, helper.state.notifications)
    end)
end)
