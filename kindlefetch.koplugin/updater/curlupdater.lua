local Device = require("device")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local Dialogs = require("ui.dialogs")
local CurlVersion = require("util.curlversion")
local FileUtil = require("util.fileutil")
local HttpUtil = require("util.httputil")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local VersionUtil = require("util.versionutil")
local PathUtil = require("util.pathutil")
local ShellUtil = require("util.shellutil")
local KindleFetchSettings = require("settings.settings")
local sha2 = require("ffi/sha2")
local T = require("ffi/util").template
local _ = require("gettext")

-- constants
local MIN_VERSION = CurlVersion.MIN_VERSION
local DOWNLOAD_URL = "https://github.com/moparisthebest/static-curl/releases/download/v" .. MIN_VERSION .. "/curl-armhf"
-- the Kindle's curl, its backup (see the README), and the new one, which replaces it only once it's all there and runs
local SYSTEM_CURL = "/usr/bin/curl"
local BACKUP_CURL = "/usr/bin/curl.system.bak"
local NEW_CURL = "/usr/bin/curl.new"

local CurlUpdater = {
    -- the SHA-256 of that release's curl-armhf, so nothing else is installed, to change with CurlVersion.MIN_VERSION
    SHA256 = "e34d59a37903cdfc1d7807ae3b8659f708d1f44eff68790f716d33e257b101b7",
}

-- the SHA-256 of the file at path, or nil if it can't be read
local function sha256(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local content = f:read("*a")
    f:close()
    return sha2.sha256(content)
end

-- download the new curl to path, saying so as it holds KOReader up: true, or nil and why not
local function download(path)
    LogUtil.debug("downloading static curl", DOWNLOAD_URL)
    local message = InfoMessage:new {
        text = T(_("Downloading curl %1..."), MIN_VERSION),
    }
    UIManager:show(message)
    UIManager:forceRePaint()
    -- (with KOReader's HTTP, as the Kindle's curl can be too old for GitHub, #57)
    local ok, err = HttpUtil.downloadFile(DOWNLOAD_URL, path, true)
    -- it's run as root once installed, so only the build that was released, not anything sent in its place
    if ok and sha256(path) ~= CurlUpdater.SHA256 then
        ok, err = nil, T(_("what downloaded isn't the curl %1 that was released"), MIN_VERSION)
    end
    UIManager:close(message)
    if not ok then
        LogUtil.warn("could not download static curl from", DOWNLOAD_URL, "error:", err)
        return nil, T(_("curl couldn't be downloaded (%1)"), err)
    end
    return true
end

-- keep the Kindle's own curl, unless it was kept before: true, or nil and why not
local function backUp()
    if FileUtil.isValidFile(BACKUP_CURL) then
        return true
    end
    -- copied whole before it's kept, as a backup cut short by the storage filling up was taken to be the Kindle's curl
    local copy = BACKUP_CURL .. ".new"
    local ok, err =
        ShellUtil.run("back up the Kindle's own curl", "cp %s %s && mv %s %s", SYSTEM_CURL, copy, copy, BACKUP_CURL)
    if not ok then
        ShellUtil.run("remove the backup cut short", "rm -f %s", copy)
        return nil, T(_("the Kindle's own curl couldn't be backed up (%1)"), err)
    end
    return true
end

-- put the curl at curl_path in the old one's place: true, or nil and why not, leaving the old one
local function replace(curl_path)
    -- next to the old one until it's all there and runs: copying over it cut it short when the storage filled up
    local ok, err = ShellUtil.run("copy the new curl into place", "cp %s %s", curl_path, NEW_CURL)
    if not ok then
        return nil, T(_("the new curl couldn't be copied into place (%1)"), err)
    end
    -- (carrying on where they can't be set, as whether it runs is what matters)
    ShellUtil.run("set the new curl's permissions", "chmod 755 %s", NEW_CURL)

    local said = ShellUtil.output(ShellUtil.quote(NEW_CURL) .. " --version 2>&1"):match("^[^\n]+")
    if not said or said:match("^curl%s+([%d%.]+)") ~= MIN_VERSION then
        LogUtil.warn("the new curl doesn't run on this Kindle, saying", said, "so keeping the old one")
        return nil, _("the new curl doesn't run on this Kindle, so the old one has been kept")
    end

    -- in one go, so there's always a curl there
    ok, err = ShellUtil.run("replace the old curl", "mv %s %s", NEW_CURL, SYSTEM_CURL)
    if not ok then
        return nil, T(_("the old curl couldn't be replaced (%1)"), err)
    end
    return true
end

-- install the curl at curl_path as https://github.com/justrals/KindleFetch/issues/40#issuecomment-4009774337 does, but
-- safely: true, or nil and why not
local function install(curl_path)
    local ok, err = ShellUtil.run("make the new curl executable", "chmod +x %s", curl_path)
    if not ok then
        return nil, T(_("the new curl couldn't be made executable (%1)"), err)
    end
    ok, err = ShellUtil.run("make the root file system writable", "mntroot rw")
    if not ok then
        return nil, T(_("the Kindle's system files couldn't be made writable (%1)"), err)
    end

    ok, err = backUp()
    if ok then
        ok, err = replace(curl_path)
        if not ok then
            ShellUtil.run("remove the new curl", "rm -f %s", NEW_CURL)
        end
    end

    -- whether or not it installed, a root file system left writable is only said in crash.log
    local remounted, remount_err = ShellUtil.run("make the root file system read-only again", "mntroot ro")
    if ok and not remounted then
        LogUtil.warn("installed static curl, but the root file system is still writable:", remount_err)
    end
    -- whichever is there now
    CurlVersion.forgetVersion()
    return ok, err
end

-- download and install static curl: true, or nil and why not
local function updateCurl()
    LogUtil.info("installing static curl " .. MIN_VERSION)
    local curl_path = PathUtil.getTmpPath() .. "/curl-armhf"
    local ok, err = download(curl_path)
    if ok then
        ok, err = install(curl_path)
    end
    FileUtil.removeFile(curl_path)
    if not ok then
        return nil, err
    end

    LogUtil.info("installed static curl " .. MIN_VERSION)
    -- ask again if it's ever out of date again, e.g. once a Kindle update puts the old one back
    KindleFetchSettings:setCurlUpdateDeclined(nil)
    return true
end

-- offer to update curl (unasked: it opens by itself, see SecondTap.showUnasked)
local function promptCurlUpdate(current_version, unasked)
    local message = T(
        _(
            "curl v%1 is installed.\nMinimum required: v%2\n\nUntil curl is updated, searches are slower and can't be "
                .. "called off, and books and their covers may not download.\n\nUpdate curl now?"
        ),
        current_version,
        MIN_VERSION
    )

    Dialogs.ask(_("Update curl?"), message, {
        {
            text = _("Cancel"),
            callback = function()
                LogUtil.info("curl update declined")
                -- so it isn't offered every day, only when asked to check, until there's a newer one
                KindleFetchSettings:setCurlUpdateDeclined(MIN_VERSION)
            end,
        },
        {
            text = _("Update"),
            callback = function()
                local ok, err = updateCurl()
                if ok then
                    NotifyUtil.info(T(_("Updated curl to v%1"), MIN_VERSION))
                else
                    NotifyUtil.error(T(_("Updating curl failed: %1"), err))
                end
            end,
        },
    }, unasked)
end

-- check curl is at least MIN_VERSION, offering to update it, once turned down only if asked to or there's a newer one
function CurlUpdater.checkVersion(user_requested)
    -- installing curl relies on mntroot, so is only possible on a Kindle
    if not Device:isKindle() then
        LogUtil.debug("not running on a kindle, skipping curl version check")
        return true
    end

    local current_version = CurlVersion.getVersion()
    if not VersionUtil.parseVersion(current_version) then
        LogUtil.warn("curl not found or its version could not be determined:", current_version)
        return false
    end
    LogUtil.info("curl is version", current_version, "and needs at least", MIN_VERSION)
    if CurlVersion.isAtLeast(MIN_VERSION) then
        return true
    end

    -- which older versions saved as true, rather than the version turned down, taken to be this one
    local declined = KindleFetchSettings:getCurlUpdateDeclined()
    if declined == true then
        declined = MIN_VERSION
        KindleFetchSettings:setCurlUpdateDeclined(declined)
    end
    if not user_requested and declined == MIN_VERSION then
        LogUtil.warn("curl", current_version, "is older than", MIN_VERSION .. ", but updating it was turned down")
        return false
    end

    LogUtil.warn("curl", current_version, "is older than", MIN_VERSION .. ", asking to update it")
    promptCurlUpdate(current_version, not user_requested)
end

return CurlUpdater
