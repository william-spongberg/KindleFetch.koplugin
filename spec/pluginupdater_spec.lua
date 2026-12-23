local helper = require("helper")

-- trimmed down response from https://api.github.com/repos/william-spongberg/KindleFetch.koplugin/releases/latest
local LATEST_RELEASE = [[{
  "html_url": "https://github.com/william-spongberg/KindleFetch.koplugin/releases/tag/%s",
  "tag_name": "%s",
  "name": "%s",
  "body": "Bug fixes\r\n- fixed updates on android"
}]]

-- where KOReader keeps its data and user plugins on each kind of device
local LAYOUTS = {
    {
        name = "kindle/kobo",
        absolute = false, -- data dir is "."
        plugins_dir = "/plugins/",
    },
    {
        name = "android",
        absolute = true, -- data dir is "/sdcard/koreader", plugins are found through "<data dir>/plugins/"
        plugins_dir = "/plugins//",
    },
}

for _, layout in ipairs(LAYOUTS) do
    describe("PluginUpdater on " .. layout.name, function()
        local data_dir, plugin_path, CurlUtil, PluginUpdater, Settings
        -- github's answer when asked for the latest release (nil when it can't be reached), and each time it was asked
        local release_response, release_lookups
        -- how the release itself is downloaded, set by the specs about updating
        local downloadRelease

        local function latestRelease(tag)
            release_response = LATEST_RELEASE:format(tag, tag, tag)
        end

        -- check for updates, and wait for the latest release to be looked up in the background
        local function checkForUpdates(user_requested)
            PluginUpdater.checkForUpdates(user_requested)
            helper.runScheduled()
        end

        before_each(function()
            helper.reset()
            data_dir = helper.tmpdir("data")
            if layout.absolute then
                data_dir = helper.abs(data_dir)
            end
            helper.state.data_dir = data_dir

            -- load PathUtil from an installed copy of the plugin, so updates never touch this repository
            plugin_path = data_dir .. layout.plugins_dir .. "kindlefetch.koplugin"
            helper.stub("util.pathutil", helper.loadPluginFileFrom(plugin_path, "util/pathutil.lua"))
            helper.writeFile(plugin_path .. "/version.txt", "0.3\n")

            helper.run("mkdir -p " .. helper.quote(data_dir .. "/settings"))

            CurlUtil = require("util.curlutil")
            Settings = require("settings.settings")
            PluginUpdater = require("updater.pluginupdater")
            -- a curl that can look the latest release up, unless a spec says there isn't one
            helper.stubCommand(
                "curl --version",
                "curl 8.21.0 (arm-unknown-linux-musleabihf) libcurl/8.21.0 OpenSSL/3.5.7 zlib/1.3.1\n"
            )

            -- not writing all of this computer's files out to storage, as installing does
            helper.stubCommand("(sync)", "exit 0\n")

            -- pretend to be curl, looking up the latest release in the background, done by the time it's checked on
            release_response, release_lookups = nil, {}
            downloadRelease = function(url)
                error("unexpected download of " .. url)
            end
            CurlUtil.startDownload = function(url, filepath, max_time)
                -- (or downloading a release, with curl's exit code from downloadRelease)
                if url:find("^https://github.com/") then
                    local exit_file = CurlUtil.createExitFile()
                    helper.writeFile(exit_file, tostring(downloadRelease(url, filepath)))
                    return 4000, exit_file
                end
                table.insert(release_lookups, {
                    url = url,
                    background = true,
                    max_time = max_time,
                })
                local exit_file = CurlUtil.createExitFile()
                if release_response then
                    helper.writeFile(filepath, release_response)
                end
                helper.writeFile(exit_file, release_response and "0" or "6")
                return 4000, exit_file
            end
            require("util.backgroundprocess").isPidRunning = function()
                return false
            end
        end)

        after_each(helper.cleanup)

        describe("checkForUpdates", function()
            it("does nothing when the installed version is the latest", function()
                latestRelease("v0.3")
                checkForUpdates()
                assert.are.equal(0, #helper.state.shown)
            end)

            -- which was only found out by a search, a cover or a book, so asking before any of those failed
            it("asks with KOReader's own HTTP where it turns out that curl doesn't work", function()
                local HttpDownload = require("util.httpdownload")
                local asked = {}
                CurlUtil.startDownload = function(url)
                    table.insert(asked, "curl " .. url:match("[^/]*$"))
                    local exit_file = CurlUtil.createExitFile()
                    -- (a crash)
                    helper.writeFile(exit_file, "139")
                    return 4000, exit_file
                end
                HttpDownload.start = function(url, filepath)
                    table.insert(asked, "KOReader " .. url:match("[^/]*$"))
                    local exit_file = CurlUtil.createExitFile()
                    helper.writeFile(filepath, LATEST_RELEASE:format("v0.4", "v0.4", "v0.4"))
                    helper.writeFile(exit_file, "0")
                    return 4001, exit_file
                end
                require("util.koreaderhttp").refusal = function() end

                checkForUpdates(true)
                assert.are.same({ "curl latest", "KOReader latest" }, asked)
                assert.are.equal("Update Kindle Fetch?", helper.lastShown().title)
            end)

            it("does nothing when the installed version is newer", function()
                helper.writeFile(plugin_path .. "/version.txt", "0.10\n")
                latestRelease("v0.9")
                checkForUpdates()
                assert.are.equal(0, #helper.state.shown)
            end)

            it("offers newer releases along with their release notes", function()
                latestRelease("v0.4")
                checkForUpdates()

                local dialog = helper.state.shown[1]
                assert.are.equal("Update Kindle Fetch?", dialog.title)
                assert.matches("Kindle Fetch v0.3 is installed.", dialog.input, 1, true)
                assert.matches("New version available: v0.4", dialog.input, 1, true)
                assert.matches("Bug fixes\n• fixed updates on android", dialog.input, 1, true)
                assert.are.equal("Skip this version", dialog.buttons[1][1].text)
                assert.are.equal("Update", dialog.buttons[1][2].text)
            end)

            -- which was shown as it's written for GitHub
            it("shows release notes without their Markdown", function()
                release_response = require("dkjson").encode({
                    tag_name = "v0.4",
                    body = "## What's changed\r\n\r\n"
                        .. "- Read `PROXY_URL` and __index once (#88)\r\n"
                        .. "* **Search** [several sites](https://example.com/a_b) at once - or one\r\n\r\n"
                        .. "**Full Changelog**: https://example.com/compare/v0.3...v0.4\r\n",
                })
                checkForUpdates()

                assert.matches(
                    "v0.4\n\nWhat's changed\n\n"
                        .. "• Read PROXY_URL and __index once (#88)\n"
                        .. "• Search several sites at once - or one\n\n"
                        .. "Full Changelog: https://example.com/compare/v0.3...v0.4",
                    helper.state.shown[1].input,
                    1,
                    true
                )
            end)

            -- of which there were hundreds
            it("leaves out the commits listed after what's new", function()
                local head = "Kindle Fetch v0.3 is installed.\nNew version available: v0.4"
                local commits = "- Fix null value (10b4389)\r\n- Update TODO.md (cf591de)\r\n"
                for body, shown in pairs({
                    ["It's faster.\r\n\r\nChanges since v0.3:\r\n\r\n" .. commits] = head .. "\n\nIt's faster.",
                    ["Changes since v0.3:\r\n\r\n" .. commits] = head,
                    [commits] = head,
                }) do
                    release_response = require("dkjson").encode({ tag_name = "v0.4", body = body })
                    checkForUpdates()
                    assert.are.equal(shown, helper.lastShown().input)
                end
            end)

            -- KOReader is in use while it checks, e.g. just after starting
            it("looks up the latest release in the background, for at most 15 seconds", function()
                latestRelease("v0.4")
                PluginUpdater.checkForUpdates()

                assert.are.same({
                    {
                        url = "https://api.github.com/repos/william-spongberg/KindleFetch.koplugin/releases/latest",
                        background = true,
                        max_time = 15,
                    },
                }, release_lookups)
                assert.are.equal(0, #helper.state.shown)

                helper.runScheduled()
                assert.are.equal("Update Kindle Fetch?", helper.state.shown[1].title)
            end)

            it("waits for curl to finish looking up the latest release", function()
                local exit_file, release_file
                CurlUtil.startDownload = function(_, filepath)
                    release_file = filepath
                    exit_file = CurlUtil.createExitFile()
                    return 4000, exit_file
                end
                require("util.backgroundprocess").isPidRunning = function()
                    return true
                end
                PluginUpdater.checkForUpdates()

                helper.tick()
                helper.tick()
                assert.are.equal(0, #helper.state.shown)

                helper.writeFile(release_file, LATEST_RELEASE:format("v0.4", "v0.4", "v0.4"))
                helper.writeFile(exit_file, "0")
                helper.runScheduled()
                assert.are.equal("Update Kindle Fetch?", helper.state.shown[1].title)
                assert.is_false(helper.exists(release_file))
            end)

            it("reads release notes with quotes in them", function()
                release_response = [[{"tag_name": "v0.4", "body": "Fixed \"Load more\"\r\n- and \"Read now\""}]]
                checkForUpdates()

                assert.matches('Fixed "Load more"\n• and "Read now"', helper.state.shown[1].input, 1, true)
            end)

            it("offers updates without release notes", function()
                release_response = '{"tag_name": "v0.4", "body": ""}'
                checkForUpdates()
                assert.matches("New version available: v0.4", helper.state.shown[1].input, 1, true)

                release_response = '{"tag_name": "v0.4", "body": null}'
                checkForUpdates()
                assert.matches("New version available: v0.4", helper.state.shown[2].input, 1, true)
            end)

            it("treats a missing version file as 0.0.0", function()
                os.remove(plugin_path .. "/version.txt")
                latestRelease("v0.3")
                checkForUpdates()

                assert.matches("Kindle Fetch v0.0.0 is installed.", helper.state.shown[1].input, 1, true)
            end)

            it("quietly gives up when the latest release cannot be fetched", function()
                checkForUpdates(false)
                assert.are.equal(0, #helper.state.shown)
                assert.are.equal(0, #helper.state.notifications)
                assert.is_nil(helper.lastError())
                assert.matches(
                    "curl exit code 6 %(could not resolve host%)",
                    helper.logged("warn", "^looking up the latest release failed")
                )
            end)

            it("reports when the latest release cannot be fetched, if the user asked", function()
                checkForUpdates(true)
                assert.are.equal("Checking for updates failed: could not resolve host", helper.lastError())
            end)

            -- which KOReader would have exited on
            it("reports when looking up the latest release goes wrong, if the user asked", function()
                latestRelease("v0.4")
                require("util.backgroundprocess").getExitCode = function()
                    error("unexpected")
                end
                checkForUpdates(true)
                assert.are.equal("Checking for updates failed: something went wrong, see crash.log", helper.lastError())
                assert.is_truthy(helper.logged("err", "^looking up the latest release went wrong:.*unexpected"))
            end)

            it("gives up when curl cannot be started", function()
                CurlUtil.startDownload = function()
                    return nil, "could not start curl"
                end
                checkForUpdates(true)
                assert.are.equal("Checking for updates failed: could not start curl", helper.lastError())
            end)

            it("gives up when the answer isn't a release", function()
                release_response = '{"message": "Repository access blocked"}'
                checkForUpdates(true)

                -- and nothing else, such as an offer to update
                assert.are.equal(1, #helper.state.shown)
                assert.are.equal(
                    "Checking for updates failed: GitHub says: Repository access blocked",
                    helper.lastError()
                )
                assert.matches("Repository access blocked", helper.logged("warn", "^could not read the releases"))
            end)

            -- which was only said to be an HTTP error, as curl leaves out what GitHub says about it
            it("says so when GitHub limits how often it can be asked, and when to try again", function()
                local status
                CurlUtil.startDownload = function(_, _, _, opts)
                    helper.writeFile(opts.headers_file, "HTTP/2 " .. status .. "\r\nx-ratelimit-remaining: 0\r\n\r\n")
                    local exit_file = CurlUtil.createExitFile()
                    helper.writeFile(exit_file, "22")
                    return 4000, exit_file
                end
                for _, limited in ipairs({ 403, 429 }) do
                    status = limited
                    checkForUpdates(true)
                    assert.are.equal(
                        "Checking for updates failed: GitHub isn't answering, as it may have been asked too often from "
                            .. "this network. Try again in an hour",
                        helper.lastError()
                    )
                end

                status = 502
                checkForUpdates(true)
                assert.are.equal("Checking for updates failed: GitHub answered with HTTP error 502", helper.lastError())
                assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
            end)

            it("gives up when the answer can't be read at all", function()
                release_response = "<html>Bad gateway</html>"
                checkForUpdates(true)
                assert.are.equal(
                    "Checking for updates failed: GitHub didn't answer with the releases",
                    helper.lastError()
                )

                -- KOReader's json gives an error rather than nothing
                helper.stub("json", {
                    decode = function()
                        error("invalid json")
                    end,
                })
                package.loaded["updater.pluginupdater"] = nil
                PluginUpdater = require("updater.pluginupdater")
                helper.state.shown = {}
                checkForUpdates(true)
                assert.are.equal(
                    "Checking for updates failed: GitHub didn't answer with the releases",
                    helper.lastError()
                )
            end)

            -- which both wrote the latest release to the same file
            it(
                "doesn't look it up again while it's being looked up, saying how it went once it has, if asked",
                function()
                    latestRelease("v0.3")
                    local lookups, exit_file = 0, nil
                    CurlUtil.startDownload = function(_, filepath)
                        lookups = lookups + 1
                        exit_file = CurlUtil.createExitFile()
                        helper.writeFile(filepath, release_response)
                        return 4000, exit_file
                    end
                    require("util.backgroundprocess").isPidRunning = function()
                        return true
                    end

                    PluginUpdater.checkForUpdates(false)
                    helper.tick()
                    PluginUpdater.checkForUpdates(true)
                    assert.are.equal(1, lookups)

                    helper.writeFile(exit_file, "0")
                    helper.runScheduled()
                    assert.are.equal("Kindle Fetch is up to date", helper.lastNotification())
                    -- and it can be looked up again once it has been
                    PluginUpdater.checkForUpdates(true)
                    assert.are.equal(2, lookups)
                end
            )

            it("says it is up to date, if the user asked", function()
                latestRelease("v0.3")
                checkForUpdates(true)
                assert.are.equal("Kindle Fetch is up to date", helper.lastNotification())

                helper.state.notifications = {}
                checkForUpdates(false)
                assert.are.equal(0, #helper.state.notifications)
            end)

            it("ignores release tags that are not version numbers", function()
                latestRelease("nightly")
                checkForUpdates()
                assert.are.equal(0, #helper.state.shown)

                -- which was downloaded from another repository
                latestRelease("v9.9/../../../../../someone/else/releases/download/v9.9")
                checkForUpdates()
                assert.are.equal(0, #helper.state.shown)
            end)

            it("skips the check in the emulator", function()
                helper.stubs.device.sdl = true
                checkForUpdates()
                assert.are.equal(0, #release_lookups)
                assert.are.equal(0, #helper.state.popen_calls)
                assert.is_nil(helper.lastNotification())
            end)

            -- which said it was checking, then nothing more
            it("says it can't update itself on a computer, if the user asked", function()
                helper.stubs.device.sdl = true
                checkForUpdates(true)
                assert.are.equal("Kindle Fetch can't update itself on a computer", helper.lastNotification())
                assert.are.equal(0, #release_lookups)
            end)

            -- so that automatic checks can wait a day before the next one
            it("remembers when the latest release was last looked up", function()
                helper.state.time = 1234567
                latestRelease("v0.3")
                checkForUpdates()
                assert.are.equal(1234567, Settings:getLastUpdateCheck())
            end)

            it("doesn't count a check that couldn't reach github", function()
                checkForUpdates()
                assert.is_nil(Settings:getLastUpdateCheck())
            end)

            -- as a Kindle's own curl can be too old to connect to GitHub (#57)
            describe("where curl can't look up the latest release", function()
                local requests

                before_each(function()
                    helper.stubCommand("curl --version", "")
                    requests = {}
                    helper.stubs.http.request = function(request)
                        table.insert(requests, request.url)
                        if not release_response then
                            return nil, "No address associated with hostname"
                        end
                        request.sink(release_response)
                        return 1, 200
                    end
                end)

                it("looks it up with KOReader's own HTTP when asked to check for updates", function()
                    latestRelease("v0.4")
                    checkForUpdates(true)

                    assert.are.same(
                        { "https://api.github.com/repos/william-spongberg/KindleFetch.koplugin/releases/latest" },
                        requests
                    )
                    assert.are.same({}, release_lookups)
                    assert.are.equal("Update Kindle Fetch?", helper.lastShown().title)
                end)

                -- (its answer isn't left out then)
                it("says so when GitHub limits how often it can be asked", function()
                    release_response = '{"message": "API rate limit exceeded for 203.0.113.7."}'
                    checkForUpdates(true)
                    assert.matches("asked too often from this network. Try again in an hour$", helper.lastError())
                end)

                it("reports when it cannot be looked up", function()
                    checkForUpdates(true)
                    assert.are.equal("Checking for updates failed: could not resolve host", helper.lastError())
                end)

                -- which would hold KOReader up while it's in use
                it("doesn't look it up by itself", function()
                    latestRelease("v0.4")
                    checkForUpdates()

                    assert.are.same({}, requests)
                    assert.are.same({}, release_lookups)
                    assert.are.equal(0, #helper.state.shown)
                end)
            end)

            -- which KOReader's dialog looks for a way to close on
            it("closes the offer on Back or a tap outside, without turning it down", function()
                latestRelease("v0.4")
                checkForUpdates()
                local prompt = helper.lastShown()
                assert.is_true(prompt:onCloseDialog())
                assert.is_true(helper.wasClosed(prompt))
                assert.is_nil(Settings:getSkippedVersion())

                checkForUpdates()
                assert.are_not.equal(prompt, helper.lastShown())
            end)

            -- as one turning a page skipped the version, or installed it
            it("ignores taps for a moment as it's offered by itself, but not when asked for", function()
                latestRelease("v0.4")
                checkForUpdates(true)
                assert.is_nil(helper.state.input_inhibited)
                checkForUpdates(false)
                assert.are.equal(1, helper.state.input_inhibited)
            end)

            describe("once an update is turned down", function()
                before_each(function()
                    latestRelease("v0.4")
                    checkForUpdates()
                    helper.state.shown[1].buttons[1][1].callback()
                end)

                it("doesn't offer that release again", function()
                    assert.are.equal("0.4", Settings:getSkippedVersion())

                    -- which a tap meant for something else can do too
                    local said = "Kindle Fetch v0.4 won't be offered again, unless you check for updates"
                    assert.are.equal(said, helper.lastShown().text)
                    local shown = #helper.state.shown
                    checkForUpdates(false)
                    assert.are.equal(shown, #helper.state.shown)
                    assert.matches("was turned down before", helper.logged("info", "^KindleFetch 0.4"))
                end)

                it("offers it again when the user asks to check for updates", function()
                    checkForUpdates(true)
                    assert.matches("New version available: v0.4", helper.lastShown().input, 1, true)
                end)

                it("offers the release after it", function()
                    latestRelease("v0.5")
                    checkForUpdates(false)
                    assert.matches("New version available: v0.5", helper.lastShown().input, 1, true)
                end)
            end)
        end)

        describe("updating", function()
            local release_zip, downloaded_url

            local function acceptUpdate()
                checkForUpdates()
                local update_button = helper.state.shown[1].buttons[1][2]
                assert.are.equal("Update", update_button.text)
                update_button.callback()
                helper.runScheduled()
            end

            before_each(function()
                -- build a release zip laid out like the ones published on github
                local build_dir = helper.tmpdir("release")
                helper.writeFile(build_dir .. "/kindlefetch.koplugin/main.lua", "-- v0.4\n")
                helper.writeFile(build_dir .. "/kindlefetch.koplugin/version.txt", "0.4\n")
                release_zip = helper.abs(build_dir) .. "/kindlefetch.koplugin.zip"
                helper.run(
                    string.format(
                        "cd %s && zip -qr %s kindlefetch.koplugin",
                        helper.quote(build_dir),
                        helper.quote(release_zip)
                    )
                )

                downloaded_url = nil
                downloadRelease = function(url, filepath)
                    downloaded_url = url
                    helper.run(string.format("cp %s %s", helper.quote(release_zip), helper.quote(filepath)))
                    return 0
                end

                latestRelease("v0.4")
            end)

            it("downloads the release asset for the new version", function()
                acceptUpdate()
                assert.are.equal(
                    "https://github.com/william-spongberg/KindleFetch.koplugin/releases/download/v0.4/"
                        .. "kindlefetch.koplugin.zip",
                    downloaded_url
                )
            end)

            -- which held KOReader up for as long as it took, up to 5 minutes
            describe("downloads it in the background", function()
                local message, killed, running, exit_file

                -- the update accepted, with its download still running
                before_each(function()
                    killed, running, exit_file = {}, true, nil
                    local startDownload = CurlUtil.startDownload
                    CurlUtil.startDownload = function(url, filepath, max_time)
                        if not url:find("^https://github.com/") then
                            return startDownload(url, filepath, max_time)
                        end
                        exit_file = CurlUtil.createExitFile()
                        helper.writeFile(filepath, "PK half of it")
                        return 4001, exit_file
                    end
                    local BackgroundProcess = require("util.backgroundprocess")
                    BackgroundProcess.isPidRunning = function(pid)
                        return pid == 4001 and running
                    end
                    BackgroundProcess.killPid = function(pid)
                        table.insert(killed, pid)
                    end
                    checkForUpdates()
                    helper.lastShown().buttons[1][2].callback()
                    message = helper.lastShown()
                    helper.tick()
                end)

                local function stops()
                    assert.are.same({ 4001 }, killed)
                    -- as curl does once it's told to
                    running = false
                    helper.writeFile(exit_file, "143")
                    helper.runScheduled()

                    assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                    assert.is_false(helper.exists(plugin_path .. ".new"))
                    assert.is_false(helper.exists(data_dir .. "/cache/kindlefetch"))
                    assert.are.same({}, helper.readDir(data_dir .. "/settings/tmp"))
                    assert.is_nil(helper.lastError())
                    assert.are.same({}, helper.state.restart_prompts)
                    assert.are.equal(0, helper.state.standby_prevented)
                end

                it("saying so with a Cancel, and keeping the device from standby meanwhile", function()
                    assert.are.equal("Downloading Kindle Fetch v0.4...", message.title)
                    assert.are.equal("Cancel", message.buttons[1][1].text)
                    assert.are.equal(1, helper.state.standby_prevented)

                    running = false
                    helper.run(
                        "cp "
                            .. helper.quote(release_zip)
                            .. " "
                            .. helper.quote(data_dir .. "/cache/kindlefetch/kindlefetch.koplugin.zip")
                    )
                    helper.writeFile(exit_file, "0")
                    helper.runScheduled()
                    assert.is_true(helper.wasClosed(message))
                    assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
                    assert.are.equal(0, helper.state.standby_prevented)
                    assert.are.same({}, killed)
                end)

                it("stopping when asked to, leaving the installed version and nothing else", function()
                    message.buttons[1][1].callback()
                    assert.is_true(helper.wasClosed(message))
                    stops()
                end)

                it("stopping when it's called off just as it has finished", function()
                    message.buttons[1][1].callback()
                    running = false
                    helper.writeFile(exit_file, "0")
                    helper.runScheduled()
                    assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                    assert.are.same({}, helper.state.restart_prompts)
                end)

                it("stopping as KOReader closes", function()
                    message:onExit()
                    assert.is_false(helper.exists(data_dir .. "/cache/kindlefetch"))
                    assert.are.same({ 4001 }, killed)
                end)

                -- which would be written to the same file
                it("one at a time", function()
                    PluginUpdater.checkForUpdates()
                    helper.tick()
                    assert.are.equal(message, helper.lastShown())
                    assert.are.equal(2, #release_lookups)

                    helper.state.shown[1].buttons[1][2].callback()
                    assert.are.equal(message, helper.lastShown())

                    message.buttons[1][1].callback()
                    stops()
                    checkForUpdates()
                    assert.are.equal("Update Kindle Fetch?", helper.lastShown().title)
                end)
            end)

            it("replaces the installed plugin with the new release", function()
                acceptUpdate()

                assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
                assert.are.equal("0.4", helper.readFile(plugin_path .. "/version.txt"))
                assert.is_false(helper.exists(plugin_path .. "/util/pathutil.lua"))
                -- offering to restart KOReader, which uses the new version once it has
                assert.are.same(
                    { "Kindle Fetch has updated to v0.4, which KOReader will use once it restarts." },
                    helper.state.restart_prompts
                )
            end)

            -- as any release can be installed instead (see chooseVersion)
            it("doesn't keep the version installed before", function()
                acceptUpdate()
                assert.is_false(helper.exists(plugin_path .. ".previous"))
            end)

            -- as the power going just after an update could leave its files empty
            it(
                "writes the new version out to storage before it replaces the old one, then before that's removed",
                function()
                    local flushed = {}
                    helper.stubCommand("(sync)", function()
                        table.insert(flushed, {
                            new = helper.exists(plugin_path .. ".new/kindlefetch.koplugin/main.lua"),
                            installed = helper.readFile(plugin_path .. "/version.txt"),
                            old_kept = helper.exists(plugin_path .. ".backup"),
                        })
                        return "exit 0\n"
                    end)
                    acceptUpdate()

                    assert.are.same({
                        { new = true, installed = "0.3\n", old_kept = false },
                        { new = false, installed = "0.4", old_kept = true },
                    }, flushed)
                    assert.is_false(helper.exists(plugin_path .. ".backup"))
                end
            )

            -- which a plugin linked to where it's worked on has all its code behind
            it("leaves what the installed plugin links to alone", function()
                local linked = helper.abs(helper.tmpdir("checkout"))
                helper.writeFile(linked .. "/version.txt", "0.3\n")
                helper.run("rm -rf " .. helper.quote(plugin_path))
                helper.run(string.format("ln -s %s %s", helper.quote(linked), helper.quote(plugin_path)))
                acceptUpdate()

                assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
                assert.are.equal("0.3\n", helper.readFile(linked .. "/version.txt"))
                assert.is_false(helper.exists(plugin_path .. ".backup"))
            end)

            it("cleans up the backup and downloaded files", function()
                acceptUpdate()

                assert.is_false(helper.exists(plugin_path .. ".backup"))
                assert.is_false(helper.exists(plugin_path .. ".new"))
                assert.is_false(helper.exists(data_dir .. "/cache/kindlefetch"))
            end)

            -- which it was unzipped over, keeping files the release no longer has
            it("removes what's left of an install that didn't finish first", function()
                helper.writeFile(plugin_path .. ".new/kindlefetch.koplugin/stale.lua", "-- v0.2")
                acceptUpdate()

                assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
                assert.is_false(helper.exists(plugin_path .. "/stale.lua"))
            end)

            -- KOReader's archiver, with unzip instead, whose entries have the given modes, returning what it opens
            local function stubArchiver(modes)
                local opened = {}
                helper.stub("ffi/archiver", {
                    Reader = {
                        new = function(self)
                            return setmetatable({}, { __index = self })
                        end,
                        open = function(self, path)
                            table.insert(opened, path)
                            self.path = path
                            return true
                        end,
                        iterate = function(self)
                            local pipe = io.popen("unzip -Z1 " .. helper.quote(self.path))
                            local entries = {}
                            for line in pipe:lines() do
                                table.insert(entries, { path = line, mode = modes and modes[line] or "file" })
                            end
                            pipe:close()
                            local i = 0
                            return function()
                                i = i + 1
                                return entries[i]
                            end
                        end,
                        extractToPath = function(self, entry, dest)
                            if entry:find("/$") then
                                helper.run("mkdir -p " .. helper.quote(dest))
                            else
                                helper.run(
                                    string.format(
                                        "mkdir -p %s && unzip -p %s %s > %s",
                                        helper.quote(dest:match("^(.*)/")),
                                        helper.quote(self.path),
                                        helper.quote(entry),
                                        helper.quote(dest)
                                    )
                                )
                            end
                            return true
                        end,
                        close = function() end,
                    },
                })
                return opened
            end

            -- as not every device has unzip (stock Android before 9 doesn't, so updating failed there every time)
            it("unzips the release with KOReader's own archiver where it has one", function()
                local opened = stubArchiver()
                helper.stubExecute("unzip -q", function()
                    error("unzipped with unzip")
                end)
                acceptUpdate()

                assert.are.equal(1, #opened)
                assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
            end)

            -- through which what's unzipped after it could end up outside the plugin's folder
            describe("doesn't install a release with a link in it", function()
                local function linkInRelease()
                    local build_dir = helper.tmpdir("linked-release")
                    helper.writeFile(build_dir .. "/kindlefetch.koplugin/main.lua", "-- v0.4\n")
                    helper.run("mkdir " .. helper.quote(build_dir .. "/kindlefetch.koplugin/util"))
                    helper.run("ln -s ../../../outside " .. helper.quote(build_dir .. "/kindlefetch.koplugin/util/out"))
                    release_zip = helper.abs(build_dir) .. "/release.zip"
                    helper.run("cd " .. helper.quote(build_dir) .. " && zip -qry release.zip kindlefetch.koplugin")
                end

                local function refused()
                    assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                    assert.is_false(helper.exists(plugin_path .. ".new"))
                    assert.are.equal(
                        "Updating Kindle Fetch failed: it has links in it, which Kindle Fetch's releases don't",
                        helper.lastError()
                    )
                end

                it("unzipped with unzip", function()
                    linkInRelease()
                    acceptUpdate()
                    refused()
                end)

                it("unzipped with KOReader's archiver", function()
                    linkInRelease()
                    stubArchiver({ ["kindlefetch.koplugin/util/out"] = "link" })
                    acceptUpdate()
                    refused()
                end)
            end)

            it("does nothing when the user cancels", function()
                checkForUpdates()
                local dialog = helper.state.shown[1]
                dialog.buttons[1][1].callback()

                assert.is_true(helper.wasClosed(dialog))
                assert.is_nil(downloaded_url)
            end)

            it("keeps the installed plugin when the release has no plugin folder", function()
                local build_dir = helper.tmpdir("bad-release")
                helper.writeFile(build_dir .. "/KindleFetch-main/main.lua", "-- v0.4\n")
                local bad_zip = helper.abs(build_dir) .. "/release.zip"
                helper.run(
                    string.format(
                        "cd %s && zip -qr %s KindleFetch-main",
                        helper.quote(build_dir),
                        helper.quote(bad_zip)
                    )
                )
                release_zip = bad_zip
                acceptUpdate()

                assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                assert.are.equal("Updating Kindle Fetch failed: it has no Kindle Fetch in it", helper.lastError())
            end)

            -- moving a folder fails as KOReader's os.rename does, for those to the given place
            local function failMovesTo(to, err)
                local rename = os.rename
                os.rename = function(from, dest)
                    if dest == to then
                        return nil, err
                    end
                    return rename(from, dest)
                end
                finally(function()
                    os.rename = rename
                end)
            end

            it("keeps the installed plugin when it cannot be moved aside", function()
                failMovesTo(plugin_path .. ".backup", "Permission denied")
                acceptUpdate()

                assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                assert.are.equal(
                    "Updating Kindle Fetch failed: the installed version couldn't be moved aside (Permission denied)",
                    helper.lastError()
                )
                assert.is_false(helper.exists(plugin_path .. ".new"))
            end)

            it("restores the installed plugin when the new one cannot be moved into place", function()
                local rename = os.rename
                os.rename = function(from, to)
                    if from == plugin_path .. ".new/kindlefetch.koplugin" then
                        return nil, "Device or resource busy"
                    end
                    return rename(from, to)
                end
                finally(function()
                    os.rename = rename
                end)
                acceptUpdate()

                assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                assert.is_false(helper.exists(plugin_path .. ".backup"))
                assert.are.equal(
                    "Updating Kindle Fetch failed: the new version couldn't be moved into place (Device or resource "
                        .. "busy)",
                    helper.lastError()
                )
            end)

            -- which leaves Kindle Fetch out of KOReader's menu
            it("says where the installed plugin is when it can't be put back", function()
                failMovesTo(plugin_path, "No space left on device")
                acceptUpdate()

                assert.are.equal("0.3\n", helper.readFile(plugin_path .. ".backup/version.txt"))
                assert.are.equal(
                    "Updating Kindle Fetch failed: the new version couldn't be moved into place (No space left on "
                        .. "device), and the installed version couldn't be put back from "
                        .. plugin_path
                        .. ".backup",
                    helper.lastError()
                )
                assert.is_truthy(helper.logged("err", "^could not put the installed version back from"))
            end)

            -- as a Kindle's own curl can be too old to connect to GitHub (#57)
            it("downloads it with KOReader's own HTTP where curl can't", function()
                helper.stubCommand("curl --version", "")
                local requests = {}
                helper.stubs.http.request = function(request)
                    table.insert(requests, request.url)
                    if request.url:find("/releases/latest", 1, true) then
                        request.sink(release_response)
                    else
                        request.sink(helper.readFile(release_zip))
                    end
                    return 1, 200
                end

                checkForUpdates(true)
                helper.lastShown().buttons[1][2].callback()
                helper.runScheduled()

                assert.are.same({
                    "https://api.github.com/repos/william-spongberg/KindleFetch.koplugin/releases/latest",
                    "https://github.com/william-spongberg/KindleFetch.koplugin/releases/download/v0.4/"
                        .. "kindlefetch.koplugin.zip",
                }, requests)
                assert.is_nil(downloaded_url)
                assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
            end)

            it("keeps the installed plugin when the download leaves no file", function()
                downloadRelease = function()
                    return 0
                end
                acceptUpdate()

                assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                assert.are.equal(
                    "Updating Kindle Fetch failed: it couldn't be downloaded (nothing downloaded)",
                    helper.lastError()
                )
            end)

            it("keeps the installed plugin when the download fails", function()
                downloadRelease = function()
                    return 28
                end
                acceptUpdate()

                assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                assert.are.equal(
                    "Updating Kindle Fetch failed: it couldn't be downloaded (request timed out)",
                    helper.lastError()
                )
            end)

            it("keeps the installed plugin when the download is not a valid zip", function()
                downloadRelease = function(_, filepath)
                    helper.writeFile(filepath, "<html>rate limited</html>")
                    return 0
                end
                acceptUpdate()

                assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
                -- with what unzip said, for crash.log
                assert.matches("^Updating Kindle Fetch failed: it couldn't be unzipped %(.+%)", helper.lastError())
                assert.is_truthy(helper.logged("warn", "^could not unzip the release:"))
            end)
        end)

        describe("chooseVersion", function()
            local RELEASES_URL = "https://api.github.com/repos/william-spongberg/KindleFetch.koplugin/releases"
                .. "?per_page=100"
            local installs, installed_url, releases_answer, releases_err

            local function release(tag, date, notes, more)
                local description = {
                    tag_name = tag,
                    published_at = date and date .. "T04:22:23Z",
                    body = notes,
                    draft = false,
                    prerelease = false,
                    assets = { { name = "kindlefetch.koplugin.zip" } },
                }
                for key, value in pairs(more or {}) do
                    description[key] = value
                end
                return description
            end

            -- list the versions, and choose one
            local function choose(text)
                PluginUpdater.chooseVersion(function()
                    installs = installs + 1
                end)
                local menu = helper.lastShown()
                for _, item in ipairs(text and menu.item_table or {}) do
                    if item.text == text then
                        item.callback()
                    end
                end
                return menu, helper.lastShown()
            end

            before_each(function()
                local build_dir = helper.tmpdir("release")
                helper.writeFile(build_dir .. "/kindlefetch.koplugin/main.lua", "-- v0.4\n")
                helper.run("cd " .. helper.quote(build_dir) .. " && zip -qr release.zip kindlefetch.koplugin")
                helper.writeFile(plugin_path .. "/version.txt", "0.9\n")
                installs, installed_url, releases_err = 0, nil, nil
                downloadRelease = function(url, filepath)
                    installed_url = url
                    helper.run(string.format("cp %s/release.zip %s", helper.quote(build_dir), helper.quote(filepath)))
                    return 0
                end
                -- out of order, as after a fix to an older version
                releases_answer = require("dkjson").encode({
                    release("v0.9", "2026-12-04", "New things"),
                    release("v0.4", "2026-09-30", "## Fixes\r\n- fixed updates on android"),
                    release("v0.10", "2026-12-24"),
                    release("nightly"),
                    release("v0.11-beta", "2026-12-25"),
                    release("v0.3", "2026-07-19"),
                    release("v0.1", "2026-07-06"),
                })
                require("util.httputil").getBody = function(url)
                    assert.are.equal(RELEASES_URL, url)
                    return releases_answer, releases_err
                end
            end)

            -- the ones before v0.4 offer updates whatever's set, or can't be changed for another version again
            it("lists the releases from v0.4 on, newest first, with when each came out", function()
                local menu = choose()
                local listed = {}
                for _, item in ipairs(menu.item_table) do
                    table.insert(listed, { item.text, item.mandatory })
                end
                assert.are.equal("Choose Version", menu.title)
                assert.is_true(menu.covers_fullscreen)
                assert.are.same({
                    { "v0.10", "2026-12-24" },
                    { "v0.9 (installed)", "2026-12-04" },
                    { "v0.4", "2026-09-30" },
                }, listed)
            end)

            -- which couldn't be installed, or aren't meant for everyone yet
            it("leaves out drafts, prereleases and releases without the zip", function()
                releases_answer = require("dkjson").encode({
                    release("v1.3", "2027-04-01", nil, { draft = true }),
                    release("v1.2", "2027-03-01", nil, { prerelease = true }),
                    release("v1.1", "2027-02-01", nil, { assets = { { name = "notes.txt" } } }),
                    release("v1.0", "2027-01-01"),
                })
                local menu = choose()
                assert.are.equal(1, #menu.item_table)
                assert.are.equal("v1.0", menu.item_table[1].text)
            end)

            it("shows a version's notes before installing it, and that it's stayed on", function()
                local _, dialog = choose("v0.4")
                assert.are.equal("Install Kindle Fetch v0.4?", dialog.title)
                assert.are.equal(
                    "Kindle Fetch v0.9 is installed. Once you install v0.4 it stays on that, as checking for updates "
                        .. "automatically is turned off. To come back, choose “Check for updates” in v0.4.\n\n"
                        .. "Fixes\n• fixed updates on android",
                    dialog.input
                )
                dialog.buttons[1][1].callback()

                assert.are.equal("Cancel", dialog.buttons[1][1].text)
                assert.is_true(helper.wasClosed(dialog))
                assert.is_nil(installed_url)
                assert.is_true(Settings:getCheckForUpdates())
                assert.is_nil(Settings:getSkippedVersion())
            end)

            it("installs the version chosen, and stops checking for updates automatically", function()
                local menu, dialog = choose("v0.4")
                assert.are.equal("Install", dialog.buttons[1][2].text)
                dialog.buttons[1][2].callback()
                helper.runScheduled()

                assert.are.equal(
                    "https://github.com/william-spongberg/KindleFetch.koplugin/releases/download/v0.4/"
                        .. "kindlefetch.koplugin.zip",
                    installed_url
                )
                assert.are.equal("-- v0.4\n", helper.readFile(plugin_path .. "/main.lua"))
                assert.are.equal("0.4", helper.readFile(plugin_path .. "/version.txt"))
                assert.is_false(Settings:getCheckForUpdates())
                assert.are.equal(1, installs)
                assert.is_true(helper.wasClosed(menu))
                assert.are.same(
                    { "Kindle Fetch v0.4 is installed, which KOReader will use once it restarts." },
                    helper.state.restart_prompts
                )
            end)

            it("installs the installed one afresh, going on checking for updates", function()
                local _, dialog = choose("v0.9 (installed)")
                assert.are.equal("Install Kindle Fetch v0.9 again?", dialog.title)
                assert.are.equal(
                    "Kindle Fetch v0.9 is installed already. This installs all of it afresh.\n\nNew things",
                    dialog.input
                )
                dialog.buttons[1][2].callback()
                helper.runScheduled()
                assert.are.equal(1, #helper.state.restart_prompts)
                assert.is_true(Settings:getCheckForUpdates())
            end)

            it("says that books are still downloading, before restarting stops them", function()
                require("api.downloader").getActiveDownloads = function()
                    return { {}, {} }
                end
                local _, dialog = choose("v0.4")
                dialog.buttons[1][2].callback()
                helper.runScheduled()
                assert.are.same({
                    "Kindle Fetch v0.4 is installed, which KOReader will use once it restarts.\n\n"
                        .. "2 books are still downloading, which restarting now stops.",
                }, helper.state.restart_prompts)
            end)

            -- rather than that it's up to date, though the old one's still running
            it("asks to restart when checking for updates before KOReader has", function()
                local _, dialog = choose("v0.4")
                dialog.buttons[1][2].callback()
                helper.runScheduled()
                PluginUpdater.checkForUpdates(false)
                assert.are.equal(1, #helper.state.restart_prompts)
                PluginUpdater.checkForUpdates(true)
                assert.are.equal(helper.state.restart_prompts[1], helper.state.restart_prompts[2])
                assert.are.equal("0.4", require("updater.installedversion").waiting())
            end)

            it("keeps the installed version, and checking for updates, when it can't be installed", function()
                downloadRelease = function()
                    return 28
                end
                local menu, dialog = choose("v0.4")
                dialog.buttons[1][2].callback()
                helper.runScheduled()

                assert.are.equal(
                    "Installing Kindle Fetch failed: it couldn't be downloaded (request timed out)",
                    helper.lastError()
                )
                assert.are.equal("0.9\n", helper.readFile(plugin_path .. "/version.txt"))
                assert.is_true(Settings:getCheckForUpdates())
                assert.are.equal(0, installs)
                assert.is_false(helper.wasClosed(menu))
                assert.are.same({}, helper.state.restart_prompts)
            end)

            it("says why the versions can't be listed", function()
                releases_answer, releases_err = nil, "couldn't connect"
                choose()
                assert.are.equal("Looking up Kindle Fetch's versions failed: couldn't connect", helper.lastError())

                releases_answer, releases_err = '{"message": "API rate limit exceeded"}', nil
                choose()
                assert.are.equal(
                    "Looking up Kindle Fetch's versions failed: GitHub isn't answering, as it may have been asked too "
                        .. "often from this network. Try again in an hour",
                    helper.lastError()
                )
            end)

            it("says nothing more once called off", function()
                releases_answer, releases_err = nil, require("util.httputil").CANCELLED
                choose()
                assert.is_nil(helper.lastError())
            end)

            it("isn't done on a computer, which updates aren't either", function()
                helper.stubs.device.isSDL = function()
                    return true
                end
                PluginUpdater.chooseVersion()
                assert.are.equal("Kindle Fetch can't change its version on a computer", helper.lastNotification())
            end)
        end)

        -- by v0.8 and v0.9, to go back to
        describe("removeKeptVersion", function()
            it("removes the version kept from before an update", function()
                helper.writeFile(plugin_path .. ".previous/util/pathutil.lua", "-- v0.8")
                helper.writeFile(plugin_path .. ".swap/main.lua", "-- v0.8")
                PluginUpdater.removeKeptVersion()

                assert.is_false(helper.exists(plugin_path .. ".previous"))
                assert.is_false(helper.exists(plugin_path .. ".swap"))
                assert.are.equal("0.3\n", helper.readFile(plugin_path .. "/version.txt"))
            end)

            it("leaves what a kept link leads to alone", function()
                local linked = helper.abs(helper.tmpdir("checkout"))
                helper.writeFile(linked .. "/main.lua", "-- being worked on")
                helper.run(string.format("ln -s %s %s", helper.quote(linked), helper.quote(plugin_path .. ".previous")))
                PluginUpdater.removeKeptVersion()

                assert.is_false(helper.exists(plugin_path .. ".previous"))
                assert.are.equal("-- being worked on", helper.readFile(linked .. "/main.lua"))
            end)
        end)
    end)
end
