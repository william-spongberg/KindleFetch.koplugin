local Device = require("device")
local UIManager = require("ui/uimanager")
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
local WaitingMessage = require("ui.waitingmessage")
local Dialogs = require("ui.dialogs")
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
local RELEASES_URL = "https://api.github.com/repos/" .. REPO_NAME .. "/releases"
local DOWNLOAD_URL = "https://github.com/" .. REPO_NAME .. "/releases/download/v%s/" .. PLUGIN_NAME .. ".zip"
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
    answer = ok and type(answer) == "table" and answer or {}
    if answer.tag_name or answer[1] then
        return answer
    end
    LogUtil.warn("could not read the releases from GitHub:", output:gsub("%s+", " "):sub(1, 300))
    local message = type(answer.message) == "string" and answer.message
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
        -- (each is null where it has none, which isn't a string once read)
        notes = release.body,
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
    return exit_code and CurlUtil.explainExitCode(exit_code, RELEASES_URL) or _("GitHub didn't answer")
end

-- download url to path in the background, as KOReader is in use, for at most max_time seconds, then call on_done with
-- true, or nil and why not, leaving nothing there; returns what stops it, after which on_done is called too
local function download(what, url, path, max_time, on_done)
    -- (which an earlier one may have left, when KOReader closed during it)
    FileUtil.removeFile(path)
    local request = Request.new(url)
    local headers_file = CurlUtil.createHeadersFile()
    local process
    local over = false
    local function finish(ok, err)
        if process and not over then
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

    local poll
    local function pollLater()
        Guard.scheduleIn(POLL_INTERVAL, what, poll, function(err)
            finish(nil, err)
        end)
    end
    local function start(transport)
        local pid, exit_file = transport.startDownload(request, path, {
            max_time = max_time,
            stall_time = Request.FILE_STALL_TIME,
            headers_file = headers_file,
        })
        if not pid then
            -- (which is then why not)
            LogUtil.warn("could not start", what .. ":", exit_file)
            finish(nil, exit_file)
            return
        end
        if not process then
            -- as KOReader can go into standby after a few seconds without a tap, which turns Wi-Fi off
            UIManager:preventStandby()
        end
        process = BackgroundProcess.new(pid, exit_file)
        pollLater()
    end

    local tried_instead = false
    function poll()
        local exit_code, running = process:poll()
        if running then
            pollLater()
            return
        end
        -- once with KOReader's own HTTP, where it's curl that doesn't work here
        local instead = exit_code ~= 0 and not tried_instead and HttpUtil.transportInstead(request, exit_code)
        if instead then
            tried_instead = true
            start(instead)
        elseif exit_code ~= 0 then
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

    -- (with KOReader's own HTTP where curl can't fetch, in a process of its own)
    start(HttpUtil.transport(request))
    return function()
        if process then
            process:kill()
        end
    end
end

-- look up the latest release in the background, as KOReader is in use, calling callback with GitHub's answer, or nil
-- and why there's none
local function fetchLatestRelease(callback)
    local url = RELEASES_URL .. "/latest"
    -- with KOReader's own HTTP where curl can't fetch (#57), which holds KOReader up (so only when asked to check)
    if not CurlVersion.canFetch() then
        callback(HttpUtil.getBody(url))
        return
    end

    local release_file = PathUtil.getTmpPath() .. "/latest_release.json"
    download("looking up the latest release", url, release_file, CHECK_MAX_TIME, function(ok, err)
        local answer = ok and FileUtil.readFile(release_file)
        FileUtil.removeFile(release_file)
        callback(answer, err)
    end)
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
    local ok, linked, err = true, false
    local has_archiver, Archiver = pcall(require, "ffi/archiver")
    if has_archiver and Archiver.Reader then
        local archive = Archiver.Reader:new()
        if not archive:open(zip_path) then
            return nil, T(_("it couldn't be opened (%1)"), tostring(archive.err))
        end
        for entry in archive:iterate() do
            if entry.mode == "link" then
                LogUtil.warn("not installing", zip_path .. ", as it has a link in it:", entry.path)
                linked = true
                break
            elseif not archive:extractToPath(entry.path, folder .. "/" .. entry.path) then
                ok = false
                break
            end
        end
        err = archive.err
        ok = ok and not err
        archive:close()
    else
        ok, err = ShellUtil.run("unzip the release", "unzip -q -o %s -d %s", zip_path, folder)
        -- (which unzip makes last)
        linked = ok and hasLink(folder)
    end

    if linked then
        return nil, _("it has links in it, which Kindle Fetch's releases don't")
    elseif not ok then
        return nil, T(_("it couldn't be unzipped (%1)"), tostring(err))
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

-- put the version in folder in the installed one's place, or that one back where it can't be: true, or nil and why not
local function replaceInstalled(folder)
    local plugin_path = PathUtil.getPluginPath()
    local backup = plugin_path .. ".backup"
    flush()
    removeCopy(backup)
    local ok, err = os.rename(plugin_path, backup)
    if not ok then
        return nil, T(_("the installed version couldn't be moved aside (%1)"), err)
    end
    ok, err = os.rename(folder, plugin_path)
    if not ok then
        local restored, restore_err = os.rename(backup, plugin_path)
        if restored then
            return nil, T(_("the new version couldn't be moved into place (%1)"), err)
        end
        -- which leaves Kindle Fetch out of KOReader's menu, so where it is is said
        LogUtil.err("could not put the installed version back from", backup .. ":", restore_err)
        return nil,
            T(
                _(
                    "the new version couldn't be moved into place (%1), and the installed version couldn't "
                        .. "be put back from %2"
                ),
                err,
                backup
            )
    end
    flush()
    ok, err = removeCopy(backup)
    if not ok then
        LogUtil.warn("could not remove the version before from", backup .. ":", err)
    end
    return true
end

-- install the release in the zip in place of the plugin: true, or nil and why not, leaving the installed version
local function installPluginRelease(zip_path, version_str)
    local plugin_path = PathUtil.getPluginPath()
    LogUtil.info("installing Kindle Fetch from", zip_path, "to", plugin_path)
    -- next to the plugin, to rename into place (only within a file system), removing any left by an unfinished install
    local staging = plugin_path .. ".new"
    FileUtil.removeDir(staging)
    lfs.mkdir(staging)

    local extracted = staging .. "/" .. PLUGIN_NAME
    local ok, err = extract(zip_path, staging)
    if ok and not FileUtil.isValidFile(extracted .. "/main.lua") then
        ok, err = nil, _("it has no Kindle Fetch in it")
    end
    if ok then
        -- the version, in case the release doesn't say, while still apart, so a failed write can't fail the install
        local written, write_err = FileUtil.writeFile(extracted .. "/version.txt", version_str)
        if not written then
            LogUtil.warn("could not write", extracted .. "/version.txt:", write_err)
        end
        ok, err = replaceInstalled(extracted)
    end
    -- what's left of the release, whether or not it installed
    FileUtil.removeDir(staging)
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

-- download version_str in the background, with a Cancel, and install it, then call on_installed, or say failed (with
-- why as its %1) where that goes wrong, neither once it's called off
local function install(version_str, failed, on_installed)
    if installing then
        LogUtil.info("already installing a version, so not", version_str)
        return
    end
    installing = true
    LogUtil.info("downloading KindleFetch", version_str)
    local message = WaitingMessage.new(T(_("Downloading Kindle Fetch v%1..."), version_str), true)
    UIManager:show(message)
    UIManager:forceRePaint()

    local tmp_path = PathUtil.getTmpPath()
    local zip_path = tmp_path .. "/" .. PLUGIN_NAME .. ".zip"
    local function onDownloaded(ok, err)
        installing = false
        if message.cancelled then
            LogUtil.info("stopped downloading KindleFetch", version_str, "when asked to")
            FileUtil.removeDir(tmp_path)
            return
        end
        WaitingMessage.close(message)
        if ok then
            NotifyUtil.info(T(_("Installing Kindle Fetch v%1..."), version_str))
            ok, err = installPluginRelease(zip_path, version_str)
            if not ok then
                LogUtil.warn("could not install KindleFetch", version_str .. ":", err)
            end
        else
            -- (which download has logged)
            err = T(_("it couldn't be downloaded (%1)"), err)
        end
        FileUtil.removeDir(tmp_path)
        if not ok then
            NotifyUtil.error(T(failed, err))
            return
        end
        LogUtil.info("installed KindleFetch", version_str)
        on_installed()
    end
    local url = string.format(DOWNLOAD_URL, version_str)
    local stopDownload = download("downloading the release", url, zip_path, Request.FILE_TIMEOUT, onDownloaded)

    -- (onDownloaded is called once it has stopped)
    local function stop()
        stopDownload()
        FileUtil.removeDir(tmp_path)
    end
    message.dismiss_callback = stop
    -- and as KOReader closes, as it would carry on without it
    message.onExit = stop
    message.onRestart = stop
end

-- ask whether to install a release, with its notes after text (see Dialogs.ask)
local function askToInstall(title, text, notes, buttons, unasked)
    notes = plainNotes(notes)
    if notes ~= "" then
        text = text .. "\n\n" .. notes
    end
    LogUtil.debug("asking:", text)
    Dialogs.ask(title, text, buttons, unasked)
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

local function promptPluginUpdate(installed_version, release, unasked)
    local version_str = release.version.str
    local function skip()
        LogUtil.info("Kindle Fetch update declined")
        -- so this release isn't offered again every day, only when asked to check
        KindleFetchSettings:setSkippedVersion(version_str)
        NotifyUtil.info(T(_("Kindle Fetch v%1 won't be offered again, unless you check for updates"), version_str))
    end
    local function update()
        install(version_str, _("Updating Kindle Fetch failed: %1"), function()
            -- KOReader loads plugins as it starts, so ask to restart, not a notification gone in seconds
            askToRestart(
                T(_("Kindle Fetch has updated to v%1, which KOReader will use once it restarts."), version_str)
            )
        end)
    end
    askToInstall(
        _("Update Kindle Fetch?"),
        T(_("Kindle Fetch v%1 is installed.\nNew version available: v%2"), installed_version, version_str),
        release.notes,
        { { text = _("Skip this version"), callback = skip }, { text = _("Update"), callback = update } },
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
    -- without a curl that can fetch, only when asked, as KOReader's own HTTP holds KOReader up (see fetchLatestRelease)
    if not user_requested and not CurlVersion.canFetch() then
        LogUtil.info("only looking up the latest release when asked to check, as curl can't look it up")
        return
    end
    -- where the last one is only waiting for KOReader to restart
    local waiting = InstalledVersion.waiting()
    if waiting then
        LogUtil.info("not checking for updates until KOReader restarts, for the one that's installed")
        if user_requested then
            askToRestart(installedText(waiting))
        end
        return
    end

    -- the one going on says how it went once it's over, when that's asked for meanwhile
    if checking then
        LogUtil.info("already checking for updates")
        checking.user_requested = checking.user_requested or user_requested
        return
    end
    local check = { user_requested = user_requested }
    checking = check

    local installed_version = VersionUtil.parseVersion(InstalledVersion.now())
    if not installed_version then
        LogUtil.warn("could not determine installed version, setting to 0.0.0")
        installed_version = VersionUtil.parseVersion("0.0.0")
    end

    fetchLatestRelease(function(answer, err)
        checking = nil
        local release
        if answer then
            release, err = parseUpdateInfo(answer)
        end
        if not release then
            LogUtil.warn("could not check for Kindle Fetch updates")
            if check.user_requested then
                NotifyUtil.error(T(_("Checking for updates failed: %1"), err or _("GitHub didn't answer")))
            end
            return
        end
        -- automatic checks wait a day from here
        KindleFetchSettings:setLastUpdateCheck(os.time())

        local version_str = release.version.str
        LogUtil.info("KindleFetch", installed_version.str, "is installed, and the latest release is", version_str)
        if VersionUtil.compareVersions(installed_version, release.version) >= 0 then
            if check.user_requested then
                NotifyUtil.info(_("Kindle Fetch is up to date"))
            end
            return
        end

        -- update available, but not offered again once turned down, unless asked to check
        if not check.user_requested and version_str == KindleFetchSettings:getSkippedVersion() then
            LogUtil.info("KindleFetch", version_str, "was turned down before, so not offering it again")
            return
        end

        -- (nor over the message saying a version chosen meanwhile is downloading)
        if installing then
            LogUtil.info("not offering to update KindleFetch, as a version is being installed")
            return
        end

        LogUtil.info("offering to update Kindle Fetch to", version_str)
        promptPluginUpdate(installed_version.str, release, not check.user_requested)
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
    local function installChosen()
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
    askToInstall(
        T(is_installed and _("Install Kindle Fetch v%1 again?") or _("Install Kindle Fetch v%1?"), version_str),
        text,
        release.notes,
        { { text = _("Cancel"), callback = function() end }, { text = _("Install"), callback = installChosen } }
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

    local installed = VersionUtil.parseVersion(InstalledVersion.now())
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
            -- (see FullScreenMenu.new for these two)
            is_popout = false,
            _sui_keep_homescreen = true,
            width = size.w,
            height = size.h,
        }
        UIManager:show(menu)
    end

    Connection.run(function()
        BackgroundTask.withMessage("looking up the releases", _("Looking up Kindle Fetch's versions..."), function()
            return HttpUtil.getBody(RELEASES_URL .. "?per_page=100")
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
