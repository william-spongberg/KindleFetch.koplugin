local LogUtil = require("util.logutil")
local Request = require("util.request")
local ProxyUtil = require("util.proxyutil")
local CurlVersion = require("util.curlversion")
local BackgroundProcess = require("util.backgroundprocess")
local ShellUtil = require("util.shellutil")
local FileUtil = require("util.fileutil")
local StringUtil = require("util.stringutil")
local Errors = require("util.errors")
local T = require("ffi/util").template
local _ = require("gettext")
local lfs = require("libs/libkoreader-lfs")
local DataStorage = require("datastorage")

local CurlUtil = {}

local TMP_DIR = DataStorage:getSettingsDir() .. "/tmp/"
-- how long a page can send nothing before it's given up on, as Library Genesis' mirrors can connect then never answer
local FETCH_STALL_TIME = 20
local CONFIG_FAILED = _("could not write the request for curl")
local CURL_ERRORS = {
    [1] = _("unsupported protocol"),
    [3] = _("malformed URL"),
    [5] = _("could not resolve proxy"),
    [6] = _("could not resolve host"),
    [7] = _("failed to connect to server"),
    [16] = _("HTTP/2 error"),
    [18] = _("the connection dropped before all of it arrived"),
    [19] = _("HTTP range request error"),
    [22] = _("HTTP error response"),
    [23] = Errors.STORAGE_FULL,
    [26] = _("failed reading local data"),
    [27] = _("out of memory"),
    [28] = _("request timed out"),
    [33] = _("the site can't carry on from where the download stopped"),
    [35] = _("TLS/SSL connection failed"),
    [36] = _("transfer was stopped"),
    [37] = _("failed to open local file"),
    [47] = _("too many redirects"),
    [51] = _("the site's TLS certificate isn't for its address"),
    [52] = _("server returned an empty response"),
    [55] = _("failed sending network data"),
    [56] = _("failed receiving network data"),
    [58] = _("problem with the TLS client certificate"),
    [59] = _("couldn't use the TLS ciphers asked for"),
    [60] = _("TLS certificate verification failed, as when the device's date and time are wrong"),
    [61] = _("the site's answer couldn't be read"),
    [63] = _("the site's page is too big"),
    [67] = _("authentication failed"),
    [77] = _("problem reading the TLS certificates to check sites' against"),
    [78] = _("requested resource was not found"),
    [83] = _("TLS certificate issuer check failed, as when the device's date and time are wrong"),
    [92] = _("HTTP/2 stream error"),
    [97] = _("the proxy turned the connection down"),
    -- from the shell rather than from curl, when it can't run curl or can't find it, or curl crashes (128 + the signal)
    [126] = _("curl can't be run on this device"),
    [127] = _("curl isn't installed on this device"),
    [132] = _("curl crashed"),
    [134] = _("curl crashed"),
    [135] = _("curl crashed"),
    [136] = _("curl crashed"),
    [139] = _("curl crashed"),
}

-- a path for a file of curl's, numbered too, as os.time() is in seconds and a book and its cover can start in one
local tmp_files_created = 0
local function tmpFile(extension)
    if not FileUtil.isValidDirectory(TMP_DIR) and not lfs.mkdir(TMP_DIR) then
        LogUtil.warn("could not create", TMP_DIR, "for curl's files")
    end
    tmp_files_created = tmp_files_created + 1
    local path = string.format("%scurl_download_%d_%d%s", TMP_DIR, os.time(), tmp_files_created, extension)
    FileUtil.removeFile(path)
    return path
end

-- note down that a book is downloading to path, a .part file among the user's own, returning the note, to be removed
-- once it's over, or else removeLeftovers removes the .part file too
function CurlUtil.notePartFile(path)
    local note = tmpFile(".part")
    FileUtil.writeFile(note, path)
    return note
end

-- remove the part of a book a note was left about: whether the note is done with, not while e.g. its SD card is out
local function removePartFile(note)
    local path = FileUtil.readFile(note)
    -- (which is all it can be, but nothing else of the user's is to be removed)
    if not path or not path:find("^.*/[^/]+%.part$") then
        return true
    end
    if FileUtil.isValidFile(path) then
        LogUtil.info("removing", path, "as the rest of the book didn't download before KOReader closed")
        FileUtil.removeFile(path)
        return true
    end
    return FileUtil.isValidDirectory(path:match("^.*/"))
end

-- remove the files left by downloads still running when KOReader last closed, only at the start, while none are in use
function CurlUtil.removeLeftovers()
    if not FileUtil.isValidDirectory(TMP_DIR) then
        return
    end

    local removed = 0
    for __, file in ipairs(FileUtil.listDir(TMP_DIR) or {}) do
        if file:find("^curl_download") and (not file:find("%.part$") or removePartFile(TMP_DIR .. file)) then
            FileUtil.removeFile(TMP_DIR .. file)
            removed = removed + 1
        end
    end
    if removed > 0 then
        LogUtil.info("removed", removed, "files left by earlier downloads")
    end
end

-- what KOReader's own HTTP says went wrong, in lower case, with curl's exit code for it, so it's said the same way
local LUASOCKET_ERRORS = {
    { "the proxy's name: ", 5 },
    { "host or service not provided, or not known", 6 },
    { "no address associated with hostname", 6 },
    { "name or service not known", 6 },
    { "temporary failure in name resolution", 6 },
    { "host not found", 6 },
    { "page is too big", 63 },
    { "timeout", 28 },
    { "connection refused", 7 },
    { "no route to host", 7 },
    { "network is unreachable", 7 },
    { "certificate isn't for", 51 },
    { "certificate", 60 },
    -- which its TLS library says when it has waited too long to read or write
    { "wantread", 28 },
    { "wantwrite", 28 },
    { "handshake", 35 },
    { "ssl", 35 },
    { "tls", 35 },
    { "closed", 56 },
    { "connection reset", 56 },
    { "no space left on device", 23 },
}

-- the exit code curl would give for what KOReader's own HTTP says went wrong, or nil where curl has no words of its own
function CurlUtil.exitCodeFor(luasocket_err)
    local lower = tostring(luasocket_err):lower()
    for __, known in ipairs(LUASOCKET_ERRORS) do
        if lower:find(known[1], 1, true) then
            return known[2]
        end
    end
end

function CurlUtil.getErrorMeaning(exit_code)
    return CURL_ERRORS[exit_code] or T(_("(curl exit code %1)"), tostring(exit_code))
end

-- those that are the proxy's doing (see also nameProxy)
for __, exit_code in ipairs({ 5, 97 }) do
    Errors.setFix(CurlUtil.getErrorMeaning(exit_code), "proxy")
end
-- and that may be the network's DNS blocking a site (#55)
Errors.setFix(CurlUtil.getErrorMeaning(6), "encrypted_dns")

-- what a Kindle's own curl fails with when connecting to Library Genesis, which it's too old to
local TLS_ERRORS = { [35] = true, [51] = true, [58] = true, [59] = true, [60] = true, [77] = true, [83] = true }
-- and of those, what it fails with when it turns the site's certificate down, as it may not be the site that answered
local CERTIFICATE_ERRORS = { [51] = true, [60] = true, [83] = true }
-- what a curl that can fetch nothing here fails with, crashing or without certificates to check any site's with
local BROKEN_ERRORS = { [77] = true, [132] = true, [134] = true, [135] = true, [136] = true, [139] = true }
-- and what it fails with when it can't find a site, or connect to it in time
local UNREACHABLE_ERRORS = { [6] = true, [7] = true, [28] = true }
CurlUtil.OUTDATED_ERROR = Errors.OUTDATED_CURL

-- whether err is what one of these exit codes means
local function isOneOf(err, exit_codes)
    for exit_code in pairs(exit_codes) do
        if err == CurlUtil.getErrorMeaning(exit_code) then
            return true
        end
    end
    return false
end

-- whether what went wrong was connecting securely, as when the device's clock is wrong and certificates seem invalid
function CurlUtil.isTlsFailure(err)
    return isOneOf(err, TLS_ERRORS)
end

-- whether what went wrong was the site's certificate, which someone else answering in its place wouldn't have
function CurlUtil.isCertificateFailure(err)
    return isOneOf(err, CERTIFICATE_ERRORS)
end

-- whether what went wrong is that curl itself doesn't work here
function CurlUtil.isBroken(err)
    return isOneOf(err, BROKEN_ERRORS)
end

-- whether what went wrong was that the site couldn't be reached at all, as when the device isn't on its network
function CurlUtil.isUnreachable(err)
    return isOneOf(err, UNREACHABLE_ERRORS)
end

-- what goes wrong when a site can't be connected to, or just as well the proxy, or the site from there
local CONNECTION_ERRORS = { [7] = true, [28] = true, [35] = true, [52] = true, [55] = true, [56] = true, [97] = true }

-- err from asking for url, saying which proxy it went through, if any, where that may be what failed
function CurlUtil.nameProxy(err, url)
    local proxy = ProxyUtil.forUrl(url)
    if proxy and isOneOf(err, CONNECTION_ERRORS) then
        local message = T(_("%1, through the proxy %2"), err, ProxyUtil.describe(proxy))
        Errors.setFix(message, "proxy")
        return message
    end
    return err
end

-- what went wrong for curl to exit with exit_code asking for url, or on a Kindle with too old a curl, that and how to
-- update it
function CurlUtil.explainExitCode(exit_code, url)
    if TLS_ERRORS[exit_code] and CurlVersion.isOutdated() then
        return CurlUtil.OUTDATED_ERROR
    end
    return CurlUtil.nameProxy(CurlUtil.getErrorMeaning(exit_code), url)
end

-- file a download can have curl note the headers it's sent down in (see downloadCommand's opts)
function CurlUtil.createHeadersFile()
    return tmpFile(".headers")
end

-- the headers curl has noted so far, none until it's sent any (as they are, with the blank line after each response's)
local function readHeaders(headers_file)
    local f = io.open(headers_file, "r")
    if not f then
        return ""
    end
    local headers = f:read("*a")
    f:close()
    return headers or ""
end

-- how big the download is by the headers curl noted, or nil; they're in before the file, so it needn't be asked first
function CurlUtil.getDownloadSize(headers_file)
    -- from the file's response, the last that sent something, not a redirect's before it, or nil if it doesn't say
    local file_size
    for block in readHeaders(headers_file):gmatch("HTTP[/%d%.]+.-\r?\n\r?\n") do
        if block:match("^HTTP[/%d%.]+ 2%d%d") then
            -- the whole file's size, when only the rest of it was sent, or where the rest ends if it leaves that out
            local last, whole = block:match("[Cc]ontent%-[Rr]ange:%s*bytes%s+%d+%-(%d+)/([%d%*]+)")
            if last then
                file_size = tonumber(whole) or tonumber(last) + 1
            elseif block:match("^HTTP[/%d%.]+ 206") or block:match("[Tt]ransfer%-[Ee]ncoding:%s*[Cc]hunked") then
                -- (a length sent with these isn't the file's)
                file_size = nil
            else
                file_size = tonumber((block:match("[Cc]ontent%-[Ll]ength:%s*(%d+)")))
            end
        end
    end
    return file_size
end

-- the HTTP status the site ended up answering a download with, by the headers curl noted, or nil if it hasn't answered
function CurlUtil.getDownloadStatus(headers_file)
    local last_status
    for status in readHeaders(headers_file):gmatch("HTTP[/%d%.]+ (%d%d%d)") do
        -- (000 being what curl gives when there was no answer, see downloadCommand)
        if status ~= "000" then
            last_status = tonumber(status)
        end
    end
    return last_status
end

-- file a page is fetched into, see fetchCommand
function CurlUtil.createPageFile()
    return tmpFile(".page")
end

-- file that says a page is no longer wanted, for fetchCommand to remove what curl leaves once it has finished
local function abandonedFile(page_file)
    return page_file .. ".abandoned"
end

-- have a page that was called off removed, with its cookies, once curl has it, as it carries on and it can have a login
function CurlUtil.abandonPage(page_file, cookie_file)
    FileUtil.writeFile(abandonedFile(page_file), "")
    -- where it finished just before
    FileUtil.removeFile(page_file)
    FileUtil.removeFile(cookie_file)
end

-- file curl keeps the cookies it's sent in, from one request to the next
function CurlUtil.createCookieFile()
    return tmpFile(".cookies")
end

function CurlUtil.createExitFile()
    return tmpFile(".exitcode")
end

-- ask as a browser does, also with any [ ] or { } in an address as they are, which curl takes as a list of addresses
function CurlUtil.pretendBrowser(curl_cmd)
    return curl_cmd .. " -g -A 'Mozilla/5.0'"
end

-- send the site as the referer, like a browser, as Library Genesis sends empty covers without one
function CurlUtil.setReferer(curl_cmd, url)
    local site = tostring(url):match("^(https?://[^/]+)")
    if not site then
        return curl_cmd
    end
    return string.format("%s -e %s", curl_cmd, ShellUtil.quote(site .. "/"))
end

-- give up once nothing has arrived for this many seconds
local function abortWhenStalled(curl_cmd, seconds)
    return string.format("%s --speed-limit 1 --speed-time %d", curl_cmd, seconds)
end

-- DNS over HTTPS for curl to look sites' names up with: Cloudflare's, by its address, so the network's DNS isn't asked
CurlUtil.DOH_URL = "https://1.1.1.1/dns-query"

-- curl_cmd with DNS over HTTPS where the request is to go with it (see Request) and curl can
function CurlUtil.applyEncryptedDns(curl_cmd, request)
    if request.encrypted_dns and CurlVersion.canUseEncryptedDns() then
        return string.format("%s --doh-url %s", curl_cmd, CurlUtil.DOH_URL)
    end
    return curl_cmd
end

-- write options (each a name and value, or a name) to a file for curl, returning it; or nil and why, which is failure
-- where it can't be written, as when the device's storage is full (what: what they are, for the log)
local function writeConfig(options, what, failure)
    local lines = {}
    for __, option in ipairs(options) do
        local name, value = option[1], option[2]
        if value == nil then
            table.insert(lines, name .. "\n")
        else
            value = tostring(value)
            -- (which would end the option early, and could start another)
            if value:find("%c") then
                LogUtil.warn("could not give curl its option", name .. ", as it has a line break in it")
                return nil, CONFIG_FAILED
            end
            table.insert(lines, string.format('%s = "%s"\n', name, (value:gsub('[\\"]', "\\%0"))))
        end
    end

    local config_file = tmpFile(".config")
    local written, err = FileUtil.writeFile(config_file, table.concat(lines))
    if not written then
        LogUtil.warn("could not write curl's", what, "to", config_file .. ":", err)
        -- leaving none of it, as it can have a password in it
        FileUtil.removeFile(config_file)
        return nil, failure
    end
    return config_file
end

-- a file of curl options (see writeConfig), kept off its command line, which any program can read; or nil and why
function CurlUtil.createConfigFile(options)
    return writeConfig(options, "options", CONFIG_FAILED)
end

-- the options logging curl in to the request's library whichever way it asks, or nil where it needs none
function CurlUtil.loginOptions(request)
    local login = request.login
    if not login then
        return nil
    end
    local options = { { "user", login.username .. ":" .. login.password }, { "anyauth" } }
    -- which older ones would send on from https to http on the same host
    if request.check_certificate and not CurlVersion.isAtLeast("7.83.0") then
        table.insert(options, { "proto-redir", "=https" })
    end
    return options
end

-- what request has that's kept off curl's command line: its proxy and login
local function privateOptions(request)
    local options = CurlUtil.loginOptions(request) or {}
    if request.proxy then
        table.insert(options, 1, { "proxy", request.proxy })
    end
    return options
end

-- curl_cmd with those options, and the file they're in, if any, to remove once it has finished; or nil and why where
-- that couldn't be written, as going without the proxy would show who's asking
local function applyPrivateOptions(curl_cmd, request)
    local options = privateOptions(request)
    if #options == 0 then
        return curl_cmd
    end
    local config_file, err = CurlUtil.createConfigFile(options)
    if not config_file then
        return nil, err
    end
    return string.format("%s -K %s", curl_cmd, ShellUtil.quote(config_file)), config_file
end

-- a command fetching a page to page_file (even an error's), printing its address, redirect if not followed and results,
-- and the file with its proxy and login, if any, which it removes; or nil and why (config_file: other options for curl,
-- if any; cookie_file: curl's, if any, to remove with the page if it's called off, see abandonPage)
function CurlUtil.fetchCommand(url, page_file, answer_timeout, page_timeout, config_file, cookie_file)
    local request = Request.new(url)

    local cmd = string.format("curl -sL -o %s %s", ShellUtil.quote(page_file), ShellUtil.quote(url))
    if CurlVersion.canDecompress() then
        -- a page of search results is a tenth of the size compressed, and Library Genesis sends them slowly
        cmd = cmd .. " --compressed"
    end
    cmd = CurlUtil.pretendBrowser(cmd)
    cmd = CurlUtil.setReferer(cmd, url)
    cmd = string.format(
        "%s --connect-timeout %d --max-time %d --max-filesize %d",
        cmd,
        request:connectTimeout(answer_timeout),
        page_timeout,
        Request.MAX_PAGE_SIZE
    )
    cmd = abortWhenStalled(cmd, FETCH_STALL_TIME)
    cmd = CurlUtil.applyEncryptedDns(cmd, request)
    local private_file
    cmd, private_file = applyPrivateOptions(cmd, request)
    if not cmd then
        return nil, private_file
    end
    -- each file of options, removed once curl has finished with it
    local config_files = {}
    if private_file then
        table.insert(config_files, ShellUtil.quote(private_file))
    end
    if config_file then
        cmd = string.format("%s -K %s", cmd, ShellUtil.quote(config_file))
        table.insert(config_files, ShellUtil.quote(config_file))
    end
    local abandoned = ShellUtil.quote(abandonedFile(page_file))
    local leftovers = { ShellUtil.quote(page_file), abandoned, cookie_file and ShellUtil.quote(cookie_file) }

    cmd = string.format(
        '(%s -w %s; exit_code=$?; %sif [ -e %s ]; then rm -f %s; fi; echo " $exit_code") 2>/dev/null',
        cmd,
        ShellUtil.quote("%{url_effective} %{redirect_url} %{http_code}"),
        #config_files > 0 and "rm -f " .. table.concat(config_files, " ") .. "; " or "",
        abandoned,
        table.concat(leftovers, " ")
    )
    return cmd, private_file
end

-- file downloadMultiple has curl write each transfer's result to
function CurlUtil.getResultsFile(config_file)
    return config_file .. ".results"
end

-- exit code of each file downloaded by downloadMultiple, by path, then the HTTP status it was sent with
function CurlUtil.getTransferResults(results_file)
    local results, statuses = {}, {}
    local f = io.open(results_file, "r")
    if not f then
        return results, statuses
    end
    for line in f:lines() do
        local exit_code, status, path = line:match("^(%d+) (%d+) (.+)$")
        if exit_code then
            results[path], statuses[path] = tonumber(exit_code), tonumber(status)
        end
    end
    f:close()
    return results, statuses
end

-- whether a file from downloadMultiple downloaded, going by curl's exit code when it didn't say for each file
function CurlUtil.isTransferComplete(results, filepath, exit_code)
    if next(results) then
        exit_code = results[filepath]
    end
    return exit_code == 0 and FileUtil.getSize(filepath) > 0
end

-- the command downloading url to filepath and its exit file, or nil and why; opts, all optional: resume carries on from
-- what's there, also on retries, headers_file is noted down in, and stall_time is how long nothing can arrive for
local function downloadCommand(download_url, filepath, max_time, opts)
    opts = opts or {}
    local request = Request.new(download_url)

    local cmd = string.format("curl -sL -f -o %s %s", ShellUtil.quote(filepath), ShellUtil.quote(download_url))
    if opts.resume then
        cmd = cmd .. " -C -"
    end
    cmd = CurlUtil.pretendBrowser(cmd)
    cmd = CurlUtil.setReferer(cmd, download_url)
    cmd = string.format("%s --retry 2 --retry-delay 2 --connect-timeout %d", cmd, request:connectTimeout(15))
    if max_time then
        cmd = string.format("%s --max-time %d --retry-max-time %d", cmd, max_time, max_time)
    end
    if opts.stall_time then
        cmd = abortWhenStalled(cmd, opts.stall_time)
    end
    cmd = CurlUtil.applyEncryptedDns(cmd, request)
    local config_file
    cmd, config_file = applyPrivateOptions(cmd, request)
    if not cmd then
        return nil, config_file
    end
    if opts.headers_file then
        -- adding the status it ended up with, as before 7.75 curl leaves out the headers of an error
        local headers_file = ShellUtil.quote(opts.headers_file)
        local status_line = ShellUtil.quote("HTTP/1.1 %{http_code}\\n")
        cmd = string.format("%s -D %s -w %s >> %s", cmd, headers_file, status_line, headers_file)
    end

    local exit_file = CurlUtil.createExitFile()
    -- without the link, which can carry a temporary key
    LogUtil.debug("curl downloading from", LogUtil.site(download_url), "to", filepath)
    return BackgroundProcess.saveExitCode(cmd, exit_file, config_file), exit_file
end

-- download url to filepath in the background, returning its pid and the file its exit code is saved in, or nil and why
function CurlUtil.startDownload(download_url, filepath, max_time, opts)
    local cmd, exit_file = downloadCommand(download_url, filepath, max_time, opts)
    if not cmd then
        return nil, exit_file
    end
    local pid, err = BackgroundProcess.spawn(cmd)
    if not pid then
        return nil, err
    end
    return pid, exit_file
end

-- download url to filepath, holding KOReader up until it has: true, or nil and what went wrong, leaving nothing behind
function CurlUtil.download(download_url, filepath, max_time, opts)
    local cmd, exit_file = downloadCommand(download_url, filepath, max_time, opts)
    if not cmd then
        return nil, exit_file
    end
    os.execute(cmd)

    local exit_code = BackgroundProcess.getExitCode(exit_file)
    if exit_code == 0 and FileUtil.getSize(filepath) > 0 then
        LogUtil.debug("downloaded", filepath)
        return true
    end
    local site = LogUtil.site(download_url)
    local err
    if not exit_code then
        err = Errors.START_FAILED
        LogUtil.warn("could not start curl to download from", site)
    elseif exit_code == 0 then
        err = _("download produced empty file")
        LogUtil.warn(string.format("download from %s to %q produced an empty file", site, filepath))
    else
        err = CurlUtil.getErrorMeaning(exit_code)
        LogUtil.warn("download from", site, "to", filepath, "failed: curl exit code", exit_code, "(" .. err .. ")")
    end
    FileUtil.removeFile(exit_file)
    FileUtil.removeFile(filepath)
    return nil, err
end

-- download each url to its filepath, num_parallel_jobs at once, giving up on those that take too long, so they don't
-- hold up the rest (opts.stall_time: also once nothing of one has arrived for that many seconds); in the background,
-- its pid, exit file and config file (see getResultsFile), or 3 nils and why, otherwise how many downloaded
function CurlUtil.downloadMultiple(download_urls, filepaths, background, num_parallel_jobs, enable_retry, timeout, opts)
    local batch = Request.batch(download_urls)
    -- going without a login curl can't be given, as what's downloaded may not need it
    if batch.login and (batch.login.username .. batch.login.password):find("%c") then
        batch.login = nil
    end
    -- the proxy and library's login are given once for all
    local options = privateOptions(batch)
    for i, download_url in ipairs(download_urls) do
        -- an address with a line break in it would add lines of its own to the config file, so leave it out
        if StringUtil.isSafeUrl(download_url) and not filepaths[i]:find("%c") then
            table.insert(options, { "url", download_url })
            table.insert(options, { "output", filepaths[i] })
        else
            LogUtil.warn("left out a download from", LogUtil.site(download_url), "as its address can't be used")
        end
    end
    local config_file, config_err =
        writeConfig(options, "list of files to download", _("could not write the list of files for curl"))
    if not config_file then
        if background then
            return nil, nil, nil, config_err
        end
        return 0
    end

    local cmd = string.format('curl -sL -f --config "%s"', config_file)
    cmd = CurlUtil.pretendBrowser(cmd)
    -- covers for a page of search results all come from the same site
    cmd = CurlUtil.setReferer(cmd, download_urls[1])
    if enable_retry then
        cmd = cmd .. " --retry 2 --retry-delay 2"
    end
    cmd = string.format("%s --connect-timeout %d --max-time %d", cmd, batch:connectTimeout(timeout), timeout * 2)
    if opts and opts.stall_time then
        cmd = abortWhenStalled(cmd, opts.stall_time)
    end
    -- which older ones don't have, and fail on, downloading them one after another instead
    if CurlVersion.isAtLeast("7.66.0") then
        cmd = string.format("%s --parallel --parallel-max %d", cmd, num_parallel_jobs)
    end
    -- a connection per file at once, as Library Genesis never lets them share: covers arrive in a third of the time
    if CurlVersion.isAtLeast("7.68.0") then
        cmd = cmd .. " --parallel-immediate"
    end
    cmd = CurlUtil.applyEncryptedDns(cmd, batch)
    -- each file's result, as some may fail, to stderr where curl can, which is unbuffered, so each shows once done
    local results_file = CurlUtil.getResultsFile(config_file)
    local write_out, redirect = "%{exitcode} %{http_code} %{filename_effective}\\n", ">"
    if CurlVersion.isAtLeast("7.63.0") then
        write_out, redirect = "%{stderr}" .. write_out, "2>"
    end
    cmd = string.format("%s -w %s %s %s", cmd, ShellUtil.quote(write_out), redirect, ShellUtil.quote(results_file))

    local exit_file = CurlUtil.createExitFile()
    cmd = BackgroundProcess.saveExitCode(cmd, exit_file)
    LogUtil.debug("curl parallel download command", cmd)

    if background then
        local pid, err = BackgroundProcess.spawn(cmd)
        if not pid then
            FileUtil.removeFile(config_file)
            FileUtil.removeFile(exit_file)
            return nil, nil, nil, err
        end
        return pid, exit_file, config_file
    end

    os.execute(cmd)

    local exit_code = BackgroundProcess.getExitCode(exit_file)
    if exit_code ~= 0 then
        LogUtil.warn("parallel download command failed:", CurlUtil.getErrorMeaning(exit_code))
    end
    local results = CurlUtil.getTransferResults(results_file)
    FileUtil.removeFile(config_file)
    FileUtil.removeFile(results_file)
    local successful_count = 0
    for __, filepath in ipairs(filepaths) do
        if CurlUtil.isTransferComplete(results, filepath, exit_code) then
            successful_count = successful_count + 1
        else
            FileUtil.removeFile(filepath)
        end
    end
    return successful_count
end

return CurlUtil
