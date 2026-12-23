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

-- constants
-- what Open Slum, a monitor of shadow libraries' sites, last found of each, asked first as it's kept up to date
local SLUM_URL = "https://open-slum.org/status.json"
local LIBGEN_KEY = "libgen"
local LIBGEN_URL = "https://en.wikipedia.org/wiki/Library_Genesis"
-- the mirrors listed when this was written, for when neither site lists any, so searching needn't wait for an update
local FALLBACK_URLS = {
    "https://libgen.vg",
    "https://libgen.la",
    "https://libgen.bz",
    "https://libgen.gl",
    "https://libgen.li",
}
-- how long a mirror that didn't answer is tried after the others for (see restUrl), even once they're looked up again
local REST_TIME = 60 * 60
-- when each mirror that didn't answer last didn't, this session
local failed_at = {}
local ZLIB_KEY = "zlib"
local ZLIB_URL = "https://en.wikipedia.org/wiki/Z-Library"
-- the address listed when this was written, for the same reason
local ZLIB_FALLBACK_URLS = {
    "https://z-lib.sk",
}

-- the pages Library Genesis' mirrors are looked up on, in turn, e.g. to test connecting to them (see Diagnostics)
UrlApi.LIBGEN_PAGES = { SLUM_URL, LIBGEN_URL }

local function parseLibgenUrls(html)
    local urls = {}

    -- only the names of sites, as anyone can edit the page: not a name followed by a path, or anything else
    for domain in html:gmatch("<li>%s*(libgen%.[%w%.%-]+)%s*</li>") do
        local url = "https://" .. domain
        table.insert(urls, url)
        LogUtil.debug("new LibGen URL", domain)
    end

    return #urls > 0 and urls or nil
end

-- what Z-Library names its sites, which it keeps as it moves between endings, e.g. z-lib.sk and z-lib.gl
local ZLIB_NAMES = { ["z-lib"] = true, ["z-library"] = true, ["1lib"] = true, ["singlelogin"] = true }

-- whether a site has one of those names, not just part of one, e.g. free-z-lib.sk, as anyone can edit Wikipedia and
-- logging in sends it the password (and as Open Slum lists pages that only link to them, e.g. go-to-library.sk)
local function isZlibName(domain)
    local name = domain:match("^([%w%-]+)%.%a+$")
    return name ~= nil and ZLIB_NAMES[name:lower()] == true
end

-- Z-Library's web addresses from the infobox's website row, not those on Tor or I2P, and only sites, not pages on them,
-- after those known when this was written, so the password only goes to one anyone could have added if those are gone
local function parseZlibUrls(html)
    local row = html:match('class="infobox%-label"[^>]*>%s*Website%s*</th>(.-)</tr>')
    if not row then
        return nil
    end

    local urls, seen, listed = {}, {}, false
    for __, url in ipairs(ZLIB_FALLBACK_URLS) do
        seen[url] = true
        table.insert(urls, url)
    end
    for domain in row:gmatch('href="https://([%w%.%-]+)/?"') do
        domain = domain:lower()
        if isZlibName(domain) then
            listed = true
            local url = "https://" .. domain
            if not seen[url] then
                seen[url] = true
                table.insert(urls, url)
                LogUtil.debug("new Z-Library URL", domain)
            end
        end
    end

    return listed and urls or nil
end

-- a parser of the sites Open Slum lists for one library, by its id, that are allowed (see isZlibName), those it found
-- down last; only sites themselves, not pages on them, nor what's listed in a section, as Anna's download servers are
local function slumParser(id, allowed)
    return function(body)
        local ok, data = pcall(JSON.decode, body)
        if not ok or type(data) ~= "table" or type(data.sites) ~= "table" then
            return nil
        end
        local domains
        for __, site in ipairs(data.sites) do
            if type(site) == "table" and site.id == id and type(site.domains) == "table" then
                domains = site.domains
            end
        end

        local up, down, seen = {}, {}, {}
        for __, entry in ipairs(domains or {}) do
            local domain = type(entry) == "table"
                and type(entry.url) == "string"
                and type(entry.section) ~= "string"
                and entry.url:match("^https://([%w%.%-]+)/?$")
            domain = domain and domain:lower()
            if domain and not seen[domain] and (not allowed or allowed(domain)) then
                seen[domain] = true
                table.insert(entry.status == "DOWN" and down or up, "https://" .. domain)
                LogUtil.debug("new", id, "URL", domain, entry.status)
            end
        end
        for __, url in ipairs(down) do
            table.insert(up, url)
        end

        return #up > 0 and up or nil
    end
end

-- where each site's mirrors are looked up, in turn, with what reads them
local LIBGEN_PAGES = {
    { SLUM_URL, slumParser("libgen") },
    { LIBGEN_URL, parseLibgenUrls },
}
local ZLIB_PAGES = {
    { SLUM_URL, slumParser("zlibrary", isZlibName) },
    { ZLIB_URL, parseZlibUrls },
}

-- urls, with those that didn't answer in the last while (see restUrl) after the others, in a new list
local function restedLast(urls)
    local now = os.time()
    local ready, resting = {}, {}
    for __, url in ipairs(urls) do
        local failed = failed_at[url]
        -- (or since the clock was put back)
        if failed and failed <= now and now - failed < REST_TIME then
            table.insert(resting, url)
        else
            table.insert(ready, url)
        end
    end
    for __, url in ipairs(resting) do
        table.insert(ready, url)
    end
    return ready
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

    if urls then
        LogUtil.info("found mirrors on", LogUtil.site(url) .. ":", table.concat(urls, ", "))
        return urls
    end

    LogUtil.warn("found no mirrors on", url, "(HTTP", tostring(status) .. ",", #html, "bytes):", LogUtil.excerpt(html))
    return nil, _("no mirrors listed"), true
end

-- the urls listed on the first of the pages ({ url, parse }) that lists any, cached or looked up again on refresh;
-- else nil, why the last couldn't be, and whether any answered at all
function UrlApi:getUrls(key, pages, refresh, name)
    if not refresh then
        local cached = UrlCache:get(key)
        if cached then
            return cached
        end
    end

    -- this takes a while, especially on the first search, so say what's happening, where what's waiting can
    HttpUtil.sayStatus(T(_("Looking up %1 mirrors..."), name or "Library Genesis"))
    local urls, err, answered
    for __, page in ipairs(pages) do
        local page_answered
        urls, err, page_answered = lookUp(page[1], page[2])
        answered = answered or page_answered
        if urls or err == HttpUtil.CANCELLED then
            break
        end
    end
    HttpUtil.sayStatus(nil)

    if urls then
        UrlCache:set(urls, key)
        return urls
    end
    return nil, err, answered or false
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
    if
        err == nil
        or err == HttpUtil.UNRESOLVED
        or err == CurlUtil.getErrorMeaning(7)
        or err == CurlUtil.getErrorMeaning(28)
    then
        return UrlApi.NO_CONNECTION_ERROR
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

-- a site's urls without looking them up: those found before, however long ago, else fallback, and whether they were
local function knownUrls(key, fallback)
    local known = UrlCache:peek(key)
    local looked_up = type(known) == "table" and #known > 0
    local urls = {}
    for __, url in ipairs(looked_up and known or fallback) do
        table.insert(urls, url)
    end
    return urls, looked_up
end

-- a site's urls (see getUrls), resting ones last; if no page can be reached, those known, unless they just failed
function UrlApi:getSiteUrls(key, pages, fallback, refresh, name)
    local urls, err, answered = self:getUrls(key, pages, refresh, name)
    if urls then
        return restedLast(urls)
    end
    if err == HttpUtil.CANCELLED or (not answered and refresh) then
        return nil, err, answered
    end
    if not answered then
        local known, looked_up = knownUrls(key, fallback)
        if looked_up then
            LogUtil.warn("using the mirrors looked up before, as no page they're listed on could be reached:", err)
        else
            LogUtil.warn("using the mirrors known when Kindle Fetch was written, as no page could be reached:", err)
        end
        -- kept for as long as any others would be, as they're looked up again as soon as they fail
        UrlCache:set(known, key)
        return restedLast(known)
    end

    -- no page listed any: these are kept like any others, rather than asking again for every page searched
    LogUtil.warn("using the mirrors known when Kindle Fetch was written, as no page listed any:", err)
    local fallback_urls = {}
    for __, fallback_url in ipairs(fallback) do
        table.insert(fallback_urls, fallback_url)
    end
    UrlCache:set(fallback_urls, key)
    return fallback_urls
end

-- Library Genesis' mirrors, looked up again when refresh is set (see getUrls)
function UrlApi:getLibgenUrls(refresh)
    return self:getSiteUrls(LIBGEN_KEY, LIBGEN_PAGES, FALLBACK_URLS, refresh, "Library Genesis")
end

-- Library Genesis' mirrors without looking them up (see knownUrls), e.g. to test connecting to them (see Diagnostics)
function UrlApi:peekLibgenUrls()
    return (knownUrls(LIBGEN_KEY, FALLBACK_URLS))
end

-- try this mirror first from now on, as it has just answered, when the ones before it may have been too busy
function UrlApi:preferLibgenUrl(url)
    return UrlCache:moveValueToFront(url, LIBGEN_KEY)
end

function UrlApi:deleteLibgenUrl(url)
    LogUtil.info("dropping mirror", LogUtil.site(url), "as it failed")
    return UrlCache:deleteValueFromKey(url, LIBGEN_KEY)
end

-- try a mirror that didn't answer after the others for a while, not drop it, as it may only have been down a moment
local function restUrl(url, key)
    failed_at[url] = os.time()
    return UrlCache:moveValueToBack(url, key)
end

function UrlApi:restLibgenUrl(url)
    LogUtil.info("trying mirror", LogUtil.site(url), "after the others for a while, as it didn't answer")
    return restUrl(url, LIBGEN_KEY)
end

-- the same for the mirror a link is on, once the file at it couldn't be downloaded, though its pages answer
function UrlApi:restLibgenLink(link)
    for __, url in ipairs(self:peekLibgenUrls()) do
        if link:sub(1, #url + 1) == url .. "/" then
            LogUtil.info("trying mirror", LogUtil.site(url), "after the others for a while, as its file failed")
            return restUrl(url, LIBGEN_KEY)
        end
    end
end

-- Z-Library's addresses, which it moves between as they're taken down, looked up again on refresh (see getUrls)
function UrlApi:getZlibUrls(refresh)
    return self:getSiteUrls(ZLIB_KEY, ZLIB_PAGES, ZLIB_FALLBACK_URLS, refresh, "Z-Library")
end

-- as peekLibgenUrls, for Z-Library's addresses
function UrlApi:peekZlibUrls()
    return (knownUrls(ZLIB_KEY, ZLIB_FALLBACK_URLS))
end

-- try this address first from now on, as it has just answered
function UrlApi:preferZlibUrl(url)
    return UrlCache:moveValueToFront(url, ZLIB_KEY)
end

function UrlApi:deleteZlibUrl(url)
    LogUtil.info("dropping Z-Library's address", LogUtil.site(url), "as it failed")
    return UrlCache:deleteValueFromKey(url, ZLIB_KEY)
end

-- as restLibgenUrl
function UrlApi:restZlibUrl(url)
    LogUtil.info("trying Z-Library's address", LogUtil.site(url), "after the others for a while, as it didn't answer")
    return restUrl(url, ZLIB_KEY)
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
