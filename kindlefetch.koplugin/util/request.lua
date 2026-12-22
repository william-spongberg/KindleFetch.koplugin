local util = require("util")
local StringUtil = require("util.stringutil")
local ProxyUtil = require("util.proxyutil")
local LibrarySites = require("util.librarysites")
local LogUtil = require("util.logutil")
local KindleFetchSettings = require("settings.settings")

-- how a site is asked for something, decided in one place from its address: proxy, encrypted DNS, login and timeouts
local Request = {}
Request.__index = Request

-- how long a site can take to answer, then to send the whole page, in seconds (generous, as Library Genesis is slow)
Request.ANSWER_TIMEOUT = 10
Request.PAGE_TIMEOUT = 60
-- how long a file can take to download, in seconds: much longer than a page, as files are big and e-readers' Wi-Fi slow
Request.FILE_TIMEOUT = 300
-- and with curl, how long it can go without any of it arriving before it's given up on
Request.FILE_STALL_TIME = 30
-- the biggest page to read, in bytes: far bigger than any site's are, but an e-reader has little memory to hold it in
Request.MAX_PAGE_SIZE = 10 * 1024 * 1024
-- how long a site on the local network can take to connect, in seconds: not long, as one that's there connects at once
Request.LOCAL_CONNECT_TIMEOUT = 5

local function isHttps(url)
    return (StringUtil.siteOf(url) or ""):find("^https:") ~= nil
end

-- whether url is on GitHub, where updates come from, or where it keeps their files, which it redirects to
local function isGitHub(url)
    local host = (StringUtil.siteOf(url) or ""):match("^%a+://(.*):%d+$") or ""
    return host == "github.com" or host:find("%.github%.com$") ~= nil or host:find("%.githubusercontent%.com$") ~= nil
end

-- asking for url, posting opts.form and sending opts.cookies; on the local network without the proxy or encrypted DNS
function Request.new(url, opts)
    opts = opts or {}
    local is_local = StringUtil.isLocalUrl(url)
    local login = LibrarySites.loginFor(url)
    return setmetatable({
        url = url,
        is_local = is_local,
        -- a library's site, logged in to where it needs one (see LibrarySites)
        library = LibrarySites.isLibrary(url),
        login = login,
        proxy = ProxyUtil.forUrl(url),
        -- where it's turned on, as the network's DNS may block sites (#55), but not for what only that DNS knows
        encrypted_dns = not is_local and KindleFetchSettings:getEncryptedDns() == true,
        form = opts.form,
        cookies = opts.cookies,
        -- whether only the site itself is to answer, going by its certificate: with updates, as they're run, or when
        -- sent a login, or a form or cookies, which can be one (but http has none, as on a home network)
        check_certificate = isHttps(url) and (isGitHub(url) or (login or opts.form or opts.cookies) ~= nil),
        -- addresses on the sites those can follow redirects to, as well as url's own (see canGoTo)
        trusted = opts.trusted or {},
    }, Request)
end

-- asking for each of urls at once, with one set of options: a library's login only where they're all from it
function Request.batch(urls)
    local all_local, group = #urls > 0, LibrarySites.groupOf(urls[1])
    for __, url in ipairs(urls) do
        all_local = all_local and StringUtil.isLocalUrl(url)
        if LibrarySites.groupOf(url) ~= group then
            group = nil
        end
    end
    -- as it would go to the others too
    local login = LibrarySites.loginFor(urls[1] or "")
    if login and not group then
        LogUtil.warn("downloading files from several sites, so without the login of the library one is on")
        login = nil
    end
    return setmetatable({
        urls = urls,
        is_local = all_local,
        login = login,
        check_certificate = login ~= nil and isHttps(urls[1]),
        proxy = not all_local and ProxyUtil.get() or nil,
        encrypted_dns = not all_local and KindleFetchSettings:getEncryptedDns() == true,
    }, Request)
end

-- how long it can take to connect, in seconds: seconds, or not long on the local network
function Request:connectTimeout(seconds)
    return self.is_local and math.min(Request.LOCAL_CONNECT_TIMEOUT, seconds) or seconds
end

-- whether its form and cookies, which can be a login, can follow a redirect to url: on its own site, or a trusted one
function Request:canGoTo(url)
    local site = StringUtil.siteOf(url)
    if site and site == StringUtil.siteOf(self.url) then
        return true
    end
    for __, trusted in ipairs(self.trusted) do
        if site and site == StringUtil.siteOf(trusted) then
            return true
        end
    end
    LogUtil.warn(LogUtil.site(self.url), "redirects to", LogUtil.site(url) .. ", which isn't trusted with a login")
    return false
end

-- the form posted, as it's sent, e.g. "message=dune&page=1", or nil where there's none
function Request:formBody()
    if not self.form then
        return nil
    end
    local fields = {}
    for __, field in ipairs(self.form) do
        table.insert(fields, util.urlEncode(field[1]) .. "=" .. util.urlEncode(tostring(field[2])))
    end
    return table.concat(fields, "&")
end

return Request
