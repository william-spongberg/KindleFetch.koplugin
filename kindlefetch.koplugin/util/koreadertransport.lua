local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local CurlUtil = require("util.curlutil")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local Request = require("util.request")
local HttpLogin = require("util.httplogin")
local HttpDownload = require("util.httpdownload")
local KoreaderHttp = require("util.koreaderhttp")
local Errors = require("util.errors")
local T = require("ffi/util").template
local _ = require("gettext")

-- fetches pages and downloads files with KOReader's own HTTP, where curl can't (see HttpUtil.transport)
local KoreaderTransport = {}

-- what went wrong when KOReader's own HTTP had no answer, as curl says it, logging its own words for crash.log
local function explainFailure(err)
    err = tostring(err or _("no response"))
    local exit_code = not Errors.isRefusal(err) and CurlUtil.exitCodeFor(err)
    if not exit_code then
        return err
    end
    LogUtil.info("KOReader's HTTP said:", err)
    return CurlUtil.getErrorMeaning(exit_code)
end

-- what luasocket puts a page in response_body with, giving up on one that's too big
local function pageSink(response_body)
    local sink, size = socketutil.table_sink(response_body), 0
    return function(chunk, err)
        size = size + #(chunk or "")
        if size > Request.MAX_PAGE_SIZE then
            return nil, "the page is too big"
        end
        return sink(chunk, err)
    end
end

-- send request with its form and cookies, if any, into a new sink each time: whether it was sent, and the answer's HTTP
-- status or what went wrong
local function ask(request, new_sink)
    local url, cookies = request.url, request.cookies or ""
    local form_body = request:formBody()
    local ok, status, headers
    -- and again when a bot check sets a cookie and redirects back, which luasocket can't follow as it keeps no cookies
    for __ = 1, 2 do
        ok, status, headers = KoreaderHttp.send(request, {
            url = url,
            method = form_body and "POST" or "GET",
            source = form_body and ltn12.source.string(form_body),
            sink = new_sink(),
            headers = {
                ["User-Agent"] = "Mozilla/5.0",
                ["Content-Type"] = form_body and "application/x-www-form-urlencoded",
                ["Content-Length"] = form_body and tostring(#form_body),
                ["Cookie"] = cookies ~= "" and cookies or nil,
            },
            redirect = not (request.form or request.cookies),
        })
        if not ok or status < 300 or status >= 400 then
            break
        end
        -- the first it sets, e.g. "name=value" from "name=value; Path=/; Secure"
        local cookie = (headers["set-cookie"] or ""):match("^%s*([^;,%s]+=[^;,]*)")
        url = headers.location or ""
        if not (cookie and url:find("^https?://") and request:canGoTo(url)) then
            break
        end
        cookies = (cookies ~= "" and cookies .. "; " or "") .. cookie
    end
    return ok, status
end

-- the request's page with KOReader's own HTTP, holding KOReader up until it has, through its proxy where it's on
function KoreaderTransport.fetchPage(request)
    local response_body
    local function newSink()
        response_body = {}
        return pageSink(response_body)
    end
    -- set through KOReader, as https requests ignore luasocket's own timeout and wait a minute instead
    socketutil:set_timeout(Request.ANSWER_TIMEOUT, Request.PAGE_TIMEOUT)
    local ok, status, final_url
    if HttpLogin.isNeeded(request) and not (request.form or request.cookies) then
        local answer = { HttpLogin.request(request, { ["User-Agent"] = "Mozilla/5.0" }, newSink) }
        ok, status, final_url = answer[1], answer[2], answer[5]
        if not ok then
            LogUtil.warn("KOReader's HTTP couldn't fetch from", LogUtil.site(request.url) .. ":", tostring(status))
        end
    else
        ok, status = ask(request, newSink)
    end
    socketutil:reset_timeout()

    if not ok then
        return nil, explainFailure(status), nil, final_url
    end
    local body = table.concat(response_body)
    if body == "" then
        return nil, T(_("empty response (HTTP %1)"), tostring(status)), status, final_url
    end
    return body, nil, status, final_url
end

-- download the request's file to path, holding KOReader up until it has, leaving nothing behind if it doesn't download
function KoreaderTransport.download(request, path, opts)
    local writable, err = FileUtil.writeFile(path, "")
    if not writable then
        return nil, T(_("could not write the file: %1"), tostring(err))
    end

    socketutil:set_timeout(Request.ANSWER_TIMEOUT, opts.max_time)
    local ok, status = HttpDownload.save(request, { ["User-Agent"] = "Mozilla/5.0" }, path)
    socketutil:reset_timeout()

    if ok and status == 200 then
        return true
    end
    FileUtil.removeFile(path)
    -- status is the HTTP status code, or what went wrong if there wasn't a response
    if not ok then
        return nil, explainFailure(status)
    end
    return nil, string.format("%s (%s)", CurlUtil.getErrorMeaning(22), tostring(status))
end

-- download the request's file to path in its own process, as CurlTransport.startDownload does, from the beginning
function KoreaderTransport.startDownload(request, path, opts)
    LogUtil.info("downloading with KOReader's own HTTP, as curl can't")
    return HttpDownload.start(request.url, path, opts)
end

-- download each of urls to its path, one after another in a process of its own, as CurlTransport.startDownloadMany does
function KoreaderTransport.startDownloadMany(urls, paths, opts)
    return HttpDownload.startMultiple(urls, paths, opts)
end

return KoreaderTransport
