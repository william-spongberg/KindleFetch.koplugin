local Trapper = require("ui/trapper")
local CurlUtil = require("util.curlutil")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local Request = require("util.request")
local Errors = require("util.errors")
local T = require("ffi/util").template
local _ = require("gettext")

-- fetches pages and downloads files with curl, without holding KOReader up (see CurlUtil for the commands it runs)
local CurlTransport = {}

-- how many redirects a request with a form or cookies follows (see fetchPage)
local MAX_REDIRECTS = 5

-- the request's page with curl, given options in a file, if any (cookie_file: the one they name, removed if called off)
local function fetch(request, trap_widget, options, cookie_file)
    local config_file, config_err
    if options then
        config_file, config_err = CurlUtil.createConfigFile(options)
        if not config_file then
            return nil, config_err
        end
    end

    local page_file = CurlUtil.createPageFile()
    local cmd, private_file_or_err = CurlUtil.fetchCommand(
        request.url,
        page_file,
        Request.ANSWER_TIMEOUT,
        Request.PAGE_TIMEOUT,
        config_file,
        cookie_file
    )
    if not cmd then
        FileUtil.removeFile(config_file)
        return nil, private_file_or_err
    end

    local completed, output
    if Trapper:isWrapped() then
        completed, output = Trapper:dismissablePopen(cmd, trap_widget)
        -- called off by Cancel, or a tap anywhere without one
        if not completed and (not trap_widget or trap_widget.cancelled) then
            CurlUtil.abandonPage(page_file, cookie_file)
            return nil, Errors.CANCELLED
        end
    else
        local pipe = io.popen(cmd, "r")
        if pipe then
            completed, output = true, pipe:read("*a")
            pipe:close()
        end
    end
    -- or the shell that runs curl couldn't be started, which isn't the same, and isn't to be passed over
    if not completed then
        LogUtil.warn("could not start curl to fetch", LogUtil.site(request.url))
        FileUtil.removeFile(page_file)
        FileUtil.removeFile(config_file)
        FileUtil.removeFile(private_file_or_err)
        return nil, Errors.START_FAILED
    end

    -- which older curls don't stop at where the site doesn't say how big it is
    local too_big = FileUtil.getSize(page_file) > Request.MAX_PAGE_SIZE
    local body = not too_big and FileUtil.readFile(page_file)
    FileUtil.removeFile(page_file)

    -- the HTTP status and curl's exit code, e.g. "200 0", or just " 127" when curl couldn't be run
    local status, exit_code = (output or ""):match("(%d*) (%d+)%s*$")
    status, exit_code = tonumber(status), tonumber(exit_code)
    if not exit_code then
        return nil, _("no response")
    end
    if too_big then
        return nil, CurlUtil.getErrorMeaning(63)
    end
    -- the site didn't answer, or stopped part of the way through the page
    if exit_code ~= 0 or not status or status == 0 then
        return nil, CurlUtil.getErrorMeaning(exit_code)
    end
    -- where it was, once redirected, and where it redirects to, when that isn't followed
    local final_url = output:match("^(https?://%S+) ")
    local redirect_url = output:match("^https?://%S+ (%S+) ")
    if not body or body == "" then
        return nil, T(_("empty response (HTTP %1)"), tostring(status)), status, final_url, redirect_url
    end
    return body, nil, status, final_url, redirect_url
end

-- the request's page with curl, following redirects, but with a form or cookies only to where those can go
function CurlTransport.fetchPage(request, trap_widget)
    if not (request.form or request.cookies) then
        return fetch(request, trap_widget)
    end

    local cookie_file = CurlUtil.createCookieFile()
    local body, err, status, final_url, redirect_url
    for __ = 0, MAX_REDIRECTS do
        -- curl keeps cookies for bot checks that set one and redirect back in its own file, so ours go in a header
        local options = { { "no-location" }, { "cookie", cookie_file }, { "cookie-jar", cookie_file } }
        if request.cookies and request.cookies ~= "" then
            table.insert(options, { "header", "Cookie: " .. request.cookies })
        end
        if request.form then
            table.insert(options, { "data", request:formBody() })
        end
        body, err, status, final_url, redirect_url = fetch(request, trap_widget, options, cookie_file)
        if not (redirect_url and request:canGoTo(redirect_url)) then
            break
        end
        request = Request.new(redirect_url, {
            -- as browsers and curl do, which only post it again for these
            form = (status == 307 or status == 308) and request.form or nil,
            cookies = request.cookies,
            trusted = request.trusted,
        })
    end
    FileUtil.removeFile(cookie_file)
    return body, err, status, final_url
end

-- download the request's file to path, holding KOReader up until it has: true, or nil and what went wrong
function CurlTransport.download(request, path, opts)
    return CurlUtil.download(request.url, path, opts.max_time, opts)
end

-- download the request's file to path in the background, returning its pid and exit file, or nil and why
function CurlTransport.startDownload(request, path, opts)
    return CurlUtil.startDownload(request.url, path, opts.max_time, opts)
end

-- download each of urls to its path in the background, as CurlUtil.downloadMultiple does, opts.parallel_jobs at once
function CurlTransport.startDownloadMany(urls, paths, opts)
    return CurlUtil.downloadMultiple(urls, paths, true, opts.parallel_jobs, false, opts.connect_timeout, {
        stall_time = opts.stall_time,
    })
end

return CurlTransport
