local socketutil = require("socketutil")
local CurlUtil = require("util.curlutil")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local BackgroundProcess = require("util.backgroundprocess")
local Request = require("util.request")
local HttpLogin = require("util.httplogin")
local KoreaderHttp = require("util.koreaderhttp")
local _ = require("gettext")

-- downloads with KOReader's own HTTP where curl can't (#63), in a process of its own, leaving the files curl's would
local HttpDownload = {}

-- the request's file, sent headers with, into path, which can be written, returning what KoreaderHttp.send does
function HttpDownload.save(request, headers, path)
    local file
    -- which KOReader's sink has done once the whole file has arrived, but not when none of it did
    local function close()
        if io.type(file) == "file" then
            file:close()
        end
    end
    -- afresh each time, as a site's answer without the login it asks for isn't the file
    local function newSink()
        close()
        file = io.open(path, "wb")
        return socketutil.file_sink(file)
    end
    local ok, code, response_headers, status_line
    if HttpLogin.isNeeded(request) then
        ok, code, response_headers, status_line = HttpLogin.request(request, headers, newSink)
    else
        ok, code, response_headers, status_line = KoreaderHttp.send(request, {
            url = request.url,
            headers = headers,
            sink = newSink(),
            redirect = true,
        })
    end
    close()
    return ok, code, response_headers, status_line
end

-- download url to path in this process, returning the exit code curl would, noting the headers as curl -D does
local function download(url, path, opts)
    opts = opts or {}
    local writable, err = FileUtil.writeFile(path, "")
    if not writable then
        LogUtil.warn(string.format("could not write %q to download to:", path), err)
        return 23
    end
    -- giving up once nothing has arrived for stall_time, but however long it all takes, as a book can be large
    socketutil:set_timeout(opts.stall_time or 30, opts.max_time or -1)
    local site = url:match("^(https?://[^/]+)")
    local ok, code, headers, status_line = HttpDownload.save(Request.new(url), {
        ["User-Agent"] = "Mozilla/5.0",
        -- as curl sends it, as Library Genesis sends empty covers without one
        ["Referer"] = site and site .. "/",
    }, path)
    socketutil:reset_timeout()

    if not ok then
        LogUtil.warn("KOReader's HTTP couldn't download from", LogUtil.site(url) .. ":", tostring(code))
        return CurlUtil.exitCodeFor(code) or 56
    end
    if opts.headers_file then
        local length = headers["content-length"]
        FileUtil.writeFile(
            opts.headers_file,
            string.format(
                "%s\r\n%s\r\n",
                status_line or "HTTP/1.1 " .. code,
                length and "content-length: " .. length .. "\r\n" or ""
            )
        )
    end
    -- what curl -f gives up with for an error
    return code >= 400 and 22 or 0, code
end

-- run fn in its own process (see BackgroundProcess.run), returning the pid and its exit file, or nil and why
local function start(fn)
    local exit_file = CurlUtil.createExitFile()
    local pid, err = BackgroundProcess.run("downloading with KOReader's HTTP", fn, exit_file)
    if not pid then
        return nil, err
    end
    return pid, exit_file
end

-- download in the background as CurlUtil.startDownload does, from the start as it can't carry on
function HttpDownload.start(download_url, filepath, opts)
    LogUtil.debug("KOReader's HTTP downloading from", LogUtil.site(download_url), "to", filepath)
    -- before it starts, as an exit code couldn't say it
    local refusal = KoreaderHttp.refusal(Request.new(download_url))
    if refusal then
        LogUtil.warn("not downloading from", LogUtil.site(download_url) .. ":", refusal)
        return nil, refusal
    end
    return start(function()
        return download(download_url, filepath, opts)
    end)
end

-- download each url to its filepath one after another in the background, returning what CurlUtil.downloadMultiple does
function HttpDownload.startMultiple(download_urls, filepaths, opts)
    -- (which there's none of, but where the results are goes by it)
    local config_file = CurlUtil.createExitFile() .. ".config"
    local results_file = CurlUtil.getResultsFile(config_file)
    local pid, exit_file = start(function()
        local last_failure = 0
        for i, download_url in ipairs(download_urls) do
            local exit_code, status = download(download_url, filepaths[i], opts)
            if exit_code ~= 0 then
                last_failure = exit_code
                FileUtil.removeFile(filepaths[i])
            end
            local f = io.open(results_file, "a")
            if f then
                f:write(string.format("%d %d %s\n", exit_code, status or 0, filepaths[i]))
                f:close()
            end
        end
        return last_failure
    end)
    if not pid then
        return nil, nil, nil, exit_file
    end
    return pid, exit_file, config_file
end

return HttpDownload
