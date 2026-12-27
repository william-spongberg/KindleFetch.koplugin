local Device = require("device")
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")
local TextViewer = require("ui/widget/textviewer")
local KindleFetchSettings = require("settings.settings")
local UrlApi = require("api.urlapi")
local ZlibAccount = require("api.zlibaccount")
local BackgroundTask = require("ui.backgroundtask")
local Connection = require("ui.connection")
local SecondTap = require("ui.secondtap")
local CurlVersion = require("util.curlversion")
local CurlUtil = require("util.curlutil")
local HttpUtil = require("util.httputil")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local StringUtil = require("util.stringutil")
local NotifyUtil = require("util.notifyutil")
local InstalledVersion = require("updater.installedversion")
local ProxyUtil = require("util.proxyutil")
local T = require("ffi/util").template
local _ = require("gettext")

-- what's known about Kindle Fetch, KOReader, the device and its connection, and what it logged, for whoever's helping
local Diagnostics = {}

-- the file it's saved as (see save), in KOReader's folder, to copy over USB without it showing up among the books
local REPORT_NAME = "kindlefetch-diagnostics.txt"
-- a book's entry in Project Gutenberg's catalogue, and Internet Archive's search for one book, to test connecting
local GUTENBERG_TEST_URL = "https://www.gutenberg.org/ebooks/1342.opds"
local ARCHIVE_TEST_URL =
    "https://archive.org/advancedsearch.php?q=identifier%3Aemma00aust&fl%5B%5D=identifier&rows=1&output=json"

-- which kind of device KOReader is on
local function deviceKind()
    return Device:isKindle() and "Kindle"
        or (Device.isKobo and Device:isKobo()) and "Kobo"
        or Device:isAndroid() and "Android"
        or Device:isSDL() and "computer"
        or "device"
end

-- the versions of Kindle Fetch, KOReader and curl, and the device, on a line, as logged when KOReader starts
function Diagnostics.summary()
    local ok, koreader_version = pcall(function()
        return require("version"):getCurrentRevision()
    end)
    return string.format(
        "Kindle Fetch %s%s on KOReader %s, %s %s, curl %s%s",
        InstalledVersion.running or "unknown",
        InstalledVersion.waiting() and " (" .. InstalledVersion.waiting() .. " once it restarts)" or "",
        ok and koreader_version or "unknown",
        deviceKind(),
        tostring(Device.model),
        CurlVersion.getVersion() or "not found",
        ProxyUtil.get() and ", through KOReader's HTTP proxy" or ""
    )
end

-- a line of the log, with the user's own libraries by name rather than address, as the report is made to be shared
local function withoutAddresses(line, libraries)
    for __, library in ipairs(libraries) do
        for __, url in ipairs({ library.url, library.search_url }) do
            local site = LogUtil.site(url)
            -- (with its port, or without, as curl's errors have it)
            for __, address in ipairs({ site, (site:gsub(":%d+$", "")) }) do
                line = line:gsub(address:gsub("%W", "%%%0"), (library.name:gsub("%%", "%%%%")))
            end
        end
    end
    return line
end

-- the last lines logged this session (see LogUtil.recent), as they can be shared
function Diagnostics.recentLog()
    local libraries = KindleFetchSettings:getLibraries()
    local lines = {}
    for i, line in ipairs(LogUtil.recent()) do
        lines[i] = withoutAddresses(line, libraries)
    end
    return lines
end

-- the report, with tested's results (see testConnection), in English for whoever helps, and no way into Z-Library
function Diagnostics.report(tested)
    local lines = { Diagnostics.summary() }
    local function add(label, value)
        table.insert(lines, label .. ": " .. tostring(value))
    end
    local function list(values)
        return #values > 0 and table.concat(values, ", ") or "none"
    end
    local function onOff(on)
        return on and "on" or "off"
    end

    add("Time", os.date("%Y-%m-%d %H:%M") .. " (secure connections fail when it's far off)")
    add("Wi-Fi", onOff(NetworkMgr:isWifiOn()) .. (NetworkMgr:isConnected() and ", connected" or ", not connected"))
    -- (not its address, which can have a password in it)
    add("HTTP proxy", onOff(ProxyUtil.get() ~= nil))
    add("Fetching with", CurlVersion.canFetch() and "curl" or "KOReader's own HTTP, as curl can't")
    local folder = KindleFetchSettings:getDownloadDir()
    local writable, err = FileUtil.checkWritableDir(folder)
    add("Download folder", folder .. (writable and "" or " (which can't be written to: " .. tostring(err) .. ")"))
    add("Library Genesis mirrors", list(UrlApi:peekLibgenUrls()))
    add(
        "Z-Library",
        (ZlibAccount:isLoggedIn() and "logged in" or "not logged in") .. ", at " .. list(UrlApi:peekZlibUrls())
    )
    -- by their names and kinds, rather than their addresses, and whether they're logged into, but never how
    local libraries = {}
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        table.insert(
            libraries,
            string.format(
                "%s (%s, %s%s)",
                library.name,
                library.kind,
                StringUtil.isLocalUrl(library.url) and "on the local network" or "on the internet",
                library.username ~= "" and ", logged into" or ""
            )
        )
    end
    add("Libraries", list(libraries))
    add("Languages", list(KindleFetchSettings:getPreferredLanguages()))
    add("File types", list(KindleFetchSettings:getPreferredFileTypes()))
    add("Book types", list(KindleFetchSettings:getPreferredBookTypes()))
    add(
        "Encrypted DNS",
        onOff(KindleFetchSettings:getEncryptedDns())
            .. (CurlVersion.canUseEncryptedDns() and "" or " (which curl can't do)")
    )
    -- (which it hides, even on tapping what's to be typed in, once it finds a keyboard connected)
    local hidden = Device:hasKeyboard() and not G_reader_settings:readSetting("virtual_keyboard_enabled")
    local why = " (KOReader finds a keyboard connected, see Settings → Device → Keyboard → Show virtual keyboard)"
    add("On-screen keyboard", onOff(not hidden) .. (hidden and why or ""))
    add("Covers", onOff(KindleFetchSettings:getShowBookCovers()))
    add("Update checks", onOff(KindleFetchSettings:getCheckForUpdates()))

    if tested then
        table.insert(lines, "")
        table.insert(lines, "Connection test:")
        for __, result in ipairs(tested) do
            table.insert(lines, "  " .. result)
        end
    end

    table.insert(lines, "")
    table.insert(lines, "Recent log, with what was searched for and downloaded lately:")
    for __, line in ipairs(Diagnostics.recentLog()) do
        table.insert(lines, line)
    end
    return table.concat(lines, "\n")
end

-- save the report's text to a file (see REPORT_NAME), saying where
function Diagnostics.save(text)
    -- (from the top, as e-readers have it as "." otherwise)
    local path = DataStorage:getFullDataDir() .. "/" .. REPORT_NAME
    local ok, err = FileUtil.writeFile(path, text)
    if not ok then
        LogUtil.warn("could not save the diagnostics to", path, "as", err)
        NotifyUtil.error(T(_("The diagnostics couldn't be saved: %1"), err))
        return
    end
    LogUtil.info("saved the diagnostics to", path)
    NotifyUtil.info(T(_("Saved to %1"), path))
end

-- show the report (see report), to copy or save, or test the connection from
function Diagnostics.show(tested)
    local text = Diagnostics.report(tested)
    local viewer
    viewer = TextViewer:new {
        title = _("Kindle Fetch diagnostics"),
        text = text,
        text_type = "code",
        -- with KOReader's own buttons (Find and Close, and ones to go to its top and bottom) after these
        add_default_buttons = true,
        buttons_table = {
            {
                {
                    text = _("Test connection"),
                    callback = function()
                        UIManager:close(viewer)
                        Diagnostics.testConnection()
                    end,
                },
                {
                    text = _("Copy"),
                    callback = function()
                        Device.input.setClipboardText(text)
                        NotifyUtil.info(_("Copied"))
                    end,
                },
                {
                    text = _("Save"),
                    callback = function()
                        Diagnostics.save(text)
                    end,
                },
            },
        },
    }
    SecondTap.show(viewer)
end

-- the sites to test, as { url, name, opts (see HttpUtil.getBody), library }: mirrors as they are (see UrlApi)
local function sitesToTest()
    local sites = {}
    local function add(url, name, opts)
        table.insert(sites, { url = url, name = name or LogUtil.site(url), opts = opts })
    end
    -- which none of the others can be found without
    if KindleFetchSettings:getEncryptedDns() and CurlVersion.canUseEncryptedDns() then
        add(CurlUtil.DOH_URL, "Encrypted DNS")
    end
    for __, url in ipairs(UrlApi.LIBGEN_PAGES) do
        add(url)
    end
    for __, url in ipairs(UrlApi:peekLibgenUrls()) do
        add(url .. "/")
    end
    add(ARCHIVE_TEST_URL)
    add(GUTENBERG_TEST_URL)
    -- its API, which needs no login for this, but redirects back for ever unless the cookie it sets is kept
    local zlib_urls = UrlApi:peekZlibUrls()
    for __, url in ipairs(zlib_urls) do
        add(url .. "/eapi/info/languages", nil, { cookies = "", trusted = zlib_urls })
    end
    -- and each library's catalogue, said by the library's name rather than its address
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        add(library.url, library.name)
        sites[#sites].library = true
    end
    return sites
end

-- how asking the site went, as a line of the report: whatever it answered with, it can be connected to; another says
-- something else answered for it (see UrlApi.isAnotherSites)
local function result(site, body, err, status, final_url, another)
    local http = status and string.format(" (HTTP %s)", tostring(status)) or ""
    if another then
        local other = final_url and LogUtil.site(final_url) or site.name
        local instead = other ~= site.name and "it was redirected to " .. other or "another page came instead"
        return string.format("%s didn't answer: %s%s", site.name, instead, http)
    elseif body or status then
        return string.format("%s answered%s", site.name, http)
    end
    return string.format("%s didn't answer: %s", site.name, tostring(err))
end

-- test each site (see sitesToTest) without holding KOReader up, then report how it went, or on Cancel how it did so far
local function testSites()
    local text = _("Testing the connection to the sites Kindle Fetch uses...")
    BackgroundTask.withMessage("testing the connection", text, function()
        local results = {}
        -- whether any site answered itself, and whether something else answered for any
        local itself, redirected = false, false
        local sites = sitesToTest()
        for index, site in ipairs(sites) do
            -- (as it can take minutes where nothing answers)
            HttpUtil.sayStatus(T(_("%1 (%2 of %3)"), site.name, index, #sites))
            local body, err, status, final_url = HttpUtil.getBody(site.url, site.opts)
            if err == HttpUtil.CANCELLED then
                LogUtil.info("the connection test was called off at", site.name)
                table.insert(results, "(called off at " .. site.name .. ")")
                break
            end
            -- (a library can be anywhere, have any page, and be on this network, so it says nothing about the Wi-Fi)
            local another = not site.library and UrlApi.isAnotherSites(site.url, body, status, final_url)
            table.insert(results, result(site, body, err, status, final_url, another))
            redirected = redirected or another
            itself = itself or status ~= nil and not another and not site.library
        end
        if redirected and not itself then
            table.insert(results, "The Wi-Fi may need logging into first, in a web browser")
        end
        return results
    end, function(results)
        LogUtil.info("tested the connection:", table.concat(results, "; "))
        Diagnostics.show(results)
    end)
end

-- test the connection (see testSites) once Wi-Fi is on, as every site would only say it can't be found
function Diagnostics.testConnection()
    Connection.run(testSites)
end

return Diagnostics
