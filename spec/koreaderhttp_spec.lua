local helper = require("helper")

-- KOReader's own HTTP, which doesn't check sites' certificates unless told to, nor whether they're for the site at all
describe("KoreaderHttp", function()
    local KoreaderHttp, Request, Errors, sent

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        KoreaderHttp = require("util.koreaderhttp")
        Request = require("util.request")
        Errors = require("util.errors")
        sent = {}
        -- connecting as it's told to, as luasocket does
        helper.stubs.http.request = function(options)
            table.insert(sent, options)
            options.proxy_used = helper.stubs.http.PROXY
            if options.create then
                local ok, err = options.create():connect(options.url:match("^https://([^/]+)"), 443)
                if not ok then
                    return nil, err
                end
            end
            return 1, 200, {}, "HTTP/1.1 200 OK"
        end
    end)

    after_each(helper.cleanup)

    local function names(...)
        helper.state.certificate = { dNSName = { ... } }
    end

    local function send(url)
        return KoreaderHttp.send(Request.new(url), { url = url, redirect = true })
    end

    describe("asking GitHub, whose updates are run", function()
        it("checks its certificate with the authorities KOReader has, and that it's GitHub's", function()
            names("github.com", "www.github.com")
            assert.are.equal(1, (send("https://github.com/releases/kindlefetch.koplugin.zip")))
            assert.are.same({ verify = "peer", cafile = "data/ca-bundle.crt" }, helper.state.secure_connections[1])
            -- which luasocket wouldn't check the next site's for
            assert.is_false(sent[1].redirect)

            names("evil.example")
            local ok, err = send("https://github.com/releases/kindlefetch.koplugin.zip")
            assert.is_nil(ok)
            assert.are.equal("the certificate isn't for github.com", err)
        end)

        -- which KOReader has none of before 2026.07
        it("checks it with the system's where KOReader has none", function()
            names("github.com")
            helper.state.fs["data/ca-bundle.crt"] = false
            helper.state.fs["/etc/ssl/certs/ca-certificates.crt"] = false
            helper.state.fs["/etc/ssl/cert.pem"] = "file"
            assert.are.equal(1, (send("https://github.com/")))
            assert.are.equal("/etc/ssl/cert.pem", helper.state.secure_connections[1].cafile)
        end)

        it("doesn't ask where it can't be checked, saying what to update", function()
            for _, path in ipairs(KoreaderHttp.AUTHORITIES) do
                helper.state.fs[path] = false
            end
            assert.are.same({ nil, Errors.UNCHECKED }, { send("https://github.com/") })
            assert.are.equal(0, #sent)
            assert.is_true(Errors.isRefusal(Errors.UNCHECKED))

            -- a Kindle with the curl it came with
            helper.stubCommand("curl --version", "curl 7.68.0 (arm) libcurl/7.68.0 OpenSSL zlib\n")
            require("util.curlversion").forgetVersion()
            assert.are.same({ nil, Errors.UNCHECKED_CURL }, { send("https://github.com/") })
            assert.are.equal("update_curl", Errors.fixOf(Errors.UNCHECKED_CURL))
            assert.are.equal(0, #sent)
        end)
    end)

    -- as KOReader's HTTP has a proxy ask in its place, even over https, so the proxy reads the password
    it("doesn't send a login, or ask for an update, through a proxy", function()
        helper.stubs.http.PROXY = "http://proxy.example:3128"
        names("github.com", "z-lib.example")
        assert.are.same({ nil, Errors.UNSAFE_PROXY }, { send("https://github.com/") })
        local url = "https://z-lib.example/eapi/user/login"
        local login = Request.new(url, { form = { { "password", "secret" } } })
        assert.are.same({ nil, Errors.UNSAFE_PROXY }, { KoreaderHttp.send(login, { url = url }) })
        assert.are.equal(0, #sent)
        assert.is_true(Errors.isRefusal(Errors.UNSAFE_PROXY))

        send("https://libgen.example/")
        assert.are.equal(1, #sent)
    end)

    it("asks other sites as KOReader does", function()
        for _, path in ipairs(KoreaderHttp.AUTHORITIES) do
            helper.state.fs[path] = false
        end
        assert.are.equal(1, (send("https://libgen.example/")))
        assert.is_nil(sent[1].create)
        assert.is_true(sent[1].redirect)
    end)

    it("goes by the names in a site's certificate, where * is all of the first part of one", function()
        local function isFor(host, certificate)
            return KoreaderHttp.isFor({
                extensions = function()
                    return { ["2.5.29.17"] = certificate }
                end,
            }, host)
        end
        local wildcard = { dNSName = { "z-lib.example", "*.Z-Lib.example" } }
        assert.is_true(isFor("z-lib.example", wildcard))
        assert.is_true(isFor("COVERS.z-lib.example.", wildcard))
        assert.is_false(isFor("a.covers.z-lib.example", wildcard))
        assert.is_false(isFor("z-lib.example.evil.example", wildcard))
        assert.is_false(isFor("evilz-lib.example", wildcard))
        assert.is_false(isFor("github.com", { dNSName = { "*.com", "*", "*github.com", "git*.com" } }))
        assert.is_true(isFor("192.168.1.5", { iPAddress = { "192.168.1.5" } }))
        assert.is_false(isFor("192.168.1.5", { dNSName = { "*.168.1.5" } }))
        -- nor by none at all
        assert.is_false(isFor("github.com", nil))
    end)

    -- as the proxy looks the site's name up
    it("says when it's the proxy's name that can't be looked up", function()
        helper.stubs.http.PROXY = "http://proxy.example:3128"
        helper.stubs.http.request = function()
            return nil, "host or service not provided, or not known"
        end
        local _, err = send("https://libgen.example/")
        assert.are.equal(5, require("util.curlutil").exitCodeFor(err))
        _, err = send("http://nas.local/opds")
        assert.are.equal(6, require("util.curlutil").exitCodeFor(err))
    end)

    it("goes through the request's proxy or none, putting KOReader's back", function()
        helper.stubs.http.PROXY = "http://proxy.example:3128"
        send("https://libgen.example/")
        assert.are.equal("http://proxy.example:3128", sent[1].proxy_used)
        send("http://nas.local/opds")
        assert.is_nil(sent[2].proxy_used)
        assert.are.equal("http://proxy.example:3128", helper.stubs.http.PROXY)
    end)
end)
