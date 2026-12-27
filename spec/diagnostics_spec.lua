local helper = require("helper")

describe("Diagnostics", function()
    local Diagnostics, Settings, LogUtil, data_dir, plugin_dir
    -- what each address answers with, as getBody returns it, and the addresses asked, in order
    local answers, asked, asked_with
    local can_fetch

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        helper.run("mkdir -p " .. helper.quote(data_dir .. "/settings"))
        plugin_dir = helper.tmpdir("plugin")
        helper.writeFile(plugin_dir .. "/version.txt", "0.8\n")
        helper.stub("util.pathutil", {
            getPluginPath = function()
                return plugin_dir
            end,
        })
        can_fetch = true
        helper.stub("util.curlversion", {
            getVersion = function()
                return "8.21.0"
            end,
            canFetch = function()
                return can_fetch
            end,
            canUseEncryptedDns = function()
                return can_fetch
            end,
        })
        answers, asked, asked_with = {}, {}, {}
        helper.stub("util.httputil", {
            CANCELLED = "request cancelled",
            canCancel = function()
                return true
            end,
            setTrapWidget = function(widget)
                helper.state.trap_widget = widget
            end,
            sayStatus = function() end,
            getBody = function(url, opts)
                table.insert(asked, url)
                asked_with[url] = opts
                local answer = answers[url] or { nil, "could not resolve host" }
                return answer[1], answer[2], answer[3], answer[4]
            end,
        })

        Settings = require("settings.settings")
        Settings:load()
        LogUtil = require("util.logutil")
        Diagnostics = require("ui.diagnostics")
    end)

    after_each(helper.cleanup)

    local function viewer()
        local shown = helper.lastShown()
        assert.are.equal("Kindle Fetch diagnostics", shown.title)
        return shown
    end

    local function button(text)
        for _, row in ipairs(viewer().buttons_table) do
            for _, b in ipairs(row) do
                if b.text == text then
                    return b
                end
            end
        end
        error("no button " .. text)
    end

    describe("report", function()
        it("says which versions, device and settings are in use", function()
            local report = Diagnostics.report()

            assert.matches("^Kindle Fetch 0.8 on KOReader .*, curl 8.21.0\n", report)
            assert.matches("\nTime: %d%d%d%d%-%d%d%-%d%d %d%d:%d%d", report)
            assert.matches("\nWi-Fi: on, connected\nHTTP proxy: off\nFetching with: curl\n", report, 1, true)
            assert.matches("\nDownload folder: [^\n]+\n", report)
            -- the ones known when it was written, as none have been looked up
            assert.matches("\nLibrary Genesis mirrors: https://libgen.vg, ", report, 1, true)
            assert.matches("\nZ-Library: not logged in, at https://z-lib.sk, ", report, 1, true)
            assert.matches("\nLanguages: en\n", report, 1, true)
            assert.matches("\nEncrypted DNS: off\n", report, 1, true)
            assert.matches("\nOn-screen keyboard: on\n", report, 1, true)
            assert.matches("\nCovers: on\n", report, 1, true)
        end)

        it("says when KOReader hides the on-screen keyboard, as it finds one connected", function()
            require("device").keyboard = true
            assert.matches("\nOn-screen keyboard: off (KOReader finds a keyboard ", Diagnostics.report(), 1, true)

            helper.state.reader_settings.virtual_keyboard_enabled = true
            assert.matches("\nOn-screen keyboard: on\n", Diagnostics.report(), 1, true)
        end)

        it("says when another version waits for KOReader to restart", function()
            helper.writeFile(plugin_dir .. "/version.txt", "0.9\n")
            assert.matches("^Kindle Fetch 0.8 %(0.9 once it restarts%) on KOReader ", Diagnostics.report())
        end)

        it("says when KOReader's own HTTP fetches, as curl can't", function()
            can_fetch = false
            assert.matches("\nFetching with: KOReader's own HTTP, as curl can't\n", Diagnostics.report(), 1, true)
        end)

        it("ends with what was logged this session, at info and above", function()
            LogUtil.debug("fetching a page")
            LogUtil.info("downloaded", '"Dune"')
            LogUtil.warn("could not fetch", "https://libgen.vg")

            local log = Diagnostics.report():match("\nRecent log, [^\n]*:\n(.*)$")
            assert.matches('%d%d:%d%d:%d%d INFO downloaded "Dune"\n', log)
            assert.matches("\n%d%d:%d%d:%d%d WARN could not fetch https://libgen.vg$", log)
            assert.is_nil(log:find("fetching a page", 1, true))
        end)

        -- which is made to be attached to an issue, for anyone to read
        it("has the libraries added by their names in the log, rather than their addresses", function()
            LogUtil.warn("could not fetch from", "192.168.1.10:8080", "error: failed to connect to 192.168.1.10")
            Settings:setLibraries({
                {
                    id = "a1",
                    name = "100% Mine",
                    url = "http://192.168.1.10:8080/opds",
                    kind = "calibre",
                    search_url = "http://192.168.1.10:8080/opds/search/{searchTerms}",
                },
            })
            local report = Diagnostics.report()
            assert.matches("could not fetch from 100% Mine error: failed to connect to 100% Mine", report, 1, true)
            assert.is_nil(report:find("192.168", 1, true))
        end)

        -- by their names and kinds, as their addresses can be someone's own, and never how they're logged into
        it("says which libraries have been added, without their addresses or logins", function()
            Settings:setLibraries({
                {
                    id = "a1",
                    name = "Books",
                    url = "http://192.168.1.10:8080/opds?library_id=Books",
                    kind = "calibre",
                    search_url = "http://192.168.1.10:8080/opds/search/{searchTerms}?library_id=Books",
                    username = "will",
                    password = "secret-password",
                },
                {
                    id = "b2",
                    name = "Comics",
                    url = "https://comics.example/opds",
                    kind = "opds",
                    search_url = "https://comics.example/opds/search?q={searchTerms}",
                },
            })
            local report = Diagnostics.report()

            assert.matches(
                "\nLibraries: Books (calibre, on the local network, logged into), Comics (opds, on the internet)\n",
                report,
                1,
                true
            )
            assert.is_nil(report:find("192.168.1.10", 1, true))
            assert.is_nil(report:find("secret-password", 1, true))
            assert.matches("\nLibraries: none\n", (Settings:setLibraries({}) and Diagnostics.report()), 1, true)
        end)

        -- which would let whoever reads it into the account
        it("says whether Z-Library is logged into, without the account", function()
            Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "secret-key" })
            local report = Diagnostics.report()

            assert.matches("\nZ-Library: logged in, at ", report, 1, true)
            assert.is_nil(report:find("reader@example.com", 1, true))
            assert.is_nil(report:find("secret-key", 1, true))
        end)
    end)

    describe("the page", function()
        it("shows the report, with KOReader's own buttons too", function()
            Diagnostics.show()

            assert.are.equal(Diagnostics.report(), viewer().text)
            assert.are.equal("code", viewer().text_type)
            assert.is_true(viewer().add_default_buttons)
        end)

        it("copies the report", function()
            Diagnostics.show()
            button("Copy").callback()

            assert.are.equal(viewer().text, helper.state.clipboard)
            assert.are.equal("Copied", helper.lastNotification())
        end)

        -- where it can be copied from over USB, without showing up among the books
        it("saves the report in KOReader's folder, saying where", function()
            -- as on e-readers, where KOReader runs from its own folder
            require("datastorage").getDataDir = function()
                return "."
            end
            require("datastorage").getFullDataDir = function()
                return data_dir
            end
            Diagnostics.show()
            button("Save").callback()

            local path = data_dir .. "/kindlefetch-diagnostics.txt"
            assert.are.equal(viewer().text, helper.readFile(path))
            assert.are.equal("Saved to " .. path, helper.lastNotification())
        end)
    end)

    describe("testing the connection", function()
        it("asks each site, then shows how it went", function()
            answers["https://open-slum.org/status.json"] = { "{}", nil, 200 }
            answers["https://en.wikipedia.org/wiki/Library_Genesis"] = { "<html></html>", nil, 200 }
            answers["https://libgen.li/"] = { "<html></html>", nil, 200 }
            answers["https://libgen.vg/"] = { "<html>Bad gateway</html>", nil, 502 }
            Diagnostics.show()
            button("Test connection").callback()

            assert.are.equal("https://open-slum.org/status.json", asked[1])
            assert.are.equal("https://en.wikipedia.org/wiki/Library_Genesis", asked[2])
            assert.are.equal("https://libgen.vg/", asked[3])
            local zlib = #asked - #require("api.urlapi"):peekZlibUrls() + 1
            assert.matches("^https://archive.org/advancedsearch.php", asked[zlib - 2])
            assert.are.equal("https://www.gutenberg.org/ebooks/1342.opds", asked[zlib - 1])
            assert.are.equal("https://z-lib.sk/eapi/info/languages", asked[zlib])

            local tested = viewer().text:match("\nConnection test:\n(.-)\n\n")
            assert.matches(
                "^  open%-slum.org answered %(HTTP 200%)\n  en.wikipedia.org answered %(HTTP 200%)\n",
                tested
            )
            assert.matches("\n  libgen.vg answered %(HTTP 502%)\n", tested)
            assert.matches("\n  libgen.li answered %(HTTP 200%)\n", tested)
            assert.matches("\n  archive.org didn't answer: could not resolve host\n", tested, 1, true)
            assert.matches("\n  www.gutenberg.org didn't answer: could not resolve host\n", tested, 1, true)
            assert.is_truthy(helper.logged("info", "^tested the connection: open%-slum.org answered"))
            -- with the message saying it was testing closed
            assert.is_nil(helper.state.trap_widget)
        end)

        it("looks names up with encrypted DNS first, where that's on, as no site can be found without it", function()
            Settings:setEncryptedDns(true)
            answers["https://1.1.1.1/dns-query"] = { nil, "HTTP error response", 400 }
            Diagnostics.testConnection()
            assert.are.equal("https://1.1.1.1/dns-query", asked[1])
            assert.matches("\n  Encrypted DNS answered (HTTP 400)\n", viewer().text, 1, true)
        end)

        -- which said that none of the sites could be found, as if they were blocked
        it("offers to turn Wi-Fi on first, where it's off", function()
            local network = require("ui/network/manager")
            network.connected, network.wifi_on = false, false
            local waiting
            network.runWhenConnected = function(_, fn)
                waiting = fn
            end
            Diagnostics.testConnection()
            assert.are.same({}, asked)
            waiting()
            assert.is_true(#asked > 0)
            assert.matches("\nWi-Fi: off, not connected\n", Diagnostics.report(), 1, true)
        end)

        it("asks each library's catalogue, saying how it went by the library's name", function()
            Settings:setLibraries({
                {
                    id = "a1",
                    name = "Books",
                    url = "http://192.168.1.10:8080/opds?library_id=Books",
                    kind = "calibre",
                    search_url = "http://192.168.1.10:8080/opds/search/{searchTerms}?library_id=Books",
                },
            })
            answers["http://192.168.1.10:8080/opds?library_id=Books"] = { "<feed/>", nil, 200 }
            Diagnostics.show()
            button("Test connection").callback()

            assert.are.equal("http://192.168.1.10:8080/opds?library_id=Books", asked[#asked])
            local tested = viewer().text:match("\nConnection test:\n(.-)\n\n")
            assert.matches("\n  Books answered %(HTTP 200%)$", tested)
        end)

        -- which said they all answered, however it was sent
        it("says when the Wi-Fi's login page answers for the sites", function()
            Settings:setLibraries({
                {
                    id = "a1",
                    name = "Books",
                    url = "http://192.168.1.10/opds",
                    kind = "calibre",
                    search_url = "http://192.168.1.10/opds/search/{searchTerms}",
                },
            })
            answers["https://open-slum.org/status.json"] =
                { "<html><form>Room</form></html>", nil, 200, "http://hotspot.hotel/login?to=open-slum.org" }
            -- as KOReader's own HTTP says it
            answers["https://en.wikipedia.org/wiki/Library_Genesis"] = { "moved", nil, 302 }
            answers["https://libgen.vg/"] = { "<html><form>Room number</form></html>", nil, 200 }
            answers["http://192.168.1.10/opds"] = { "<html><form>Log in</form></html>", nil, 200 }
            Diagnostics.testConnection()

            local tested = viewer().text:match("\nConnection test:\n(.-)\n\n")
            assert.matches(
                "  open-slum.org didn't answer: it was redirected to hotspot.hotel (HTTP 200)\n"
                    .. "  en.wikipedia.org didn't answer: another page came instead (HTTP 302)\n"
                    .. "  libgen.vg didn't answer: another page came instead (HTTP 200)\n",
                tested,
                1,
                true
            )
            assert.matches(
                "  Books answered %(HTTP 200%)\n  The Wi%-Fi may need logging into first, in a web browser$",
                tested
            )
        end)

        -- as one that has gone can redirect to whoever has its name now
        it("doesn't put one site's redirect down to the Wi-Fi when others answer", function()
            answers["https://open-slum.org/status.json"] = { "{}", nil, 200, "https://open-slum.org/status.json" }
            answers["https://libgen.vg/"] = { "<html></html>", nil, 200, "https://casino.example/" }
            answers["https://libgen.li/"] = { "<html></html>", nil, 200, "http://libgen.gl/" }
            Diagnostics.testConnection()

            local tested = viewer().text:match("\nConnection test:\n(.-)\n\n")
            assert.matches("\n  libgen.vg didn't answer: it was redirected to casino.example ", tested, 1, true)
            assert.matches("\n  libgen.li answered (HTTP 200)\n", tested, 1, true)
            assert.is_nil(tested:find("Wi-Fi", 1, true))
        end)

        -- as when logging in, or it's redirected back to the same address until curl gives up
        it("keeps the cookie Z-Library's bot check sets", function()
            Diagnostics.testConnection()

            local opts = asked_with["https://z-lib.sk/eapi/info/languages"]
            assert.are.same({ cookies = "", trusted = require("api.urlapi"):peekZlibUrls() }, opts)
            assert.is_nil(asked_with["https://libgen.vg/"])
        end)

        -- rather than looking them up again, or changing them
        it("asks the mirrors as they are", function()
            local UrlCache = require("cache.urlcache")
            UrlCache:set({ "https://libgen.example", "https://libgen.other" }, "libgen")
            Diagnostics.testConnection()

            assert.are.equal("https://libgen.example/", asked[3])
            assert.are.equal("https://libgen.other/", asked[4])
            assert.are.same({ "https://libgen.example", "https://libgen.other" }, UrlCache:get("libgen"))
        end)

        -- as each site that doesn't answer is waited on for a while
        it("can be called off, saying how it went with the sites tested by then", function()
            answers["https://open-slum.org/status.json"] = { "{}", nil, 200 }
            answers["https://en.wikipedia.org/wiki/Library_Genesis"] = { "<html></html>", nil, 200 }
            answers["https://libgen.vg/"] = { nil, "request cancelled" }
            Diagnostics.testConnection()

            assert.are.equal(3, #asked)
            local tested = viewer().text:match("\nConnection test:\n(.-)\n\n")
            assert.are.equal(
                "  open-slum.org answered (HTTP 200)\n  en.wikipedia.org answered (HTTP 200)\n"
                    .. "  (called off at libgen.vg)",
                tested
            )
            assert.is_nil(helper.state.trap_widget)
        end)
    end)
end)
