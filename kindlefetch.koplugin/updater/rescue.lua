local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local Trapper = require("ui/trapper")
local http = require("socket.http")
local https = require("ssl.https")
local socket = require("socket")
local socketutil = require("socketutil")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

-- installs the latest release for SafeMode where the updater can't be loaded either, so with only KOReader's modules
local Rescue = {}

local PLUGIN_NAME = "kindlefetch.koplugin"
local REPO_URL = "https://github.com/william-spongberg/KindleFetch.koplugin"
local LATEST_URL = REPO_URL .. "/releases/latest/download/" .. PLUGIN_NAME .. ".zip"
-- the certificates KOReader comes with, from 2026.07 on, to check GitHub's against
local CERTIFICATES = "data/ca-bundle.crt"
local PLUGIN_PATH = debug.getinfo(1, "S").source:match("^@(.+)/updater/rescue%.lua$")

-- run cmd, its %s being each of the paths and addresses given, quoted: whether it worked
local function run(cmd, ...)
    local quoted = {}
    for __, value in ipairs({ ... }) do
        table.insert(quoted, "'" .. value:gsub("'", "'\\''") .. "'")
    end
    return os.execute(string.format("(" .. cmd .. ") >/dev/null 2>&1", unpack(quoted))) == 0
end

-- whether a certificate is for host, by a name it has, or one with * for the first part of it
local function isFor(certificate, host)
    local names = certificate and certificate:extensions()["2.5.29.17"]
    for __, name in ipairs(names and names.dNSName or {}) do
        name = name:lower()
        if name == host or name:sub(1, 2) == "*." and name:sub(2) == host:match("%..+$") then
            return true
        end
    end
    return false
end

-- a connection for KOReader's HTTP which checks who answers, as its own don't
local function checkedConnection()
    local connection = https.tcp({ verify = "peer", cafile = CERTIFICATES })()
    local connect = connection.connect
    function connection:connect(host, port)
        connect(self, host, port)
        return socket.try(isFor(self.sock:getpeercertificate(), host:lower()), "the certificate isn't for " .. host)
    end
    return connection
end

-- download url to path with KOReader's HTTP: whether it did, and its status or what went wrong. It follows redirects
-- itself, only to https, as KOReader's HTTP forgets to check who answers after one
local function request(url, path, redirects)
    local ok, status, headers = http.request {
        url = url,
        sink = socketutil.file_sink(io.open(path, "wb")),
        create = checkedConnection,
        redirect = false,
    }
    local location = ok and headers.location
    if location and location:find("^https://") and redirects > 0 then
        return request(location, path, redirects - 1)
    end
    return ok and status == 200, status
end

-- download the latest release to path, only from GitHub itself, as it's run once installed: true, or nil and why not
local function download(path)
    if http.PROXY then
        return nil, _("it can't be downloaded through a proxy")
    end
    -- curl checks who answers by itself, but there may be none, or one too old to connect
    if run("curl -sfL --proto =https --connect-timeout 15 --max-time 120 -o %s %s", path, LATEST_URL) then
        return true
    end
    socketutil:set_timeout(15, 120)
    local ok, status = request(LATEST_URL, path, 5)
    socketutil:reset_timeout()
    if not ok then
        return nil, T(_("it couldn't be downloaded (%1)"), tostring(status))
    end
    return true
end

-- unzip the release at path into folder, only its files, as a link could lead out of it: whether it worked
local function unzip(path, folder)
    local has_archiver, Archiver = pcall(require, "ffi/archiver")
    if not has_archiver then
        return run('unzip -q -o %s -d %s && test -z "$(find %s -type l)"', path, folder, folder)
    end
    local archive = Archiver.Reader:new()
    if not archive:open(path) then
        return false
    end
    for entry in archive:iterate() do
        if entry.mode == "file" and not archive:extractToPath(entry.path, folder .. "/" .. entry.path) then
            return false
        end
    end
    return not archive.err
end

-- put the latest release in folder, written out to storage: true, or nil and why not
local function fetch(folder)
    local zip = folder .. "/release.zip"
    if not run("rm -rf %s && mkdir %s", folder, folder) then
        return nil, _("there's no room for it, or KOReader's plugins can't be changed")
    end
    local ok, err = download(zip)
    if not ok then
        return nil, err
    end
    if not (unzip(zip, folder) and run("test -s %s && sync", folder .. "/" .. PLUGIN_NAME .. "/main.lua")) then
        return nil, _("it couldn't be unzipped")
    end
    return true
end

-- put the version in folder in the plugin's place, or the old one back: true, or nil and why not
local function replace(folder)
    local backup = PLUGIN_PATH .. ".backup"
    run("rm -rf %s", backup)
    local ok, err = os.rename(PLUGIN_PATH, backup)
    if not ok then
        return nil, err
    end
    ok, err = os.rename(folder .. "/" .. PLUGIN_NAME, PLUGIN_PATH)
    if not ok then
        os.rename(backup, PLUGIN_PATH)
        return nil, err
    end
    run("sync; rm -rf %s", backup)
    return true
end

-- download and install the latest release, unless a tap calls it off, then ask to restart, or call failed with why not
function Rescue.install(failed)
    local folder = PLUGIN_PATH .. ".new"
    Trapper:wrap(function()
        local message = InfoMessage:new { text = _("Downloading the latest Kindle Fetch… (tap to cancel)") }
        UIManager:show(message)
        UIManager:forceRePaint()
        local finished, ok, err = Trapper:dismissableRunInSubprocess(function()
            return fetch(folder)
        end, message)
        UIManager:close(message)
        if ok then
            ok, err = replace(folder)
        end
        run("rm -rf %s", folder)
        if ok then
            UIManager:askForRestart(
                _("The latest Kindle Fetch is installed, which KOReader will use once it restarts.")
            )
        elseif finished then
            logger.err("KindleFetch:", "could not install the latest release:", err)
            failed(tostring(err))
        end
    end)
end

return Rescue
