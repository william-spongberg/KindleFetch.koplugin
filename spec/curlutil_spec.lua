local helper = require("helper")

describe("CurlUtil", function()
    local data_dir, CurlUtil

    -- pretend to be curl: write body to the -o file and the exit code to the exit file
    local function fakeCurl(body, exit_code)
        return function(cmd)
            local output = cmd:match("%-o '([^']+)'")
            if output and body then
                helper.writeFile(output, body)
            end
            helper.writeFile(cmd:match("echo %$s > '([^']+)'"), tostring(exit_code or 0) .. "\n")
        end
    end

    -- the proxy a curl command was given in a config file, and the file
    local function proxyGiven(cmd)
        for config_file in cmd:gmatch("%-K '([^']+)'") do
            local proxy = (helper.readFile(config_file) or ""):match('proxy = "(.-)"\n')
            if proxy then
                return proxy, config_file
            end
        end
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        helper.run("mkdir -p " .. helper.quote(data_dir .. "/settings"))
        CurlUtil = require("util.curlutil")
    end)

    after_each(helper.cleanup)

    it("sends the site as the referer", function()
        assert.are.equal(
            "curl -e 'https://libgen.example/'",
            CurlUtil.setReferer("curl", "https://libgen.example/fictioncovers/1/abc_small.jpg")
        )
        assert.are.equal("curl", CurlUtil.setReferer("curl", "not a url"))
    end)

    it("explains curl exit codes", function()
        assert.are.equal("could not resolve host", CurlUtil.getErrorMeaning(6))
        assert.are.equal(
            "TLS certificate verification failed, as when the device's date and time are wrong",
            CurlUtil.getErrorMeaning(60)
        )
        assert.are.equal("the site can't carry on from where the download stopped", CurlUtil.getErrorMeaning(33))
        -- e.g. gzip that isn't, which has nothing to do with the connection
        assert.are.equal("the site's answer couldn't be read", CurlUtil.getErrorMeaning(61))
        -- downloads need curl, which not every e-reader has
        assert.are.equal("curl isn't installed on this device", CurlUtil.getErrorMeaning(127))
        assert.are.equal("curl can't be run on this device", CurlUtil.getErrorMeaning(126))
        assert.are.equal("(curl exit code 99)", CurlUtil.getErrorMeaning(99))
    end)

    -- as the site's connection failing says the same, with nothing about the proxy, which few would think of
    it("says which proxy a site couldn't be connected to through", function()
        assert.are.equal("request timed out", CurlUtil.explainExitCode(28, "https://libgen.example/"))
        helper.stubs.http.PROXY = "http://reader:secret@proxy.example:3128"
        assert.are.equal(
            "failed to connect to server, through the proxy http://proxy.example:3128",
            CurlUtil.explainExitCode(7, "https://libgen.example/")
        )
        assert.are.equal("HTTP error response", CurlUtil.explainExitCode(22, "https://libgen.example/"))
        assert.are.equal("failed to connect to server", CurlUtil.explainExitCode(7, "http://nas.local/opds"))
    end)

    -- which were said only as numbers, like the TLS ones from a Kindle's own curl, which can't reach Library Genesis
    it("explains each exit code of curl's that can come up", function()
        for _, exit_code in ipairs({ 16, 51, 58, 59, 77, 83, 92 }) do
            assert.is_nil(CurlUtil.getErrorMeaning(exit_code):find("exit code", 1, true), tostring(exit_code))
        end
        assert.are.equal("(curl exit code 99)", CurlUtil.getErrorMeaning(99))
    end)

    it("explains that a Kindle's curl is too old, and how to update it, when that's why it couldn't connect", function()
        helper.stubCommand("curl --version", "curl 7.68.0 (arm-kindle-linux-gnueabi) libcurl/7.68.0 OpenSSL/1.0.2\n")
        assert.is_true(require("util.curlversion").isOutdated())
        assert.are.equal(CurlUtil.OUTDATED_ERROR, CurlUtil.explainExitCode(35))
        assert.are.equal(CurlUtil.OUTDATED_ERROR, CurlUtil.explainExitCode(60))
        -- which isn't why it couldn't when it was offline
        assert.are.equal("could not resolve host", CurlUtil.explainExitCode(6))

        helper.stubCommand("curl --version", "curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0\n")
        require("util.curlversion").forgetVersion()
        assert.is_false(require("util.curlversion").isOutdated())
        assert.are.equal("TLS/SSL connection failed", CurlUtil.explainExitCode(35))

        -- other devices' curls aren't updated, and connect whatever their version
        helper.stubs.device.kindle = false
        helper.stubCommand("curl --version", "curl 7.68.0 (x86_64-pc-linux-gnu) libcurl/7.68.0\n")
        require("util.curlversion").forgetVersion()
        assert.is_false(require("util.curlversion").isOutdated())
        assert.are.equal("TLS/SSL connection failed", CurlUtil.explainExitCode(35))
    end)

    it("reads curl's version", function()
        helper.stubCommand("curl --version", "curl 8.17.0 (arm-unknown-linux-musleabihf) libcurl/8.17.0\n")
        assert.are.equal("8.17.0", require("util.curlversion").getVersion())
        helper.stubCommand("curl --version", "")
        require("util.curlversion").forgetVersion()
        assert.is_nil(require("util.curlversion").getVersion())
    end)

    -- it's asked for when KOReader starts, before searching, and before offering to update curl
    it("only starts curl to ask its version once per session", function()
        helper.stubCommand("curl --version", "curl 8.17.0 (arm-unknown-linux-musleabihf) libcurl/8.17.0\n")
        require("util.curlversion").getVersion()
        require("util.curlversion").canFetch()
        require("util.curlversion").getVersion()
        assert.are.equal(1, #helper.state.popen_calls)

        -- or once it isn't there
        helper.stubCommand("curl --version", "")
        require("util.curlversion").forgetVersion()
        require("util.curlversion").getVersion()
        require("util.curlversion").canFetch()
        assert.are.equal(2, #helper.state.popen_calls)
    end)

    it("asks again once told to forget, e.g. after curl has been updated", function()
        helper.stubCommand("curl --version", "curl 7.68.0 (arm-kindle-linux-gnueabi) libcurl/7.68.0 OpenSSL/1.0.2\n")
        assert.is_false(require("util.curlversion").canFetch())

        helper.stubCommand("curl --version", "curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0 zlib\n")
        require("util.curlversion").forgetVersion()
        assert.are.equal("8.21.0", require("util.curlversion").getVersion())
        assert.is_true(require("util.curlversion").canFetch())
    end)

    -- pages are fetched with curl where it's up to it, as it asks for them compressed and can wait in the background
    describe("fetching pages", function()
        local function installedCurl(description)
            helper.stubCommand("curl --version", description .. "\nRelease-Date: 2025-11-05\n")
        end

        it("is left to curl once it's been updated on a Kindle", function()
            installedCurl("curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0 OpenSSL/3.5.7 zlib/1.3.1")
            assert.is_true(require("util.curlversion").canFetch())
            assert.is_truthy(helper.logged("info", "^fetching pages with curl compressed$"))
        end)

        it("isn't left to the curl a Kindle comes with, or an older update", function()
            installedCurl("curl 7.68.0 (arm-kindle-linux-gnueabi) libcurl/7.68.0 OpenSSL/1.0.2 zlib/1.2.8")
            assert.is_false(require("util.curlversion").canFetch())

            installedCurl("curl 8.17.0 (arm-unknown-linux-musleabihf) libcurl/8.17.0 OpenSSL/3.5.4 zlib/1.3.1")
            require("util.curlversion").forgetVersion()
            assert.is_false(require("util.curlversion").canFetch())
        end)

        it("is left to whichever curl other devices have", function()
            helper.stubs.device.kindle = false
            installedCurl("curl 7.68.0 (x86_64-pc-linux-gnu) libcurl/7.68.0 OpenSSL/1.1.1 zlib/1.2.11")
            assert.is_true(require("util.curlversion").canFetch())
        end)

        -- as every site is https, which it fetched none of, rather than KOReader's own HTTP fetching them
        it("isn't left to a curl that can't make secure connections", function()
            helper.stubCommand(
                "curl --version",
                "curl 7.88.1 (arm-linux) libcurl/7.88.1\nRelease-Date: 2023-02-20\nProtocols: file ftp http\n"
            )
            assert.is_false(require("util.curlversion").canFetch())
            assert.is_truthy(
                helper.logged("info", "^fetching pages with KOReader, as curl can't make secure connections")
            )
        end)

        it("isn't left to curl when there isn't one", function()
            assert.is_false(require("util.curlversion").canFetch())
            assert.is_truthy(helper.logged("info", "^fetching pages with KOReader, as curl is missing or too old,"))
        end)

        it("is only worked out once per session, as it means running curl", function()
            installedCurl("curl 8.17.0 (arm-unknown-linux-musleabihf) libcurl/8.17.0 OpenSSL/3.5.4 zlib/1.3.1")
            require("util.curlversion").canFetch()
            require("util.curlversion").canFetch()
            CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)

            assert.are.equal(1, #helper.state.popen_calls)
        end)

        it("asks for the page compressed, like a browser, and prints the status and curl's exit code", function()
            installedCurl("curl 8.17.0 (arm-unknown-linux-musleabihf) libcurl/8.17.0 OpenSSL/3.5.4 zlib/1.3.1")
            assert.are.equal(
                "(curl -sL -o 'the page' 'https://libgen.example/index.php?req=dune' --compressed -g -A 'Mozilla/5.0' "
                    .. "-e 'https://libgen.example/' --connect-timeout 10 --max-time 60 --max-filesize 10485760 "
                    .. "--speed-limit 1 --speed-time 20 -w '%{url_effective} %{redirect_url} %{http_code}'; "
                    .. "exit_code=$?; if [ -e 'the page.abandoned' ]; then rm -f 'the page' 'the page.abandoned'; fi; "
                    .. 'echo " $exit_code") 2>/dev/null',
                CurlUtil.fetchCommand("https://libgen.example/index.php?req=dune", "the page", 10, 60)
            )
        end)

        it("doesn't ask for the page compressed when curl can't decompress it", function()
            installedCurl("curl 8.17.0 (arm-unknown-linux-musleabihf) libcurl/8.17.0 OpenSSL/3.5.4")
            local cmd = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)
            assert.is_nil(cmd:find("--compressed", 1, true))
        end)

        -- as KOReader's own HTTP does, in a file, as it can have a password and any program can read a command line
        it("goes through KOReader's HTTP proxy, where it's on", function()
            helper.stubs.http.PROXY = "http://user:secret@proxy.example:8080"
            local cmd = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)

            local proxy, config_file = proxyGiven(cmd)
            assert.are.equal("http://user:secret@proxy.example:8080", proxy)
            assert.is_nil(cmd:find("secret", 1, true))
            -- removed once curl has finished with it
            assert.matches("; rm -f '" .. config_file .. "'; ", cmd, 1, true)
        end)

        -- as the proxy can be there for sites, or the network, not to see who's asking
        it("doesn't ask without the proxy where curl can't be told of it", function()
            installedCurl("curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0")
            helper.stubs.http.PROXY = "http://proxy.example:3128"
            helper.writeFile(data_dir .. "/settings/tmp", "not a folder")

            local cmd, err = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)
            assert.is_nil(cmd)
            assert.are.equal("could not write the request for curl", err)
            local body
            body, err = require("util.httputil").getBody("https://libgen.example")
            assert.is_nil(body)
            assert.are.equal("could not write the request for curl", err)
        end)

        it("goes without a proxy where there's none", function()
            local cmd = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)
            assert.is_nil(cmd:find("-K", 1, true))
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
        end)

        -- one for the proxy, and one for the rest, e.g. a form to post
        it("gives curl the proxy along with the other options it's given in a file", function()
            helper.stubs.http.PROXY = "http://koreader.example:3128"
            local cmd = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60, "options.txt")

            local _, config_file = proxyGiven(cmd)
            assert.matches(" -K 'options.txt' -w ", cmd, 1, true)
            assert.matches("; rm -f '" .. config_file .. "' 'options.txt'; ", cmd, 1, true)
        end)

        -- where the network's own DNS blocks the sites (#55)
        it("looks names up with encrypted DNS where it's turned on, and curl can", function()
            installedCurl("curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0")
            local cmd = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)
            assert.is_nil(cmd:find("--doh-url", 1, true))

            require("settings.settings"):setEncryptedDns(true)
            assert.is_true(require("util.curlversion").canUseEncryptedDns())
            cmd = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)
            assert.matches(" --doh-url https://1.1.1.1/dns-query", cmd, 1, true)
        end)

        -- which curl can only from 7.62.0
        it("goes without encrypted DNS where curl is too old for it", function()
            -- (other than a Kindle, where curl that old can't fetch at all)
            helper.stubs.device.kindle = false
            installedCurl("curl 7.61.1 (x86_64-pc-linux-gnu) libcurl/7.61.1")
            require("settings.settings"):setEncryptedDns(true)

            assert.is_true(require("util.curlversion").canFetch())
            assert.is_false(require("util.curlversion").canUseEncryptedDns())
            local cmd = CurlUtil.fetchCommand("https://libgen.example", "page", 10, 60)
            assert.is_nil(cmd:find("--doh-url", 1, true))
        end)

        -- e.g. a library's, which only that network's DNS knows and a proxy can't reach, given up on soon if not there
        it("goes without encrypted DNS and the proxy on the network the device is on", function()
            installedCurl("curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0")
            require("settings.settings"):setEncryptedDns(true)
            helper.stubs.http.PROXY = "http://proxy.example:3128"

            local cmd = CurlUtil.fetchCommand("http://nas.local:8080/opds", "page", 10, 60)
            assert.is_nil(cmd:find("--doh-url", 1, true))
            assert.is_nil(proxyGiven(cmd))
            assert.matches("--connect-timeout 5 --max-time 60", cmd, 1, true)

            cmd = CurlUtil.fetchCommand("https://books.example/opds", "page", 10, 60)
            assert.matches(" --doh-url ", cmd, 1, true)
            assert.are.equal("http://proxy.example:3128", proxyGiven(cmd))
        end)

        -- which curl answers whichever way the site asks: Basic, or Digest, as Calibre's content server does
        it("logs in to a library's site, giving curl the login in a file", function()
            require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })
            assert.are.same(
                { { "user", "will:secret" }, { "anyauth" } },
                CurlUtil.loginOptions(require("util.request").new("http://nas:8080/opds/search/dune"))
            )
            assert.is_nil(CurlUtil.loginOptions(require("util.request").new("https://libgen.example/index.php")))
        end)

        -- which it sent it on to over http, on the same host
        it("keeps to https with a library's login where curl is older than 7.83.0", function()
            require("util.librarysites").add("https://nas/opds", { username = "will", password = "secret" })
            local request = require("util.request").new("https://nas/opds")
            installedCurl("curl 7.82.0 (x86_64-pc-linux-gnu) libcurl/7.82.0")
            assert.are.same(
                { { "user", "will:secret" }, { "anyauth" }, { "proto-redir", "=https" } },
                CurlUtil.loginOptions(request)
            )

            require("util.curlversion").forgetVersion()
            installedCurl("curl 7.83.0 (x86_64-pc-linux-gnu) libcurl/7.83.0")
            assert.are.same({ { "user", "will:secret" }, { "anyauth" } }, CurlUtil.loginOptions(request))
        end)

        it("fetches into a file of its own in the plugin's tmp dir", function()
            local page_file = CurlUtil.createPageFile()
            assert.matches(data_dir .. "/settings/tmp/curl_download_", page_file, 1, true)
            assert.are_not.equal(page_file, CurlUtil.createPageFile())
        end)

        -- for what mustn't be on its command line, where any program on the device can read it, such as a password
        describe("with options from a file", function()
            it("writes each option quoted, in a file of its own that's removed if KOReader closes first", function()
                local config_file = CurlUtil.createConfigFile({
                    { "cookie", "" },
                    { "data", 'email=a%40b.c&note=say "hi" \\ bye' },
                })

                assert.matches(data_dir .. "/settings/tmp/curl_download_", config_file, 1, true)
                assert.matches("%.config$", config_file)
                assert.are.equal(
                    'cookie = ""\ndata = "email=a%40b.c&note=say \\"hi\\" \\\\ bye"\n',
                    helper.readFile(config_file)
                )
            end)

            it("writes an option without a value by its name alone", function()
                local config_file = CurlUtil.createConfigFile({ { "user", "will:secret" }, { "anyauth" } })
                assert.are.equal('user = "will:secret"\nanyauth\n', helper.readFile(config_file))
            end)

            it("says when it can't be written in full, leaving none of it, as when the storage is full", function()
                local open = io.open
                io.open = function(path, mode)
                    return open(path:find("%.config$") and "/dev/full" or path, mode)
                end
                local config_file, err = CurlUtil.createConfigFile({ { "user", "will:secret" } })
                io.open = open
                assert.is_nil(config_file)
                assert.are.equal("could not write the request for curl", err)
            end)

            -- which would end the option early, and could start another
            it("won't write a value with a line break in it", function()
                assert.is_nil(CurlUtil.createConfigFile({ { "data", "a=1\noutput = /etc/passwd" } }))
                assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
            end)

            it("has curl read them, then removes the file, still printing curl's exit code", function()
                local config_file = CurlUtil.createConfigFile({ { "data", "password=secret" } })
                local cmd = CurlUtil.fetchCommand("https://z-lib.example/login", "page", 10, 60, config_file)
                assert.matches(
                    " -K '" .. config_file .. "' -w '%{url_effective} %{redirect_url} %{http_code}'",
                    cmd,
                    1,
                    true
                )
                assert.is_nil(cmd:find("secret", 1, true))

                -- in place of curl, something that answers with a status and exits as curl does when it times out
                local pipe = io.popen((cmd:gsub("^%(curl ", "(sh -c 'printf 200; exit 28' ")))
                local output = pipe:read("*a")
                pipe:close()
                assert.are.equal("200 28\n", output)
                assert.is_false(helper.exists(config_file))
            end)
        end)

        -- which curl carries on with, e.g. Z-Library's answer to a login, with what logs in from then on
        it("removes a page that was called off, and its cookies, once curl has them", function()
            local page_file, cookie_file = CurlUtil.createPageFile(), CurlUtil.createCookieFile()
            local cmd = CurlUtil.fetchCommand("https://z-lib.example/login", page_file, 10, 60, nil, cookie_file)
            -- in place of curl, something that writes both, and answers
            local curl = string.format('(sh -c \'echo page > "%s"; echo key > "%s"\' ', page_file, cookie_file)
            local function run()
                local pipe = io.popen((cmd:gsub("^%(curl ", function()
                    return curl
                end)))
                assert.are.equal(" 0\n", pipe:read("*a"))
                pipe:close()
            end
            run()
            assert.are.equal("page\n", helper.readFile(page_file))
            assert.is_true(helper.exists(cookie_file))

            -- whether or not it has them yet
            CurlUtil.abandonPage(page_file, cookie_file)
            assert.is_false(helper.exists(page_file))
            assert.is_false(helper.exists(cookie_file))
            run()
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
        end)
    end)

    describe("getDownloadSize", function()
        local headers_file

        before_each(function()
            headers_file = CurlUtil.createHeadersFile()
        end)

        it("is in the plugin's tmp dir, apart from other downloads' files", function()
            assert.matches(data_dir .. "/settings/tmp/curl_download_", headers_file, 1, true)
            assert.are_not.equal(headers_file, CurlUtil.createHeadersFile())
            assert.is_false(helper.exists(headers_file))
        end)

        it("uses the content length of the final response after redirects", function()
            helper.writeFile(
                headers_file,
                "HTTP/1.1 302 Found\r\nLocation: https://cdn.example/book\r\nContent-Length: 0\r\n\r\n"
                    .. "HTTP/2 200\r\ncontent-length: 1048576\r\n\r\n"
            )
            assert.are.equal(1048576, CurlUtil.getDownloadSize(headers_file))
        end)

        -- when curl has asked for the rest of a download that stalled
        it("uses the whole file's size when only the rest of it was sent", function()
            helper.writeFile(
                headers_file,
                "HTTP/2 200\r\ncontent-length: 1048576\r\naccept-ranges: bytes\r\n\r\n"
                    .. "HTTP/2 206\r\ncontent-range: bytes 524288-1048575/1048576\r\ncontent-length: 524288\r\n\r\n"
            )
            assert.are.equal(1048576, CurlUtil.getDownloadSize(headers_file))
        end)

        -- rather than the size of the rest, which the whole file is bigger than
        it("works out the whole file's size when only the rest's was given, or says it's unknown", function()
            local partial = "HTTP/2 206\r\ncontent-length: 524288\r\n"
            helper.writeFile(headers_file, partial .. "content-range: bytes 524288-1048575/*\r\n\r\n")
            assert.are.equal(1048576, CurlUtil.getDownloadSize(headers_file))
            helper.writeFile(headers_file, partial .. "\r\n")
            assert.is_nil(CurlUtil.getDownloadSize(headers_file))
        end)

        it("returns nil when the size is unknown", function()
            helper.writeFile(headers_file, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n")
            assert.is_nil(CurlUtil.getDownloadSize(headers_file))
            helper.writeFile(headers_file, "HTTP/1.1 200 OK\r\nContent-Length: 9\r\nTransfer-Encoding: chunked\r\n\r\n")
            assert.is_nil(CurlUtil.getDownloadSize(headers_file))

            -- rather than the size of the redirect to it
            helper.writeFile(
                headers_file,
                "HTTP/1.1 302 Found\r\nLocation: https://cdn.example/book\r\nContent-Length: 162\r\n\r\n"
                    .. "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
            )
            assert.is_nil(CurlUtil.getDownloadSize(headers_file))
        end)

        -- which a proxy answers first, before the site's own answer
        it("uses the size of the file, rather than the proxy's connection", function()
            helper.writeFile(
                headers_file,
                "HTTP/1.1 200 Connection established\r\n\r\nHTTP/2 200\r\ncontent-length: 1048576\r\n\r\n"
            )
            assert.are.equal(1048576, CurlUtil.getDownloadSize(headers_file))
        end)

        -- which is why curl gave up, when it gives up because of the site's answer
        it("says which HTTP status the site ended up answering with", function()
            assert.is_nil(CurlUtil.getDownloadStatus(headers_file))

            helper.writeFile(
                headers_file,
                "HTTP/1.1 302 Found\r\nLocation: https://cdn.example/book\r\n\r\n"
                    .. "HTTP/2 503 \r\ncontent-length: 212\r\n\r\n"
            )
            assert.are.equal(503, CurlUtil.getDownloadStatus(headers_file))
        end)

        -- which leaves out the headers of an error it gives up on
        it("says which HTTP status curl older than 7.75 ended up with", function()
            helper.writeFile(
                headers_file,
                "HTTP/1.1 302 Found\r\nLocation: https://cdn.example/book\r\n\r\nHTTP/1.1 503\n"
            )
            assert.are.equal(503, CurlUtil.getDownloadStatus(headers_file))
            -- or none where nothing answered
            helper.writeFile(headers_file, "HTTP/1.1 000\n")
            assert.is_nil(CurlUtil.getDownloadStatus(headers_file))
            -- with the size as it was otherwise
            helper.writeFile(headers_file, "HTTP/2 200\r\ncontent-length: 1048576\r\n\r\nHTTP/1.1 200\n")
            assert.are.equal(1048576, CurlUtil.getDownloadSize(headers_file))
            assert.are.equal(200, CurlUtil.getDownloadStatus(headers_file))
        end)

        it("returns nil until curl has noted the headers down", function()
            assert.is_nil(CurlUtil.getDownloadSize(headers_file))

            -- still arriving
            helper.writeFile(headers_file, "HTTP/2 200\r\ncontent-length: 1048576\r\n")
            assert.is_nil(CurlUtil.getDownloadSize(headers_file))
        end)
    end)

    describe("exit files", function()
        it("creates a fresh exit file path in the plugin's tmp dir", function()
            local exit_file = CurlUtil.createExitFile()
            assert.matches(data_dir .. "/settings/tmp/curl_download_", exit_file, 1, true)
            assert.is_false(helper.exists(exit_file))
        end)

        -- a book's cover and the book itself can start downloading within the same second
        it("are different for downloads started within the same second", function()
            helper.state.time = 1000
            assert.are_not.equal(CurlUtil.createExitFile(), CurlUtil.createExitFile())
        end)

        it("reads and removes the exit code once curl has finished", function()
            local exit_file = CurlUtil.createExitFile()
            assert.is_nil(require("util.backgroundprocess").getExitCode(exit_file))

            helper.writeFile(exit_file, "22\n")
            assert.are.equal(22, require("util.backgroundprocess").getExitCode(exit_file))
            assert.is_false(helper.exists(exit_file))
        end)

        -- a finished download was said to have ended unexpectedly if checked on while its exit file was still empty
        it("waits for the exit code to be written, rather than losing it", function()
            local exit_file = CurlUtil.createExitFile()
            helper.writeFile(exit_file, "")
            assert.is_nil(require("util.backgroundprocess").getExitCode(exit_file))
            assert.is_true(helper.exists(exit_file))

            helper.writeFile(exit_file, "0\n")
            assert.are.equal(0, require("util.backgroundprocess").getExitCode(exit_file))
        end)
    end)

    -- KOReader may close while downloads are running, leaving their files with nothing to remove them
    describe("removeLeftovers", function()
        it("removes the files left by earlier downloads", function()
            local tmp_dir = data_dir .. "/settings/tmp/"
            helper.writeFile(tmp_dir .. "curl_download_1784192163.exitcode", "0")
            helper.writeFile(tmp_dir .. "curl_download_config_1784192163_2.txt", 'url = "https://covers.example"')
            helper.writeFile(tmp_dir .. "curl_download_config_1784192163_2.txt.results", "0 a.jpg")
            helper.writeFile(tmp_dir .. "curl_download_1784192163_3.headers", "HTTP/2 200")
            helper.writeFile(tmp_dir .. "someone-elses.txt", "not ours")

            CurlUtil.removeLeftovers()
            assert.are.same({ "someone-elses.txt" }, helper.readDir(tmp_dir))
            assert.is_truthy(helper.logged("info", "^removed 4 files left by earlier downloads$"))
        end)

        -- hidden among the user's books, taking up space
        it("removes the parts of books noted down, which a crash left, and nothing else", function()
            local books = data_dir .. "/Books"
            helper.run("mkdir -p " .. helper.quote(books))
            for _, name in ipairs({ "Dune.epub.part", "Mine.part", "Emma.epub" }) do
                helper.writeFile(books .. "/" .. name, "half")
            end
            CurlUtil.notePartFile(books .. "/Dune.epub.part")
            CurlUtil.notePartFile(books .. "/Emma.epub")
            CurlUtil.notePartFile(books .. "/Gone.epub.part")

            CurlUtil.removeLeftovers()
            assert.are.same({ "Emma.epub", "Mine.part" }, helper.readDir(books))
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp/"))
        end)

        it("keeps the note of one that can't be found for now, as when its SD card is out", function()
            CurlUtil.notePartFile(data_dir .. "/SD/Dune.epub.part")
            CurlUtil.removeLeftovers()
            helper.run("mkdir " .. helper.quote(data_dir .. "/SD"))
            helper.writeFile(data_dir .. "/SD/Dune.epub.part", "half")

            CurlUtil.removeLeftovers()
            assert.are.same({}, helper.readDir(data_dir .. "/SD"))
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp/"))
        end)

        it("does nothing when there's nothing left", function()
            CurlUtil.removeLeftovers()
            assert.is_false(helper.exists(data_dir .. "/settings/tmp"))
            assert.is_nil(helper.logged("info", "^removed"))
        end)
    end)

    it("builds a download command that saves curl's exit code", function()
        helper.stubs.http.PROXY = "http://proxy.example:8080"
        helper.stubExecute("curl -sL -f -o", fakeCurl("epub data"))
        local path = data_dir .. "/Dune.epub"
        CurlUtil.download("https://libgen.example/get.php", path)
        local cmd = helper.state.executed[#helper.state.executed]
        local exit_file = cmd:match("echo %$s > '([^']+)'")
        local _, config_file = proxyGiven(cmd)

        -- removing the file curl was given the proxy in once it has finished
        assert.are.equal(
            "(trap 'kill $c 2>/dev/null' TERM; curl -sL -f -o '"
                .. path
                .. "' 'https://libgen.example/get.php' "
                .. "-g -A 'Mozilla/5.0' -e 'https://libgen.example/' --retry 2 --retry-delay 2 --connect-timeout 15 "
                .. "-K '"
                .. config_file
                .. "' & c=$!; wait $c; s=$?; if kill -0 $c 2>/dev/null; then wait $c; "
                .. "s=$?; fi; rm -f '"
                .. config_file
                .. "'; echo $s > '"
                .. exit_file
                .. "') >/dev/null 2>&1",
            cmd
        )
    end)

    describe("download", function()
        local filepath

        before_each(function()
            filepath = data_dir .. "/Dune.epub"
        end)

        it("downloads the file with retries, a timeout and a browser user agent", function()
            helper.stubExecute("curl -sL -f -o", fakeCurl("epub data"))

            assert.is_true(CurlUtil.download("https://libgen.example/get.php?md5=abc", filepath))
            -- logging where from, but not the link, which can carry a temporary key
            assert.is_truthy(helper.logged("dbg", "^curl downloading from libgen.example to"))
            assert.is_nil(helper.logged("dbg", "md5=abc"))
            assert.are.equal("epub data", helper.readFile(filepath))

            local cmd = helper.state.executed[#helper.state.executed]
            assert.matches("'https://libgen.example/get.php?md5=abc'", cmd, 1, true)
            assert.matches("-g -A 'Mozilla/5.0'", cmd, 1, true)
            -- Library Genesis sends empty covers without a referer
            assert.matches("-e 'https://libgen.example/'", cmd, 1, true)
            assert.matches("--retry 2 --retry-delay 2", cmd, 1, true)
            assert.matches("--connect-timeout 15", cmd, 1, true)
        end)

        it("can limit how long the download takes", function()
            helper.stubExecute("curl -sL -f -o", fakeCurl("jpeg"))

            CurlUtil.download("https://libgen.example/cover.jpg", filepath, 10)
            assert.matches("--max-time 10 --retry-max-time 10", helper.state.executed[#helper.state.executed], 1, true)

            CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(helper.state.executed[#helper.state.executed]:find("--max-time", 1, true))
        end)

        -- which say how big the file is, see getDownloadSize
        it("has curl note down the headers it's sent when asked to", function()
            helper.stubExecute("curl -sL -f -o", fakeCurl("epub data"))

            CurlUtil.download("https://libgen.example/get.php", filepath, nil, {
                headers_file = data_dir .. "/it's headers",
            })
            assert.matches(
                "-D '" .. data_dir .. "/it'\\''s headers'",
                helper.state.executed[#helper.state.executed],
                1,
                true
            )
            -- with the status it ended up with after them
            assert.matches(
                "-w 'HTTP/1.1 %{http_code}\\n' >> '" .. data_dir .. "/it'\\''s headers'",
                helper.state.executed[#helper.state.executed],
                1,
                true
            )

            CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(helper.state.executed[#helper.state.executed]:find(" -D ", 1, true))
        end)

        it("carries on from what has already downloaded, including when it tries again, when asked to", function()
            helper.stubExecute("curl -sL -f -o", fakeCurl("epub data"))

            CurlUtil.download("https://libgen.example/get.php", filepath, nil, { resume = true })
            assert.matches(" -C - ", helper.state.executed[#helper.state.executed], 1, true)

            CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(helper.state.executed[#helper.state.executed]:find(" -C ", 1, true))
        end)

        it("gives up on a download once nothing has arrived for a while, when asked to", function()
            helper.stubExecute("curl -sL -f -o", fakeCurl("epub data"))

            CurlUtil.download("https://libgen.example/get.php", filepath, nil, { stall_time = 30 })
            assert.matches("--speed-limit 1 --speed-time 30", helper.state.executed[#helper.state.executed], 1, true)

            CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(helper.state.executed[#helper.state.executed]:find("--speed-time", 1, true))
        end)

        it("fails and cleans up when curl fails", function()
            helper.stubExecute("curl -sL -f -o", fakeCurl("partial", 6))

            local ok, err = CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(ok)
            assert.are.equal("could not resolve host", err)
            assert.is_false(helper.exists(filepath))
        end)

        it("fails when the download is empty", function()
            helper.stubExecute("curl -sL -f -o", fakeCurl(""))

            local ok, err = CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(ok)
            assert.are.equal("download produced empty file", err)
            assert.is_false(helper.exists(filepath))
        end)

        it("downloads through KOReader's HTTP proxy, where it's on", function()
            helper.stubs.http.PROXY = "http://proxy.example:8080"
            helper.stubExecute("curl -sL -f -o", fakeCurl("epub data"))

            assert.is_true(CurlUtil.download("https://libgen.example/get.php", filepath))
            assert.are.equal("http://proxy.example:8080", proxyGiven(helper.state.executed[#helper.state.executed]))
        end)

        it("doesn't download without the proxy, or a library's login, where curl can't be told of it", function()
            require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })
            helper.stubs.http.PROXY = "http://proxy.example:8080"
            helper.writeFile(data_dir .. "/settings/tmp", "not a folder")

            for _, url in ipairs({ "https://libgen.example/get.php", "http://nas:8080/get/epub/1" }) do
                local ok, err = CurlUtil.download(url, filepath)
                assert.is_nil(ok)
                assert.are.equal("could not write the request for curl", err)
                assert.are.same(
                    { nil, "could not write the request for curl" },
                    { CurlUtil.startDownload(url, filepath) }
                )
            end
            assert.are.same({}, helper.state.executed)
            assert.are.same({}, helper.state.popen_calls)
        end)

        -- in a file of its own, rather than on its command line, removed with the proxy's once curl has finished
        it("logs in to a library's site, where it needs a login", function()
            require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })
            helper.stubs.http.PROXY = "http://proxy.example:3128"
            local login, login_file
            helper.stubExecute("curl -sL -f -o", function(cmd)
                for config_file in cmd:gmatch("%-K '([^']+)'") do
                    if not login then
                        login, login_file = helper.readFile(config_file):match("^user = .*"), config_file
                    end
                end
                fakeCurl("epub data")(cmd)
            end)

            assert.is_true(CurlUtil.download("http://nas:8080/get/epub/1", filepath))
            assert.are.equal('user = "will:secret"\nanyauth\n', login)
            local cmd = helper.state.executed[#helper.state.executed]
            assert.is_nil(cmd:find("secret", 1, true))
            assert.matches("; rm -f '" .. login_file .. "'; ", cmd, 1, true)
            -- (and goes without the proxy, as the library is on the network the device is on)
            assert.is_nil(proxyGiven(cmd))
            assert.matches("--connect-timeout 5", cmd, 1, true)

            CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(helper.state.executed[#helper.state.executed]:find("user =", 1, true))
        end)

        -- which was said to have failed with "(curl exit code nil)"
        it("says when curl couldn't be started", function()
            helper.stubExecute("curl -sL -f -o", function()
                return 127
            end)
            local ok, err = CurlUtil.download("https://libgen.example/get.php", filepath)
            assert.is_nil(ok)
            assert.are.equal("could not start curl", err)
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
        end)

        it("runs in the background and returns the curl pid", function()
            helper.stubCommand("& echo $!", "4242\n")

            local pid, exit_file = CurlUtil.startDownload("https://libgen.example/get.php", filepath)
            assert.are.equal(4242, pid)
            assert.matches(data_dir .. "/settings/tmp/curl_download_", exit_file, 1, true)
        end)

        it("reports when the background download cannot start", function()
            helper.stubCommand("& echo $!", "")

            local pid, err = CurlUtil.startDownload("https://libgen.example/get.php", filepath)
            assert.is_nil(pid)
            assert.are.equal("could not start curl", err)
        end)
    end)

    describe("downloadMultiple", function()
        local urls, paths

        -- pretend to be curl --config: write each output listed in the config file, and each one's result
        local function fakeParallelCurl(bodies, exit_code, transfer_exit_codes)
            return function(cmd)
                local config = helper.readFile(cmd:match('%-%-config "([^"]+)"'))
                local results = {}
                local i = 0
                for output in config:gmatch('output = "([^"]+)"') do
                    i = i + 1
                    if bodies[i] then
                        helper.writeFile(output, bodies[i])
                    end
                    if transfer_exit_codes then
                        table.insert(results, transfer_exit_codes[i] .. " 200 " .. output)
                    end
                end
                helper.writeFile(cmd:match("%-w '[^']*' 2?> '([^']+)'"), table.concat(results, "\n"))
                helper.writeFile(cmd:match("echo %$s > '([^']+)'"), tostring(exit_code or 0))
            end
        end

        before_each(function()
            urls = { "https://covers.example/a.jpg", "https://covers.example/b.jpg", "https://covers.example/c.jpg" }
            paths = { data_dir .. "/a.jpg", data_dir .. "/b.jpg", data_dir .. "/c.jpg" }
        end)

        it("downloads files in parallel and counts the successful ones", function()
            helper.stubCommand("curl --version", "curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0\n")
            helper.stubExecute("curl -sL -f --config", fakeParallelCurl({ "a", "", "c" }))

            assert.are.equal(2, CurlUtil.downloadMultiple(urls, paths, false, 4, true, 15))
            -- with any [ ] or { } in their addresses as they are
            assert.matches(" -g ", helper.state.executed[#helper.state.executed], 1, true)
            assert.is_true(helper.exists(paths[1]))
            assert.is_false(helper.exists(paths[2]))
            assert.is_true(helper.exists(paths[3]))

            local cmd = helper.state.executed[#helper.state.executed]
            assert.matches("--parallel --parallel-max 4", cmd, 1, true)
            -- stalled files are given up on
            assert.matches("--connect-timeout 15 --max-time 30", cmd, 1, true)
            assert.matches("%{exitcode} %{http_code} %{filename_effective}\\n'", cmd, 1, true)
            assert.matches("-e 'https://covers.example/'", cmd, 1, true)
            assert.matches("--retry 2", cmd, 1, true)
        end)

        -- rather than waiting to see whether they can share one connection, which Library Genesis never allows
        it("opens a connection for every file at once, where curl can", function()
            helper.stubExecute("curl -sL -f --config", fakeParallelCurl({ "a", "b", "c" }))
            local function command()
                CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15)
                return helper.state.executed[#helper.state.executed]
            end

            helper.stubCommand("curl --version", "curl 7.68.0 (x86_64-pc-linux-gnu) libcurl/7.68.0\n")
            assert.matches("--parallel --parallel-max 4 --parallel-immediate", command(), 1, true)

            -- older curls stop at options they don't know
            helper.stubCommand("curl --version", "curl 7.67.0 (x86_64-pc-linux-gnu) libcurl/7.67.0\n")
            require("util.curlversion").forgetVersion()
            assert.is_nil(command():find("--parallel-immediate", 1, true))

            helper.stubCommand("curl --version", "")
            require("util.curlversion").forgetVersion()
            assert.is_nil(command():find("--parallel-immediate", 1, true))
        end)

        -- which curl older than 7.66 doesn't have, and failed on, so no covers downloaded
        it("downloads them one after another with a curl too old to download them at once", function()
            helper.stubExecute("curl -sL -f --config", fakeParallelCurl({ "a", "b", "c" }))
            helper.stubCommand("curl --version", "curl 7.65.3 (x86_64-pc-linux-gnu) libcurl/7.65.3\n")

            assert.are.equal(3, CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15))
            assert.is_nil(helper.state.executed[#helper.state.executed]:find("--parallel", 1, true))
        end)

        -- so covers can be shown as they arrive, rather than once the slowest has
        it("writes each file's result as soon as it has downloaded, where curl can", function()
            helper.stubExecute("curl -sL -f --config", fakeParallelCurl({ "a", "b", "c" }, 0, { 0, 0, 0 }))
            local function command()
                CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15)
                return helper.state.executed[#helper.state.executed]
            end

            -- its stderr isn't buffered, unlike its stdout
            helper.stubCommand("curl --version", "curl 7.63.0 (x86_64-pc-linux-gnu) libcurl/7.63.0\n")
            assert.matches("-w '%{stderr}%{exitcode} %{http_code} %{filename_effective}\\n' 2> '", command(), 1, true)
            assert.is_true(helper.exists(paths[3]))

            -- older curls can only write them out together, once they've all finished
            helper.stubCommand("curl --version", "curl 7.62.0 (x86_64-pc-linux-gnu) libcurl/7.62.0\n")
            require("util.curlversion").forgetVersion()
            assert.matches("-w '%{exitcode} %{http_code} %{filename_effective}\\n' > '", command(), 1, true)
            assert.is_true(helper.exists(paths[3]))
        end)

        -- anything else in the file is read by curl as an option, such as where to save a file
        it("only writes addresses and where to save them to curl's config file", function()
            helper.stubCommand("& echo $!", "4242\n")
            urls[2] =
                "https://covers.example/b.jpg\noutput = /mnt/us/koreader/patches/2-evil.lua\nurl = https://evil.example"
            urls[3] = 'https://covers.example/c.jpg"\n'
            paths[1] = data_dir .. '/a "quoted" back\\slash.jpg'

            local _, _, config_file = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            assert.are.equal(
                'url = "https://covers.example/a.jpg"\n'
                    .. 'output = "'
                    .. data_dir
                    .. '/a \\"quoted\\" back\\\\slash.jpg"\n',
                helper.readFile(config_file)
            )
            assert.is_truthy(helper.logged("warn", "^left out a download from .* as its address can't be used"))
        end)

        -- with them, rather than on curl's command line
        it("gives curl the proxy in its config file", function()
            helper.stubCommand("& echo $!", "4242\n")
            helper.stubs.http.PROXY = "http://koreader.example:3128"

            local _, _, config_file = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            assert.matches('^proxy = "http://koreader.example:3128"\nurl = ', helper.readFile(config_file))
        end)

        -- e.g. a library's covers, which CoverCache downloads apart from the rest
        it("logs in to a library's site where every file is on it", function()
            helper.stubCommand("& echo $!", "4242\n")
            require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })
            local library_urls = { "http://nas:8080/get/thumb/1", "http://nas:8080/get/thumb/2" }

            local _, _, config_file = CurlUtil.downloadMultiple(library_urls, paths, true, 4, false, 15)
            assert.matches('^user = "will:secret"\nanyauth\nurl = ', helper.readFile(config_file))
            assert.is_nil(helper.state.popen_calls[#helper.state.popen_calls]:find("secret", 1, true))
        end)

        -- as curl is given the login once for all of them
        it("never sends a library's login to the other sites' files it's given with its own", function()
            helper.stubCommand("& echo $!", "4242\n")
            require("util.librarysites").add("http://nas:8080/opds", { username = "will", password = "secret" })

            local _, _, config_file = CurlUtil.downloadMultiple(
                { "http://nas:8080/get/thumb/1", "https://covers.example/b.jpg" },
                paths,
                true,
                4,
                false,
                15
            )
            assert.is_nil(helper.readFile(config_file):find("secret", 1, true))
            assert.is_truthy(helper.logged("warn", "^downloading files from several sites, so without the login"))
        end)

        -- e.g. a library's covers, on the network the device is on
        it("goes without the proxy and encrypted DNS where every file is on the network the device is on", function()
            helper.stubCommand("curl --version", "curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0\n")
            helper.stubCommand("& echo $!", "4242\n")
            require("util.curlversion").forgetVersion()
            require("settings.settings"):setEncryptedDns(true)
            helper.stubs.http.PROXY = "http://proxy.example:3128"
            local local_urls = { "http://192.168.1.10:8080/get/thumb/1", "http://192.168.1.10:8080/get/thumb/2" }

            local _, _, config_file = CurlUtil.downloadMultiple(local_urls, paths, true, 4, false, 15)
            assert.matches("^url = ", helper.readFile(config_file))
            local cmd = helper.state.popen_calls[#helper.state.popen_calls]
            assert.is_nil(cmd:find("--doh-url", 1, true))
            assert.matches("--connect-timeout 5", cmd, 1, true)

            _, _, config_file = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            assert.matches("^proxy = ", helper.readFile(config_file))
            assert.matches("--doh-url", helper.state.popen_calls[#helper.state.popen_calls], 1, true)
        end)

        -- the next page's covers are fetched once these have finished, and older curls only say once they all have
        it("gives up on a file once nothing of it has arrived for a while, when asked to", function()
            helper.stubExecute("curl -sL -f --config", fakeParallelCurl({ "a", "b", "c" }))

            CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15, { stall_time = 10 })
            assert.matches(
                "--max-time 30 --speed-limit 1 --speed-time 10",
                helper.state.executed[#helper.state.executed],
                1,
                true
            )

            CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15)
            assert.is_nil(helper.state.executed[#helper.state.executed]:find("--speed-time", 1, true))
        end)

        it("removes the curl config file afterwards", function()
            local config_file
            helper.stubExecute("curl -sL -f --config", function(cmd)
                config_file = cmd:match('%-%-config "([^"]+)"')
                fakeParallelCurl({ "a", "b", "c" })(cmd)
            end)

            CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15)
            assert.is_false(helper.exists(config_file))
        end)

        it("keeps the files that downloaded when others fail", function()
            helper.stubExecute("curl -sL -f --config", fakeParallelCurl({ "a", "partial", "c" }, 28, { 0, 28, 0 }))

            assert.are.equal(2, CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15))
            assert.is_true(helper.exists(paths[1]))
            assert.is_false(helper.exists(paths[2]))
            assert.is_true(helper.exists(paths[3]))
        end)

        -- logging why, which what's on screen says if need be, rather than a notification of its own
        it("discards everything when curl fails", function()
            helper.stubExecute("curl -sL -f --config", fakeParallelCurl({ "a", "b", "c" }, 28))

            assert.are.equal(0, CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15))
            assert.is_false(helper.exists(paths[1]))
            assert.are.same({}, helper.state.notifications)
            assert.is_truthy(helper.logged("warn", "^parallel download command failed"))
        end)

        it("runs in the background and returns the pid and files to poll", function()
            helper.stubCommand("& echo $!", "4242\n")

            local pid, exit_file, config_file = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            assert.are.equal(4242, pid)
            assert.is_not_nil(exit_file)
            assert.matches('output = "' .. paths[2] .. '"', helper.readFile(config_file), 1, true)
        end)

        it("keeps the files of downloads started within the same second apart", function()
            helper.stubCommand("& echo $!", "4242\n")
            helper.state.time = 1000

            local _, first_exit, first_config = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            local _, second_exit, second_config = CurlUtil.downloadMultiple(
                { urls[1] },
                { paths[1] },
                true,
                4,
                false,
                15
            )
            assert.are_not.equal(first_exit, second_exit)
            assert.are_not.equal(first_config, second_config)
            assert.are_not.equal(CurlUtil.getResultsFile(first_config), CurlUtil.getResultsFile(second_config))
            assert.matches('output = "' .. paths[2] .. '"', helper.readFile(first_config), 1, true)
        end)

        it("doesn't start curl with a proxy it can't be given", function()
            helper.stubs.http.PROXY = "http://proxy.example:3128\noutput = x"
            local pid, _, _, err = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            assert.is_nil(pid)
            assert.are.equal("could not write the request for curl", err)
            assert.are.same({}, helper.state.popen_calls)
        end)

        -- e.g. once the device's storage is full, when KOReader exited on writing it
        it("doesn't start curl when the list of files to download can't be written", function()
            helper.writeFile(data_dir .. "/settings/tmp", "not a folder")

            local pid, _, _, err = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            assert.is_nil(pid)
            assert.are.equal("could not write the list of files for curl", err)
            assert.are.equal(0, CurlUtil.downloadMultiple(urls, paths, false, 4, false, 15))
            assert.are.same({}, helper.state.popen_calls)
            assert.is_truthy(helper.logged("warn", "^could not create .*/settings/tmp/ for curl's files"))
            assert.is_truthy(helper.logged("warn", "^could not write curl's list of files to download"))
        end)

        it("cleans up when the background download cannot start", function()
            helper.stubCommand("& echo $!", "")

            local pid, _, _, err = CurlUtil.downloadMultiple(urls, paths, true, 4, false, 15)
            assert.is_nil(pid)
            assert.are.equal("could not start curl", err)
            assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
        end)
    end)
end)
