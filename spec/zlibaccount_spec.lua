local helper = require("helper")
local fixtures = require("fixtures")

describe("ZlibAccount", function()
    local web, ZlibAccount, Settings

    -- Z-Library's address, as if looked up already (see UrlApi), and another it has had
    local SITE = "https://z-lib.example"
    local OTHER_SITE = "https://z-library.example"
    local LOGIN_URL = SITE .. "/eapi/user/login"
    local PROFILE_URL = SITE .. "/eapi/user/profile"
    local SLUM_URL = "https://open-slum.org/status.json"
    local KEY = "0123456789abcdef0123456789abcdef"

    -- the addresses Z-Library is asked at, as they're cached, in the order they're tried
    local function addresses()
        return require("cache.urlcache"):get("zlib")
    end

    local function loggedIn()
        Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = KEY })
    end

    -- the settings as they're saved, rather than as they're read back
    local function saved()
        return helper.state.settings_files[helper.state.data_dir .. "/settings/kindlefetch_settings.lua"] or {}
    end

    -- none of secrets are in anything logged, nor in the lines kept for the diagnostics
    local function assertNotLogged(...)
        local lines = require("util.logutil").recent()
        for _, log in ipairs(helper.state.logs) do
            for i = 2, #log do
                table.insert(lines, tostring(log[i]))
            end
        end
        for _, secret in ipairs({ ... }) do
            for _, line in ipairs(lines) do
                assert.is_nil(line:find(secret, 1, true), line)
            end
        end
    end

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.state.fs["/mnt/us/documents"] = false
        web = fixtures.fakeWeb(helper)
        require("cache.urlcache"):set({ SITE }, "zlib")
        -- where it's looked up again, when its addresses fail
        web.pages[SLUM_URL] = fixtures.slumStatus({ zlibrary = { "z-lib.example" } })
        ZlibAccount = require("api.zlibaccount")
        Settings = require("settings.settings")
    end)

    after_each(helper.cleanup)

    describe("login", function()
        it(
            "logs in with the email and password, keeping what Z-Library answers with rather than the password",
            function()
                web.pages[LOGIN_URL] = fixtures.zlibLogin(42, KEY)

                assert.are.same({ true }, { ZlibAccount:login("reader@example.com", "p4ssword") })
                assert.are.same({ { "email", "reader@example.com" }, { "password", "p4ssword" } }, web.requests[1].form)
                assert.is_true(ZlibAccount:isLoggedIn())
                assert.are.equal("reader@example.com", ZlibAccount:getEmail())
                assert.are.same({ email = "reader@example.com", user_id = 42, user_key = KEY }, saved().zlib_account)
                assert.is_truthy(helper.logged("info", "^logged in to Z%-Library$"))
            end
        )

        -- which logs into the account, as the password does
        it("doesn't log the key", function()
            web.pages[LOGIN_URL] = fixtures.zlibLogin(42, KEY)
            ZlibAccount:login("reader@example.com", "p4ssword")

            assertNotLogged(KEY, "p4ssword", "reader@example.com")
        end)

        it("doesn't log an answer with the key in it that can't be read, as it's asked for in reports", function()
            web.pages[LOGIN_URL] = "<b>Notice</b>: x" .. fixtures.zlibLogin(42, KEY)
            assert.are.same(
                { false, "unexpected response from Z-Library" },
                { ZlibAccount:login("reader@example.com", "p4ssword") }
            )
            web.pages[LOGIN_URL] = fixtures.zlibLogin(42, KEY):sub(1, -20)
            ZlibAccount:login("reader@example.com", "p4ssword")

            assertNotLogged(KEY, "p4ssword", "reader@example.com")
        end)

        it("doesn't log an error that says the email and password back", function()
            web.pages[LOGIN_URL] = fixtures.zlibError("Incorrect password p4ssword for reader@example.com")

            assert.are.same(
                { false, "Z-Library says: Incorrect password p4ssword for reader@example.com" },
                { ZlibAccount:login("reader@example.com", "p4ssword") }
            )
            require("util.logutil").warn("Incorrect password p4ssword for reader@example.com")
            assertNotLogged("p4ssword", "reader@example.com")
        end)

        it("says why it couldn't, as Z-Library does", function()
            web.pages[LOGIN_URL] = function()
                return fixtures.zlibError("Incorrect email or password"), nil, 400
            end

            assert.are.same(
                { false, "Z-Library says: Incorrect email or password" },
                { ZlibAccount:login("reader@example.com", "wrong") }
            )
            assert.is_false(ZlibAccount:isLoggedIn())
        end)

        -- which was taken for being logged out, asking to log in again
        it("says there have been too many attempts, as Z-Library does", function()
            for _, message in ipairs({ "Too many login attempts", "Please login later" }) do
                web.pages[LOGIN_URL] = fixtures.zlibError(message)
                assert.are.same(
                    { false, "Z-Library says: " .. message },
                    { ZlibAccount:login("reader@example.com", "p4ssword") }
                )
            end
        end)

        it("says when Z-Library doesn't answer", function()
            assert.are.same(
                { false, "Z-Library didn't answer (failed to connect to server)" },
                { ZlibAccount:login("reader@example.com", "p4ssword") }
            )
        end)

        it("says when Z-Library answers with an error page", function()
            web.pages[LOGIN_URL] = function()
                return "<html>Bad gateway</html>", nil, 502
            end

            assert.are.same(
                { false, "Z-Library answered with an error (HTTP 502), try again later" },
                { ZlibAccount:login("reader@example.com", "p4ssword") }
            )
            assert.is_truthy(
                helper.logged("warn", "^unexpected answer from z%-lib%.example to /eapi/user/login: HTTP 502 24 bytes")
            )
        end)

        -- as it's sent to curl in a cookie
        it("won't keep a key that isn't only letters and digits", function()
            web.pages[LOGIN_URL] = fixtures.zlibLogin(42, 'abc"\ndef')

            assert.are.same(
                { false, "unexpected response from Z-Library" },
                { ZlibAccount:login("reader@example.com", "p4ssword") }
            )
            assert.is_false(ZlibAccount:isLoggedIn())
        end)

        it(
            "says when the account couldn't be saved, rather than that it's logged in until KOReader restarts",
            function()
                web.pages[LOGIN_URL] = fixtures.zlibLogin(42, KEY)
                helper.state.settings_unwritable = true

                assert.are.same(
                    { false, "Kindle Fetch's settings couldn't be saved" },
                    { ZlibAccount:login("reader@example.com", "p4ssword") }
                )
                assert.is_false(ZlibAccount:isLoggedIn())
                assert.is_nil(helper.logged("info", "^logged in to Z%-Library$"))
            end
        )

        it("passes on that it was called off", function()
            web.pages[LOGIN_URL] = function()
                return nil, require("util.httputil").CANCELLED
            end

            local logged_in, err = ZlibAccount:login("reader@example.com", "p4ssword")
            assert.is_false(logged_in)
            assert.are.equal(require("util.httputil").CANCELLED, err)
        end)

        -- which none of its other addresses would change
        it("passes on that the login couldn't be sent safely, so wasn't", function()
            local Errors = require("util.errors")
            web.pages[LOGIN_URL] = function()
                return nil, Errors.UNCHECKED
            end

            local logged_in, err = ZlibAccount:login("reader@example.com", "p4ssword")
            assert.is_false(logged_in)
            assert.are.equal(Errors.UNCHECKED, err)
        end)
    end)

    describe("request", function()
        it("asks as the account logged into", function()
            loggedIn()
            web.pages[PROFILE_URL] = '{"success":1,"user":{"downloads_today":1}}'

            local data = ZlibAccount:request("/eapi/user/profile")
            assert.are.equal(1, data.user.downloads_today)
            assert.are.equal("remix_userid=42; remix_userkey=" .. KEY, web.requests[1].cookies)
            -- which isn't sent on anywhere but Z-Library's addresses (see Request.canGoTo)
            assert.are.same({ SITE }, web.requests[1].trusted)
        end)

        -- e.g. a search page that has them in it, as the account was logged into before KOReader was restarted
        it("never logs the account's key or email", function()
            loggedIn()
            web.pages[SITE .. "/eapi/book/search"] = "<html>" .. KEY .. " reader@example.com</html>"
            ZlibAccount:request("/eapi/book/search", { { "message", "1984" } })

            assertNotLogged(KEY, "reader@example.com")
            assert.is_truthy(helper.logged("warn", "^unexpected answer from z%-lib%.example to /eapi/book/search"))
        end)

        -- e.g. once it has been logged out of elsewhere
        it("forgets the account once Z-Library no longer accepts it", function()
            loggedIn()
            web.pages[PROFILE_URL] = function()
                return fixtures.zlibError("Please login"), nil, 400
            end

            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal(ZlibAccount.LOGGED_OUT_ERROR, err)
            assert.is_false(ZlibAccount:isLoggedIn())
            -- but its email, which was to be typed again on an e-reader's keyboard, until it's logged out of here
            assert.is_nil(ZlibAccount:getEmail())
            assert.are.equal("reader@example.com", ZlibAccount:getEmailToLogIn())
            ZlibAccount:logout()
            assert.is_nil(ZlibAccount:getEmailToLogIn())
        end)

        -- as when a search was still waiting for its answer
        it("keeps an account logged into since it asked", function()
            loggedIn()
            web.pages[PROFILE_URL] = function()
                Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "new" .. KEY })
                return fixtures.zlibError("Please login"), nil, 400
            end

            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal(ZlibAccount.LOGGED_OUT_ERROR, err)
            assert.are.equal("new" .. KEY, Settings:getZlibAccount().user_key)
        end)

        -- e.g. downloading a book found before logging out
        it("says to log in again when there's no account to ask as", function()
            web.pages[PROFILE_URL] = function()
                return fixtures.zlibError("Please login"), nil, 400
            end

            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal(ZlibAccount.LOGGED_OUT_ERROR, err)
            assert.are.equal("", web.requests[1].cookies)
        end)

        it("keeps the account when Z-Library says something else is wrong", function()
            loggedIn()
            for _, message in ipairs({ "Invalid hash", "Too many login attempts" }) do
                web.pages[PROFILE_URL] = function()
                    return fixtures.zlibError(message), nil, 400
                end

                local data, err = ZlibAccount:request("/eapi/user/profile")
                assert.is_nil(data)
                assert.are.equal("Z-Library says: " .. message, err)
                assert.is_true(ZlibAccount:isLoggedIn())
            end
        end)
    end)

    -- which it moves between as they're taken down
    describe("at Z-Library's addresses", function()
        before_each(function()
            web.pages[PROFILE_URL] = '{"success":1,"user":{"downloads_today":1}}'
        end)

        it("asks at the next address when one doesn't answer, trying the one that does first from then on", function()
            require("cache.urlcache"):set({ OTHER_SITE, SITE }, "zlib")

            local data = ZlibAccount:request("/eapi/user/profile")
            assert.are.equal(1, data.user.downloads_today)
            assert.are.same({ OTHER_SITE .. "/eapi/user/profile", PROFILE_URL }, web.fetched)
            -- as the internet is working, it may be down, so it's asked after the other
            assert.are.same({ SITE, OTHER_SITE }, addresses())
        end)

        it("drops an address that answers with something other than Z-Library's API", function()
            require("cache.urlcache"):set({ OTHER_SITE, SITE }, "zlib")
            web.pages[OTHER_SITE .. "/eapi/user/profile"] = "<html>This domain is for sale</html>"

            assert.are.equal(1, ZlibAccount:request("/eapi/user/profile").user.downloads_today)
            assert.are.same({ SITE }, addresses())
            assert.matches("for sale", helper.logged("warn", "^unexpected answer from z%-library%.example"))
        end)

        -- on what's waiting, e.g. the message saying a search is going on, so it doesn't look stuck
        it("says which address it's trying, and what happened with the one before", function()
            require("cache.urlcache"):set({ OTHER_SITE, SITE }, "zlib")
            local statuses = {}
            require("util.httputil").setTrapWidget({
                setStatus = function(_, status)
                    table.insert(statuses, status)
                end,
            })

            ZlibAccount:request("/eapi/user/profile")
            assert.are.same({
                "Trying z-library.example (address 1 of 2)...",
                "z-library.example didn't answer.\nTrying z-lib.example (address 2 of 2)...",
            }, statuses)
        end)

        it("looks the addresses up again when none of them answer", function()
            require("cache.urlcache"):set({ OTHER_SITE }, "zlib")

            assert.are.equal(1, ZlibAccount:request("/eapi/user/profile").user.downloads_today)
            assert.are.equal(1, web.scrapes)
            assert.are.same({ SITE }, addresses())
        end)

        -- as when the network blocks them, where waiting for each again took as long again (#102)
        it("doesn't wait again for those that timed out, once they're looked up again", function()
            local function timedOut()
                return nil, "request timed out"
            end
            require("cache.urlcache"):set({ SITE, OTHER_SITE }, "zlib")
            web.pages[SLUM_URL] =
                fixtures.slumStatus({ zlibrary = { "z-lib.example", "z-library.example", "1lib.example" } })
            web.pages[OTHER_SITE .. "/eapi/user/profile"] = timedOut
            local new_url = "https://1lib.example/eapi/user/profile"
            web.pages[new_url] = web.pages[PROFILE_URL]
            web.pages[PROFILE_URL] = timedOut

            assert.are.equal(1, ZlibAccount:request("/eapi/user/profile").user.downloads_today)
            assert.are.same({ PROFILE_URL, OTHER_SITE .. "/eapi/user/profile", SLUM_URL, new_url }, web.fetched)
            assert.are.same({ "https://1lib.example", SITE, OTHER_SITE }, addresses())

            -- nor any, where that's all of them
            web.pages[new_url], web.fetched = timedOut, {}
            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal("Z-Library didn't answer (request timed out)", err)
            assert.are.equal(4, #web.fetched)
            -- but they are the next time
            web.fetched = {}
            ZlibAccount:request("/eapi/user/profile")
            assert.are.equal(4, #web.fetched)
        end)

        -- as when the network is blocking them, as for Library Genesis (#55)
        it("says when none of its addresses can be found on this network, though where they're listed can", function()
            web.pages[PROFILE_URL] = function()
                return nil, "could not resolve host"
            end

            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal(require("util.errors").ZLIB_UNFOUND, err)
            assert.matches("which may be blocking them", err, 1, true)
        end)

        -- as one that isn't blocked may only answer browsers
        it("says so too when most can't be, whatever another answers with", function()
            local function unfound()
                return nil, "could not resolve host"
            end
            web.pages[SLUM_URL] =
                fixtures.slumStatus({ zlibrary = { "z-lib.example", "z-library.example", "other.example" } })
            web.pages[PROFILE_URL] = unfound
            web.pages[OTHER_SITE .. "/eapi/user/profile"] = unfound
            web.pages["https://other.example/eapi/user/profile"] = function()
                return "<html>Verifying your browser</html>", nil, 513
            end

            local _, err = ZlibAccount:request("/eapi/user/profile")
            assert.are.equal(require("util.errors").ZLIB_UNFOUND, err)
        end)

        it("says there's no internet connection when neither its addresses nor where they're listed answer", function()
            web.pages[PROFILE_URL] = nil
            web.lookup_down = "failed to connect to server"

            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal("no internet connection", err)
            -- rather than forgetting them while offline
            assert.are.same({ SITE }, addresses())
        end)

        it("says what an address answered with when they can't be looked up again", function()
            web.pages[PROFILE_URL] = function()
                return "<html>Internal Server Error</html>", nil, 500
            end
            web.lookup_down = true

            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal("Z-Library answered with an error (HTTP 500), try again later", err)
        end)

        it("says Z-Library didn't answer when its addresses don't, even once looked up again", function()
            web.pages[PROFILE_URL] = nil

            local data, err = ZlibAccount:request("/eapi/user/profile")
            assert.is_nil(data)
            assert.are.equal("Z-Library didn't answer (failed to connect to server)", err)
            assert.are.equal(1, web.scrapes)
        end)
    end)

    it("logs out, forgetting the account", function()
        loggedIn()
        assert.is_true(ZlibAccount:logout())

        assert.is_false(ZlibAccount:isLoggedIn())
        assert.is_nil(ZlibAccount:getEmail())
        assert.is_nil(saved().zlib_account)
    end)

    it("says when logging out couldn't be saved", function()
        loggedIn()
        helper.state.settings_unwritable = true
        assert.are.same({ nil, "Kindle Fetch's settings couldn't be saved" }, { ZlibAccount:logout() })
        assert.is_nil(helper.logged("info", "^logged out of Z%-Library$"))
    end)

    -- catches Z-Library changing how it's logged into. needs an account, so it's skipped without one (as in CI)
    local email, password = os.getenv("KINDLEFETCH_ZLIB_EMAIL"), os.getenv("KINDLEFETCH_ZLIB_PASSWORD")
    -- (or empty, as the Live sites workflow gives them where the repository has no secrets of those names)
    if email and email ~= "" and password and password ~= "" then
        it("logs in to the live Z-Library site #live", function()
            web.live = true
            -- at the addresses Open Slum lists
            require("cache.urlcache"):clear()

            local logged_in, login_err = ZlibAccount:login(email, password)
            helper.skipIfDown(login_err, "Z-Library")
            assert.are.same({ true }, { logged_in, login_err })
            local data, err = ZlibAccount:request("/eapi/user/profile")
            helper.skipIfDown(err, "Z-Library")
            assert.is_nil(err)
            assert.are.equal("number", type(data.user.downloads_limit))
        end)
    else
        pending("logs in to the live Z-Library site #live (needs KINDLEFETCH_ZLIB_EMAIL and KINDLEFETCH_ZLIB_PASSWORD)")
    end
end)
