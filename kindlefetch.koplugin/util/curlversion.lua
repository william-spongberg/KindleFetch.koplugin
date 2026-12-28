local Device = require("device")
local LogUtil = require("util.logutil")
local ShellUtil = require("util.shellutil")
local VersionUtil = require("util.versionutil")

-- which curl is installed, and what it can do: fetch pages (securely), ask for them compressed, use encrypted DNS
local CurlVersion = {}

-- the curl installed on Kindles, whose own is too old for Library Genesis: the latest static build, for security fixes
CurlVersion.MIN_VERSION = "8.21.0"

-- whether version, or none, is at least min_version
local function isAtLeast(version, min_version)
    local parsed = VersionUtil.parseVersion(version)
    return parsed ~= nil and VersionUtil.compareVersions(parsed, VersionUtil.parseVersion(min_version)) >= 0
end

-- the installed curl, looked at once a session as it means starting it: its version (nil if it isn't there) and what it
-- was built with, then whether it can_fetch pages (see canFetch) and has_stopped (see stopFetching)
local curl
local function installedCurl()
    if not curl then
        local output = ShellUtil.output("curl --version 2>/dev/null")
        -- "curl X.Y.Z (platform) ..."
        local description = output:match("^[^\n]*")
        local protocols = output:match("\nProtocols:%s*([^\n]*)")
        curl = {
            version = description:match("^curl%s+([%d%.]+)"),
            has_zlib = description:find("zlib", 1, true) ~= nil,
            -- the protocols it can use leave https out without it, where it says them
            has_tls = not protocols or (" " .. protocols .. " "):find(" https ", 1, true) ~= nil,
            has_stopped = false,
        }
    end
    return curl
end

-- the installed curl's version, e.g. "8.17.0", or nil if curl isn't there
function CurlVersion.getVersion()
    return installedCurl().version
end

-- whether the installed curl is at least min_version, e.g. "7.68.0", for options older ones would fail on
function CurlVersion.isAtLeast(min_version)
    return isAtLeast(CurlVersion.getVersion(), min_version)
end

-- whether curl can fetch web pages, worked out the first time it's asked
function CurlVersion.canFetch()
    local installed = installedCurl()
    if installed.can_fetch == nil then
        -- every site is https, which a curl built without TLS can't fetch at all; and on a Kindle, only once it has
        -- been updated, as the curl it comes with can't connect to Library Genesis
        installed.can_fetch = installed.has_tls
            and isAtLeast(installed.version, Device:isKindle() and CurlVersion.MIN_VERSION or "0")
        LogUtil.info(
            "fetching pages with",
            installed.can_fetch and "curl"
                or not installed.has_tls and "KOReader, as curl can't make secure connections,"
                or "KOReader, as curl is missing or too old,",
            installed.can_fetch and installed.has_zlib and "compressed" or "uncompressed"
        )
    end
    return installed.can_fetch
end

-- fetch pages with KOReader's own HTTP for the rest of the session, as curl has been found not to connect where it can
function CurlVersion.stopFetching(why)
    if CurlVersion.canFetch() then
        LogUtil.warn("fetching pages with KOReader from now on, as", why)
        local installed = installedCurl()
        installed.can_fetch, installed.has_stopped = false, true
    end
end

-- whether curl fetched pages until it was given up on (see stopFetching)
function CurlVersion.hasStopped()
    return installedCurl().has_stopped
end

-- whether curl can ask for pages compressed, which a curl built without zlib can't
function CurlVersion.canDecompress()
    return installedCurl().has_zlib
end

-- look curl up again when it's next needed, e.g. once a newer one has been installed
function CurlVersion.forgetVersion()
    curl = nil
end

-- whether this is a Kindle whose curl is older than the oldest known to connect to Library Genesis
function CurlVersion.isOutdated()
    return Device:isKindle() and CurlVersion.getVersion() ~= nil and not CurlVersion.isAtLeast(CurlVersion.MIN_VERSION)
end

-- whether curl can look sites' names up with DNS over HTTPS, which it can from 7.62.0 (see CurlUtil.applyEncryptedDns)
function CurlVersion.canUseEncryptedDns()
    return CurlVersion.canFetch() and CurlVersion.isAtLeast("7.62.0")
end

return CurlVersion
