local Device = require("device")
local UIManager = require("ui/uimanager")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local JSON = require("json")
local lfs = require("libs/libkoreader-lfs")
local Connection = require("ui.connection")
local BackgroundTask = require("ui.backgroundtask")
local FileUtil = require("util.fileutil")
local CurlUtil = require("util.curlutil")
local CurlVersion = require("util.curlversion")
local BackgroundProcess = require("util.backgroundprocess")
local HttpUtil = require("util.httputil")
local Request = require("util.request")
local Errors = require("util.errors")
local WaitingMessage = require("ui.waitingmessage")
local SecondTap = require("ui.secondtap")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local VersionUtil = require("util.versionutil")
local StringUtil = require("util.stringutil")
local PathUtil = require("util.pathutil")
local InstalledVersion = require("updater.installedversion")
local ShellUtil = require("util.shellutil")
local KindleFetchSettings = require("settings.settings")
local Guard = require("util.guard")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

-- constants
local REPO_NAME = "william-spongberg/KindleFetch.koplugin"
local PLUGIN_NAME = "kindlefetch.koplugin"
local GITHUB_API_URL = "https://api.github.com/repos/"
local GITHUB_URL = "https://github.com/"
local REPO_VERSION_URL = GITHUB_API_URL .. REPO_NAME
local REPO_DOWNLOAD_URL = GITHUB_URL .. REPO_NAME
local POLL_INTERVAL = 0.5
-- KOReader is in use while the latest release is looked up, so don't keep at it for long
local CHECK_MAX_TIME = 15
-- the oldest version to choose from (see chooseVersion), as v0.3 can't be told not to offer updates, and nothing before
-- it can be changed for another
local OLDEST_VERSION = VersionUtil.parseVersion("0.4")
-- the first that has versions to choose from itself
local FIRST_TO_CHOOSE = VersionUtil.parseVersion("1.0")

-- what's said once GitHub has been asked too often (60 times in an hour, by everyone sharing an internet address)
local RATE_LIMITED =
    _("GitHub isn't answering, as it may have been asked too often from this network. Try again in an hour")

local PluginUpdater = {}

-- the check for updates going on, if there is one, so another isn't started meanwhile (they wrote the same file)
local checking
-- and whether a version is being downloaded to install, so another isn't meanwhile, for the same reason
local installing = false

-- github's answer decoded, being a release or a list of them, or nil and why it isn't
local function decodeAnswer(output)
    local ok, answer = pcall(JSON.decode, output)
    if ok and type(answer) == "table" and (answer.tag_name or answer[1]) then
        return answer
    end
    LogUtil.warn("could not read the releases from GitHub:", output:gsub("%s+", " "):sub(1, 300))
    local message = ok and type(answer) == "table" and type(answer.message) == "string" and answer.message
    if message and message:lower():find("rate limit", 1, true) then
        return nil, RATE_LIMITED
    end
    return nil, message and T(_("GitHub says: %1"), message) or _("GitHub didn't answer with the releases")
end

-- the version, release notes and date in github's description of a release, or nil and why not
local function parseRelease(release)
    local tag = tostring(release.tag_name):gsub("^v", "")
    -- (only digits and dots, as it goes into the address it downloads from)
    local version = tag:match("^[%d.]+$") and VersionUtil.parseVersion(tag)
    if not version then
        LogUtil.warn("could not read the version of the release tagged", tag)
        return nil, T(_("the latest release's version can't be read (%1)"), tag)
    end

    return {
        version = version,
        -- a release without notes has null here, which isn't a string once read
        notes = type(release.body) == "string" and release.body or nil,
        date = type(release.published_at) == "string" and release.published_at:match("^%d+%-%d+%-%d+") or nil,
    }
end

-- the latest release, from github's answer when asked for it, or nil and why not
local function parseUpdateInfo(output)
    local release, err = decodeAnswer(output)
    if not release then
        return nil, err
    end
    return parseRelease(release)
end

-- what went wrong when a download gave up with exit_code: for an error GitHub answered with, by its HTTP status in the
-- headers noted, as curl only says that there was one
local function explainFailure(exit_code, headers_file)
    local status = exit_code == 22 and CurlUtil.getDownloadStatus(headers_file)
    if status == 403 or status == 429 then
        return RATE_LIMITED
    elseif status then
        return T(_("GitHub answered with HTTP error %1"), status)
    end
    return exit_code and CurlUtil.explainExitCode(exit_code, REPO_VERSION_URL) or _("GitHub didn't answer")
end

-- download url to path in the background, as KOReader is in use, for at most max_time seconds, then call on_done with
-- true, or nil and why not, leaving nothing there; returns what stops it, after which on_done is called too, or nil
local function download(what, url, path, max_time, on_done)
    -- (which an earlier one may have left, when KOReader closed during it)
    FileUtil.removeFile(path)
    -- (with KOReader's own HTTP where curl can't fetch, in a process of its own)
    local request = Request.new(url)
    local headers_file = CurlUtil.createHeadersFile()
    local process
    -- true, or nil and why not
    local function start(transport)
        local pid, exit_file = transport.startDownload(request, path, {
            max_time = max_time,
            stall_time = Request.FILE_STALL_TIME,
            headers_file = headers_file,
        })
        if not pid then
            -- (which is then why not)
            LogUtil.warn("could not start", what .. ":", exit_file)
            return nil, exit_file
        end
        process = BackgroundProcess.new(pid, exit_file)
        return true
    end
    local started, start_err = start(HttpUtil.transport(request))
    if not started then
        on_done(nil, start_err)
        return nil
    end

    -- as KOReader can go into standby after a few seconds without a tap, which turns Wi-Fi off
    UIManager:preventStandby()
    local over = false
    local function finish(ok, err)
        if not over then
            over = true
            UIManager:allowStandby()
            process:stop()
            FileUtil.removeFile(headers_file)
        end
        if not ok then
            FileUtil.removeFile(path)
        end
        on_done(ok, err)
    end
    -- as if it couldn't be downloaded, once something goes wrong (see Guard)
    local function failed(err)
        finish(nil, err)
    end
    local tried_instead = false
    local function poll()
        local exit_code, running = process:poll()
        if running then
            Guard.scheduleIn(POLL_INTERVAL, what, poll, failed)
            return
        end
        -- once with KOReader's own HTTP, where it's curl that doesn't work here
        local instead = exit_code ~= 0 and not tried_instead and HttpUtil.transportInstead(request, exit_code)
        if instead then
            tried_instead = true
            local restarted, err = start(instead)
            if restarted then
                Guard.scheduleIn(POLL_INTERVAL, what, poll, failed)
            else
                finish(nil, err)
            end
            return
        end
        if exit_code ~= 0 then
            local err = explainFailure(exit_code, headers_file)
            LogUtil.warn(what, "failed: curl exit code", tostring(exit_code), "(" .. err .. ")")
            finish(nil, err)
        elseif FileUtil.getSize(path) == 0 then
            LogUtil.warn(what, "left no file, or an empty one")
            finish(nil, _("nothing downloaded"))
        else
            finish(true)
        end
    end
    Guard.scheduleIn(POLL_INTERVAL, what, poll, failed)
    return function()
        process:kill()
    end
end

-- look up the latest release in the background, as KOReader is in use, calling callback with it, or nil and why not
local function fetchUpdateInfo(callback)
    -- with KOReader's own HTTP where curl can't fetch (#57), which holds KOReader up (so only when asked to check)
    if not CurlVersion.canFetch() then
        local body, err = HttpUtil.getBody(REPO_VERSION_URL .. "/releases/latest")
        if not body then
            LogUtil.warn("could not look up the latest release on GitHub:", err)
            callback(nil, err)
            return
        end
        callback(parseUpdateInfo(body))
        return
    end

    local release_file = PathUtil.getTmpPath() .. "/latest_release.json"
    local url = REPO_VERSION_URL .. "/releases/latest"
    download("looking up the latest release", url, release_file, CHECK_MAX_TIME, function(ok, err)
        if not ok then
            callback(nil, err)
            return
        end
        local output = FileUtil.readFile(release_file)
        FileUtil.removeFile(release_file)
        callback(parseUpdateInfo(output))
    end)
end

-- read installed plugin version from version.txt
local function getInstalledVersion(plugin_path)
    local version_file = plugin_path .. "/version.txt"
    if not FileUtil.isValidFile(version_file) then
        return nil
    end

    local version_str = FileUtil.readFile(version_file)
    if not version_str then
        return nil
    end

    return VersionUtil.parseVersion(version_str)
end

-- download a release from github in the background, saying so with a Cancel, then call on_done with where it downloaded
-- to, or nil and what went wrong (Errors.CANCELLED once called off)
local function downloadPluginRelease(version_str, on_done)
    LogUtil.info("downloading KindleFetch", version_str)
    local download_url = string.format(REPO_DOWNLOAD_URL .. "/releases/download/v%s/%s.zip", version_str, PLUGIN_NAME)
    local zip_path = PathUtil.getTmpPath() .. "/" .. PLUGIN_NAME .. ".zip"

    LogUtil.debug("plugin download url", download_url)

    local message = WaitingMessage.new(T(_("Downloading Kindle Fetch v%1..."), version_str), true)
    UIManager:show(message)
    UIManager:forceRePaint()
    local stopDownload = download(
        "downloading the release",
        download_url,
        zip_path,
        Request.FILE_TIMEOUT,
        function(ok, err)
            if message.cancelled then
                LogUtil.info("stopped downloading KindleFetch", version_str, "when asked to")
                ok, err = nil, Errors.CANCELLED
            else
                WaitingMessage.close(message)
            end
            if not ok then
                FileUtil.removeDir(PathUtil.getTmpPath())
                on_done(nil, err == Errors.CANCELLED and err or T(_("it couldn't be downloaded (%1)"), err))
                return
            end
            LogUtil.debug("plugin release downloaded successfully", zip_path)
            on_done(zip_path)
        end
    )

    -- (on_done is called once it has stopped)
    local function stop()
        if stopDownload then
            stopDownload()
        end
        FileUtil.removeDir(PathUtil.getTmpPath())
    end
    message.dismiss_callback = stop
    -- and as KOReader closes, as it would carry on without it
    message.onExit = stop
    message.onRestart = stop
end

-- whether there's a link anywhere in folder
local function hasLink(folder)
    for __, name in ipairs(FileUtil.listDir(folder) or {}) do
        local path = folder .. "/" .. name
        local mode = lfs.symlinkattributes(path, "mode")
        if mode == "link" or mode == "directory" and hasLink(path) then
            return true
        end
    end
    return false
end

-- unzip into folder with KOReader's archiver where it has one, as stock Android before 9 has no unzip, otherwise unzip,
-- but nothing with a link in it, as no release has one, and what's unzipped after it could go anywhere it leads
local function extract(zip_path, folder)
    local LINKED = _("it has links in it, which Kindle Fetch's releases don't")
    local has_archiver, Archiver = pcall(require, "ffi/archiver")
    if has_archiver and type(Archiver) == "table" and Archiver.Reader then
        local archive = Archiver.Reader:new()
        if not archive:open(zip_path) then
            LogUtil.warn("could not open", zip_path, "to unzip it:", archive.err)
            return nil, T(_("it couldn't be opened (%1)"), tostring(archive.err))
        end
        local extracted = true
        for entry in archive:iterate() do
            if entry.mode == "link" then
                LogUtil.warn("not installing", zip_path .. ", as it has a link in it:", entry.path)
                archive:close()
                return nil, LINKED
            end
            if not archive:extractToPath(entry.path, folder .. "/" .. entry.path) then
                extracted = false
                break
            end
        end
        local err = archive.err
        archive:close()
        if not extracted or err then
            LogUtil.warn("could not unzip", zip_path, err)
            return nil, T(_("it couldn't be unzipped (%1)"), tostring(err))
        end
        return true
    end

    local ok, err = ShellUtil.run(
        "unzip the release",
        string.format("unzip -q -o %s -d %s", ShellUtil.quote(zip_path), ShellUtil.quote(folder))
    )
    if not ok then
        return nil, T(_("it couldn't be unzipped (%1)"), err)
    end
    -- (which unzip makes last)
    if hasLink(folder) then
        LogUtil.warn("not installing", zip_path .. ", as it has a link in it")
        return nil, LINKED
    end
    return true
end

-- remove a copy of the plugin kept beside it, only the link where it's one, not what it links to (as in development)
local function removeCopy(path)
    if lfs.symlinkattributes(path, "mode") == "link" then
        return os.remove(path)
    end
    return FileUtil.removeDir(path)
end

-- write what's still in memory out to storage, as the power going just after an update could leave its files empty:
-- before the new version takes the old one's place, and before the old one is removed
local function flush()
    ShellUtil.run("write the new version out to storage", "sync")
end

-- install the zip in place of the plugin, putting the old one back if that fails
local function installPluginRelease(plugin_path, zip_path, version_str)
    LogUtil.info("installing Kindle Fetch from", zip_path, "to", plugin_path)

    -- next to the plugin, to rename into place (only within a file system), removing any left by an unfinished install
    local staging = plugin_path .. ".new"
    local backup = plugin_path .. ".backup"
    FileUtil.removeDir(staging)
    lfs.mkdir(staging)

    local ok, err = extract(zip_path, staging)
    local extracted = staging .. "/" .. PLUGIN_NAME
    if ok and not FileUtil.isValidFile(extracted .. "/main.lua") then
        LogUtil.warn("the release has no", PLUGIN_NAME, "folder with a main.lua in it")
        ok, err = nil, _("it has no Kindle Fetch in it")
    end

    if ok then
        -- the version, in case the release doesn't say, while still apart, so a failed write can't fail the install
        local written, write_err = FileUtil.writeFile(extracted .. "/version.txt", version_str)
        if not written then
            LogUtil.warn("could not write", extracted .. "/version.txt:", write_err)
        end

        flush()
        removeCopy(backup)
        local moved, move_err = os.rename(plugin_path, backup)
        if not moved then
            LogUtil.warn("could not move", plugin_path, "aside to", backup .. ":", move_err)
            ok, err = nil, T(_("the installed version couldn't be moved aside (%1)"), move_err)
        else
            moved, move_err = os.rename(extracted, plugin_path)
            if moved then
                flush()
                local removed, remove_err = removeCopy(backup)
                if not removed then
                    LogUtil.warn("could not remove the version before from", backup .. ":", remove_err)
                end
            else
                LogUtil.warn("could not move", extracted, "to", plugin_path .. ":", move_err)
                local restored, restore_err = os.rename(backup, plugin_path)
                if restored then
                    ok, err = nil, T(_("the new version couldn't be moved into place (%1)"), move_err)
                else
                    -- which leaves Kindle Fetch out of KOReader's menu, so where it is is said
                    LogUtil.err("could not put the installed version back from", backup .. ":", restore_err)
                    ok, err =
                        nil,
                        T(
                            _(
                                "the new version couldn't be moved into place (%1), and the installed version couldn't "
                                    .. "be put back from %2"
                            ),
                            move_err,
                            backup
                        )
                end
            end
        end
    end

    -- what's left of the release, whether or not it installed
    FileUtil.removeDir(staging)
    FileUtil.removeDir(PathUtil.getTmpPath())
    if ok then
        LogUtil.info("installed KindleFetch", version_str)
    end
    return ok, err
end

-- release notes as they're read, without the Markdown GitHub shows them from, or the commits older ones end with
local function plainNotes(notes)
    local lines = {}
    for line in (StringUtil.trim(StringUtil.replaceCarriageReturns(notes)) .. "\n"):gmatch("(.-)\n") do
        if line:find("^Changes since v[%d.]+:%s*$") or line:find("^%s*[*-]%s.*%(%x%x%x%x%x%x%x+%)%s*$") then
            break
        end
        line = line:gsub("^%s*#+%s+", ""):gsub("^(%s*)[*-]%s+", "%1• ")
        line = line:gsub("%*%*(.-)%*%*", "%1"):gsub("`([^`]+)`", "%1"):gsub("!?%[([^%]]+)%]%([^)]*%)", "%1")
        table.insert(lines, line)
    end
    return StringUtil.trim(table.concat(lines, "\n"))
end

-- the notes set apart from what's before them, where there are any
local function withNotes(text, notes)
    notes = plainNotes(notes)
    return notes ~= "" and text .. "\n\n" .. notes or text
end

-- download and install version_str, then call on_installed, or say failed (with why as %1) if that goes wrong, neither
-- once it's called off
local function install(version_str, failed, on_installed)
    if installing then
        LogUtil.info("already installing a version, so not", version_str)
        return
    end
    installing = true
    downloadPluginRelease(version_str, function(zip_path, err)
        installing = false
        if err == Errors.CANCELLED then
            return
        end
        local ok
        if zip_path then
            NotifyUtil.info(T(_("Installing Kindle Fetch v%1..."), version_str))
            ok, err = installPluginRelease(PathUtil.getPluginPath(), zip_path, version_str)
        end
        if not ok then
            NotifyUtil.error(T(failed, err))
            return
        end
        on_installed()
    end)
end

-- ask whether to install a release, in message, which has its notes, so it can be scrolled. each button closes it first
-- (unasked: it opens by itself, see SecondTap.showUnasked)
local function askToInstall(title, message, decline_text, on_declined, install_text, on_accepted, unasked)
    LogUtil.debug("asking:", message)
    local confirm_dialog
    local function button(text, callback)
        return {
            text = text,
            callback = function()
                UIManager:close(confirm_dialog)
                callback()
            end,
        }
    end
    confirm_dialog = InputDialog:new {
        title = title,
        input_type = "text",
        input = message,
        readonly = true,
        -- on Back or a tap outside, which only puts it off, rather than turning it down
        onCloseDialog = function(self)
            UIManager:close(self)
            return true
        end,
        buttons = { { button(decline_text, on_declined), button(install_text, on_accepted) } },
    }
    local show = unasked and SecondTap.showUnasked or SecondTap.show
    show(confirm_dialog)
end

-- that a version is installed, but not running yet
local function installedText(version_str)
    return T(_("Kindle Fetch v%1 is installed, which KOReader will use once it restarts."), version_str)
end

-- ask to restart KOReader after saying text, and what that stops
local function askToRestart(text)
    -- (where it's loaded, as it mightn't be in safe mode)
    local Downloader = package.loaded["api.downloader"]
    local downloading = Downloader and #Downloader:getActiveDownloads() or 0
    if downloading > 0 then
        text = text
            .. "\n\n"
            .. T(
                StringUtil.plural(
                    "1 book is still downloading, which restarting now stops.",
                    "%1 books are still downloading, which restarting now stops.",
                    downloading
                ),
                downloading
            )
    end
    UIManager:askForRestart(text)
end

local function promptPluginUpdate(installed_version, available_update, unasked)
    local version_str = available_update.version.str
    askToInstall(
        _("Update Kindle Fetch?"),
        withNotes(
            T(_("Kindle Fetch v%1 is installed.\nNew version available: v%2"), installed_version, version_str),
            available_update.notes
        ),
        _("Skip this version"),
        function()
            LogUtil.info("Kindle Fetch update declined")
            -- so this release isn't offered again every day, only when asked to check
            KindleFetchSettings:setSkippedVersion(version_str)
            NotifyUtil.info(T(_("Kindle Fetch v%1 won't be offered again, unless you check for updates"), version_str))
        end,
        _("Update"),
        function()
            install(version_str, _("Updating Kindle Fetch failed: %1"), function()
                -- KOReader loads plugins as it starts, so ask to restart, not a notification gone in seconds
                askToRestart(
                    T(_("Kindle Fetch has updated to v%1, which KOReader will use once it restarts."), version_str)
                )
            end)
        end,
        unasked
    )
end

-- offer to update if there's a new version, saying how it went if asked to check, returning before the check is over
function PluginUpdater.checkForUpdates(user_requested)
    if Device:isSDL() then
        LogUtil.debug("running in emulator, skipping plugin version check")
        if user_requested then
            NotifyUtil.info(_("Kindle Fetch can't update itself on a computer"))
        end
        return
    end
    -- without a curl that can fetch, only when asked, as KOReader's own HTTP holds KOReader up (see fetchUpdateInfo)
    if not user_requested and not CurlVersion.canFetch() then
        LogUtil.info("only looking up the latest release when asked to check, as curl can't look it up")
        return
    end
    -- where the last one is only waiting for KOReader to restart
    if InstalledVersion.waiting() then
        LogUtil.info("not checking for updates until KOReader restarts, for the one that's installed")
        if user_requested then
            askToRestart(installedText(InstalledVersion.waiting()))
        end
        return
    end
    LogUtil.debug("checking for plugin updates from", REPO_VERSION_URL)

    -- the one going on says how it went once it's over, when that's asked for meanwhile
    if checking then
        LogUtil.info("already checking for updates")
        checking.user_requested = checking.user_requested or user_requested
        return
    end
    local check = { user_requested = user_requested }
    checking = check

    local installed_version = getInstalledVersion(PathUtil.getPluginPath())
    if not installed_version then
        LogUtil.warn("could not determine installed version, setting to 0.0.0")
        installed_version = VersionUtil.parseVersion("0.0.0")
    end

    fetchUpdateInfo(function(repo_update, err)
        checking = nil
        user_requested = check.user_requested
        if not repo_update then
            LogUtil.warn("could not check for Kindle Fetch updates")
            if user_requested then
                NotifyUtil.error(T(_("Checking for updates failed: %1"), err or _("GitHub didn't answer")))
            end
            return
        end
        -- automatic checks wait a day from here
        KindleFetchSettings:setLastUpdateCheck(os.time())

        LogUtil.info(
            "KindleFetch",
            installed_version.str,
            "is installed, and the latest release is",
            repo_update.version.str
        )

        local cmp = VersionUtil.compareVersions(installed_version, repo_update.version)
        if cmp >= 0 then
            LogUtil.debug("plugin is up to date")
            if user_requested then
                NotifyUtil.info(_("Kindle Fetch is up to date"))
            end
            return
        end

        -- update available, but not offered again once turned down, unless asked to check
        if not user_requested and repo_update.version.str == KindleFetchSettings:getSkippedVersion() then
            LogUtil.info("KindleFetch", repo_update.version.str, "was turned down before, so not offering it again")
            return
        end

        -- (nor over the message saying a version chosen meanwhile is downloading)
        if installing then
            LogUtil.info("not offering to update KindleFetch, as a version is being installed")
            return
        end

        LogUtil.info("offering to update Kindle Fetch to", repo_update.version.str)
        promptPluginUpdate(installed_version.str, repo_update, not user_requested)
    end)
end

-- ask to install a release chosen, which Kindle Fetch then stays on, rather than offering to update from it every day,
-- unless it's the one installed, e.g. to mend it
local function promptChosen(release, installed_version, on_installed)
    local version_str = release.version.str
    local is_installed = version_str == installed_version
    local text = T(_("Kindle Fetch v%1 is installed already. This installs all of it afresh."), version_str)
    if not is_installed then
        text = T(
            _(
                "Kindle Fetch v%1 is installed. Once you install v%2 it stays on that, as checking for updates "
                    .. "automatically is turned off."
            ),
            installed_version,
            version_str
        )
        if VersionUtil.compareVersions(release.version, FIRST_TO_CHOOSE) < 0 then
            text = text .. " " .. T(_("To come back, choose “Check for updates” in v%1."), version_str)
        end
    end
    askToInstall(
        T(is_installed and _("Install Kindle Fetch v%1 again?") or _("Install Kindle Fetch v%1?"), version_str),
        withNotes(text, release.notes),
        _("Cancel"),
        function() end,
        _("Install"),
        function()
            install(version_str, _("Installing Kindle Fetch failed: %1"), function()
                if not is_installed then
                    local saved, err = KindleFetchSettings:setCheckForUpdates(false)
                    if not saved then
                        NotifyUtil.error(err)
                    end
                end
                on_installed()
                askToRestart(installedText(version_str))
            end)
        end
    )
end

-- whether a release can be chosen: published, not one to try out first, and with the zip to install
local function isInstallable(description)
    if description.draft == true or description.prerelease == true then
        return false
    end
    for __, asset in ipairs(type(description.assets) == "table" and description.assets or {}) do
        if asset.name == PLUGIN_NAME .. ".zip" then
            return true
        end
    end
    return false
end

-- the releases to choose from in github's list of them, newest first, or nil and why not
local function parseReleases(output)
    local answer, err = decodeAnswer(output)
    if not answer then
        return nil, err
    end
    local releases = {}
    for __, description in ipairs(answer) do
        local release = isInstallable(description) and parseRelease(description)
        if release and VersionUtil.compareVersions(release.version, OLDEST_VERSION) >= 0 then
            table.insert(releases, release)
        end
    end
    table.sort(releases, function(a, b)
        return VersionUtil.compareVersions(a.version, b.version) > 0
    end)
    return releases
end

-- list the releases on GitHub, to install any of them, calling on_installed (where given) once one is
function PluginUpdater.chooseVersion(on_installed)
    if Device:isSDL() then
        NotifyUtil.info(_("Kindle Fetch can't change its version on a computer"))
        return
    end

    local installed = getInstalledVersion(PathUtil.getPluginPath())
    local function show(releases)
        local size = Screen:getSize()
        local menu
        local items = {}
        for __, release in ipairs(releases) do
            local is_installed = installed and VersionUtil.compareVersions(release.version, installed) == 0
            table.insert(items, {
                text = T(is_installed and _("v%1 (installed)") or "v%1", release.version.str),
                mandatory = release.date,
                callback = function()
                    promptChosen(release, installed and installed.str or "?", function()
                        UIManager:close(menu)
                        if on_installed then
                            on_installed()
                        end
                    end)
                end,
            })
        end
        menu = Menu:new {
            title = _("Choose Version"),
            item_table = items,
            covers_fullscreen = true,
            is_borderless = true,
            -- (see SettingsPage:newMenu for these two)
            is_popout = false,
            _sui_keep_homescreen = true,
            width = size.w,
            height = size.h,
        }
        UIManager:show(menu)
    end

    Connection.run(function()
        BackgroundTask.withMessage("looking up the releases", _("Looking up Kindle Fetch's versions..."), function()
            return HttpUtil.getBody(REPO_VERSION_URL .. "/releases?per_page=100")
        end, function(body, err)
            if err == HttpUtil.CANCELLED then
                return
            end
            local releases
            if body then
                releases, err = parseReleases(body)
            end
            if not releases then
                NotifyUtil.error(T(_("Looking up Kindle Fetch's versions failed: %1"), err))
                return
            end
            show(releases)
        end)
    end)
end

-- remove the version from before the last update, which updating with v0.8 or v0.9 kept beside the plugin to go back to
function PluginUpdater.removeKeptVersion()
    for __, suffix in ipairs({ ".previous", ".swap" }) do
        local kept = PathUtil.getPluginPath() .. suffix
        if lfs.symlinkattributes(kept, "mode") then
            LogUtil.info("removing", kept .. ", which was kept to go back to")
            removeCopy(kept)
        end
    end
end

return PluginUpdater
