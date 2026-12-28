-- answers for the sites, with what a test says each does (see standin.py), so it needs no internet, and none are asked

local ffi = require("ffi")
local Event = require("ui/event")
local JSON = require("json")
local MD5 = require("ffi/MD5")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local socket = require("socket")
local CurlVersion = require("util.curlversion")
local KoreaderHttp = require("util.koreaderhttp")
local Settings = require("settings.settings")
local fixtures = require("fixtures")
local H = require("helpers")

local StandIn = {}

local folder = H.work_dir .. "/standin"
-- the options curl has for every site
local curl_options_path = folder .. "/.curlrc"
local https_port, http_port
-- what the sites answer with, how many tests there have been, and whether Wi-Fi is on
local rules, tests_begun, is_wifi_on = {}, 0, true

-- the settings put back as they were after each test
local SETTINGS = {
    "SearchSources",
    "RecentSearches",
    "PreferredLanguages",
    "PreferredFileTypes",
    "PreferredBookTypes",
    "SearchCacheExpiryDays",
    "MirrorCacheExpiryDays",
    "EncryptedDns",
    "DownloadDir",
    "Libraries",
    "ZlibAccount",
    "ZlibEmail",
}
-- them, and what else is changed for each test, by its name in what has it
local settings_before, curl_options
local tcp = getmetatable(socket.tcp()).__index
local originals = {
    [tcp] = { connect = tcp.connect },
    [KoreaderHttp] = { AUTHORITIES = KoreaderHttp.AUTHORITIES },
    [CurlVersion] = { canFetch = CurlVersion.canFetch },
    [NetworkMgr] = {
        isWifiOn = NetworkMgr.isWifiOn,
        isConnected = NetworkMgr.isConnected,
        turnOnWifi = NetworkMgr.turnOnWifi,
    },
}

-- change a file read by the stand-in or curl, neither ever finding it half written
local function replaceFile(path, content)
    H.writeFile(path .. ".new", content)
    os.rename(path .. ".new", path)
end

-- have the sites answer with the rules from here on
local function writeRules()
    replaceFile(folder .. "/rules.json", #rules > 0 and JSON.encode(rules) or "[]")
end

-- answer for every site from here on, with nothing served at first
local function start()
    https_port, http_port = H.readFile(folder .. "/ports"):match("(%d+) (%d+)")
    rules = {}
    writeRules()
    H.writeFile(folder .. "/requests.jsonl", "")
    tests_begun = tests_begun + 1
    -- where Library Genesis is, elsewhere for each test, as a mirror that fails is asked last for the next hour
    StandIn.LIBGEN = "https://mirror" .. tests_begun .. ".libgen.test"

    settings_before = {}
    for _, setting in ipairs(SETTINGS) do
        settings_before[setting] = Settings["get" .. setting](Settings)
    end

    -- curl is told by its own options, and KOReader's HTTP as it connects
    curl_options = H.readFile(curl_options_path)
    ffi.C.setenv("CURL_HOME", folder, 1)
    KoreaderHttp.AUTHORITIES = { folder .. "/ca.pem", unpack(KoreaderHttp.AUTHORITIES) }
    function tcp:connect(_, port)
        return originals[tcp].connect(self, "127.0.0.1", tonumber(port) == 443 and https_port or http_port)
    end

    -- (as not every KOReader for a computer has Wi-Fi to turn off)
    is_wifi_on = true
    function NetworkMgr:isWifiOn()
        return is_wifi_on
    end
    NetworkMgr.isConnected = NetworkMgr.isWifiOn
    function NetworkMgr:turnOnWifi(on_done)
        is_wifi_on = true
        on_done()
    end
end

-- undo what start and the test did
local function stop()
    for owner, fields in pairs(originals) do
        for name, original in pairs(fields) do
            owner[name] = original
        end
    end

    for _, setting in ipairs(SETTINGS) do
        Settings["set" .. setting](Settings, settings_before[setting])
    end
    -- (not loaded where a test has damaged Kindle Fetch, see offline_updates_e2e.lua)
    local Libraries, Downloader = package.loaded["api.libraries"], package.loaded["api.downloader"]
    if Libraries and Downloader then
        Libraries.register()
        Downloader:cancelAllDownloads()
        Downloader.finished_downloads = {}
    end
    os.execute("rm -rf '" .. H.books_dir .. "'/*")

    replaceFile(curl_options_path, curl_options)
    ffi.C.setenv("CURL_HOME", "", 1)
end

-- describe tests where the stand-in answers for every site, closing what each leaves open, and putting back the
-- settings and books there were
function StandIn.describe(name, tests)
    describe("Offline, " .. name, function()
        -- (see run.sh)
        if not lfs.attributes(folder .. "/ports") then
            pending("needs Python 3 and OpenSSL")
            return
        end
        before_each(start)
        after_each(H.closeAll)
        after_each(stop)
        tests()
    end)
end

-- have url (without what's after its ?, and with * for any host or path) answer with a page, or as a table says:
--   body, file       what it sends: text, or a file's content
--   status, headers  200 and none unless given
--   containing       only for requests with this in what's after the ?, or in the form posted
--   delay            seconds before it answers
--   rate             bytes it sends a second, until something else is served in its place
--   stop_after       bytes it hangs up after
--   claims           how many bytes it says it's sending, whatever it does
--   silent           hang up without an answer
--   login            "username:password" it answers only to, asked for the Basic way, or the Digest way with digest
-- the last to match a request answers it
function StandIn.serve(url, answer)
    local rule = type(answer) == "table" and answer or { body = answer }
    rule.host, rule.path = url:match("^https?://([^/]+)(.*)$")
    rule.path = rule.path == "" and "/" or rule.path
    table.insert(rules, 1, rule)
    writeRules()
end

-- the ports it answers https and http on, for asking it at 127.0.0.1 as a computer on the local network
function StandIn.ports()
    return https_port, http_port
end

-- the requests made so far of url, or of anything on its site where it has no path, oldest first: each one's method,
-- scheme (http or https), query, form and headers
function StandIn.requests(url)
    local host, path = url:match("^https?://([^/]+)(.*)$")
    local requests = {}
    for line in H.readFile(folder .. "/requests.jsonl"):gmatch("[^\n]+") do
        local request = JSON.decode(line)
        if request.host == host and (path == "" or request.path == path) then
            table.insert(requests, request)
        end
    end
    return requests
end

-- have KOReader's own HTTP ask for everything, as where there's no curl
function StandIn.withoutCurl()
    function CurlVersion.canFetch()
        return false
    end
end

-- have the network find none of these hosts, or none at all where none are given, as when it blocks them
function StandIn.blockHosts(...)
    local options = curl_options
    for _, host in ipairs(select("#", ...) > 0 and { ... } or { "" }) do
        -- (as what isn't a name, so that nothing is asked for it)
        options = string.format('connect-to = "%s::a..b:"\n%s', host, options)
    end
    replaceFile(curl_options_path, options)
end
function StandIn.unblockHosts()
    replaceFile(curl_options_path, curl_options)
end

-- turn Wi-Fi on or off, which KOReader is told of, unless quietly, as not every device does
function StandIn.setWifi(is_on, quietly)
    is_wifi_on = is_on
    if not quietly then
        UIManager:broadcastEvent(Event:new(is_on and "NetworkConnected" or "NetworkDisconnected"))
    end
end

-- have Open Slum list these sites for each library, by its id there, e.g. { libgen = { "libgen.vg" } }
function StandIn.listSites(libraries)
    StandIn.serve("https://open-slum.org/status.json", fixtures.slumStatus(libraries))
end

-- an epub KOReader can open, with as many paragraphs as given, returning its path and md5
local function makeEpub(title, author, paragraphs)
    local path = folder .. "/" .. title:gsub("%W", "") .. ".epub"
    local text = {}
    -- (not repeating itself, so it isn't compressed to nothing)
    for i = 1, paragraphs do
        table.insert(text, string.format("<p>%s, paragraph %d: %s</p>", title, i, tostring(i * 7919):rep(9)))
    end
    local epub = require("ffi/archiver").Writer:new()
    assert(epub:open(path, "zip"))
    epub:setZipCompression("store")
    epub:addFileFromMemory("mimetype", "application/epub+zip")
    epub:addFileFromMemory(
        "META-INF/container.xml",
        '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            .. '<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles>'
            .. "</container>"
    )
    epub:addFileFromMemory(
        "book.opf",
        '<?xml version="1.0"?><package version="2.0" xmlns="http://www.idpf.org/2007/opf" unique-identifier="id">'
            .. '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>'
            .. title
            .. "</dc:title><dc:creator>"
            .. author
            .. '</dc:creator><dc:language>en</dc:language><dc:identifier id="id">e2e</dc:identifier></metadata>'
            .. '<manifest><item id="text" href="text.xhtml" media-type="application/xhtml+xml"/></manifest>'
            .. '<spine><itemref idref="text"/></spine></package>'
    )
    epub:addFileFromMemory(
        "text.xhtml",
        '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>'
            .. title
            .. "</title></head><body>"
            .. table.concat(text)
            .. "</body></html>"
    )
    epub:close()
    return path, MD5.sumFile(path)
end

-- a book for Library Genesis to list, by Frank Herbert in English unless changes says otherwise, with the path and md5
-- of its epub, which has a few paragraphs, unless changes says how many
function StandIn.book(title, changes)
    local book = {
        title = title,
        authors = "Frank Herbert",
        language = "English",
        file_type = "epub",
        file_size = "1 MB",
        paragraphs = 20,
    }
    for name, value in pairs(changes or {}) do
        book[name] = value
    end
    book.path, book.md5 = makeEpub(title, book.authors, book.paragraphs)
    return book
end

-- have Library Genesis find the books (see book) for any search, and send the epub of each, unless serve says otherwise
function StandIn.serveLibgen(...)
    StandIn.listSites({ libgen = { (StandIn.LIBGEN:gsub("^https://", "")) } })
    for _, book in ipairs({ ... }) do
        StandIn.serve(StandIn.LIBGEN .. "/ads.php", { containing = book.md5, body = fixtures.libgenAds(book.md5) })
        StandIn.serve(StandIn.LIBGEN .. "/get.php", { containing = book.md5, file = book.path })
    end
    StandIn.serve(StandIn.LIBGEN .. "/index.php", fixtures.libgenResults({ ... }))
end

return StandIn
