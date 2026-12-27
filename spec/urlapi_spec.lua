local helper = require("helper")
local fixtures = require("fixtures")

local SLUM_URL = "https://open-slum.org/status.json"

-- what Open Slum and Wikipedia's pages list unless a spec says otherwise (see fixtures.fakeWeb)
local CANNED = {
    [SLUM_URL] = fixtures.slumStatus({ libgen = fixtures.LIBGEN_MIRRORS, zlibrary = fixtures.ZLIB_ADDRESSES }),
    ["https://en.wikipedia.org/wiki/Library_Genesis"] = fixtures.wikipediaLibgen(fixtures.LIBGEN_MIRRORS),
    ["https://en.wikipedia.org/wiki/Z-Library"] = fixtures.wikipediaZlib(fixtures.ZLIB_ADDRESSES),
}

-- those tagged #live look the mirrors up on the live Open Slum and Wikipedia pages, so they need internet access
describe("UrlApi", function()
    local http, UrlApi, live

    -- Open Slum and Wikipedia answering with the pages given, by the site's name: false where it can't be reached,
    -- "live" where the live one answers, and what's above where none is given
    local function serve(pages)
        http.request = function(request)
            local page = pages[request.url:find("open-slum.org", 1, true) and "slum" or "wikipedia"]
            if page == "live" then
                return live(request)
            end
            table.insert(http.requests, request.url)
            if page == nil then
                page = CANNED[request.url]
            end
            if not page then
                return nil, "could not resolve host"
            end
            request.sink(page)
            return 1, 200
        end
    end

    -- a #live test is skipped when the site's page couldn't be reached, as when it's down or blocks where tests run
    local function skipIfUnreached(site, host)
        host = host:gsub("%p", "%%%0")
        local err = helper.logged("warn", "^could not look up mirrors on https://[%w%.]*" .. host)
            or helper.logged("warn", "^found no mirrors on https://[%w%.]*" .. host .. "%S* %(HTTP [45]%d%d,")
        if err then
            pending(site .. " is down or can't be reached from here: " .. err)
        end
    end

    -- a #live test of Open Slum falls back as the plugin does when Open Slum turns it away (as it does GitHub's
    -- runners, with HTTP 403) or can't be reached: to Wikipedia, then to the mirrors built in; but it fails when Open
    -- Slum answers without listing any, as when its page has changed, and when Open Slum lists some, they're all asked
    local function checkSlumLookup()
        assert.is_nil(
            helper.logged("warn", "^found no mirrors on https://open%-slum%.org%S* %(HTTP 2%d%d,"),
            "Open Slum answered but listed no mirrors"
        )
        assert.are.equal(SLUM_URL, http.requests[1])
        if helper.logged("info", "^found mirrors on open%-slum.org: ") then
            assert.are.same({ SLUM_URL }, http.requests)
        end
    end

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        http = helper.useLiveHttp()
        live = http.request
        serve({})
        UrlApi = require("api.urlapi")
    end)

    after_each(helper.cleanup)

    describe("Library Genesis mirrors", function()
        it("are looked up on Open Slum", function()
            assert.are.same(
                { "https://libgen.first", "https://libgen.second", "https://libgen.third" },
                UrlApi:getLibgenUrls()
            )
            assert.are.same({ SLUM_URL }, http.requests)
        end)

        it("are looked up on the live Open Slum, else Wikipedia, else those built in #live", function()
            serve({ slum = "live", wikipedia = "live" })
            local urls = UrlApi:getLibgenUrls()
            checkSlumLookup()
            assert.is_true(#urls > 0)
            for _, url in ipairs(urls) do
                assert.matches("^https://[%w%.%-]+$", url)
            end
        end)

        it("are scraped from Wikipedia when Open Slum can't be reached", function()
            serve({ slum = false })

            assert.are.same(
                { "https://libgen.first", "https://libgen.second", "https://libgen.third" },
                UrlApi:getLibgenUrls()
            )
            assert.are.equal(SLUM_URL, http.requests[1])
            assert.matches("wikipedia.org", http.requests[2], 1, true)
        end)

        it("are scraped from the live Wikipedia, else those built in #live", function()
            serve({ slum = false, wikipedia = "live" })
            local urls = UrlApi:getLibgenUrls()
            skipIfUnreached("Wikipedia", "wikipedia.org")
            assert.is_true(#urls > 0)

            local seen = {}
            for _, url in ipairs(urls) do
                -- the site's root, not a link to a page on it
                assert.matches("^https://libgen%.[%w%.]+$", url)
                assert.is_nil(seen[url], "duplicate mirror " .. url)
                seen[url] = true
            end
        end)

        it("are scraped from Wikipedia when Open Slum lists none", function()
            serve({
                slum = fixtures.slumStatus({ zlibrary = { "z-lib.example" } }),
                wikipedia = "<ul><li>libgen.example</li></ul>",
            })

            assert.are.same({ "https://libgen.example" }, UrlApi:getLibgenUrls())
            assert.are.equal(2, #http.requests)
            assert.is_truthy(helper.logged("warn", "^found no mirrors on " .. SLUM_URL:gsub("%p", "%%%0")))
        end)

        -- not Randombook's libgen.pw, nor pages on a site, nor what's in a section, as Anna's download servers are
        it("are only Library Genesis' own sites on Open Slum, those it found down last", function()
            serve({
                slum = fixtures.slumStatus({
                    libgen = {
                        { url = "https://libgen.down", status = "DOWN" },
                        { url = "https://LIBGEN.example/", status = "UP" },
                        { url = "https://libgen.example", status = "UP" },
                        { url = "https://libgen.evil/steal?from=you", status = "UP" },
                        { url = "http://libgen.plain", status = "UP" },
                        { url = "https://libgen.download", status = "UP", section = "download" },
                        { url = "https://libgen.protected", status = "PROTECTED" },
                    },
                    Randombook = { "libgen.pw" },
                }),
                wikipedia = false,
            })

            assert.are.same(
                { "https://libgen.example", "https://libgen.protected", "https://libgen.down" },
                UrlApi:getLibgenUrls()
            )
            assert.are.equal(1, #http.requests)
        end)

        it("are cached so they're only looked up once", function()
            local urls = UrlApi:getLibgenUrls()
            assert.are.same(urls, UrlApi:getLibgenUrls())
            assert.are.equal(1, #http.requests)
        end)

        -- as it takes a while, especially on the first search, on what's waiting for them (where it can say so)
        it("say when they're being looked up, but not when they're cached", function()
            local said = {}
            require("util.httputil").setTrapWidget({
                setStatus = function(_, text)
                    table.insert(said, text)
                end,
            })
            UrlApi:getLibgenUrls()
            assert.are.same({ "Looking up Library Genesis mirrors..." }, said)

            UrlApi:getLibgenUrls()
            assert.are.equal(1, #said)
            -- rather than in a notification of its own
            assert.are.same({}, helper.state.notifications)
            require("util.httputil").setTrapWidget(nil)
        end)

        it("can be removed once they stop working", function()
            local urls = UrlApi:getLibgenUrls()
            UrlApi:deleteLibgenUrl(urls[1])

            local remaining = UrlApi:getLibgenUrls()
            assert.are.equal(#urls - 1, #remaining)
            assert.are.equal(urls[2], remaining[1])
        end)

        it("can have the one that last worked tried first, without being looked up again any sooner", function()
            local urls = UrlApi:getLibgenUrls()
            UrlApi:preferLibgenUrl(urls[#urls])

            local reordered = UrlApi:getLibgenUrls()
            assert.are.equal(urls[#urls], reordered[1])
            assert.are.equal(urls[1], reordered[2])
            assert.are.equal(#urls, #reordered)
            assert.are.equal(1, #http.requests)
        end)

        it("are scraped again once every cached mirror has failed", function()
            local urls = UrlApi:getLibgenUrls()

            for i = 1, #urls - 1 do
                UrlApi:deleteLibgenUrl(urls[i])
            end
            assert.are.same({ urls[#urls] }, UrlApi:getLibgenUrls())
            assert.are.equal(1, #http.requests)

            UrlApi:deleteLibgenUrl(urls[#urls])
            assert.are.same(urls, UrlApi:getLibgenUrls())
            assert.are.equal(2, #http.requests)
        end)

        -- e.g. where they're blocked, where the mirrors may well still work
        describe("when neither Open Slum nor Wikipedia can be reached", function()
            local function unreachable()
                serve({ slum = false, wikipedia = false })
            end

            it("are the ones known when the plugin was written, when none were looked up before", function()
                unreachable()
                local urls = UrlApi:getLibgenUrls()

                assert.are.equal("https://libgen.vg", urls[1])
                assert.are.equal(5, #urls)
                assert.is_truthy(
                    helper.logged(
                        "warn",
                        "^using the mirrors known, as no page could be reached: could not resolve host$"
                    )
                )
            end)

            it("are the ones looked up before, however long ago, then those known when it was written", function()
                local built_in = UrlApi:peekLibgenUrls()
                helper.state.time = os.time()
                local urls = UrlApi:getLibgenUrls()
                helper.state.time = helper.state.time + 8 * 24 * 60 * 60
                unreachable()

                for _, url in ipairs(built_in) do
                    table.insert(urls, url)
                end
                assert.are.same(urls, UrlApi:getLibgenUrls())
                -- kept, rather than both being asked again for every page of every search
                UrlApi:getLibgenUrls()
                assert.are.equal(3, #http.requests)
            end)

            -- which there's no point in trying again
            it("are nil just after the ones there were failed, saying why", function()
                UrlApi:getLibgenUrls()
                unreachable()

                local urls, err = UrlApi:getLibgenUrls(true)
                assert.is_nil(urls)
                assert.are.equal("could not resolve host", err)
            end)
        end)

        -- rather than being forgotten, as it may only not have answered for a moment
        it("can have one that didn't answer tried after the others for a while, even once looked up again", function()
            local urls = UrlApi:getLibgenUrls()
            UrlApi:restLibgenUrl(urls[1])

            local reordered = UrlApi:getLibgenUrls()
            assert.are.equal(#urls, #reordered)
            assert.are.equal(urls[2], reordered[1])
            assert.are.equal(urls[1], reordered[#reordered])
            assert.are.equal(urls[1], UrlApi:getLibgenUrls(true)[#urls])

            -- until it has been a while
            helper.state.time = os.time() + 60 * 60 + 1
            assert.are.equal(urls[1], UrlApi:getLibgenUrls(true)[1])
        end)

        -- Wikipedia can be edited by anyone
        it("are only the names of sites, on Wikipedia", function()
            serve({
                slum = false,
                wikipedia = "<ul><li>libgen.example</li><li> libgen.my-mirror.example </li>"
                    .. "<li>libgen.evil.example/steal?from=you</li><li>libgen.evil example</li>"
                    .. '<li>libgen.evil.example"</li><li>not-libgen.example</li></ul>',
            })

            assert.are.same({ "https://libgen.example", "https://libgen.my-mirror.example" }, UrlApi:getLibgenUrls())
        end)

        -- e.g. once their pages have been rearranged, which would otherwise stop every search until the next update
        describe("when neither Open Slum nor Wikipedia answers with any", function()
            before_each(function()
                http.request = function(request)
                    table.insert(http.requests, request.url)
                    request.sink("<html><body>Page not found</body></html>")
                    return 1, 404
                end
            end)

            it("are the ones known when the plugin was written", function()
                local urls = UrlApi:getLibgenUrls()

                assert.are.equal("https://libgen.vg", urls[1])
                assert.are.equal(5, #urls)
                assert.is_truthy(helper.logged("warn", "^using the mirrors known, as no page listed any"))
                -- saying what each answered with, for crash.log
                assert.matches("Page not found", helper.logged("warn", "^found no mirrors on .* %(HTTP 404, "))
            end)

            -- rather than for every page of every search
            it("are kept, so they aren't looked up again until they stop working", function()
                local urls = UrlApi:getLibgenUrls()
                UrlApi:getLibgenUrls()
                assert.are.equal(2, #http.requests)

                UrlApi:deleteLibgenUrl(urls[1])
                assert.are.equal("https://libgen.la", UrlApi:getLibgenUrls()[1])
                assert.are.equal(4, #UrlApi:getLibgenUrls())
                assert.are.equal(2, #http.requests)

                -- the built-in list itself is left as it was
                assert.are.equal(5, #UrlApi:getLibgenUrls(true))
                assert.are.equal(4, #http.requests)
            end)
        end)
    end)

    -- which it moves between as they're taken down
    describe("Z-Library's addresses", function()
        -- those known when the plugin was written
        local built_in
        before_each(function()
            built_in = UrlApi:peekZlibUrls()
        end)

        -- those, then the ones given
        local function builtInThen(...)
            local urls = { unpack(built_in) }
            for _, url in ipairs({ ... }) do
                table.insert(urls, url)
            end
            return urls
        end

        -- Wikipedia answering with the page, as Open Slum can't be reached
        local function wikipediaAnswers(page)
            serve({ slum = false, wikipedia = page })
        end

        it("are looked up on Open Slum", function()
            assert.are.same({ "https://z-lib.first", "https://z-lib.second" }, UrlApi:getZlibUrls())
            assert.are.same({ SLUM_URL }, http.requests)
            assert.is_truthy(helper.logged("info", "^looking up mirrors on open%-slum.org"))
        end)

        it("are looked up on the live Open Slum, else Wikipedia, else those built in #live", function()
            serve({ slum = "live", wikipedia = "live" })
            local urls = UrlApi:getZlibUrls()
            checkSlumLookup()
            assert.is_true(#urls > 0)
            for _, url in ipairs(urls) do
                assert.matches("^https://[%w%-]+%.%a+$", url)
            end
        end)

        -- as logging in sends the password to the first that answers
        it("are all those on Open Slum, those with Z-Library's names first and those down last (#102)", function()
            serve({
                slum = fixtures.slumStatus({
                    zlibrary = {
                        { url = "https://z-lib.gl", status = "DOWN" },
                        { url = "https://z-library.sk", status = "PROTECTED" },
                        { url = "https://go-to-library.sk", status = "PROTECTED" },
                        { url = "https://1lib.sk", status = "UP" },
                    },
                    libgen = { "z-lib.libgen" },
                }),
            })

            assert.are.same(
                { "https://z-library.sk", "https://1lib.sk", "https://go-to-library.sk", "https://z-lib.gl" },
                UrlApi:getZlibUrls()
            )
        end)

        it("are looked up on the live Wikipedia, else those built in #live", function()
            serve({ slum = false, wikipedia = "live" })
            local urls = UrlApi:getZlibUrls()
            skipIfUnreached("Wikipedia", "wikipedia.org")
            assert.is_not_nil(urls, "no Z-Library addresses found on Wikipedia")
            assert.is_true(#urls > 0)
            for _, url in ipairs(urls) do
                -- the site's root, not a link to a page on it
                assert.matches("^https://[%w%-]+%.%a+$", url)
            end
            assert.are.equal("https://en.wikipedia.org/wiki/Z-Library", http.requests[2])
        end)

        it("are cached apart from Library Genesis' mirrors", function()
            wikipediaAnswers(fixtures.wikipediaZlib({ "z-lib.example" }))
            UrlApi:getZlibUrls()

            assert.are.same(builtInThen("https://z-lib.example"), UrlApi:getZlibUrls())
            assert.are.equal(2, #http.requests)
            assert.is_nil(require("cache.urlcache"):get("libgen"))
        end)

        -- not Tor or I2P (needing extra software) nor others, as anyone can edit the page and logins send the password
        it(
            "are only the names of sites on the web, from Wikipedia's infobox's website row, named as Z-Library's are",
            function()
                wikipediaAnswers(fixtures.wikipediaZlib({
                    "Z-Library.example",
                    "free-zlibrary-login.xyz",
                    "z-lib-login.example",
                    "my1lib.example",
                    "1lib.sk",
                    "singlelogin.re",
                    "z-lib.sk",
                    "evil.example",
                    "z-lib.evil.example",
                    "z-lib.sk/steal?from=you",
                    'z-lib.sk" bad="',
                }))

                assert.are.same(
                    builtInThen("https://z-library.example", "https://singlelogin.re"),
                    UrlApi:getZlibUrls()
                )
            end
        )

        -- as anyone can add one there too, and the first that answers is sent the password
        it("are asked after those known when the plugin was written, from Wikipedia", function()
            wikipediaAnswers(fixtures.wikipediaZlib({ "z-lib.example", "z-lib.sk" }))
            assert.are.same(builtInThen("https://z-lib.example"), UrlApi:getZlibUrls())
        end)

        -- as Wikipedia, which no longer lists any, answers where Open Slum can't be reached
        it("are those looked up before, then those known when it was written, when neither page lists any", function()
            serve({
                slum = fixtures.slumStatus({ libgen = { "libgen.example" } }),
                wikipedia = "<html><body>Page not found</body></html>",
            })
            assert.are.same(built_in, UrlApi:getZlibUrls())

            require("cache.urlcache"):set({ "https://z-lib.example" }, "zlib")
            table.insert(built_in, 1, "https://z-lib.example")
            assert.are.same(built_in, UrlApi:getZlibUrls(true))
            assert.is_truthy(helper.logged("warn", "^using the mirrors known, as no page listed any"))
        end)

        it("can have the one that answered tried first, and those that failed removed", function()
            wikipediaAnswers(fixtures.wikipediaZlib({ "z-lib.example", "z-library.example", "1lib.example" }))
            UrlApi:getZlibUrls()

            UrlApi:preferZlibUrl("https://1lib.example")
            UrlApi:deleteZlibUrl("https://z-lib.example")
            local expected = builtInThen("https://z-library.example")
            table.insert(expected, 1, "https://1lib.example")
            assert.are.same(expected, UrlApi:getZlibUrls())
            assert.are.equal(2, #http.requests)
        end)
    end)

    describe("another site answering", function()
        local MIRROR = "https://libgen.vg/index.php?req=dune"
        local LOGIN = "<!DOCTYPE html><html><body>Welcome <form>Room number</form></body></html>"

        it("is a redirect to one, or a page asking for something that doesn't name the site", function()
            assert.is_true(UrlApi.isAnotherSites(MIRROR, LOGIN, 200, "http://hotspot.hotel/login?to=libgen.vg"))
            assert.is_true(UrlApi.isAnotherSites(MIRROR, "Gone", 404, "https://casino.example/"))
            assert.is_true(UrlApi.isAnotherSites(MIRROR, LOGIN, 200, MIRROR))
            assert.is_true(UrlApi.isAnotherSites(MIRROR, LOGIN, 200))
            assert.is_true(UrlApi.isAnotherSites(MIRROR, "<html>Log in</html>", 511))
            assert.is_true(
                UrlApi.isAnotherSites(
                    MIRROR,
                    '<html><meta http-equiv="refresh" content="0;url=http://a.b"></html>',
                    200
                )
            )
            -- KOReader's own HTTP, which doesn't say where to
            assert.is_true(UrlApi.isAnotherSites(MIRROR, "moved", 302))
            assert.is_true(UrlApi.isAnotherSites(MIRROR, nil, 302))
        end)

        it("isn't one of a site's addresses redirecting to another, an error, or the site's page changing", function()
            assert.is_false(UrlApi.isAnotherSites(MIRROR, LOGIN, 502, MIRROR))
            assert.is_false(UrlApi.isAnotherSites(MIRROR, nil, nil))
            assert.is_false(UrlApi.isAnotherSites(MIRROR, "<html>Welcome</html>", 200, MIRROR))
            assert.is_false(UrlApi.isAnotherSites(MIRROR, "<html><form>LibGen</form></html>", 200, MIRROR))
            assert.is_false(UrlApi.isAnotherSites(MIRROR, "{}", 200, "http://libgen.li/index.php"))
            assert.is_false(UrlApi.isAnotherSites("https://z-lib.sk/eapi", "{}", 200, "https://z-library.sk/eapi"))
            assert.is_false(UrlApi.isAnotherSites("https://archive.org/a", "{}", 200, "https://www.archive.org/a"))
        end)
    end)
end)
