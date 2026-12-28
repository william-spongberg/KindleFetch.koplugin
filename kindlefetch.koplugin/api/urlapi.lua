local NetworkMgr = require("ui/network/manager")
local HttpUtil = require("util.httputil")
local CurlUtil = require("util.curlutil")
local UrlCache = require("cache.urlcache")
local LogUtil = require("util.logutil")
local StringUtil = require("util.stringutil")
local Errors = require("util.errors")
local JSON = require("json")
local T = require("ffi/util").template
local _ = require("gettext")

local UrlApi = {}

-- when neither the mirrors nor the sites they're looked up on answer at all, as when the device isn't online
UrlApi.NO_CONNECTION_ERROR = Errors.NO_CONNECTION

-- what Open Slum, a monitor of shadow libraries' sites, last found of each, asked first as it's kept up to date
local SLUM_URL = "https://open-slum.org/status.json"
local LIBGEN_URL = "https://en.wikipedia.org/wiki/Library_Genesis"
local ZLIB_URL = "https://en.wikipedia.org/wiki/Z-Library"
-- Z-Library's addresses listed when this was written (see ZLIB)
local ZLIB_FALLBACK_URLS = {
    "https://z-lib.sk",
    "https://z-lib.gl",
    "https://z-library.sk",
    "https://z-lib.gd",
    "https://1lib.sk",
    "https://library-access.sk",
    "https://go-to-library.sk",
}

-- the pages Library Genesis' mirrors are looked up on, in turn, e.g. to test connecting to them (see Diagnostics)
UrlApi.LIBGEN_PAGES = { SLUM_URL, LIBGEN_URL }

-- the urls in each of the lists, in turn, leaving out any already listed, in a new list
local function joined(...)
    local urls, seen = {}, {}
    for __, list in ipairs({ ... }) do
        for __, url in ipairs(list) do
            if not seen[url] then
                seen[url] = true
                table.insert(urls, url)
            end
        end
    end
    return urls
end

local function parseLibgenUrls(html)
    local urls = {}
    -- only the names of sites, as anyone can edit the page: not a name followed by a path, or anything else
    for domain in html:gmatch("<li>%s*(libgen%.[%w%.%-]+)%s*</li>") do
        table.insert(urls, "https://" .. domain)
    end
    return urls
end

-- what Z-Library names its sites, which it keeps as it moves between endings, e.g. z-lib.sk and z-lib.gl
local ZLIB_NAMES = { ["z-lib"] = true, ["z-library"] = true, ["1lib"] = true, ["singlelogin"] = true }

-- whether a site has one of those names, not just part of one, e.g. free-z-lib.sk, as anyone can edit Wikipedia and
-- logging in sends it the password
local function isZlibName(domain)
    return ZLIB_NAMES[domain:match("^([%w%-]+)%.%a+$")]
end

-- Z-Library's web addresses from the infobox's website row, not those on Tor or I2P, and only sites, not pages on them,
-- after those known when this was written, so the password only goes to one anyone could have added if those are gone
local function parseZlibUrls(html)
    local row = html:match('class="infobox%-label"[^>]*>%s*Website%s*</th>(.-)</tr>') or ""
    local listed = {}
    for domain in row:gmatch('href="https://([%w%.%-]+)/?"') do
        domain = domain:lower()
        if isZlibName(domain) then
            table.insert(listed, "https://" .. domain)
        end
    end
    return #listed > 0 and joined(ZLIB_FALLBACK_URLS, listed) or listed
end

-- a parser of the sites Open Slum lists for one library, by its id, those with Z-Library's names first, as they're sent
-- the password, and those it found down last; only sites themselves, not pages on them, nor what's listed in a section,
-- as Anna's download servers are
local function slumParser(id)
    return function(body)
        local ok, data = pcall(JSON.decode, body)
        local sites = ok and type(data) == "table" and type(data.sites) == "table" and data.sites or {}
        local domains = {}
        for __, site in ipairs(sites) do
            if type(site) == "table" and site.id == id and type(site.domains) == "table" then
                domains = site.domains
            end
        end

        local named, others, down = {}, {}, {}
        for __, entry in ipairs(domains) do
            local domain = type(entry) == "table"
                and type(entry.url) == "string"
                and type(entry.section) ~= "string"
                and entry.url:match("^https://([%w%.%-]+)/?$")
            if domain then
                domain = domain:lower()
                local list = entry.status == "DOWN" and down or isZlibName(domain) and named or others
                table.insert(list, "https://" .. domain)
            end
        end
        return joined(named, others, down)
    end
end

-- the sites whose mirrors are looked up: their name, the key those found are cached under, the pages they're looked up
-- on, in turn, with what reads them, and those listed when this was written, for when no page lists any, so searching
-- needn't wait for an update
local LIBGEN = {
    name = "Library Genesis",
    key = "libgen",
    pages = {
        { SLUM_URL, slumParser("libgen") },
        { LIBGEN_URL, parseLibgenUrls },
    },
    fallback = {
        "https://libgen.vg",
        "https://libgen.la",
        "https://libgen.bz",
        "https://libgen.gl",
        "https://libgen.li",
    },
}
local ZLIB = {
    name = "Z-Library",
    key = "zlib",
    pages = {
        { SLUM_URL, slumParser("zlibrary") },
        { ZLIB_URL, parseZlibUrls },
    },
    fallback = ZLIB_FALLBACK_URLS,
}

-- how long a mirror that didn't answer is tried after the others for (see restUrl), even once they're looked up again
local REST_TIME = 60 * 60
-- when each mirror that didn't answer last didn't, this session
local failed_at = {}

-- urls, with those that didn't answer in the last while (see restUrl) after the others, in a new list
local function restedLast(urls)
    local now = os.time()
    local ready, resting = {}, {}
    for __, url in ipairs(urls) do
        local failed = failed_at[url]
        -- (or since the clock was put back)
        local is_resting = failed and failed <= now and now - failed < REST_TIME
        table.insert(is_resting and resting or ready, url)
    end
    return joined(ready, resting)
end

-- the urls listed on a page, else nil, why, and whether the page answered at all
local function lookUp(url, parse)
    LogUtil.info("looking up mirrors on", LogUtil.site(url))
    local html, err, status = HttpUtil.getBody(url)
    if not html then
        if err ~= HttpUtil.CANCELLED then
            LogUtil.warn("could not look up mirrors on", url, "error:", err)
        end
        return nil, err, status ~= nil
    end

    local urls = parse(html)
    if #urls > 0 then
        LogUtil.info("found mirrors on", LogUtil.site(url) .. ":", table.concat(urls, ", "))
        return urls
    end

    LogUtil.warn("found no mirrors on", url, "(HTTP", tostring(status) .. ",", #html, "bytes):", LogUtil.excerpt(html))
    return nil, _("no mirrors listed"), true
end

-- a site's urls without looking them up: those found before, however long ago, else those listed when this was written
local function knownUrls(site)
    local known = UrlCache:peek(site.key)
    return joined(type(known) == "table" and #known > 0 and known or site.fallback)
end

-- a site's urls, cached or looked up again on refresh, resting ones last (see restUrl); if no page lists any, those
-- known, then the rest of its fallback, as when none can be reached, unless they just failed: then nil and why
local function getUrls(site, refresh)
    local urls = not refresh and UrlCache:get(site.key)
    if urls then
        return restedLast(urls)
    end

    -- this takes a while, especially on the first search, so say what's happening, where what's waiting can
    HttpUtil.sayStatus(T(_("Looking up %1 mirrors..."), site.name))
    local err
    local answered = false
    for __, page in ipairs(site.pages) do
        local page_answered
        urls, err, page_answered = lookUp(page[1], page[2])
        answered = answered or page_answered
        if urls or err == HttpUtil.CANCELLED then
            break
        end
    end
    HttpUtil.sayStatus(nil)

    if not urls then
        if err == HttpUtil.CANCELLED or (refresh and not answered) then
            return nil, err
        end
        LogUtil.warn("using the mirrors known, as no page", answered and "listed any:" or "could be reached:", err)
        urls = joined(knownUrls(site), site.fallback)
    end
    -- (those known too, rather than asking again for every page searched)
    UrlCache:set(urls, site.key)
    return restedLast(urls)
end

-- why the mirrors couldn't be looked up: no connection if the pages can't be reached, or that the network may be
-- blocking them if they can't be found on it, else e.g. a wrong clock
function UrlApi.explainLookupFailure(err)
    if err == HttpUtil.CANCELLED then
        return err
    end
    if err == HttpUtil.UNRESOLVED and NetworkMgr:isConnected() then
        return Errors.unansweredAs(Errors.SITES_UNFOUND, err)
    end
    if err == nil or CurlUtil.isUnreachable(err) then
        return Errors.NO_CONNECTION
    end
    if CurlUtil.isCertificateFailure(err) then
        return T(_("the sites the mirrors are looked up on couldn't be connected to securely (%1)"), err)
    elseif CurlUtil.isTlsFailure(err) then
        return T(
            _(
                "the sites the mirrors are looked up on couldn't be connected to securely (%1): check the "
                    .. "device's date and time"
            ),
            err
        )
    end
    local message = T(_("the mirrors couldn't be looked up (%1)"), err)
    -- (rather than a page having answered with something else)
    return Errors.fixOf(err) == "proxy" and Errors.unansweredAs(message, err) or message
end

-- try a mirror that didn't answer after the others for a while, not drop it, as it may only have been down a moment
local function restUrl(site, url)
    failed_at[url] = os.time()
    UrlCache:moveValueToBack(url, site.key)
end

-- Library Genesis' mirrors, looked up again when refresh is set, or nil and why they couldn't be (see getUrls)
function UrlApi:getLibgenUrls(refresh)
    return getUrls(LIBGEN, refresh)
end

-- Library Genesis' mirrors without looking them up (see knownUrls), e.g. to test connecting to them (see Diagnostics)
function UrlApi:peekLibgenUrls()
    return knownUrls(LIBGEN)
end

-- try this mirror first from now on, as it has just answered, when the ones before it may have been too busy
function UrlApi:preferLibgenUrl(url)
    UrlCache:moveValueToFront(url, LIBGEN.key)
end

function UrlApi:deleteLibgenUrl(url)
    LogUtil.info("dropping mirror", LogUtil.site(url), "as it failed")
    UrlCache:deleteValueFromKey(url, LIBGEN.key)
end

function UrlApi:restLibgenUrl(url)
    LogUtil.info("trying mirror", LogUtil.site(url), "after the others for a while, as it didn't answer")
    restUrl(LIBGEN, url)
end

-- the same for the mirror a link is on, once the file at it couldn't be downloaded, though its pages answer
function UrlApi:restLibgenLink(link)
    for __, url in ipairs(self:peekLibgenUrls()) do
        if link:sub(1, #url + 1) == url .. "/" then
            LogUtil.info("trying mirror", LogUtil.site(url), "after the others for a while, as its file failed")
            restUrl(LIBGEN, url)
            return
        end
    end
end

-- the same for Z-Library's addresses, which it moves between as they're taken down
function UrlApi:getZlibUrls(refresh)
    return getUrls(ZLIB, refresh)
end

function UrlApi:peekZlibUrls()
    return knownUrls(ZLIB)
end

function UrlApi:preferZlibUrl(url)
    UrlCache:moveValueToFront(url, ZLIB.key)
end

function UrlApi:deleteZlibUrl(url)
    LogUtil.info("dropping Z-Library's address", LogUtil.site(url), "as it failed")
    UrlCache:deleteValueFromKey(url, ZLIB.key)
end

function UrlApi:restZlibUrl(url)
    LogUtil.info("trying Z-Library's address", LogUtil.site(url), "after the others for a while, as it didn't answer")
    restUrl(ZLIB, url)
end

-- the name a web address's site goes by at any of its addresses, e.g. "libgen" for libgen.li and "archive" for
-- www.archive.org
local function siteName(url)
    local host = (StringUtil.siteOf(url) or ""):match("://(.*):%d+$") or ""
    return isZlibName(host) and "z-lib" or host:match("([^.]+)%.%a[^.]*$") or host
end

-- what a page asking to log into the Wi-Fi has, or goes on to one with, which an error page hasn't
local LOGIN_SIGNS = { "<form", "<input", "<button", "http%-equiv=[\"']?refresh", "location%.", "log ?in", "wi%-?fi" }

-- whether what answered for url isn't its site, as when Wi-Fi sends its own page for every site until it's logged into:
-- redirected to another (not another of its addresses), or a page asking for something that doesn't name the site
function UrlApi.isAnotherSites(url, body, status, final_url)
    -- (511 is for just this)
    if status == 511 or final_url and siteName(final_url) ~= siteName(url) then
        return true
    end
    -- KOReader's own HTTP doesn't follow a redirect from a secure site to one that isn't, nor say where it was to
    if status and status >= 300 then
        return status < 400
    end
    local page = body and body:lower() or ""
    if not page:find("<html", 1, true) or page:find(siteName(url), 1, true) then
        return false
    end
    for __, sign in ipairs(LOGIN_SIGNS) do
        if page:find(sign) then
            return true
        end
    end
    return false
end

return UrlApi
