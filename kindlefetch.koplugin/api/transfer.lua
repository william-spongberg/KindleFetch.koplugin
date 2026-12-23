local UIManager = require("ui/uimanager")
local BD = require("ui/bidi")
local NetworkMgr = require("ui/network/manager")
local LogUtil = require("util.logutil")
local FileUtil = require("util.fileutil")
local Book = require("api.book")
local CurlUtil = require("util.curlutil")
local BackgroundProcess = require("util.backgroundprocess")
local FileCheck = require("util.filecheck")
local HttpUtil = require("util.httputil")
local Request = require("util.request")
local Errors = require("util.errors")
local Guard = require("util.guard")
local T = require("ffi/util").template
local _ = require("gettext")

-- a book downloading to a .part file, moved into place once whole, so half a book never looks whole or replaces one
local Transfer = {
    -- what it's doing: finding its link, downloading (paused while Wi-Fi's off), checking it, then done or failed
    FINDING_LINK = "finding link",
    DOWNLOADING = "downloading",
    PAUSED = "paused",
    CHECKING = "checking",
    DONE = "done",
    FAILED = "failed",
}
Transfer.__index = Transfer

-- constants
local DOWNLOAD_POLL_INTERVAL = 0.5
-- a download that hasn't received anything for this many seconds is given up on, rather than waited on forever
local DOWNLOAD_STALL_TIME = 30
-- and once it hasn't for this many, the progress says it has stalled, as it may be a while before curl tries again
local STALL_NOTICE_TIME = 10
-- how long to wait for a busy site, as curl waits as long as it's asked to before it tries again, which can be hours
local MAX_BUSY_WAIT = 30
-- what curl gives up with when the book's server doesn't answer or stops sending, rather than e.g. storage being full
local SERVER_FAILURES = { [6] = true, [7] = true, [28] = true, [52] = true, [56] = true }
-- and when the connection drops partway, or can't be made again yet, as Wi-Fi has just come back, which it doesn't try
-- again after itself, how many times to carry on from there
local DROPPED = { [6] = true, [7] = true, [16] = true, [18] = true, [52] = true, [56] = true, [92] = true }
local MAX_DROPS = 2
-- and where nothing answers though the Wi-Fi is on, as with a phone's in a tunnel, or something else does in the site's
-- place, as a hotel's does once its login runs out, how long to wait before each go: a few minutes in all
local OUT_OF_REACH = { [6] = true, [7] = true, [28] = true, [51] = true, [60] = true }
local NOT_THE_SITE = { [51] = true, [60] = true }
local OUTAGE_WAITS = { 2, 5, 10, 15, 30, 30, 30, 30 }
-- what it ends with when it couldn't be written: all, part or none of it arriving
local STORAGE_FAILURES = { [0] = true, [18] = true, [23] = true }
-- how often a download that's waiting for Wi-Fi checks whether it's back, as KOReader doesn't say so on every device
local RECONNECT_POLL_INTERVAL = 2

-- what a site listed a book's file as, to check what arrives against (see check): its md5 and size, where valid
local function expectedFile(listed)
    listed = type(listed) == "table" and listed or {}
    local md5 = type(listed.md5) == "string" and #listed.md5 == 32 and listed.md5:match("^%x+$")
    local bytes = tonumber(listed.bytes)
    return {
        md5 = md5 and md5:lower() or nil,
        bytes = bytes and bytes > 0 and bytes or nil,
    }
end

local function folderOf(filepath)
    local folder = filepath:match("^(.*)/[^/]*$")
    return folder ~= "" and folder or "/"
end

local function fullError(folder)
    local why = _("books can't be saved in %1, as it's full, so make some room or choose another folder")
    return T(why, BD.dirpath(folder))
end

-- why a book can't be saved at filepath, or nil: its folder is gone, read-only or full
function Transfer.cantSaveTo(filepath)
    local folder = folderOf(filepath)
    local ok, err = FileUtil.checkWritableDir(folder)
    if ok then
        return nil
    end
    LogUtil.warn("can't download to", folder, "as", err)
    if err == FileUtil.FULL then
        return fullError(folder)
    end
    return T(_("books can't be saved in %1, as %2, so choose another folder"), BD.dirpath(folder), err)
end

-- how long a storage counts as full for once a download has failed for that, and until when each does: those that fail
-- along with it find room again, as what had arrived of it has been removed
local FULL_FOR = 10
local full_until = {}

-- why what was downloading to part_path couldn't be written, or nil if it could, as far as can be told (before it's
-- removed): curl says so itself with 23, unless it was KOReader's own storage, with tmp_dir, that was full
local function storageError(part_path, tmp_dir, exit_code)
    local err = Transfer.cantSaveTo(part_path)
    if not err and not FileUtil.checkWritableDir(tmp_dir) then
        return Errors.STORAGE_FULL
    end
    local folder = folderOf(part_path)
    local storage = select(2, FileUtil.freeSpace(folder)) or folder
    if not err and (exit_code == 23 or os.time() < (full_until[storage] or 0)) then
        err = fullError(folder)
    end
    if err == fullError(folder) then
        full_until[storage] = os.time() + FULL_FOR
    end
    return err
end

-- the download of fields.book from fields.site to fields.filepath, shown by fields.progress_widget, then on_over (see
-- close) and callback(ok, err, filepath, hidden, renamed), hidden being whether its progress was, and renamed whether
-- filepath had to be another, as there's a file there now, and overwrite isn't set. others() is every download there is
-- (see hasRoom), and on_pause() is called when it starts or stops waiting for Wi-Fi, on_link_failed(url), where given,
-- when the site fails to send the book, and on_relink(failed_url, hidden), where given, asks for another link
function Transfer.new(fields)
    local transfer = setmetatable(fields, Transfer)
    transfer.state = Transfer.FINDING_LINK
    transfer.part_path = fields.filepath .. ".part"
    -- so that curl carries on from where a download that stalled got to, rather than starting it again
    transfer.carry_on = true
    transfer.drops = 0
    transfer.expected = {}
    transfer.started = os.time()
    return transfer
end

-- whether it's over, done or not
function Transfer:isOver()
    return self.state == Transfer.DONE or self.state == Transfer.FAILED
end

-- stop showing and following it (see on_over in new), as it's over in state
function Transfer:close(state)
    self.state = state
    self.progress_widget:close()
    self.on_over()
end

-- remove what's noted down about it while it downloads, once its .part file is gone
function Transfer:tidyUp()
    FileUtil.removeFile(self.headers_file)
    FileUtil.removeFile(self.part_note)
end

-- start the download in the background with curl, or KOReader's HTTP where a device has none, as a Kobo can (#63)
function Transfer:spawn()
    local request = Request.new(self.download_url)
    local transport = self.transport or HttpUtil.transport(request)
    local pid, exit_file_or_err = transport.startDownload(request, self.part_path, {
        headers_file = self.headers_file,
        stall_time = DOWNLOAD_STALL_TIME,
        -- (which KOReader's HTTP can't, starting from the beginning)
        resume = self.carry_on,
    })
    if not pid then
        return false, exit_file_or_err
    end
    self.process = BackgroundProcess.new(pid, exit_file_or_err)
    return true
end

-- download the book from url, the link found for it, checking it against what the site listed it as (see check)
function Transfer:download(url, listed)
    self.download_url = url
    self.expected = expectedFile(listed)
    -- note down the headers curl is sent, which say how big the book is
    self.headers_file = CurlUtil.createHeadersFile()
    -- and what it's downloading to, to remove at the next start if KOReader crashes
    self.part_note = CurlUtil.notePartFile(self.part_path)
    self.state = Transfer.DOWNLOADING

    -- what's left of an earlier download of the same name may be another book, so curl mustn't carry on from it
    FileUtil.removeFile(self.part_path)

    -- start background curl downloader
    local started, spawn_err = self:spawn()
    if not started then
        LogUtil.warn("could not start curl to download:", spawn_err)
        self:tidyUp()
        self:close(Transfer.FAILED)
        self.callback(false, spawn_err or Errors.START_FAILED, nil, not self.progress_widget.is_visible)
        return
    end

    -- which takes a few seconds, and sometimes many more, before the book starts to arrive
    self.progress_widget:update(0, T(_("Waiting for %1..."), self.site.NAME))
    self:pollIn(DOWNLOAD_POLL_INTERVAL)
end

-- stop the download, keeping what arrived (see resume), saying status, or that it's waiting for Wi-Fi while that's off,
-- rather than failing as if the site had
function Transfer:pause(why, status)
    -- (nor once it has all arrived, and is being checked, see check)
    if self.state ~= Transfer.DOWNLOADING or self.progress_widget.cancelled then
        return
    end
    self.state = Transfer.PAUSED
    -- (whose exit code isn't looked at)
    self.process:stop()
    LogUtil.info(
        string.format(
            "pausing the download of %q at %d bytes, as %s",
            self.book.title,
            FileUtil.getSize(self.part_path),
            why
        )
    )
    if status then
        self.progress_widget:update(self.progress_widget.percentage or 0, status)
    else
        self:awaitWifi()
    end
end

function Transfer:callOff()
    LogUtil.info(
        string.format("download of %q cancelled at %d bytes", self.book.title, FileUtil.getSize(self.part_path))
    )
    if self.process then
        self.process:kill()
        FileUtil.removeFile(self.part_path)
    end
    self:finish(false, Errors.CANCELLED)
end

-- stop as soon as Cancel is tapped, being called off at once where nothing's going on until it's next checked on
function Transfer:onCancel()
    if self.state == Transfer.PAUSED or self.waiting_to_start then
        self:callOff()
    elseif self.process then
        self.process:kill()
    end
end

-- say a paused download is waiting for Wi-Fi, which can take hours (see on_pause in new)
function Transfer:awaitWifi()
    if self.awaiting_wifi then
        return
    end
    self.awaiting_wifi = true
    self.progress_widget:update(self.progress_widget.percentage or 0, _("Waiting for Wi-Fi..."))
    self.on_pause()
end

-- before it has a link, call start(hidden) in its place once connected, hidden being whether its progress is by then,
-- after a moment where pause
function Transfer:whenConnected(start, pause)
    if self:isOver() then
        return
    end
    -- (having waited for a moment first, as it may only just be)
    if NetworkMgr:isConnected() and (self.waiting_to_start or not pause) then
        self:close(Transfer.FAILED)
        start(not self.progress_widget.is_visible)
        return
    end
    self.waiting_to_start = true
    Guard.scheduleIn(RECONNECT_POLL_INTERVAL, "waiting for Wi-Fi to download a book", function()
        self:whenConnected(start, pause)
    end, function(err)
        self:abandon(err)
    end)
end

-- resume a paused one from what arrived, with the same link (a new one can count as another Z-Library download)
function Transfer:resume()
    if self.state ~= Transfer.PAUSED then
        return true
    end
    LogUtil.info(string.format("carrying on with the download of %q", self.book.title))
    self.state = Transfer.DOWNLOADING
    self.awaiting_wifi = false
    self.on_pause()
    self.carry_on = true
    self.resumed = true
    -- (unlike resumed, only where there was a link before, see retry)
    self.carried_on = true
    self.quiet_polls = 0
    FileUtil.removeFile(self.process.exit_file)
    local started, err = self:spawn()
    if not started then
        LogUtil.warn("could not start curl to carry on with the download:", err)
        FileUtil.removeFile(self.part_path)
        self:finish(false, err)
        return false
    end
    self.progress_widget:update(self.progress_widget.percentage or 0, T(_("Waiting for %1..."), self.site.NAME))
    return true
end

-- check on the download again in this many seconds (see poll), abandoning it once something goes wrong
function Transfer:pollIn(seconds)
    Guard.scheduleIn(seconds, "checking on a download", function()
        self:poll()
    end, function(err)
        self:abandon(err)
    end)
end

-- ask for another link (see on_relink in new), looking it up without holding KOReader up, as when it was started
function Transfer:relink()
    self:close(Transfer.FAILED)
    FileUtil.removeFile(self.part_path)
    self:tidyUp()
    UIManager:forceRePaint()
    self.on_relink(self.download_url, not self.progress_widget.is_visible)
end

-- try again when a download fails or isn't the book: from the start where the site can't resume, or with another link
function Transfer:retry(exit_code, http_status, bad_book)
    local instead = not bad_book
        and not self.transport
        and HttpUtil.transportInstead(Request.new(self.download_url), exit_code)
    if bad_book then
        -- (which can't be carried on from)
        FileUtil.removeFile(self.part_path)
    elseif instead or exit_code == 33 and self.carry_on then
        LogUtil.info(
            "downloading the book again from the beginning,",
            instead and "with KOReader's own HTTP, as curl can't: " .. CurlUtil.getErrorMeaning(exit_code)
                or "as the site can't carry on from where it stopped"
        )
        self.transport = instead or nil
        self.carry_on = false
        FileUtil.removeFile(self.part_path)
        local started, spawn_err = self:spawn()
        if not started then
            LogUtil.warn("could not start curl to try again:", spawn_err)
            FileUtil.removeFile(self.part_path)
            self:finish(false, spawn_err or _("download failed and could not be tried again"))
            return true
        end
        self:pollIn(DOWNLOAD_POLL_INTERVAL)
        return true
    end

    -- (or doesn't carry on after the connection dropped, as links stop working after a while)
    local server_failed = http_status and http_status >= 500 or SERVER_FAILURES[exit_code] or self.drops > 0
    if self.on_link_failed and (bad_book or server_failed or http_status) then
        self.on_link_failed(self.download_url)
    end
    -- as overnight, with the device asleep
    local ran_out = self.carried_on and http_status and http_status >= 400 and http_status < 500 and http_status ~= 429
    if self.on_relink and (ran_out or not self.relink_only_once_run_out and (bad_book or server_failed)) then
        LogUtil.info(
            "asking for another download link, as",
            ran_out and "this one seems to have run out"
                or "the server the link went to " .. (bad_book and "didn't send the book" or "failed")
        )
        self:relink()
        return true
    end
    return false
end

-- why the download failed, by curl's exit code and how much had arrived, naming the site where the connection did
function Transfer:explainFailure(exit_code, size)
    local err = CurlUtil.explainExitCode(exit_code, self.download_url)
    -- (18 says as much)
    local connection_failed = exit_code ~= 18 and (SERVER_FAILURES[exit_code] or DROPPED[exit_code])
    if err == CurlUtil.OUTDATED_ERROR or not connection_failed then
        return err
    end
    return size > 0 and T(_("%1 stopped sending the book (%2)"), self.site.NAME, err)
        or Errors.noAnswer(self.site.NAME, err)
end

-- what arrived isn't the book (see check), so try again (see retry), or fail with err
function Transfer:reject(err)
    if not self:retry(nil, nil, true) then
        self:finish(false, err)
    end
end

-- work out the book's md5 a piece at a time, between whatever else KOReader is doing, as a large book takes a while
function Transfer:pollChecksum()
    local book, checksum = self.book, self.checksum
    if self.progress_widget.cancelled then
        LogUtil.info(string.format("download of %q cancelled while checking it", book.title))
        checksum:close()
        self.checksum = nil
        FileUtil.removeFile(self.part_path)
        self:finish(false, Errors.CANCELLED)
        return
    end

    local md5, err = checksum:step()
    if md5 == nil then
        Guard.nextTick("checking a downloaded book", function()
            self:pollChecksum()
        end, function(step_err)
            self:abandon(step_err)
        end)
        return
    end
    self.checksum = nil
    if not md5 then
        -- which isn't for this to say, as it has arrived
        LogUtil.warn(string.format("could not read %q to check it: %s", book.title, tostring(err)))
        self:finish(true)
    elseif md5 ~= self.expected.md5 then
        LogUtil.warn(string.format("%q has the md5 %s, rather than the %s listed", book.title, md5, self.expected.md5))
        self:reject(_("the file that downloaded doesn't match the one listed, and may be damaged"))
    else
        LogUtil.info("it has the md5 listed")
        self:finish(true)
    end
end

-- check what arrived is the book, not e.g. a web page saying the site is busy: by how it starts and ends, or its md5
function Transfer:check()
    local book = self.book
    -- it has finished, so Cancel has nothing to stop (collecting KOReader's own process, if that downloaded it)
    self.process:collect()

    local problem, start = FileCheck.problem(self.part_path, book.file_type)
    if problem == "web page" then
        LogUtil.warn(string.format("a web page arrived in place of %q: %s", book.title, start))
        self:reject(T(_("%1 sent a web page rather than the book, try again later"), self.site.NAME))
        return
    elseif problem then
        LogUtil.warn(string.format("what arrived of %q isn't %s: %s", book.title, book.file_type, start))
        self:reject(T(_("the file that downloaded isn't the %1 it should be"), book.file_type:upper()))
        return
    end

    -- (but not a PDF, which KOReader can still read without its end, nor what's as the site lists it)
    if not self.expected.md5 and book.file_type ~= "pdf" and FileCheck.isCutOff(self.part_path) then
        LogUtil.warn(string.format("%q stops partway, though it's as big as the site said", book.title))
        self:reject(_("the file that downloaded stops partway, so it's damaged"))
        return
    end

    local checksum = self.expected.md5 and FileCheck.md5(self.part_path)
    if not checksum then
        self:finish(true)
        return
    end
    self.state = Transfer.CHECKING
    self.checksum = checksum
    self.progress_widget:update(1, _("Checking the book..."))
    Guard.nextTick("checking a downloaded book", function()
        self:pollChecksum()
    end, function(err)
        self:abandon(err)
    end)
end

-- how many bytes in the units that suit a file of total, in kB where it's too small for MB, or without where bare
local function sizeText(bytes, total, bare)
    if total < 1024 * 1024 then
        return string.format(bare and "%d" or "%d kB", math.floor(bytes / 1024 + 0.5))
    end
    return string.format(bare and "%.1f" or "%.1f MB", bytes / (1024 * 1024))
end

-- whether there's room for the rest of the book, once it's known how big it is, besides that of those there was room
-- for before, as downloading more at once than there's room for would leave none of them whole
function Transfer:hasRoom()
    local free, storage = FileUtil.freeSpace(folderOf(self.part_path))
    if not free then
        return true
    end
    local wanted = self.total_size - FileUtil.getSize(self.part_path)
    for __, other in pairs(self.others and self.others() or {}) do
        if other ~= self and other.has_room and not other:isOver() then
            if select(2, FileUtil.freeSpace(folderOf(other.part_path))) == storage then
                free = free - math.max(0, other.total_size - FileUtil.getSize(other.part_path))
            end
        end
    end
    -- (all of it may have arrived already)
    self.has_room = wanted <= 0 or wanted + FileUtil.MIN_ROOM <= free
    if not self.has_room then
        LogUtil.warn(string.format("no room for the %d bytes left of %q, with %d free", wanted, self.book.title, free))
    end
    return self.has_room
end

-- whether the site has only answered with an error for a while, counted like a stall (see poll)
function Transfer:isBusyForLong()
    local status = self.quiet_polls > 0 and CurlUtil.getDownloadStatus(self.headers_file)
    self.busy_polls = status and status >= 400 and (self.busy_polls or 0) + 1 or 0
    return self.busy_polls * DOWNLOAD_POLL_INTERVAL >= MAX_BUSY_WAIT
end

-- when the connection drops partway, carry on from there in a moment: whether it will
function Transfer:carryOnLater(exit_code, size)
    -- (nothing having arrived since Wi-Fi came back counts too)
    local partway = self.resumed or size > 0
    -- as many times again once more has arrived
    if size > (self.furthest or 0) then
        self.furthest = size
        self.drops = 0
    end
    local waits = OUT_OF_REACH[exit_code] and OUTAGE_WAITS
    if not partway or not (waits or DROPPED[exit_code]) or self.drops >= (waits and #waits or MAX_DROPS) then
        return false
    end
    self.drops = self.drops + 1
    self:pause(
        "the connection dropped",
        NOT_THE_SITE[exit_code] and _("The Wi-Fi may need logging into, trying again...")
            or _("The connection dropped, trying again...")
    )
    self:pollIn(waits and waits[self.drops] or RECONNECT_POLL_INTERVAL)
    return true
end

-- check on the download until it's over, showing its progress, then finish with whether it worked
function Transfer:poll()
    if self:isOver() then
        return
    end
    local book, part_path, progress_widget = self.book, self.part_path, self.progress_widget
    if progress_widget.cancelled then
        self:callOff()
        return
    end

    -- waiting for Wi-Fi (see pause), checked for here too, as KOReader doesn't say it's back on every device
    if self.state == Transfer.PAUSED then
        if not NetworkMgr:isConnected() then
            self:awaitWifi()
        elseif not self.sleeping and not self:resume() then
            return
        end
        self:pollIn(self.state == Transfer.PAUSED and RECONNECT_POLL_INTERVAL or DOWNLOAD_POLL_INTERVAL)
        return
    end

    local bytes_downloaded = FileUtil.getSize(part_path)
    -- count checks that find nothing new to tell a stall, rather than time it, as the clock can be put back or jump
    if bytes_downloaded ~= self.last_size then
        self.last_size = bytes_downloaded
        self.quiet_polls = 0
    else
        self.quiet_polls = (self.quiet_polls or 0) + 1
    end
    local stalled = bytes_downloaded > 0 and self.quiet_polls * DOWNLOAD_POLL_INTERVAL >= STALL_NOTICE_TIME

    -- curl notes down the headers it's sent, which say how big the book is, before the book starts to arrive
    if not self.total_size and bytes_downloaded > 0 then
        self.total_size = CurlUtil.getDownloadSize(self.headers_file)
        if self.total_size then
            LogUtil.info("the file is", self.total_size, "bytes")
            if not self:hasRoom() then
                self.process:stop()
                FileUtil.removeFile(part_path)
                local why = _("there isn't enough room for it in %1, so make some or choose another folder")
                self:finish(false, T(why, BD.dirpath(folderOf(part_path))))
                return
            end
        end
    end
    local total_size = self.total_size

    -- about how big the site lists it as, where that isn't known until it's all there, as with KOReader's own HTTP
    local is_listed = not total_size
    local size_shown = total_size or self.expected.bytes or Book.parseSize(book.file_size)
    -- cap at 99% while still in progress and under the total size
    if size_shown and size_shown > 0 and bytes_downloaded > 0 and bytes_downloaded <= size_shown then
        local percentage = math.min(bytes_downloaded / size_shown, 0.99)
        progress_widget:update(
            percentage,
            stalled and T(_("Stalled at %1%, retrying..."), math.floor(percentage * 100))
                or string.format(
                    is_listed and _("%d%% · %s of about %s") or _("%d%% · %s / %s"),
                    math.floor(percentage * 100),
                    sizeText(bytes_downloaded, size_shown, true),
                    sizeText(size_shown, size_shown)
                )
        )
    elseif bytes_downloaded > 0 then
        -- the size wasn't known, or was wrong
        local size = sizeText(bytes_downloaded, bytes_downloaded)
        progress_widget:update(
            progress_widget.percentage or 0,
            stalled and T(_("Stalled at %1, retrying..."), size) or size
        )
    end

    LogUtil.debug("download progress", {
        title = book.title,
        id = book.id,
        bytes_downloaded = bytes_downloaded,
        total_size = total_size,
    })

    local exit_code, running = self.process:poll()
    if not exit_code and self:isBusyForLong() then
        LogUtil.info(LogUtil.site(self.download_url), "is still too busy, so giving up on it")
        self.process:stop()
        exit_code = 22
    elseif not exit_code and bytes_downloaded == 0 and not FileUtil.isValidDirectory(self.part_path:match("^.*/")) then
        -- e.g. with the SD card it's on, which curl may not notice, and would carry on to the end
        LogUtil.info("the folder being downloaded to is gone, so stopping")
        self.process:stop()
        exit_code = 23
    end
    if exit_code then
        local final_size = FileUtil.getSize(part_path)

        -- check if completed successfully
        local seconds = os.time() - self.started
        if exit_code == 0 and final_size and final_size > 0 then
            -- the size last sent (a retry's can differ), or else listed, as curl can miss the site stopping partway
            total_size = CurlUtil.getDownloadSize(self.headers_file) or total_size
            local expected_size = total_size or self.expected.bytes
            if expected_size and final_size < expected_size then
                LogUtil.warn(
                    string.format("only %d of the %d bytes of %q arrived", final_size, expected_size, book.title)
                )
                -- as curl says when it does notice
                exit_code = 18
            elseif total_size and final_size > total_size then
                -- (but not bigger than listed, as e.g. Calibre changes books while sending them)
                LogUtil.warn(
                    string.format("%d bytes of %q arrived, rather than the %d sent", final_size, book.title, total_size)
                )
                self:reject(_("the file that downloaded is bigger than the one sent, and may be damaged"))
                return
            elseif not expected_size and FileCheck.isCutOff(part_path) then
                -- (which nothing else tells, as the site didn't say how big it is)
                LogUtil.warn(string.format("%q stops partway, at %d bytes", book.title, final_size))
                exit_code = 18
            else
                progress_widget:update(1, "100%")
                LogUtil.info(
                    string.format(
                        "downloaded %q: %d bytes%s in %ds",
                        book.title,
                        final_size,
                        expected_size and expected_size ~= final_size and " (expected " .. expected_size .. ")" or "",
                        seconds
                    )
                )
                self:check()
                return
            end
        end

        -- the error the site answered with, when that's why curl gave up
        local http_status = exit_code == 22 and CurlUtil.getDownloadStatus(self.headers_file) or nil
        if http_status and http_status < 400 then
            http_status = nil
        end
        LogUtil.warn(
            string.format(
                "download of %q from %s failed after %ds: curl exit code %d (%s%s), %d of %s bytes",
                book.title,
                LogUtil.site(self.download_url),
                seconds,
                exit_code,
                exit_code == 0 and "empty file" or CurlUtil.getErrorMeaning(exit_code),
                http_status and ", HTTP " .. http_status or "",
                final_size or 0,
                tostring(total_size or "unknown")
            )
        )

        -- Wi-Fi went off unannounced, not the site failing: carry on once it's back, as trying again now can't work
        if (SERVER_FAILURES[exit_code] or DROPPED[exit_code]) and not NetworkMgr:isConnected() then
            -- (which is a fresh start)
            self.drops = 0
            self:pause("Wi-Fi is off")
            self:pollIn(RECONNECT_POLL_INTERVAL)
            return
        end

        if self:carryOnLater(exit_code, final_size) then
            return
        end

        -- (whose certificate was right for what has arrived)
        local not_the_site = NOT_THE_SITE[exit_code] and (self.furthest or 0) > 0
        if not not_the_site and self:retry(exit_code, http_status) then
            return
        end

        -- (before making room by removing what arrived)
        local tmp_dir = folderOf(self.headers_file)
        local storage_err = STORAGE_FAILURES[exit_code] and storageError(part_path, tmp_dir, exit_code)
        FileUtil.removeFile(part_path)
        local err = storage_err
            or exit_code == 0 and T(_("%1 sent an empty file, try again later"), self.site.NAME)
            or self:explainFailure(exit_code, final_size or 0)
        if http_status == 401 and self.site.library then
            -- a library that turned its login down (see OpdsSearch)
            err = Errors.LIBRARY_LOGIN
        elseif not_the_site then
            err = Errors.WIFI_LOGIN
        elseif self.site.library and OUT_OF_REACH[exit_code] then
            err = Errors.LIBRARY_UNREACHABLE
        elseif http_status == 404 or http_status == 410 then
            err = T(_("%1 no longer has this book, so search for it again"), self.site.NAME)
        elseif http_status then
            -- its servers failing, as they do while very busy, rather than e.g. the book not being there
            err = (http_status >= 500 or http_status == 429)
                    and T(_("%1 is too busy to send books right now, try again in a few minutes"), self.site.NAME)
                or T(_("%1 answered with an error (HTTP %2)"), self.site.NAME, http_status)
        end
        self:finish(false, err)
        return
    end

    -- exit early if process ends abruptly
    if not running then
        LogUtil.warn(
            string.format(
                "curl stopped without reporting back while downloading %q, at %d bytes",
                book.title,
                bytes_downloaded or 0
            )
        )
        local storage_err = storageError(part_path, folderOf(self.headers_file))
        FileUtil.removeFile(part_path)
        self:finish(false, storage_err or _("download process ended unexpectedly"))
        return
    end

    -- schedule download check
    self:pollIn(DOWNLOAD_POLL_INTERVAL)
end

-- it's over, so move what arrived into place where it worked, and say how it went
function Transfer:finish(ok, err)
    self:close(ok and Transfer.DONE or Transfer.FAILED)
    -- where it was KOReader's own process that downloaded it, rather than curl
    if self.process then
        self.process:collect()
    end
    -- put there since the download started, e.g. by Syncthing, so it's not known to be the same book
    local renamed = ok and not self.overwrite and FileUtil.isValidFile(self.filepath)
    if renamed then
        self.filepath = FileUtil.unusedPath(self.filepath)
        LogUtil.info("saving the book as", self.filepath, "as there's a file with its name now")
    end
    if ok and not os.rename(self.part_path, self.filepath) then
        LogUtil.warn("could not move the downloaded book from", self.part_path, "to", self.filepath)
        ok, err = false, Transfer.cantSaveTo(self.part_path) or _("could not save the book")
        FileUtil.removeFile(self.part_path)
        self.state = Transfer.FAILED
    end
    if self.download_url then
        self:tidyUp()
    end
    UIManager:forceRePaint()
    self.callback(ok, err, self.filepath, not self.progress_widget.is_visible, renamed)
end

-- after a mistake in Kindle Fetch while it's going (see Guard), stop it, cleaning up all that can be
function Transfer:abandon(err)
    -- other than once it has finished, as then it did download, and what went wrong was what's done with it
    if self:isOver() then
        return
    end
    if self.state ~= Transfer.FINDING_LINK then
        if self.checksum then
            self.checksum:close()
        end
        if self.process then
            self.process:stop()
        end
        FileUtil.removeFile(self.part_path)
        self:tidyUp()
    end
    self:close(Transfer.FAILED)
    self.callback(false, err, nil, not self.progress_widget.is_visible)
end

return Transfer
