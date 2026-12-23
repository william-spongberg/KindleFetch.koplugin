local helper = require("helper")

describe("ErrorFixes", function()
    local ErrorFixes, Errors, Settings, logins, answer, asked, curl_outdated, checks

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        logins = {}
        helper.stub("ui.zliblogin", {
            show = function(on_logged_in)
                table.insert(logins, on_logged_in)
            end,
        })
        answer, asked = { nil, "HTTP error response", 400 }, {}
        require("util.httputil").getBody = function(url)
            table.insert(asked, url)
            return unpack(answer, 1, 3)
        end
        curl_outdated = false
        local CurlVersion = require("util.curlversion")
        CurlVersion.canUseEncryptedDns = function()
            return not curl_outdated
        end
        CurlVersion.isOutdated = function()
            return curl_outdated
        end
        checks = 0
        helper.stub("updater.pluginupdater", {
            checkForUpdates = function(user_requested)
                checks = checks + (user_requested and 1 or 0)
            end,
        })
        ErrorFixes = require("ui.errorfixes")
        Errors = require("util.errors")
        Settings = require("settings.settings")
    end)

    after_each(helper.cleanup)

    -- the texts of the buttons for err, where it can be tried again, then the buttons
    local function buttonsFor(err, retry)
        local texts, buttons = {}, ErrorFixes.buttons(err, retry or function() end)
        for i, button in ipairs(buttons) do
            texts[i] = button.text
        end
        return texts, buttons
    end

    it("has a fix of every kind an error says fixes it", function()
        for name, err in pairs(Errors) do
            if type(err) == "string" and Errors.fixOf(err) then
                assert.is_function(ErrorFixes.FIXES[Errors.fixOf(err)], name)
            end
        end
    end)

    it("offers what fixes an error, which then tries again", function()
        local retry = function() end
        local buttons = ErrorFixes.buttons(Errors.LOGGED_OUT, retry)
        assert.are.equal(1, #buttons)
        assert.are.equal("Log in", buttons[1].text)
        buttons[1].callback()
        assert.are.same({ retry }, logins)
    end)

    it("offers trying again for an error nothing fixes, where it can be", function()
        local retry = function() end
        assert.is_nil(ErrorFixes.fix("the site said no", retry))
        assert.are.same({ { text = "Try again", callback = retry } }, ErrorFixes.buttons(Errors.BUSY, retry))
        assert.are.same({ { text = "Try again", callback = retry } }, ErrorFixes.buttons("the site said no", retry))
        assert.are.same({}, ErrorFixes.buttons("the site said no"))
        assert.are.same({}, ErrorFixes.buttons(nil))
        assert.are.same({}, ErrorFixes.buttons(Errors.LIBRARY_UNREACHABLE))
    end)

    it("doesn't offer trying again for what that can't change", function()
        assert.are.same({}, ErrorFixes.buttons(Errors.AUDIOBOOK, function() end))
    end)

    -- which asked for the password again for each book that had failed for it
    it("only tries again once logged in", function()
        Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "abc" })
        assert.are.same({ "Try again" }, (buttonsFor(Errors.LOGGED_OUT)))
    end)

    it("offers trying again beside what may have been put right already", function()
        assert.are.same({ "Your Libraries…", "Try again" }, (buttonsFor(Errors.LIBRARY_LOGIN)))
        assert.are.same({ "HTTP Proxy…", "Try again" }, (buttonsFor(Errors.UNSAFE_PROXY)))
    end)

    it("offers checking for updates where a site's pages may have changed", function()
        local texts, buttons = buttonsFor(Errors.UNREADABLE)
        assert.are.same({ "Check for updates", "Try again" }, texts)
        buttons[1].callback()
        assert.are.equal(1, checks)
    end)

    it("offers the same for a site that didn't answer as for why it didn't", function()
        local CurlUtil = require("util.curlutil")
        local function fixes(exit_code)
            return (buttonsFor(Errors.noAnswer("Internet Archive", CurlUtil.getErrorMeaning(exit_code))))
        end
        assert.are.same({ "Use encrypted DNS", "Try again" }, fixes(6))
        assert.are.same({ "HTTP Proxy…", "Try again" }, fixes(5))
        assert.are.same({ "Try again" }, fixes(28))

        require("socket.http").PROXY = "http://proxy.example:8080"
        local refused = CurlUtil.explainExitCode(7, "https://archive.org/search")
        require("socket.http").PROXY = nil
        assert.are.same({ "HTTP Proxy…", "Try again" }, (buttonsFor(Errors.noAnswer("Internet Archive", refused))))
    end)

    describe("where the network may be blocking the sites", function()
        local retries
        local function retry()
            retries = retries + 1
        end

        before_each(function()
            retries = 0
        end)

        it("turns encrypted DNS on once it's been reached, then tries again", function()
            local texts, buttons = buttonsFor(Errors.UNFOUND, retry)
            assert.are.same({ "Use encrypted DNS", "Try again" }, texts)
            buttons[1].callback()
            assert.are.same({ "https://1.1.1.1/dns-query" }, asked)
            assert.is_true(Settings:getEncryptedDns())
            assert.are.equal(1, retries)
        end)

        -- which kept it on, so that the sites that could be found before couldn't be either
        it("leaves it off where the network blocks that too, or it's called off", function()
            answer = { nil, "failed to connect to server" }
            local _, buttons = buttonsFor(Errors.UNFOUND, retry)
            buttons[1].callback()
            assert.is_false(Settings:getEncryptedDns())
            assert.are.equal(
                "Encrypted DNS can't be reached on this network either, so try another Wi-Fi network",
                helper.lastError()
            )

            local shown = #helper.state.shown
            answer = { nil, Errors.CANCELLED }
            buttons[1].callback()
            assert.is_false(Settings:getEncryptedDns())
            -- (just that it was trying)
            assert.are.equal(shown + 1, #helper.state.shown)
            assert.are.equal(0, retries)
        end)

        -- as on a network that blocks it, after one that needed it
        it("offers to turn it off where it's on", function()
            Settings:setEncryptedDns(true)
            local texts, buttons = buttonsFor(Errors.SITES_UNFOUND, retry)
            assert.are.same({ "Turn off encrypted DNS", "Try again" }, texts)
            assert.are.same({ "Try again", "Turn off encrypted DNS" }, (buttonsFor(Errors.NO_CONNECTION)))
            buttons[1].callback()
            assert.is_false(Settings:getEncryptedDns())
            assert.are.equal(1, retries)
        end)

        it("offers updating curl on a Kindle whose curl can't use it", function()
            curl_outdated = true
            assert.are.same({ "Update curl", "Try again" }, (buttonsFor(Errors.UNFOUND)))
        end)
    end)

    it("turns Wi-Fi on before trying again, where it's off", function()
        local retry = function() end
        assert.are.equal("Try again", ErrorFixes.buttons(Errors.NO_CONNECTION, retry)[1].text)
        require("ui/network/manager").wifi_on = false
        assert.are.equal("Turn on Wi-Fi", ErrorFixes.buttons(Errors.NO_CONNECTION, retry)[1].text)
    end)
end)
