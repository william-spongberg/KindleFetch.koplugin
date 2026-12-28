local ffi = require("ffi")
local Archiver = require("ffi/archiver")
local JSON = require("json")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local sha2 = require("ffi/sha2")
local H = require("helpers")
local StandIn = require("standin")
local Settings = require("settings.settings")

-- Each test has a KOReader of its own, with its own folders, and copy of Kindle Fetch to damage or install others over.
-- It's started again for each of the test's steps, as only then does it use what was installed.

-- the step this KOReader was started for, if a test started it
local STEP = tonumber(os.getenv("E2E_STEP"))
local REPO = os.getenv("E2E_REPO")
local PLUGINS = os.getenv("KO_HOME") .. "/plugins"
local PLUGIN = PLUGINS .. "/kindlefetch.koplugin"

local API = "https://api.github.com/repos/william-spongberg/KindleFetch.koplugin/releases"
local DOWNLOADS = "https://github.com/william-spongberg/KindleFetch.koplugin/releases"
local ZIP = "kindlefetch.koplugin.zip"
-- a newer version than any there is, and an older one
local NEWER, OLDER = "99.0", "0.9"

local VERSION = H.readFile(REPO .. "/kindlefetch.koplugin/version.txt"):match("%S+")

-- (as it was, since the tests of installing curl have it run little else, see onlyInstallCurl)
local popen = io.popen
-- run a shell command, with the rest of what's given in its %s, returning what it says
local function run(command, ...)
    local pipe = popen(string.format(command, ...) .. " 2>&1")
    local said = pipe:read("*a")
    pipe:close()
    return said
end

-- a test in steps, KOReader restarting before each
local function itRestarting(name, ...)
    local steps = { ... }
    it(name, function()
        if STEP then
            -- (once Kindle Fetch's own check as KOReader first starts is over, which does nothing on a computer, and
            -- without what KOReader says then, which would be over its menu for a while)
            H.waitUnlessError("the check for updates as KOReader starts", function()
                return Settings:getLastUpdateCheck()
            end)
            H.closeAll()
            steps[STEP]()
            return
        end

        local work = H.work_dir .. "/" .. name:gsub("%W+", "-")
        run('mkdir -p "%s/books" "%s/screenshots" "%s/koreader/plugins"', work, work, work)
        run('ln -s ../standin "%s/standin"', work)
        run('cp -r "%s/kindlefetch.koplugin" "%s/koreader/plugins/"', REPO, work)
        for step = 1, #steps do
            local log = string.format("%s/koreader-%d.log", work, step)
            run(
                'E2E_STEP=%d E2E_FILTER="%s" E2E_WORK="%s" KO_HOME="%s/koreader" ./luajit "%s/e2e/runner.lua" >"%s"',
                step,
                name,
                work,
                work,
                REPO,
                log
            )
            local said = H.readFile(log)
            if not said:find("\nE2E|1 passed, 0 failed", 1, true) then
                local results = {}
                for line in said:gmatch("\nE2E|([^\n]+)") do
                    table.insert(results, line)
                end
                error(string.format("in step %d, whose log is %s\n%s", step, log, table.concat(results, "\n")), 0)
            end
        end
    end)
end

-- have GitHub serve a version, returning its folder: this one, but for what change(folder) does to it. its zip is
-- served as damage(zip) makes it, where given
local function serveRelease(version, change, damage)
    local folder = H.work_dir .. "/" .. version
    local release = folder .. "/kindlefetch.koplugin"
    run('mkdir "%s" && cp -r "%s/kindlefetch.koplugin" "%s"', folder, REPO, folder)
    H.writeFile(release .. "/version.txt", version)
    if change then
        change(release)
    end
    local zip = Archiver.Writer:new()
    assert(zip:open(folder .. "/" .. ZIP, "zip"))
    zip:addPath("kindlefetch.koplugin", release, true)
    zip:close()
    if damage then
        H.writeFile(folder .. "/" .. ZIP, damage(H.readFile(folder .. "/" .. ZIP)))
    end

    -- (GitHub keeps the files elsewhere)
    local asset = "https://release-assets.githubusercontent.com/" .. version
    StandIn.serve(DOWNLOADS .. "/download/v" .. version .. "/" .. ZIP, { status = 302, headers = { Location = asset } })
    StandIn.serve(asset, { file = folder .. "/" .. ZIP })
    return release
end

-- GitHub's description of a version
local function describeRelease(version, changes)
    local release = {
        tag_name = "v" .. version,
        body = "## New in " .. version .. "\r\n\r\n- Finds **more** books",
        published_at = "2026-01-02T03:04:05Z",
        prerelease = false,
        draft = false,
        assets = { { name = ZIP } },
    }
    for name, value in pairs(changes or {}) do
        release[name] = value
    end
    return release
end

local function serveLatest(version, changes)
    StandIn.serve(API .. "/latest", JSON.encode(describeRelease(version, changes)))
end

-- run fn as on the device
local function asDevice(fn)
    -- (made first, by the file browser that's open, as KOReader's menu for a device needs the rest of it)
    local menu = H.fileManager().menu
    if not menu.tab_item_table then
        menu:setUpdateItemTable()
    end
    H.asDevice(fn)
end

-- the same, with a curl that's new enough, or the version given
local function onDevice(fn, curl)
    local CurlVersion = require("util.curlversion")
    -- (found out first, as this computer's may be too old for a Kindle)
    CurlVersion.canFetch()
    CurlVersion.getVersion = function()
        return curl or CurlVersion.MIN_VERSION
    end
    asDevice(fn)
end

-- open the file browser as if it's a day later, when Kindle Fetch checks for updates by itself
local function openNextDay()
    Settings:setLastUpdateCheck(os.time() - 25 * 60 * 60)
    require("apps/filemanager/filemanager"):showFiles(H.books_dir)
end

-- ask to check for updates, and wait for the offer of one, returning it
local function checkForUpdates()
    H.openMainMenu({ "Kindle Fetch", "Check for updates" })
end
local function waitForOffer()
    return H.waitForWindow("Update Kindle Fetch?")
end

-- wait for the offer to restart, saying which version is installed
local function waitForRestart(text)
    H.waitForMessage(text)
    H.shot("restart")
    H.tapButton("Restart later")
end

-- every file in a folder, with its checksum
local function contents(folder)
    return run('cd "%s" && find . -type f -exec md5sum {} + | sort -k 2', folder)
end

-- that there's nothing left of what's downloaded to install, or of the version before
local function assertNothingLeft()
    H.eq("kindlefetch.koplugin\n", run('ls "%s"', PLUGINS), "KOReader's plugins")
    H.eq("", run('find "%s/../cache" -path "*/kindlefetch/*"', PLUGINS), "files left over")
end

-- that Kindle Fetch is what's in folder
local function assertInstalled(folder)
    H.eq(contents(folder), contents(PLUGIN), "files installed")
    assertNothingLeft()
end

StandIn.describe("updating", function()
    itRestarting("installs a newer version, showing what's new, and runs it once KOReader restarts", function()
        serveLatest(NEWER, {
            body = "## Better\r\n\r\n- Finds **more** books\r\n\r\nChanges since v1.0:\r\n- Fix it (abc1234)",
        })
        local release = serveRelease(NEWER)
        -- (which the newer one hasn't, so it should be gone)
        H.writeFile(PLUGIN .. "/old.lua", "return {}")
        onDevice(function()
            checkForUpdates()
            local offer = waitForOffer()
            H.shot("offered")
            H.includes(
                offer:getInputText(),
                "New version available: v" .. NEWER .. "\n\nBetter\n\n• Finds more books"
            )
            H.leavesOut(offer:getInputText(), "abc1234")
            H.tapButton("Update")
            waitForRestart("Kindle Fetch has updated to v" .. NEWER)
        end)
        assertInstalled(release)
    end, function()
        serveLatest(NEWER)
        H.eq("v" .. NEWER, H.valueOf(H.openSettings(), "Choose Version"), "version running")
        H.closeAll()

        local since = #H.notifications
        onDevice(function()
            checkForUpdates()
            H.waitForNotification("Kindle Fetch is up to date", 30, since)
        end)
    end)

    -- as what an older version saved may not work with it
    itRestarting("searches again once updated, rather than showing what was found before", function()
        StandIn.serveLibgen(StandIn.book("Dune"))
        H.startSearch("dune")
        H.waitForBooks("Dune")
        -- (as KOReader does before it restarts)
        UIManager:flushSettings()
        H.writeFile(PLUGIN .. "/version.txt", NEWER)
    end, function()
        StandIn.serveLibgen(StandIn.book("Dune Messiah"))
        H.startSearch("dune")
        H.waitForBooks("Dune Messiah")
    end)

    itRestarting("doesn't offer a version again once it's skipped, unless asked to check", function()
        serveLatest(NEWER)
        onDevice(function()
            openNextDay()
            waitForOffer()
            H.tapButton("Skip this version")
        end)
    end, function()
        serveLatest(NEWER)
        onDevice(function()
            openNextDay()
            H.waitUnlessError("the check, as the log says", function()
                assert(not H.findButton("Skip this version"), "it's offered again")
                io.stdout:flush()
                return H.readFile(H.work_dir .. "/koreader-2.log"):find("so not offering it again", 1, true)
            end)
        end)
        onDevice(function()
            checkForUpdates()
            waitForOffer()
        end)
    end)

    itRestarting("installs an older version chosen in the settings, and stays on it", function()
        StandIn.serve(
            API,
            JSON.encode({
                describeRelease("99.1", { prerelease = true }),
                describeRelease(NEWER),
                describeRelease(VERSION),
                describeRelease(OLDER),
                describeRelease("0.8", { assets = {} }),
            })
        )
        local release = serveRelease(OLDER)
        onDevice(function()
            local settings = H.openSettings()
            H.tapEntry(settings, "Choose Version")
            local versions = H.waitForWindow("Choose Version")
            H.shot("versions")
            local listed = {}
            for _, item in ipairs(versions.item_table) do
                table.insert(listed, item.text)
            end
            H.eq(
                string.format("v%s, v%s (installed), v%s", NEWER, VERSION, OLDER),
                table.concat(listed, ", "),
                "versions, without those to try out first or with nothing to install"
            )

            H.tapEntry(versions, "v" .. OLDER)
            local question = H.waitForWindow("Install Kindle Fetch v" .. OLDER .. "?")
            H.includes(question:getInputText(), "• Finds more books")
            H.tapButton("Install")
            waitForRestart("Kindle Fetch v" .. OLDER .. " is installed")
            H.eq("v" .. OLDER .. " after a restart", H.valueOf(settings, "Choose Version"), "version in the settings")
        end)
        assertInstalled(release)
    end, function()
        serveLatest(NEWER)
        onDevice(function()
            openNextDay()
            local last_check = Settings:getLastUpdateCheck()
            assert(not H.poll(1, function()
                return Settings:getLastUpdateCheck() ~= last_check
            end), "it checks for updates")
        end)
    end)

    itRestarting("keeps the version installed when a new one can't be, saying why", function()
        local before = contents(PLUGIN)
        local function assertRefused(version, why, change, damage)
            serveLatest(version)
            serveRelease(version, change, damage)
            checkForUpdates()
            waitForOffer()
            H.tapButton("Update")
            H.waitForError(why)
            H.dismissError()
            H.eq(before, contents(PLUGIN), "files installed after v" .. version)
            assertNothingLeft()
        end
        onDevice(function()
            assertRefused("99.1", "it couldn't be unzipped", nil, function(zip)
                return zip:sub(1, #zip / 2)
            end)
            assertRefused("99.2", "it has no Kindle Fetch in it", function(folder)
                os.remove(folder .. "/main.lua")
            end)
            -- which could have what's unzipped after it written anywhere
            assertRefused("99.3", "it has links in it", function(folder)
                run('ln -s /etc "%s/linked"', folder)
            end)

            StandIn.serve(API .. "/latest", {
                status = 403,
                body = JSON.encode({ message = "API rate limit exceeded for 203.0.113.7." }),
            })
            checkForUpdates()
            H.waitForError("asked too often from this network")
        end)
    end)

    itRestarting("stops downloading a newer version when told to, keeping the one installed", function()
        local before = contents(PLUGIN)
        serveLatest(NEWER)
        serveRelease(NEWER)
        -- (which would take it minutes)
        StandIn.serve(
            "https://release-assets.githubusercontent.com/" .. NEWER,
            { file = H.work_dir .. "/" .. NEWER .. "/" .. ZIP, rate = 1000 }
        )
        local zip = require("util.pathutil").getTmpPath() .. "/" .. ZIP
        onDevice(function()
            checkForUpdates()
            waitForOffer()
            H.tapButton("Update")
            H.waitForWindow("Downloading Kindle Fetch v" .. NEWER .. "...")
            H.waitUnlessError("some of it to arrive", function()
                return (lfs.attributes(zip, "size") or 0) > 0
            end)
            H.shot("downloading")
            H.tapButton("Cancel")
            H.waitFor("the download to stop", 30, function()
                -- (looked for in a way that doesn't find the command that's looking)
                return run('grep -ls "%s" /proc/[0-9]*/cmdline', (zip:gsub("zip$", "[z]ip"))) == ""
            end)
            assert(not H.poll(2, H.errorShown), "it says that it failed")
        end)
        H.eq(H.fileManager(), H.frontWindow(), "window in front")
        H.eq(before, contents(PLUGIN), "files installed")
        assertNothingLeft()
    end)

    if H.profile.kindle then
        itRestarting(
            "offers a newer curl on a Kindle with an old one, not again once declined, unless asked",
            function()
                serveLatest(VERSION)
                onDevice(function()
                    openNextDay()
                    local offer = H.waitForWindow("Update curl?")
                    H.shot("curl")
                    H.includes(offer:getInputText(), "curl v7.86.0 is installed")
                    H.tapButton("Cancel")
                end, "7.86.0")
            end,
            function()
                serveLatest(VERSION)
                onDevice(function()
                    openNextDay()
                    -- (which is after the check of curl)
                    H.waitUnlessError("the check for updates", function()
                        return #StandIn.requests(API .. "/latest") > 0
                    end)
                    H.eq(nil, H.findButton("Update"), "it's offered again")
                end, "7.86.0")
                onDevice(function()
                    checkForUpdates()
                    H.waitForWindow("Update curl?")
                    H.tapButton("Cancel")
                end, "7.86.0")
                H.eq(0, #StandIn.requests("https://github.com"), "downloads")
            end
        )

        -- where the Kindle's curl is in these tests, as /usr/bin has this computer's own, and what says whether its
        -- system files are writable (rw) or read-only (ro), as mntroot last made them
        local BIN, MOUNTED = H.work_dir .. "/bin", H.work_dir .. "/mounted"

        -- have what's run from here on be run in BIN rather than /usr/bin, with mntroot only noted down, and only the
        -- steps that install curl: anything else is an error, and isn't run, so this computer's curl can't change
        local function onlyInstallCurl()
            local downloaded = "'" .. require("util.pathutil").getTmpPath() .. "/curl-armhf'"
            local steps = {}
            for _, step in ipairs({
                "chmod +x " .. downloaded,
                "mntroot rw",
                "cp '/usr/bin/curl' '/usr/bin/curl.system.bak.new'"
                    .. " && mv '/usr/bin/curl.system.bak.new' '/usr/bin/curl.system.bak'",
                "cp " .. downloaded .. " '/usr/bin/curl.new'",
                "chmod 755 '/usr/bin/curl.new'",
                "mv '/usr/bin/curl.new' '/usr/bin/curl'",
                "rm -f '/usr/bin/curl.new'",
                "mntroot ro",
            }) do
                steps["(" .. step .. ') 2>&1; echo "exit $?"'] = true
            end
            steps["curl --version 2>/dev/null"] = true
            steps["'/usr/bin/curl.new' --version 2>&1"] = true

            local function inBin(text)
                return (text:gsub("/usr/bin/", { ["/usr/bin/"] = BIN .. "/" }))
            end
            -- (ShellUtil's commands are all run with popen, and none of the others are to change what's there either)
            for name, owner in pairs({ popen = io, open = io, execute = os, remove = os, rename = os }) do
                local original = owner[name]
                owner[name] = function(first, ...)
                    if name == "popen" then
                        assert(steps[first], "not a step installing curl, so not run: " .. first)
                        first = inBin(first):gsub("mntroot (r[wo])", function(how)
                            return string.format("echo %s >'%s'", how, MOUNTED)
                        end)
                    end
                    local all = table.concat({ first, ... }, " ")
                    H.leavesOut(all, "/usr/bin/")
                    H.leavesOut(all, "mntroot")
                    return original(first, ...)
                end
            end
            local FileUtil = require("util.fileutil")
            local isValidFile = FileUtil.isValidFile
            function FileUtil.isValidFile(path)
                return isValidFile(path and inBin(path))
            end
        end

        -- a curl that only says it's this version
        local function curl(version)
            return "#!/bin/sh\necho curl " .. version .. "\n"
        end

        -- run fn as on a Kindle whose own curl is this version, given the newest
        local function onKindle(version, fn)
            lfs.mkdir(BIN)
            H.writeFile(BIN .. "/curl", curl(version))
            run('chmod +x "%s/curl"', BIN)
            H.writeFile(MOUNTED, "ro\n")
            onlyInstallCurl()
            ffi.C.setenv("PATH", BIN .. ":" .. os.getenv("PATH"), 1)
            local CurlVersion = require("util.curlversion")
            CurlVersion.forgetVersion()
            StandIn.withoutCurl()
            serveLatest(VERSION)
            asDevice(function()
                fn(CurlVersion.MIN_VERSION)
            end)
        end

        -- update to the curl GitHub answers with, which is the one released unless that's given
        local function updateCurl(answer, released)
            require("updater.curlupdater").SHA256 = sha2.sha256(released or answer.body)
            local version = require("util.curlversion").MIN_VERSION
            local asset = "https://release-assets.githubusercontent.com/curl"
            StandIn.serve(
                "https://github.com/moparisthebest/static-curl/releases/download/v" .. version .. "/curl-armhf",
                { status = 302, headers = { Location = asset } }
            )
            StandIn.serve(asset, answer)
            checkForUpdates()
            H.waitForWindow("Update curl?")
            H.tapButton("Update")
        end

        -- that these are all there is in BIN, with the version each says it is, that the Kindle's system files are
        -- read-only again, and that there's nothing left of what's downloaded
        local function assertCurls(curls)
            H.eq(curls, run('cd "%s" && for file in *; do echo "$file: $(./$file)"; done', BIN), "curls there are")
            H.eq("ro\n", H.readFile(MOUNTED), "how the Kindle's system files are left")
            assertNothingLeft()
        end

        itRestarting("installs a newer curl on a Kindle, always keeping a backup of its own", function()
            onKindle("7.86.0", function(newest)
                updateCurl({ body = curl(newest) })
                H.waitForNotification("Updated curl to v" .. newest, 30)
                assertCurls("curl: curl " .. newest .. "\ncurl.system.bak: curl 7.86.0\n")

                local since = #H.notifications
                checkForUpdates()
                H.waitForNotification("Kindle Fetch is up to date", 30, since)
                H.eq(nil, H.findButton("Update"), "it's offered again")
            end)
        end, function()
            -- as once a Kindle update has put an old one back, which may not be the one it came with
            onKindle("7.87.0", function(newest)
                updateCurl({ body = curl(newest) })
                H.waitForNotification("Updated curl to v" .. newest, 30)
                assertCurls("curl: curl " .. newest .. "\ncurl.system.bak: curl 7.86.0\n")
            end)
        end)

        itRestarting("keeps a Kindle's curl when the new one isn't what was released or doesn't run", function()
            onKindle("7.86.0", function(newest)
                local function assertRefused(why, curls, ...)
                    updateCurl(...)
                    H.waitForError("Updating curl failed: " .. why)
                    H.dismissError()
                    assertCurls(curls)
                end
                local own = "curl: curl 7.86.0\n"
                assertRefused("curl couldn't be downloaded (HTTP error", own, { status = 503, body = "busy" })
                assertRefused(
                    "curl couldn't be downloaded (what downloaded isn't the curl " .. newest .. " that was released)",
                    own,
                    { body = curl(newest) },
                    "another"
                )
                assertRefused(
                    "the new curl doesn't run on this Kindle, so the old one has been kept",
                    own .. "curl.system.bak: curl 7.86.0\n",
                    { body = "#!/not/on/this/kindle\n" }
                )
            end)
        end)
    end
end)

StandIn.describe("a damaged Kindle Fetch", function()
    -- the step before KOReader starts with Kindle Fetch damaged
    local function damage(file, content)
        return function()
            H.writeFile(PLUGIN .. "/" .. file, content)
        end
    end

    local function assertCouldNotStart(why)
        H.openMainMenu({ "Kindle Fetch", "Kindle Fetch couldn't start" })
        H.waitForError(why)
        H.shot("couldnt-start")
        H.dismissError()
    end

    local function assertStarts()
        H.openMainMenu({ "Kindle Fetch", "Search" })
        H.waitForWindow("Search for books")
    end

    -- as when the power goes before an update is written out
    itRestarting(
        "says why it couldn't start, and starts once another version is installed",
        damage("kindlefetch.lua", ""),
        function()
            assertCouldNotStart("kindlefetch.lua is empty or damaged")

            StandIn.serve(API, JSON.encode({ describeRelease(NEWER) }))
            local release = serveRelease(NEWER)
            onDevice(function()
                H.openMainMenu({ "Kindle Fetch", "Choose another version" })
                H.tapEntry(H.waitForWindow("Choose Version"), "v" .. NEWER)
                H.waitForWindow("Install Kindle Fetch v" .. NEWER .. "?")
                H.tapButton("Install")
                waitForRestart("Kindle Fetch v" .. NEWER .. " is installed")
            end)
            assertInstalled(release)
        end,
        assertStarts
    )

    itRestarting(
        "says why when something goes wrong as it starts",
        damage(
            "kindlefetch.lua",
            [[
local KindleFetch = require("ui/widget/container/widgetcontainer"):new { name = "kindlefetch" }
function KindleFetch:init()
    error("this KOReader is too old")
end
return KindleFetch]]
        ),
        function()
            assertCouldNotStart("this KOReader is too old")
        end
    )

    itRestarting(
        "installs the latest version when what updates it is damaged too",
        damage("updater/pluginupdater.lua", "?"),
        function()
            local release = serveRelease(NEWER)
            StandIn.serve(DOWNLOADS .. "/latest/download/" .. ZIP, {
                status = 302,
                headers = { Location = DOWNLOADS .. "/download/v" .. NEWER .. "/" .. ZIP },
            })
            H.openMainMenu({ "Kindle Fetch", "Choose another version" })
            H.waitForMessage("Install the latest version")
            H.tapButton("Install")
            waitForRestart("The latest Kindle Fetch is installed")
            assertInstalled(release)
        end,
        assertStarts
    )
end)
