local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local BD = require("ui/bidi")
local NetworkMgr = require("ui/network/manager")
local Connection = require("ui.connection")
local Device = require("device")
local PluginShare = require("pluginshare")
local ConfirmBox = require("ui/widget/confirmbox")
local LogUtil = require("util.logutil")
local DownloadProgress = require("ui.downloadprogress")
local DownloadPrompt = require("ui.downloadprompt")
local SecondTap = require("ui.secondtap")
local Transfer = require("api.transfer")
local BackgroundTask = require("ui.backgroundtask")
local HttpUtil = require("util.httputil")
local FileUtil = require("util.fileutil")
local StringUtil = require("util.stringutil")
local Sites = require("api.sites")
local KindleFetchSettings = require("settings.settings")
local CoverCache = require("cache.covercache")
local Errors = require("util.errors")
local Guard = require("util.guard")
local T = require("ffi/util").template
local _ = require("gettext")

-- downloads books from the site they were found on (see Sites), in the background
local Downloader = {}
Downloader.active_downloads = {}
-- those over since KOReader was opened, the latest first: the last to download (see addFinished), and how many of those
-- are remembered, and any that failed (see addFailed)
Downloader.finished_downloads = {}
local MAX_FINISHED = 10
-- how many more goes a link that can't be looked up has once Wi-Fi is back (see shouldWait)
local MAX_GOES = 3
-- how many downloads have been started this session, to list them in the order they were (see getActiveDownloads)
local downloads_started = 0

-- noted down while a Kindle's kept awake, as it stays so if KOReader crashes meanwhile (see allowSleepAfterCrash)
local AWAKE_NOTE = DataStorage:getSettingsDir() .. "/kindlefetch_awake"

local function preventScreenSaver(prevent)
    os.execute("lipc-set-prop com.lab126.powerd preventScreenSaver " .. (prevent and 1 or 0))
end

-- keep the device from sleeping while books download, as that turns Wi-Fi off; each is put back unless changed since
local awake
local function keepAwake()
    if awake then
        return
    end
    awake = { pause_auto_suspend = PluginShare.pause_auto_suspend }
    if UIManager.preventStandby then
        UIManager:preventStandby()
    end
    PluginShare.pause_auto_suspend = true
    if Device:isKindle() and not PluginShare.keepalive then
        FileUtil.writeFile(AWAKE_NOTE, "")
        preventScreenSaver(true)
        awake.screensaver_prevented = true
    end
    LogUtil.info("keeping the device awake while books download")
end
local function allowSleep()
    if not awake then
        return
    end
    if UIManager.allowStandby then
        UIManager:allowStandby()
    end
    if PluginShare.pause_auto_suspend == true then
        PluginShare.pause_auto_suspend = awake.pause_auto_suspend
    end
    if awake.screensaver_prevented then
        if not PluginShare.keepalive then
            preventScreenSaver(false)
        end
        FileUtil.removeFile(AWAKE_NOTE)
    end
    awake = nil
    LogUtil.info("letting the device sleep again, as no books are downloading")
end

-- let a Kindle sleep again at the start, where KOReader crashed while it was kept awake
function Downloader:allowSleepAfterCrash()
    if awake or not FileUtil.isValidFile(AWAKE_NOTE) then
        return
    end
    LogUtil.info("letting the Kindle sleep again, as KOReader crashed while books were downloading")
    if not PluginShare.keepalive then
        preventScreenSaver(false)
    end
    FileUtil.removeFile(AWAKE_NOTE)
end

-- keep the device awake while there are any downloads, but not only for ones waiting for Wi-Fi, which can take hours
function Downloader:updateAwake()
    for __, transfer in pairs(self.active_downloads) do
        if not transfer.awaiting_wifi then
            keepAwake()
            return
        end
    end
    allowSleep()
end

-- follow a download from when it's started (see active_downloads)
function Downloader:track(id, download)
    downloads_started = downloads_started + 1
    download.order = downloads_started
    self.active_downloads[id] = download
    self:forgetFailed(id)
    self:updateAwake()
end

-- stop following a download once it's over
function Downloader:untrack(id)
    self.active_downloads[id] = nil
    self:updateAwake()
end

-- the download of a book, not started yet, showing status_text as its progress unless hidden (see track, to follow it)
function Downloader:_newTransfer(book, filepath, callback, status_text, how)
    local transfer
    local progress_widget = DownloadProgress.new(book.display_title or book.title, function()
        transfer:onCancel()
    end, how.hidden, status_text)
    transfer = Transfer.new {
        book = book,
        site = Sites[book.source],
        filepath = filepath,
        overwrite = how.overwrite,
        progress_widget = progress_widget,
        callback = callback,
        others = function()
            return self.active_downloads
        end,
        on_over = function()
            self:untrack(book.id)
        end,
        on_pause = function()
            self:updateAwake()
        end,
        on_link_failed = function(link)
            Sites[book.source]:linkFailed(link)
        end,
    }
    progress_widget:show()
    return transfer
end

-- whether to wait for Wi-Fi to look a book's link up again, as it's off, or as err may only be that it had been: the
-- device slept meanwhile, or it has just come back, and names can't be looked up yet
local function shouldWait(transfer, err, how)
    if not NetworkMgr:isConnected() then
        how.goes = 0
        return true
    end
    how.goes = (how.goes or transfer.slept and 0 or MAX_GOES) + 1
    return how.goes <= MAX_GOES and Errors.maybeConnection(err)
end

-- how it's started: hidden, where it was already, overwrite, over a book that's there, retrying, once its link has
-- failed, with failed_url where another is to be asked for (see Transfer.relink), and goes, how many it has had since
-- Wi-Fi came back
function Downloader:_startDownload(book, filepath, callback, how)
    local site = Sites[book.source]
    LogUtil.info(
        string.format(
            "downloading %q (%s, %s, id %s) to %s%s",
            book.title,
            tostring(book.file_type),
            tostring(book.file_size),
            tostring(book.id),
            filepath,
            how.retrying and ", after looking its link up again" or ""
        )
    )

    -- create and show progress widget immediately, as finding the link can mean trying several of the site's mirrors
    local status_text = _("Finding a download link...")
    local transfer = self:_newTransfer(book, filepath, callback, status_text, how)
    -- so that it has a few goes too
    transfer.resumed = how.goes ~= nil
    local progress_widget = transfer.progress_widget
    Downloader:track(book.id, transfer)

    -- look the link up without blocking where it can, so Cancel works; else Cancel's off, as taps would arrive late
    local can_cancel = HttpUtil.canCancel()
    if not can_cancel then
        progress_widget:setCancellable(false)
        UIManager:forceRePaint()
    end
    HttpUtil.setTrapWidget(progress_widget)
    local looked_up, download_url, lookup_err, mirror_failed, listed =
        Guard.pcall("looking up the download link", site.findDownloadLink, site, book, how.retrying, how.failed_url)
    HttpUtil.setTrapWidget(nil)
    progress_widget.dismiss_callback = nil
    if not can_cancel then
        progress_widget:setCancellable(true)
    end
    if not looked_up then
        download_url, lookup_err, mirror_failed, listed = nil, Errors.UNEXPECTED, false, nil
    end

    if not download_url then
        transfer:close(Transfer.FAILED)

        if lookup_err == HttpUtil.CANCELLED then
            LogUtil.info(string.format("download of %q cancelled while looking up its link", book.title))
            callback(false, Errors.CANCELLED)
            return
        end
        LogUtil.warn("found no download link:", lookup_err)
        local again = { hidden = not progress_widget.is_visible, overwrite = how.overwrite, goes = how.goes }
        if shouldWait(transfer, lookup_err, again) then
            self:_startOnceConnected(book, filepath, callback, again)
            return
        end
        -- look the mirrors up again if any failed, in case they've moved, and try again
        if not how.retrying and mirror_failed then
            again.retrying = true
            return self:_startDownload(book, filepath, callback, again)
        end

        callback(false, lookup_err, nil, again.hidden)
        return
    end

    -- ask for another link once, rather than fail with the server this one goes to, or as it has run out meanwhile
    transfer.relink_only_once_run_out = not site.NEW_LINK_WHEN_SERVER_FAILS
    if (site.NEW_LINK_WHEN_SERVER_FAILS or site.LINKS_RUN_OUT) and not how.retrying then
        transfer.on_relink = function(link, hidden)
            local again = { hidden = hidden, overwrite = how.overwrite, retrying = true, failed_url = link }
            self:_startDownloadInBackground(book, filepath, callback, again)
        end
    end
    transfer:download(download_url, listed)
end

-- start the download without holding KOReader up while its link is looked up, saying so if it goes wrong (see Guard)
function Downloader:_startDownloadInBackground(book, filepath, callback, how)
    BackgroundTask.run(
        "starting the download of " .. tostring(book.title),
        nil,
        function()
            self:_startDownload(book, filepath, callback, how)
        end,
        nil,
        function(err)
            local transfer = Downloader.active_downloads[book.id]
            if transfer then
                transfer:abandon(err)
                return
            end
            callback(false, err, nil, how.hidden)
        end
    )
end

-- wait for Wi-Fi with the book's progress saying so, then start its download
function Downloader:_startOnceConnected(book, filepath, callback, how)
    LogUtil.info(string.format("waiting for Wi-Fi to download %q", book.title))
    local transfer = self:_newTransfer(book, filepath, callback, _("Waiting for Wi-Fi..."), how)
    transfer:awaitWifi()
    self:track(book.id, transfer)
    transfer:whenConnected(function(hidden)
        local again = { hidden = hidden, overwrite = how.overwrite, goes = how.goes or 0 }
        self:_startDownloadInBackground(book, filepath, callback, again)
    end, how.goes ~= nil)
end

-- why a book can't download to filepath, or nil: it can't be saved there, or another book shares its .part file
function Downloader:cantDownloadTo(filepath)
    local err = Transfer.cantSaveTo(filepath)
    if err then
        return err
    end
    -- (whatever their capitals, as most e-readers' storage and SD cards ignore them)
    local taken, wanted = false, StringUtil.lower(filepath)
    for __, download in pairs(self.active_downloads) do
        taken = taken or StringUtil.lower(download.filepath) == wanted
    end
    if taken then
        LogUtil.warn(string.format("another book is already downloading to %q", filepath))
        return T(
            _("“%1” is already downloading, so wait for it to finish, or choose another folder"),
            BD.filename(filepath:match("[^/]*$"))
        )
    end
end

-- callback is given whether it downloaded, why not, where to (the path chosen, if it didn't), and whether it was hidden
-- and renamed; open_existing, if given, the path of a book already there, to read rather than download again
-- missing_folder, where given, is one that can't be found, which filepath is instead of
function Downloader:downloadBook(book, filepath, callback, open_existing, missing_folder)
    callback = callback or function() end

    -- show the progress of a book that is already downloading, in case it was hidden
    if self:showDownload(book.id) then
        return
    end

    -- get the book cover in the background, unless they're turned off; the prompt shows a placeholder until it arrives
    if book.image_url and KindleFetchSettings:getShowBookCovers() and not CoverCache:cacheExists(book.id) then
        LogUtil.debug("downloading book cover", {
            title = book.title,
            id = book.id,
        })
        CoverCache:downloadMultiple({ book }, 1)
    end

    -- show download prompt to let user choose folder and confirm
    local prompt = DownloadPrompt.new(book, filepath, function(confirmed_filepath)
        local function done(ok, err, saved_filepath, ...)
            callback(ok, err, saved_filepath or confirmed_filepath, ...)
        end
        -- before the link is looked up, which can count as one of the few downloads Z-Library allows a day
        local function canStart()
            if self:showDownload(book.id) then
                return false
            end
            local err = self:cantDownloadTo(confirmed_filepath)
            if err then
                done(false, err)
            end
            return not err
        end
        local function start(overwrite)
            if not canStart() then
                return
            end
            -- when set to ignore Wi-Fi being off, KOReader waits without a word, and gives up after a while
            if Connection.isIgnored() then
                self:_startOnceConnected(book, confirmed_filepath, done, { overwrite = overwrite })
                return
            end
            -- turning on wifi first if need be, as KOReader is set up to (it says so itself if it can't connect)
            NetworkMgr:runWhenConnected(function()
                -- (again, as the book may have been chosen again since, and both would write to one .part file)
                if canStart() then
                    self:_startDownloadInBackground(book, confirmed_filepath, done, { overwrite = overwrite })
                end
            end)
        end

        if not FileUtil.isValidFile(confirmed_filepath) then
            start(false)
            return
        end

        -- ask before downloading over a book that's there (maybe another edition of the same title), as KOReader does
        LogUtil.info("asking before downloading over", confirmed_filepath)
        local question = ConfirmBox:new {
            text = T(_("%1 already exists."), BD.filepath(confirmed_filepath)),
            ok_text = _("Overwrite"),
            ok_callback = function()
                start(true)
            end,
            -- so that a second tap on Download again doesn't answer it, nor one on its Cancel land on what's behind it
            flush_events_on_show = true,
        }
        SecondTap.show(question)
    end, open_existing, missing_folder)

    prompt:show()
end

-- each download whose book has started to download, whose curl can be stopped and started again
local function eachTransfer(active_downloads, fn)
    for __, transfer in pairs(active_downloads) do
        if transfer.download_url then
            fn(transfer)
        end
    end
end

-- the device is going to sleep, turning Wi-Fi off, so pause each download (sent via main.lua, as are those below)
function Downloader:onSuspend()
    for __, transfer in pairs(self.active_downloads) do
        transfer.slept = true
    end
    eachTransfer(self.active_downloads, function(transfer)
        transfer.sleeping = true
        transfer:pause("the device is going to sleep")
    end)
end

-- carry on with each download once the device is awake, as soon as it's connected again (see Transfer.poll)
function Downloader:onResume()
    eachTransfer(self.active_downloads, function(transfer)
        transfer.sleeping = nil
        if transfer.state == Transfer.PAUSED and NetworkMgr:isConnected() then
            transfer:resume()
        end
    end)
end

function Downloader:onNetworkDisconnected()
    eachTransfer(self.active_downloads, function(transfer)
        transfer:pause("Wi-Fi went off")
    end)
end

function Downloader:onNetworkConnected()
    eachTransfer(self.active_downloads, function(transfer)
        if transfer.state == Transfer.PAUSED and not transfer.sleeping then
            transfer:resume()
        end
    end)
end

-- show the progress of a download, if it was hidden. returns whether the book with that id is downloading
function Downloader:showDownload(id)
    local active_download = self.active_downloads[id]
    if not active_download then
        return false
    end

    if not active_download.progress_widget.is_visible then
        active_download.progress_widget:toggleVisibility()
    end
    return true
end

-- the downloads in progress, in the order they were started
function Downloader:getActiveDownloads()
    local downloads = {}
    for id, download_info in pairs(self.active_downloads) do
        table.insert(downloads, {
            id = id,
            title = download_info.book.display_title or download_info.book.title,
            filepath = download_info.filepath,
            widget = download_info.progress_widget,
            order = download_info.order or 0,
        })
    end
    table.sort(downloads, function(a, b)
        if a.order ~= b.order then
            return a.order < b.order
        end
        return a.title < b.title
    end)
    return downloads
end

-- forget the finished downloads that matches(finished) is true for
function Downloader:_forgetFinished(matches)
    local finished = self.finished_downloads
    for i = #finished, 1, -1 do
        if matches(finished[i]) then
            table.remove(finished, i)
        end
    end
end

-- remember a book that has downloaded, until KOReader is closed, for reading it from Downloads
function Downloader:addFinished(book, filepath)
    self:_forgetFinished(function(finished)
        return finished.filepath == filepath
    end)
    table.insert(
        self.finished_downloads,
        1,
        { id = book.id, title = book.display_title or book.title, filepath = filepath }
    )
    -- (however many failed, as those would be lost without a word)
    local downloaded = 0
    for i, finished in ipairs(self.finished_downloads) do
        downloaded = downloaded + (finished.failed and 0 or 1)
        if downloaded > MAX_FINISHED then
            table.remove(self.finished_downloads, i)
            return
        end
    end
end

-- remember a book that failed to download to folder with err, until it's tried again, as it can be from Downloads, or
-- KOReader is closed
function Downloader:addFailed(book, err, folder)
    self:forgetFailed(book.id)
    table.insert(self.finished_downloads, 1, {
        id = book.id,
        title = book.display_title or book.title,
        failed = true,
        err = err,
        book = book,
        folder = folder,
    })
end

-- forget that a book failed to download, if it did
function Downloader:forgetFailed(id)
    self:_forgetFinished(function(finished)
        return finished.failed and finished.id == id
    end)
end

-- the books that have downloaded, but for those deleted or moved since, and those that failed, the last first
function Downloader:getFinishedDownloads()
    local downloads = {}
    for __, download in ipairs(self.finished_downloads) do
        if download.failed or FileUtil.isValidFile(download.filepath) then
            table.insert(downloads, download)
        end
    end
    return downloads
end

-- where the book was downloaded to since KOReader opened, if it's still there, or nil
function Downloader:downloadedTo(id)
    for __, download in ipairs(self.finished_downloads) do
        if download.id == id and not download.failed and FileUtil.isValidFile(download.filepath) then
            return download.filepath
        end
    end
end

function Downloader:cancelAllDownloads()
    for id, download_info in pairs(self.active_downloads) do
        -- stops curl straight away, as there may not be another poll to stop it (e.g. when exiting)
        download_info.progress_widget:cancel()
        FileUtil.removeFile(download_info.part_path)
        download_info:tidyUp()
    end
    self.active_downloads = {}
    allowSleep()
end

return Downloader
