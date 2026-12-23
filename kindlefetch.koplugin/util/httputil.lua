local CurlUtil = require("util.curlutil")
local CurlVersion = require("util.curlversion")
local CurlTransport = require("util.curltransport")
local KoreaderTransport = require("util.koreadertransport")
local KoreaderHttp = require("util.koreaderhttp")
local LogUtil = require("util.logutil")
local Request = require("util.request")
local ProxyUtil = require("util.proxyutil")
local Errors = require("util.errors")
local _ = require("gettext")

-- fetches pages and downloads files the way that works here (see transport), saying what's waited for
local HttpUtil = {}

-- the error when a request was called off, by a tap on the trap widget (see setTrapWidget)
HttpUtil.CANCELLED = Errors.CANCELLED
-- curl's error when a site's name couldn't be looked up, as when the network blocks it, which KOReader's is turned into
HttpUtil.UNRESOLVED = CurlUtil.getErrorMeaning(6)
-- what a proxy that needs a login answers in the site's place
local PROXY_LOGIN = _("the proxy needs a user name and password")
Errors.setFix(PROXY_LOGIN, "proxy")

-- whether requests made from inside Trapper:wrap can be called off (see setTrapWidget), which those made with curl can
function HttpUtil.canCancel()
    return CurlVersion.canFetch()
end

-- each coroutine's widget that calls off its requests when tapped, as one search's Cancel called off another's download
local trap_widgets = setmetatable({}, { __mode = "k" })
local MAIN = {}

-- set the widget calling off this coroutine's requests from here on, or nil once they're over (in Trapper:wrap)
function HttpUtil.setTrapWidget(widget)
    trap_widgets[coroutine.running() or MAIN] = widget
end

-- the widget that calls off the requests made in the coroutine this is called from (see setTrapWidget)
function HttpUtil.getTrapWidget()
    return trap_widgets[coroutine.running() or MAIN]
end

-- say what's being waited for on that widget, where it says such things, or with nil what it said before
function HttpUtil.sayStatus(text)
    local widget = HttpUtil.getTrapWidget()
    if widget and widget.setStatus then
        widget:setStatus(text)
    end
end

-- the transport request goes by: curl, or KOReader's own HTTP where curl can't (see CurlVersion.canFetch), unless that
-- can't send it safely, where there's a curl that was only given up on, as that can
function HttpUtil.transport(request)
    if CurlVersion.canFetch() or CurlVersion.hasStopped() and KoreaderHttp.refusal(request) then
        return CurlTransport
    end
    return KoreaderTransport
end

-- pages in a row only KOReader's HTTP could fetch securely before it takes over, not one, as it doesn't check them all
local TLS_FALLBACKS = 3
local tls_fallbacks = 0

-- whether to ask with KOReader's own HTTP for what curl failed to get with err: as curl doesn't work, or can't connect
-- securely, as when built without TLS or too old for the site's (but not a library's site, whose certificate that may
-- not check, nor where someone else answered in place of a site that has to be the real one)
local function canAskInstead(request, err)
    if CurlUtil.isBroken(err) then
        return true
    end
    return CurlUtil.isTlsFailure(err)
        and not (request.library or CurlUtil.isCertificateFailure(err) and request.check_certificate)
end

-- stop using curl at once where it's curl itself that doesn't work, going by err
local function stopIfBroken(err)
    if CurlUtil.isBroken(err) then
        CurlVersion.stopFetching(string.format("curl can't fetch anything here (%s)", err))
    end
end

-- the transport to download with instead of curl, by the exit code curl failed with, or nil where that wouldn't help
function HttpUtil.transportInstead(request, exit_code)
    local err = CurlUtil.getErrorMeaning(exit_code)
    if HttpUtil.transport(request) ~= CurlTransport or not canAskInstead(request, err) then
        return nil
    end
    stopIfBroken(err)
    return not KoreaderHttp.refusal(request) and KoreaderTransport or nil
end

-- the page curl couldn't fetch with KOReader's own HTTP, after whether that's curl's doing, rather than the network's
local function fetchInstead(request, rejected)
    if rejected then
        -- checking its certificate too: only curl turns it down where those it checks with are out of date, but both do
        -- where the network answers in the site's place (e.g. until logged in to), or the device's clock is wrong
        request.check_certificate = true
        local body, err, status, final_url = KoreaderTransport.fetchPage(request)
        request.check_certificate = false
        if body or not (CurlUtil.isCertificateFailure(err) or Errors.isRefusal(err)) then
            return true, body, err, status, final_url
        end
    end
    return not rejected, KoreaderTransport.fetchPage(request)
end

-- fetch a page with curl, or KOReader's own HTTP where curl can't, through KOReader's HTTP proxy where it's on
function HttpUtil.requestBody(request_url, opts)
    local request = Request.new(request_url, opts)
    if HttpUtil.transport(request) == KoreaderTransport then
        return KoreaderTransport.fetchPage(request)
    end

    local body, err, status, final_url = CurlTransport.fetchPage(request, HttpUtil.getTrapWidget())
    if body or not canAskInstead(request, err) then
        if body then
            tls_fallbacks = 0
        end
        return body, err, status, final_url
    end
    LogUtil.warn("curl couldn't fetch from", LogUtil.site(request_url) .. ":", err .. ", so trying KOReader's own HTTP")
    local curls_fault, fetched, fetch_err, fetch_status, fetch_url =
        fetchInstead(request, CurlUtil.isCertificateFailure(err))
    if not fetched then
        return nil, Errors.isRefusal(fetch_err) and fetch_err or err, status
    end
    stopIfBroken(err)
    if curls_fault then
        tls_fallbacks = tls_fallbacks + 1
        if tls_fallbacks >= TLS_FALLBACKS then
            CurlVersion.stopFetching(
                string.format("curl couldn't connect securely %d times in a row where it could", tls_fallbacks)
            )
        end
    end
    return fetched, fetch_err, fetch_status, fetch_url
end

-- a page's body, or nil and why, its HTTP status, and where it was once redirected (always known for a library's); not
-- logging opts.form (to post) and opts.cookies, as they can be logins, nor all of url, as a library's can have its key
function HttpUtil.getBody(url, opts)
    local site = LogUtil.site(url)
    if opts and opts.form then
        local names = {}
        for __, field in ipairs(opts.form) do
            table.insert(names, field[1])
        end
        LogUtil.debug("posting", table.concat(names, ", "), "to", site)
    else
        LogUtil.debug("fetching from", site)
    end
    local body, err, status, final_url = HttpUtil.requestBody(url, opts)
    -- which the proxy answers, not the site, when it needs a login
    if status == 407 and ProxyUtil.forUrl(url) then
        body, err = nil, PROXY_LOGIN
    end
    if body then
        LogUtil.debug("fetched", #body, "bytes, HTTP", status, "from", site)
        return body, nil, status, final_url
    end
    if err == HttpUtil.CANCELLED then
        LogUtil.info("stopped waiting for", site, "when asked to")
        return nil, err
    end
    LogUtil.warn("could not fetch from", site, "error:", err)
    return nil, CurlUtil.nameProxy(err, url), status, final_url
end

-- download to path with curl, or KOReader's HTTP where it can't, with time limits, as a stall froze KOReader mid-update
-- (hash_known: what arrives is checked against its hash afterwards, so it doesn't matter who sends it)
function HttpUtil.downloadFile(url, path, hash_known)
    LogUtil.debug("downloading from", LogUtil.site(url), "to", path)
    local request = Request.new(url)
    request.check_certificate = request.check_certificate and not hash_known
    local opts = {
        max_time = Request.FILE_TIMEOUT,
        stall_time = Request.FILE_STALL_TIME,
    }
    local transport = HttpUtil.transport(request)
    local ok, err = transport.download(request, path, opts)
    if not ok and transport == CurlTransport and canAskInstead(request, err) then
        LogUtil.warn("curl couldn't download it:", err .. ", so trying KOReader's own HTTP")
        local curl_err = err
        ok, err = KoreaderTransport.download(request, path, opts)
        if ok then
            stopIfBroken(curl_err)
        end
    end
    if not ok then
        return nil, CurlUtil.nameProxy(err, url)
    end
    return true
end

return HttpUtil
