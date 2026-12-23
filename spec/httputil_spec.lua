local helper = require("helper")

describe("HttpUtil", function()
    local data_dir, requests, responses, http, HttpUtil

    -- queue up luasocket responses: {body, ok, status, headers}
    local function respond(...)
        responses = { ... }
    end

    -- as if KOReader, which has none before 2026.07, and the system had nothing to check certificates with
    local function noAuthorities()
        for _, path in ipairs(require("util.koreaderhttp").AUTHORITIES) do
            helper.state.fs[path] = false
        end
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        helper.run("mkdir -p " .. helper.quote(data_dir .. "/settings"))
        requests = {}
        responses = {}
        http = helper.stubs.http
        http.request = function(request)
            table.insert(requests, request)
            request.timeouts = helper.state.http_timeouts
            local response = table.remove(responses, 1) or { "", nil, "connection refused" }
            if response[1] ~= "" then
                request.sink(response[1])
            end
            return response[2], response[3], response[4]
        end
        HttpUtil = require("util.httputil")
    end)

    after_each(helper.cleanup)

    it("fetches a page with a browser user agent, following redirects", function()
        respond({ "<html>results</html>", 1, 200 })

        assert.are.equal("<html>results</html>", HttpUtil.getBody("https://libgen.example/index.php?req=dune"))
        assert.are.equal("https://libgen.example/index.php?req=dune", requests[1].url)
        assert.are.equal("Mozilla/5.0", requests[1].headers["User-Agent"])
        assert.is_true(requests[1].redirect)
        assert.is_nil(requests[1].proxy)
    end)

    -- https requests ignore luasocket's own timeout, and would wait a minute for a mirror that is down
    it("waits 10 seconds for an answer and a minute for the page, then puts KOReader's timeouts back", function()
        respond({ "<html>results</html>", 1, 200 })
        HttpUtil.getBody("https://libgen.example")

        assert.are.same({ 10, 60 }, requests[1].timeouts)
        assert.is_nil(helper.state.http_timeouts)
        assert.is_nil(http.TIMEOUT)
    end)

    it("stops at a page that's too big to hold in memory", function()
        require("util.request").MAX_PAGE_SIZE = 20
        local taken = {}
        http.request = function(request)
            for i = 1, 3 do
                local ok, err = request.sink(("a"):rep(10))
                if not ok then
                    return nil, err
                end
                taken[i] = true
            end
            return 1, 200
        end
        local body, err = HttpUtil.getBody("https://libgen.example")
        assert.is_nil(body)
        assert.are.equal("the site's page is too big", err)
        assert.are.equal(2, #taken)
    end)

    it("puts KOReader's timeouts back when the request fails", function()
        respond({ "", nil, "timeout" })
        HttpUtil.getBody("https://libgen.example")

        assert.are.same({ 10, 60 }, requests[1].timeouts)
        assert.is_nil(helper.state.http_timeouts)
    end)

    -- e.g. from the TLS library, which KOReader exited on, without its timeouts being put back
    it("says what went wrong when KOReader's HTTP raises it rather than returning it", function()
        http.request = function()
            error("tlsv1 alert protocol version")
        end

        local body, err = HttpUtil.getBody("https://libgen.example")
        assert.is_nil(body)
        assert.are.equal("TLS/SSL connection failed", err)
        assert.is_nil(helper.state.http_timeouts)
        assert.is_truthy(helper.logged("warn", "^KOReader's HTTP raised an error rather than returning it"))
    end)

    it("returns the HTTP status, e.g. of an error page", function()
        respond({ "<html>Forbidden</html>", 1, 403 })

        local body, err, status = HttpUtil.getBody("https://libgen.example")
        assert.are.equal("<html>Forbidden</html>", body)
        assert.is_nil(err)
        assert.are.equal(403, status)
    end)

    -- as curl says it, so it can be told apart from other failures, e.g. when the network blocks a site (#55)
    it("says that a site's name couldn't be looked up as curl does", function()
        for _, said in ipairs({
            "host or service not provided, or not known",
            "No address associated with hostname",
            "temporary failure in name resolution",
        }) do
            respond({ "", nil, said })
            local body, err = HttpUtil.getBody("https://libgen.example")
            assert.is_nil(body)
            assert.are.equal("could not resolve host", err)
            assert.are.equal(HttpUtil.UNRESOLVED, err)
        end
    end)

    -- as a library's can have its key in it
    it("logs the site it asks, but not the rest of the address", function()
        respond({ "<html>books</html>", 1, 200 })
        HttpUtil.getBody("http://nas:5000/api/opds/KEY/series?query=dune")
        respond({ "", nil, "timeout" })
        HttpUtil.getBody("http://nas:5000/api/opds/KEY/series?query=dune")
        HttpUtil.downloadFile("http://nas:5000/api/opds/KEY/book.epub", data_dir .. "/book.epub")

        assert.is_truthy(helper.logged("dbg", "^fetching from nas:5000$"))
        assert.is_nil(helper.logged("dbg", "KEY"))
        assert.is_nil(helper.logged("info", "KEY"))
        assert.is_nil(helper.logged("warn", "KEY"))
    end)

    it("returns the error when the request fails, and logs it", function()
        respond({ "", nil, "timeout" })

        local body, err = HttpUtil.getBody("https://libgen.example")
        assert.is_nil(body)
        assert.are.equal("request timed out", err)
        assert.are.equal(
            "could not fetch from libgen.example error: request timed out",
            helper.logged("warn", "^could not fetch")
        )
        -- and what KOReader's HTTP said itself
        assert.is_truthy(helper.logged("info", "^KOReader's HTTP said: timeout"))
    end)

    it("says when it's the proxy that may have failed, naming it", function()
        helper.stubs.http.PROXY = "http://reader:secret@proxy.example:3128"
        respond({ "", nil, "connection refused" }, { "<html>Log in</html>", 1, 407 }, { "", nil, "timeout" })
        local _, err = HttpUtil.getBody("https://libgen.example")
        assert.are.equal("failed to connect to server, through the proxy http://proxy.example:3128", err)
        -- so it isn't taken for having no connection at all, and the proxy can be changed from there
        local looking_up = require("api.urlapi").explainLookupFailure(err)
        assert.are_not.equal(require("api.urlapi").NO_CONNECTION_ERROR, looking_up)
        assert.are.equal("proxy", require("util.errors").fixOf(looking_up))

        local body
        body, err = HttpUtil.getBody("https://libgen.example")
        assert.is_nil(body)
        assert.are.equal("the proxy needs a user name and password", err)

        _, err = HttpUtil.downloadFile("https://libgen.example/file", data_dir .. "/file")
        assert.are.equal("request timed out, through the proxy http://proxy.example:3128", err)
    end)

    -- which said luasocket's and its TLS library's own words, e.g. "wantread", unlike when curl fetched the page
    it("says what went wrong as curl says it", function()
        for luasocket_err, said in pairs({
            ["timeout"] = "request timed out",
            ["connection refused"] = "failed to connect to server",
            ["Network is unreachable"] = "failed to connect to server",
            ["wantread"] = "request timed out",
            ["wantwrite"] = "request timed out",
            ["tlsv1 alert handshake failure"] = "TLS/SSL connection failed",
            ["certificate verify failed"] = "TLS certificate verification failed, "
                .. "as when the device's date and time are wrong",
            ["closed"] = "failed receiving network data",
            -- and as it was, when curl has no words of its own for it
            ["something else"] = "something else",
        }) do
            respond({ "", nil, luasocket_err })
            local _, err = HttpUtil.getBody("https://libgen.example")
            assert.are.equal(said, err)
        end
    end)

    it("treats an empty page as a failure", function()
        respond({ "", 1, 200 })
        assert.is_nil(HttpUtil.getBody("https://libgen.example"))
    end)

    -- where it's turned on, as for KOReader's own requests
    it("goes through KOReader's HTTP proxy", function()
        helper.stubs.http.PROXY = "http://koreader.example:3128"
        respond({ "<html>ok</html>", 1, 200 })

        assert.are.equal("<html>ok</html>", HttpUtil.getBody("https://libgen.example"))
        assert.are.equal("http://koreader.example:3128", requests[1].proxy)
    end)

    it("goes without a proxy where there's none, asking once", function()
        respond({ "", nil, "connection refused" })

        assert.is_nil(HttpUtil.getBody("https://libgen.example"))
        assert.are.equal(1, #requests)
        assert.is_nil(requests[1].proxy)
    end)

    -- the Digest way, as Calibre's content server asks unless it's set up with HTTPS (see HttpLogin)
    it("logs in to a library's site the way it asks, keeping only the page it sends once it has", function()
        require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })
        respond({
            "<html>Unauthorized</html>",
            1,
            401,
            { ["www-authenticate"] = 'Digest realm="calibre", nonce="abc", qop="auth"' },
        }, { "<feed>books</feed>", 1, 200 })

        local body, err, status, final_url = HttpUtil.getBody("http://nas:8080/opds/search/dune")
        assert.are.equal("<feed>books</feed>", body)
        assert.is_nil(err)
        assert.are.equal(200, status)
        assert.are.equal("http://nas:8080/opds/search/dune", final_url)
        assert.are.equal(2, #requests)
        assert.matches('^Digest username="will", realm="calibre"', requests[2].headers.Authorization)
        assert.is_false(requests[2].redirect)
        assert.are.same({ 10, 60 }, requests[2].timeouts)
        assert.is_nil(helper.state.http_timeouts)
    end)

    describe("posting a form", function()
        local form = { { "email", "reader@example.com" }, { "password", "p@ss word" }, { "languages[]", "english" } }

        it("sends its fields, as a browser does", function()
            respond({ '{"success":1}', 1, 200 })

            assert.are.equal(
                '{"success":1}',
                HttpUtil.getBody("https://z-lib.example/eapi/user/login", { form = form })
            )
            assert.are.equal("POST", requests[1].method)
            local body = "email=reader%40example.com&password=p%40ss%20word&languages%5B%5D=english"
            assert.are.equal(body, requests[1].source.text)
            assert.are.equal("application/x-www-form-urlencoded", requests[1].headers["Content-Type"])
            assert.are.equal(tostring(#body), requests[1].headers["Content-Length"])
        end)

        -- which can be a password
        it("logs the names of its fields, but not what's in them", function()
            respond({ '{"success":1}', 1, 200 })
            HttpUtil.getBody("https://z-lib.example/eapi/user/login", { form = form })

            assert.is_truthy(helper.logged("dbg", "^posting email, password, languages%[%] to z%-lib%.example$"))
            for _, log in ipairs(helper.state.logs) do
                for i = 2, #log do
                    assert.is_nil(tostring(log[i]):find("p@ss", 1, true))
                end
            end
        end)
    end)

    it("sends the cookies it's given", function()
        respond({ "<html>profile</html>", 1, 200 })
        HttpUtil.getBody("https://z-lib.example/eapi/user/profile", { cookies = "remix_userid=1; remix_userkey=abc" })

        assert.are.equal("GET", requests[1].method)
        assert.are.equal("remix_userid=1; remix_userkey=abc", requests[1].headers["Cookie"])
    end)

    -- as a site's check that it isn't a bot can, which luasocket can't follow by itself, as it doesn't keep cookies
    it("asks again with the cookie a site answers with, along with a redirect back to where it was", function()
        respond({
            "",
            1,
            307,
            {
                location = "https://z-lib.example/eapi/user/login",
                ["set-cookie"] = "__wall=xyz; Path=/; Expires=Fri, 09 Oct 2026 12:00:00 GMT; Secure",
            },
        }, { '{"success":1}', 1, 200 })

        local body = HttpUtil.getBody(
            "https://z-lib.example/eapi/user/login",
            { form = { { "email", "a@b.c" } }, cookies = "remix_userid=1" }
        )
        assert.are.equal('{"success":1}', body)
        assert.are.equal(2, #requests)
        assert.is_false(requests[1].redirect)
        assert.are.equal("remix_userid=1; __wall=xyz", requests[2].headers["Cookie"])
        assert.are.equal("POST", requests[2].method)
        assert.are.equal("email=a%40b.c", requests[2].source.text)
    end)

    it("doesn't send what may be a login on to another site it isn't trusted with", function()
        local opts = { form = { { "password", "secret" } }, trusted = { "https://z-library.example" } }
        local function redirectTo(location)
            requests = {}
            respond({ "", 1, 307, { location = location, ["set-cookie"] = "a=1" } }, { '{"success":1}', 1, 200 })
            return HttpUtil.getBody("https://z-lib.example/eapi/user/login", opts)
        end

        assert.is_nil(redirectTo("https://z-lib.elsewhere.example/eapi/user/login"))
        assert.are.equal(1, #requests)
        assert.is_nil(redirectTo("http://z-library.example/eapi/user/login"))
        assert.are.equal(1, #requests)
        assert.are.equal('{"success":1}', redirectTo("https://z-library.example/eapi/user/login"))
        assert.are.equal(2, #requests)
    end)

    describe("with a curl that can fetch pages", function()
        local fetches

        -- pretend to be curl: save the page in the file it was told to, then print the status and its exit code
        local function curlAnswers(answer)
            helper.stubCommand("curl -sL -o", function(cmd)
                table.insert(fetches, cmd)
                local page, status, exit_code = answer(cmd)
                if page then
                    helper.writeFile(cmd:match("%-o '([^']+)'"), page)
                end
                return string.format("%s %d\n", status or "000", exit_code or 0)
            end)
        end

        before_each(function()
            fetches = {}
            helper.stubCommand(
                "curl --version",
                "curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0 OpenSSL/3.5.7 zlib/1.3.1\n"
            )
        end)

        -- as an e-reader has little memory, and an older curl only stops at one whose size is said first
        it("refuses a page that's too big, rather than read it", function()
            require("util.request").MAX_PAGE_SIZE = 20
            curlAnswers(function(cmd)
                assert.matches(" --max-filesize 20 ", cmd, 1, true)
                return ("a"):rep(21), "https://libgen.example/  200", 0
            end)
            local body, err = HttpUtil.getBody("https://libgen.example")
            assert.is_nil(body)
            assert.are.equal("the site's page is too big", err)
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))

            curlAnswers(function()
                return ("a"):rep(20), "https://libgen.example/  200", 0
            end)
            assert.are.equal(("a"):rep(20), (HttpUtil.getBody("https://libgen.example")))
        end)

        -- as on a device without its libraries, or without certificates to check any site's with
        it("stops using a curl that doesn't work, once KOReader's own HTTP fetches a page", function()
            for exit_code, said in pairs({
                [77] = "problem reading the TLS certificates to check sites' against",
                [139] = "curl crashed",
            }) do
                requests, fetches = {}, {}
                require("util.curlversion").forgetVersion()
                curlAnswers(function()
                    return nil, nil, exit_code
                end)
                respond({ "", nil, "connection refused" }, { "<html>results</html>", 1, 200 })
                local _, err = HttpUtil.getBody("https://libgen.example")
                assert.are.equal(said, err)
                assert.is_true(require("util.curlversion").canFetch())
                -- also from a library
                require("util.librarysites").add("https://books.example/opds")
                assert.are.equal("<html>results</html>", (HttpUtil.getBody("https://books.example/opds")))
                assert.is_false(require("util.curlversion").canFetch())
                assert.are.equal(2, #fetches)
            end
        end)

        -- which a curl built without TLS, or too old for a site's, can't, and KOReader's own HTTP was never tried
        describe("when curl can't connect securely", function()
            before_each(function()
                curlAnswers(function()
                    return nil, nil, 35
                end)
            end)

            it("fetches the page with KOReader's own HTTP instead", function()
                respond({ "<html>results</html>", 1, 200 })
                local body, err, status = HttpUtil.getBody("https://libgen.example")
                assert.are.equal("<html>results</html>", body)
                assert.is_nil(err)
                assert.are.equal(200, status)
                assert.are.equal(1, #fetches)
                assert.are.equal(1, #requests)
                assert.is_truthy(helper.logged("warn", "^curl couldn't fetch from libgen.example"))
            end)

            it("says curl's error when KOReader's own HTTP can't either", function()
                respond({ "", nil, "certificate verify failed" })
                local body, err = HttpUtil.getBody("https://libgen.example")
                assert.is_nil(body)
                assert.are.equal("TLS/SSL connection failed", err)
            end)

            -- rather than after the first, as one site's certificate can have expired, dropping curl though it works
            it("fetches pages with KOReader's own HTTP from then on, once curl couldn't 3 times in a row", function()
                for i = 1, 3 do
                    respond({ "<html>page " .. i .. "</html>", 1, 200 })
                    HttpUtil.getBody("https://libgen.example/" .. i)
                end
                assert.is_false(require("util.curlversion").canFetch())
                respond({ "<html>page 4</html>", 1, 200 })
                HttpUtil.getBody("https://libgen.example/4")
                assert.are.equal(3, #fetches)
            end)

            -- whose certificate KOReader's HTTP may not check, nor should it stop curl fetching every site's pages
            it("doesn't fetch a library's page with KOReader's own HTTP instead", function()
                require("util.librarysites").add("https://books.example/opds")
                for _ = 1, 3 do
                    local body, err = HttpUtil.getBody("https://books.example/opds")
                    assert.is_nil(body)
                    assert.are.equal("TLS/SSL connection failed", err)
                end
                assert.are.equal(0, #requests)
                assert.is_true(require("util.curlversion").canFetch())
            end)

            describe("as it turned the certificate down", function()
                local LOGIN = { form = { { "email", "a@b.c" }, { "password", "secret" } } }

                -- as whoever answered may not be the site, and KOReader's HTTP may not check the certificate
                it("doesn't send a login with KOReader's own HTTP instead", function()
                    for exit_code, said in pairs({
                        [51] = "the site's TLS certificate isn't for its address",
                        [60] = "TLS certificate verification failed, as when the device's date and time are wrong",
                        [83] = "TLS certificate issuer check failed, as when the device's date and time are wrong",
                    }) do
                        curlAnswers(function()
                            return nil, nil, exit_code
                        end)
                        for _, opts in ipairs({ LOGIN, { cookies = "remix_userid=1; remix_userkey=abc" } }) do
                            local body, err = HttpUtil.getBody("https://z-lib.example/eapi/user/login", opts)
                            assert.is_nil(body)
                            assert.are.equal(said, err)
                        end
                    end
                    assert.are.equal(0, #requests)
                end)

                -- nor an update, which is run
                it("doesn't ask GitHub with KOReader's own HTTP instead", function()
                    curlAnswers(function()
                        return nil, nil, 60
                    end)
                    local body, err = HttpUtil.getBody("https://api.github.com/releases")
                    assert.is_nil(body)
                    assert.matches("^TLS certificate verification failed", err)
                    assert.are.equal(0, #requests)
                end)
            end)

            describe("until KOReader's own HTTP fetches pages from then on", function()
                local LOGIN = { form = { { "email", "a@b.c" }, { "password", "secret" } } }

                before_each(function()
                    for i = 1, 3 do
                        respond({ "<html>page " .. i .. "</html>", 1, 200 })
                        HttpUtil.getBody("https://libgen.example/" .. i)
                    end
                    requests, fetches = {}, {}
                end)

                it("sends a login with that, checking the site's certificate", function()
                    respond({ '{"success":1}', 1, 200 })
                    assert.is_truthy(HttpUtil.getBody("https://z-lib.example/eapi/user/login", LOGIN))
                    assert.are.equal(0, #fetches)
                    assert.is_function(requests[1].create)
                end)

                it("still sends one with curl where KOReader's own HTTP can't check who answers", function()
                    noAuthorities()
                    HttpUtil.getBody("https://z-lib.example/eapi/user/login", LOGIN)
                    assert.are.equal(1, #fetches)
                    assert.are.equal(0, #requests)

                    require("util.librarysites").add("https://nas.example/opds", { username = "w", password = "s" })
                    local request = require("util.request").new("https://nas.example/get/epub/2")
                    assert.are.equal(require("util.curltransport"), HttpUtil.transport(request))
                end)
            end)

            describe("as it turned down the certificate of a page that could be anyone's", function()
                before_each(function()
                    curlAnswers(function()
                        return nil, nil, 60
                    end)
                end)

                -- as before logging in to a hotel's Wi-Fi, or with the clock wrong, which isn't curl's doing
                it("doesn't count it where KOReader's own HTTP turns it down too", function()
                    for i = 1, 4 do
                        respond({ "", nil, "certificate verify failed" }, { "<html>page " .. i .. "</html>", 1, 200 })
                        assert.is_truthy(HttpUtil.getBody("https://libgen.example/" .. i))
                        assert.is_function(requests[2 * i - 1].create)
                        assert.is_nil(requests[2 * i].create)
                    end
                    assert.is_true(require("util.curlversion").canFetch())
                end)

                it("doesn't count it where KOReader has nothing to check it with either", function()
                    noAuthorities()
                    for i = 1, 4 do
                        respond({ "<html>page</html>", 1, 200 })
                        assert.is_truthy(HttpUtil.getBody("https://libgen.example/" .. i))
                    end
                    assert.are.equal(4, #requests)
                    assert.is_true(require("util.curlversion").canFetch())
                end)

                -- as on a device whose curl hasn't been updated for years
                it("counts it where KOReader's own HTTP accepts it, as curl's own are out of date", function()
                    for i = 1, 3 do
                        respond({ "<html>page</html>", 1, 200 })
                        assert.is_truthy(HttpUtil.getBody("https://libgen.example/" .. i))
                    end
                    assert.are.equal(3, #requests)
                    assert.is_false(require("util.curlversion").canFetch())
                end)

                it("doesn't ask a third time where the site doesn't answer", function()
                    respond({ "", nil, "timeout" }, { "<html>page</html>", 1, 200 })
                    assert.is_nil(HttpUtil.getBody("https://libgen.example/"))
                    assert.are.equal(1, #requests)
                end)
            end)

            it("keeps fetching pages with curl when it connects in between", function()
                for i = 1, 4 do
                    if i == 3 then
                        curlAnswers(function()
                            return "<html>curl</html>", 200, 0
                        end)
                    else
                        curlAnswers(function()
                            return nil, nil, 35
                        end)
                    end
                    respond({ "<html>page " .. i .. "</html>", 1, 200 })
                    HttpUtil.getBody("https://libgen.example/" .. i)
                end
                assert.is_true(require("util.curlversion").canFetch())
            end)
        end)

        -- compressed, which Library Genesis sends several times sooner, without holding KOReader up while it waits
        it("fetches the page with curl rather than luasocket, within the same time limits", function()
            curlAnswers(function()
                return "<html>results</html>\n", 200
            end)

            local body, err, status = HttpUtil.getBody("https://libgen.example/index.php?req=dune")
            assert.are.equal("<html>results</html>", body)
            assert.is_nil(err)
            assert.are.equal(200, status)
            assert.are.equal(0, #requests)
            assert.matches("'https://libgen.example/index.php?req=dune' --compressed", fetches[1], 1, true)
            assert.matches("--connect-timeout 10 --max-time 60", fetches[1], 1, true)
            -- and removes the file the page was fetched into
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
        end)

        it("says where the page was, once redirected there", function()
            helper.stubCommand("curl -sL -o", function(cmd)
                helper.writeFile(cmd:match("%-o '([^']+)'"), "<feed/>")
                return "https://nas/opds  200 0\n"
            end)
            assert.are.same({ "<feed/>", nil, 200, "https://nas/opds" }, { HttpUtil.getBody("http://nas/opds") })
        end)

        it("returns the HTTP status and page of an error", function()
            curlAnswers(function()
                return "<html>Forbidden</html>", 403
            end)

            local body, err, status = HttpUtil.getBody("https://libgen.example")
            assert.are.equal("<html>Forbidden</html>", body)
            assert.is_nil(err)
            assert.are.equal(403, status)
        end)

        it("fails without a status when the site doesn't answer", function()
            curlAnswers(function()
                return nil, "000", 6
            end)

            local body, err, status = HttpUtil.getBody("https://libgen.example")
            assert.is_nil(body)
            assert.are.equal("could not resolve host", err)
            assert.is_nil(status)
        end)

        -- part of a page of search results would be taken for all of them
        it("fails when the site stops part of the way through the page", function()
            curlAnswers(function()
                return "<html><table id='tablelibgen'><tbody><tr>", 200, 28
            end)

            local body, err, status = HttpUtil.getBody("https://libgen.example")
            assert.is_nil(body)
            assert.are.equal("request timed out", err)
            assert.is_nil(status)
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
        end)

        it("treats an empty page as a failure", function()
            curlAnswers(function()
                return nil, 200
            end)

            local body, err, status = HttpUtil.getBody("https://libgen.example")
            assert.is_nil(body)
            assert.are.equal("empty response (HTTP 200)", err)
            assert.are.equal(200, status)
        end)

        it("says when curl has gone since it was last looked for", function()
            helper.stubCommand("curl -sL -o", " 127\n")

            local body, err = HttpUtil.getBody("https://libgen.example")
            assert.is_nil(body)
            assert.are.equal("curl isn't installed on this device", err)
        end)

        it("holds KOReader up while it waits, when it wasn't asked to wait in the background", function()
            curlAnswers(function()
                return "<html>results</html>", 200
            end)
            HttpUtil.getBody("https://libgen.example")

            assert.are.same({}, helper.state.trapped)
        end)

        -- in a file of its own, rather than on curl's command line, where any program on the device can read them
        it("passes curl the form and cookies in a file", function()
            local config
            curlAnswers(function(cmd)
                config = helper.readFile(cmd:match("%-K '([^']+)'"))
                return '{"success":1}', 200
            end)

            local body = HttpUtil.getBody("https://z-lib.example/eapi/user/login", {
                form = { { "email", "a@b.c" }, { "password", "secret" } },
                cookies = "remix_userid=1",
            })
            assert.are.equal('{"success":1}', body)
            assert.matches(
                '\nheader = "Cookie: remix_userid=1"\ndata = "email=a%40b.c&password=secret"\n',
                config,
                1,
                true
            )
            assert.is_nil(fetches[1]:find("secret", 1, true))
        end)

        it("passes curl a library's login in a file", function()
            require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })
            local config
            curlAnswers(function(cmd)
                config = helper.readFile(cmd:match("%-K '([^']+)'"))
                return "<feed/>", 200
            end)

            assert.are.equal("<feed/>", HttpUtil.getBody("http://nas:8080/opds"))
            assert.are.equal('user = "will:secret"\nanyauth\n', config)
            assert.is_nil(fetches[1]:find("secret", 1, true))
        end)

        -- so curl keeps the cookie a site's bot check answers with, which it only does when given none to send
        it("has curl keep cookies, even when there are none to send", function()
            local config
            curlAnswers(function(cmd)
                config = helper.readFile(cmd:match("%-K '([^']+)'"))
                return "{}", 200
            end)

            HttpUtil.getBody("https://z-lib.example/eapi/user/login", { form = { { "email", "a@b.c" } } })
            local cookie_file = config:match('^no%-location\ncookie = "([^"]+)"\n')
            assert.matches('\ncookie-jar = "' .. cookie_file .. '"\ndata = "email=a%40b.c"\n', config, 1, true)
        end)

        describe("redirected with a login", function()
            local SITE, OTHER_SITE = "https://z-lib.example", "https://z-library.example"
            local configs, redirects

            -- curl sent on from the first addresses asked at to these, each { status, url }, then answered
            before_each(function()
                configs, redirects = {}, {}
                helper.stubCommand("curl -sL -o", function(cmd)
                    table.insert(fetches, cmd:match("^%(curl %-sL %-o '[^']+' '([^']+)'"))
                    local config_file = cmd:match("%-K '([^']+)'")
                    table.insert(configs, helper.readFile(config_file))
                    -- as the shell running curl does, and curl with the cookies it was sent
                    os.remove(config_file)
                    helper.writeFile(configs[#configs]:match('\ncookie%-jar = "([^"]+)"'), "")
                    local redirect = redirects[#fetches]
                    if redirect then
                        return string.format("%s %s %d 0\n", fetches[#fetches], redirect[2], redirect[1])
                    end
                    helper.writeFile(cmd:match("%-o '([^']+)'"), '{"success":1}')
                    return fetches[#fetches] .. "  200 0\n"
                end)
            end)

            local function login()
                return HttpUtil.getBody(SITE .. "/eapi/user/login", {
                    form = { { "password", "secret" } },
                    cookies = "remix_userkey=abc",
                    trusted = { SITE, OTHER_SITE },
                })
            end

            it("follows it on the same site, as its bot checks do, and to another it's trusted with", function()
                redirects = { { 307, SITE .. "/eapi/user/login?checked" }, { 308, OTHER_SITE .. "/eapi/user/login" } }

                assert.are.equal('{"success":1}', login())
                assert.are.same({
                    SITE .. "/eapi/user/login",
                    SITE .. "/eapi/user/login?checked",
                    OTHER_SITE .. "/eapi/user/login",
                }, fetches)
                for _, config in ipairs(configs) do
                    assert.matches('\ndata = "password=secret"\n', config, 1, true)
                    assert.matches('\nheader = "Cookie: remix_userkey=abc"\n', config, 1, true)
                end
                -- the cookies its bot check set kept for the next, then removed with everything else
                assert.are.equal(configs[1], configs[2])
                assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
            end)

            it("doesn't post it again where it's sent on to see something else, as browsers don't", function()
                redirects = { { 302, SITE .. "/profile" } }
                login()
                assert.is_nil(configs[2]:find("data = ", 1, true))
            end)

            it("doesn't follow it anywhere else, or where it isn't encrypted", function()
                for _, elsewhere in ipairs({
                    "https://z-lib.elsewhere.example/login",
                    "https://z-lib.example.evil.example/login",
                    "https://z-lib.example:8443/login",
                    "http://z-lib.example/login",
                }) do
                    fetches, redirects = {}, { { 307, elsewhere } }
                    local body, _, status = login()
                    assert.is_nil(body)
                    assert.are.equal(307, status)
                    assert.are.equal(1, #fetches)
                end
                assert.is_truthy(
                    helper.logged("warn", "^z%-lib.example redirects to z%-lib.elsewhere.example, which isn't trusted")
                )
            end)

            it("gives up on one that never ends", function()
                for i = 1, 10 do
                    redirects[i] = { 307, SITE .. "/" .. i }
                end
                local body, _, status = login()
                assert.is_nil(body)
                assert.are.equal(307, status)
                assert.are.equal(6, #fetches)
            end)
        end)

        -- which was said to have been called off, so nothing was said at all, and the password was left in a file
        it("says when curl couldn't be started, rather than that it was called off", function()
            local popen = io.popen
            io.popen = function(cmd, ...)
                if cmd:find("%{http_code}", 1, true) then
                    return nil
                end
                return popen(cmd, ...)
            end
            local body, err = HttpUtil.getBody("https://z-lib.example/eapi/user/login", {
                form = { { "password", "secret" } },
            })
            io.popen = popen
            assert.is_nil(body)
            assert.are.equal("could not start curl", err)
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))

            -- as it does when waiting in the background with a message that wasn't tapped
            helper.stubs.trapper.wrapped = true
            HttpUtil.setTrapWidget({ text = "Logging in..." })
            helper.state.dismiss = true
            body, err = HttpUtil.getBody("https://z-lib.example/eapi/user/login")
            assert.is_nil(body)
            assert.are.equal("could not start curl", err)
        end)

        it("fetches other pages without a file of options", function()
            curlAnswers(function()
                return "<html>results</html>", 200
            end)

            HttpUtil.getBody("https://libgen.example")
            assert.is_nil(fetches[1]:find(" -K ", 1, true))
        end)

        describe("asked to wait in the background", function()
            local message

            before_each(function()
                helper.stubs.trapper.wrapped = true
                message = { text = "Searching..." }
                HttpUtil.setTrapWidget(message)
                curlAnswers(function()
                    return "<html>results</html>", 200
                end)
            end)

            it("lets KOReader carry on, with a tap on the message given calling it off", function()
                assert.are.equal("<html>results</html>", HttpUtil.getBody("https://libgen.example"))
                assert.are.equal(1, #helper.state.trapped)
                assert.are.equal(message, helper.state.trapped[1].trap_widget)
                assert.are.equal(fetches[1], helper.state.trapped[1].cmd)
            end)

            -- each search, download and login waits in a coroutine of its own, and one's Cancel called off another's
            it("calls off each coroutine's requests with its own widget", function()
                local first_message, second_message = { text = "Finding a download link..." }, { text = "Searching..." }
                local first = coroutine.create(function()
                    HttpUtil.setTrapWidget(first_message)
                    coroutine.yield()
                    HttpUtil.getBody("https://libgen.example/ads.php")
                    HttpUtil.setTrapWidget(nil)
                end)
                local second = coroutine.create(function()
                    HttpUtil.setTrapWidget(second_message)
                    coroutine.yield()
                    HttpUtil.getBody("https://libgen.example/index.php")
                    HttpUtil.setTrapWidget(nil)
                end)

                assert.is_true(coroutine.resume(first))
                assert.is_true(coroutine.resume(second))
                assert.is_true(coroutine.resume(first))
                assert.is_true(coroutine.resume(second))
                assert.are.equal(first_message, helper.state.trapped[1].trap_widget)
                assert.are.equal(second_message, helper.state.trapped[2].trap_widget)
                -- and what's waited for outside them still has the one given there
                assert.are.equal(message, HttpUtil.getTrapWidget())
            end)

            it("says so when it's called off", function()
                -- a tap on its Cancel
                message.cancelled = true
                helper.state.dismiss = true

                local body, err, status = HttpUtil.getBody("https://libgen.example")
                assert.is_nil(body)
                assert.are.equal(HttpUtil.CANCELLED, err)
                assert.is_nil(status)
                assert.are.equal(1, #helper.state.trapped)
                -- curl still has to remove what it leaves (see CurlUtil.abandonPage)
                local left = helper.readDir(data_dir .. "/settings/tmp")
                assert.are.equal(1, #left)
                assert.matches("%.page%.abandoned$", left[1])
                -- it's what was asked for, so not a warning
                assert.is_nil(helper.logged("warn", "could not fetch"))
            end)
        end)
    end)

    describe("downloading a file", function()
        local path

        before_each(function()
            path = data_dir .. "/curl-armhf"
        end)

        -- as a Kindle's own curl is too old to connect to many sites, such as GitHub (#57)
        it("downloads it with KOReader's own HTTP where curl can't fetch, following redirects", function()
            respond({ "\127ELF\0binary", 1, 200 })

            assert.is_true(HttpUtil.downloadFile("https://github.example/releases/curl-armhf", path))
            assert.are.equal("\127ELF\0binary", helper.readFile(path))
            assert.are.equal("https://github.example/releases/curl-armhf", requests[1].url)
            assert.are.equal("Mozilla/5.0", requests[1].headers["User-Agent"])
            assert.is_true(requests[1].redirect)
        end)

        -- as an update is run, while curl's build is checked against the hash it's known to have
        it("checks it's GitHub that sends it, unless its hash is known", function()
            respond({ "zip", 1, 200 }, { "curl", 1, 200 })
            HttpUtil.downloadFile("https://github.com/releases/kindlefetch.koplugin.zip", path)
            HttpUtil.downloadFile("https://github.com/releases/curl-armhf", path, true)

            assert.is_function(requests[1].create)
            assert.is_nil(requests[2].create)
        end)

        it("says when who sends it can't be checked, leaving nothing behind", function()
            noAuthorities()
            local ok, err = HttpUtil.downloadFile("https://github.com/releases/kindlefetch.koplugin.zip", path)
            assert.is_nil(ok)
            assert.are.equal(require("util.errors").UNCHECKED, err)
            assert.are.equal(0, #requests)
            assert.is_false(helper.exists(path))
        end)

        -- e.g. a cover, in place of what it says when asked without the login
        it("logs in to a library's site the way it asks, saving only the file it sends once it has", function()
            require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })
            respond(
                { "<html>Unauthorized</html>", 1, 401, { ["www-authenticate"] = 'Basic realm="Calibre-Web"' } },
                { "\255\216\255cover", 1, 200 }
            )

            assert.is_true(HttpUtil.downloadFile("http://nas:8080/opds/cover/1", path))
            assert.are.equal("\255\216\255cover", helper.readFile(path))
            assert.are.equal("will", requests[2].user)
            assert.are.same({ 10, 300 }, requests[2].timeouts)
        end)

        -- as a file can be several megabytes, and an e-reader's Wi-Fi slow
        it(
            "waits 10 seconds for an answer and five minutes for the file, then puts KOReader's timeouts back",
            function()
                respond({ "binary", 1, 200 })
                HttpUtil.downloadFile("https://github.example/curl-armhf", path)

                assert.are.same({ 10, 300 }, requests[1].timeouts)
                assert.is_nil(helper.state.http_timeouts)
            end
        )

        it("leaves nothing behind when the download fails", function()
            respond({ "", nil, "timeout" })

            local ok, err = HttpUtil.downloadFile("https://github.example/curl-armhf", path)
            assert.is_nil(ok)
            assert.are.equal("request timed out", err)
            assert.is_false(helper.exists(path))
        end)

        it("leaves nothing behind when KOReader's HTTP raises what went wrong", function()
            http.request = function()
                error("closed")
            end

            local ok, err = HttpUtil.downloadFile("https://github.example/curl-armhf", path)
            assert.is_nil(ok)
            assert.are.equal("failed receiving network data", err)
            assert.is_false(helper.exists(path))
            assert.is_nil(helper.state.http_timeouts)
        end)

        -- rather than keeping the page saying what's wrong in place of the file
        it("says that the site's name couldn't be looked up as curl does", function()
            respond({ "", nil, "No address associated with hostname" })

            local ok, err = HttpUtil.downloadFile("https://github.example/curl-armhf", path)
            assert.is_nil(ok)
            assert.are.equal("could not resolve host", err)
        end)

        it("leaves nothing behind when the site answers with an error", function()
            respond({ "<html>Not Found</html>", 1, 404 })

            local ok, err = HttpUtil.downloadFile("https://github.example/curl-armhf", path)
            assert.is_nil(ok)
            assert.are.equal("HTTP error response (404)", err)
            assert.is_false(helper.exists(path))
        end)

        it("downloads it with curl where curl can fetch", function()
            helper.stubCommand(
                "curl --version",
                "curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0 OpenSSL/3.5.7 zlib/1.3.1\n"
            )
            local CurlUtil = require("util.curlutil")
            local download
            CurlUtil.download = function(url, filepath, max_time, opts)
                download = { url, filepath, max_time, opts }
                return nil, "request timed out"
            end

            local ok, err = HttpUtil.downloadFile("https://github.example/curl-armhf", path)
            assert.is_nil(ok)
            assert.are.equal("request timed out", err)
            -- for at most 5 minutes, and 30 seconds without anything arriving, as it holds KOReader up meanwhile
            assert.are.same(
                { "https://github.example/curl-armhf", path, 300, { max_time = 300, stall_time = 30 } },
                download
            )
            assert.are.equal(0, #requests)
        end)
    end)
end)
