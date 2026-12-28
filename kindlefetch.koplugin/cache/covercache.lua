local lfs = require("libs/libkoreader-lfs")
local DataStorage = require("datastorage")
local FileUtil = require("util.fileutil")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local KindleFetchCache = require("cache.cache")
local CurlUtil = require("util.curlutil")
local HttpUtil = require("util.httputil")
local BackgroundProcess = require("util.backgroundprocess")
local FileCheck = require("util.filecheck")
local LibrarySites = require("util.librarysites")
local Request = require("util.request")
local LogUtil = require("util.logutil")
local Guard = require("util.guard")

local CoverCache = {}

-- constants
local CACHE_DIR = DataStorage:getSettingsDir() .. "/kindlefetch_covers/"
local POLL_INTERVAL = 0.5
-- the HTTP status a login that's turned down is answered with
local UNAUTHORIZED = 401
-- covers are shown as they arrive, but at most once in this many polls (a second), as each refreshes the screen
local PROGRESS_POLLS = 2
-- the cover is fetched before the download prompt shows, so don't wait long for it
local COVER_MAX_TIME = 10
-- give up on a cover nothing has arrived of for this long, rather than keep its placeholder and hold up the next page
local COVER_STALL_TIME = 10

-- ids of the books whose covers are being downloaded, so they aren't downloaded twice at once
local downloading = {}
-- ids of the books whose covers couldn't be downloaded this session, so they aren't shown as coming
local unavailable = {}
-- when each library (see LibrarySites.groupOf) last turned its login down when asked for covers, for which it isn't
-- sent again for a while, as some stop letting a device log in after a few that failed
local refused = {}
local REFUSED_FOR = 10 * 60

-- the covers' paths, by their books' ids
local persistent_cache = KindleFetchCache:new {
    filename = "kindlefetch_covercache.lua",
    max_entries = 500, -- each cover image around 40KB, so around 20MB
    -- remove a cover's file once newer covers push it out, or it would be left behind for good
    onEvict = function(_, path)
        FileUtil.removeFile(path)
    end,
}

-- the names of the files in the covers' folder, if there is one
local function cachedFiles()
    return FileUtil.isValidDirectory(CACHE_DIR) and FileUtil.listDir(CACHE_DIR) or {}
end

-- remove covers older versions forgot without removing their files, once per session, as only an update leaves more
local orphans_removed = false
local function removeOrphans()
    if orphans_removed then
        return
    end
    orphans_removed = true

    local removed = 0
    for _, file in ipairs(cachedFiles()) do
        local id = file:match("^(.+)%.jpg$")
        if id and not downloading[id] and not persistent_cache:get(id) then
            FileUtil.removeFile(CACHE_DIR .. file)
            removed = removed + 1
        end
    end
    if removed > 0 then
        LogUtil.info("removed", removed, "covers that were no longer in the cache")
    end
end

-- whether the cover at path is an image, not a web page sent instead that would be kept for good, removing it if not
local function isImage(id, path)
    local head = FileCheck.head(path) or ""
    if FileCheck.isImage(head) then
        return true
    end
    LogUtil.warn(
        "left out the cover of",
        id,
        "as it isn't an image:",
        FileCheck.pageTitle(head) or (head:sub(1, 40):gsub("[^%w%p ]", "?"))
    )
    FileUtil.removeFile(path)
    return false
end

-- where a cover is kept, making the folder it's in, if need be
function CoverCache:getPath(id)
    lfs.mkdir(CACHE_DIR)
    return CACHE_DIR .. id .. ".jpg"
end

function CoverCache:cacheExists(id)
    -- must agree with get, as covers are shown using the path it returns
    return self:get(id) ~= nil
end

-- the book's full-size cover as a book of its own, or nil: the site's, or Library Genesis' thumbnail without _small
local function fullSizeCover(book)
    local url = book.full_image_url or book.image_url and book.image_url:gsub("_small(%.%w+)$", "%1")
    if not book.id or not url or url == book.image_url then
        return nil
    end
    return {
        id = book.id .. "_full",
        image_url = url,
    }
end

-- the book's full-size cover, if it has downloaded
function CoverCache:getFullSize(book)
    local cover = fullSizeCover(book)
    return cover and self:get(cover.id)
end

-- download the book's full-size cover in the background, for showing larger than in results, or false if there's none
function CoverCache:downloadFullSize(book)
    local cover = fullSizeCover(book)
    return cover ~= nil and self:downloadMultiple({ cover }, 1)
end

-- forget every cover, removing their files, e.g. so each end-to-end test starts afresh
function CoverCache:clear()
    persistent_cache:clear()
    downloading = {}
    unavailable = {}
    refused = {}
    for _, file in ipairs(cachedFiles()) do
        FileUtil.removeFile(CACHE_DIR .. file)
    end
end

-- whether the book's full-size cover is still on its way, once asked for
function CoverCache:isFullSizeComing(book)
    local cover = fullSizeCover(book)
    return cover ~= nil and self:isComing(cover)
end

-- whether a cover for the book is on its way, so worth showing a placeholder for
function CoverCache:isComing(book)
    return book.image_url ~= nil and not unavailable[book.id] and not self:cacheExists(book.id)
end

function CoverCache:get(id)
    local path = persistent_cache:get(id)
    if not path or FileUtil.isValidFile(path) then
        return path
    end
    -- its file is gone, so forget it
    persistent_cache:delete(id)
    persistent_cache:save()
    return nil
end

function CoverCache:download(id, url)
    local path = self:getPath(id)
    if CurlUtil.download(url, path, COVER_MAX_TIME) and isImage(id, path) then
        persistent_cache:set(path, id)
        return path
    end

    return nil
end

-- download the covers at urls to paths in the background, calling on_progress with the paths downloaded so far, then
-- on_done with those that did and the HTTP status of each where known: with curl, or KOReader's own HTTP where it can't
-- (see HttpUtil.transport), as a Kobo may have no curl at all (#63), or once curl has failed (instead: that transport)
local function startDownloads(urls, paths, parallel_jobs, on_progress, on_done, instead)
    local batch = Request.batch(urls)
    local transport = instead or HttpUtil.transport(batch)
    local pid, exit_file, config_file, err = transport.startDownloadMany(urls, paths, {
        parallel_jobs = parallel_jobs,
        connect_timeout = 15,
        stall_time = COVER_STALL_TIME,
        max_time = COVER_MAX_TIME,
    })
    if not pid then
        LogUtil.warn("could not start curl to download", #urls, "covers:", err)
        on_done({})
        return
    end

    local process = BackgroundProcess.new(pid, exit_file)
    local results_file = CurlUtil.getResultsFile(config_file)
    local check
    local function checkLater()
        -- once something goes wrong, as having none of them (see Guard)
        Guard.scheduleIn(POLL_INTERVAL, "checking on covers' downloads", check, function()
            on_done({})
        end)
    end
    function check()
        local exit_code, running = process:poll()
        local results, statuses = CurlUtil.getTransferResults(results_file)
        local downloaded, missing = {}, {}
        for _, path in ipairs(paths) do
            local has_downloaded = CurlUtil.isTransferComplete(results, path, exit_code)
            table.insert(has_downloaded and downloaded or missing, path)
        end
        if running then
            on_progress(downloaded)
            checkLater()
            return
        end

        FileUtil.removeFile(config_file)
        FileUtil.removeFile(results_file)
        -- where it was KOReader's own process that downloaded them, rather than curl
        process:collect()
        if #missing > 0 then
            LogUtil.warn(
                string.format(
                    "%d of %d covers didn't download: curl exit code %s (%s)",
                    #missing,
                    #paths,
                    tostring(exit_code),
                    CurlUtil.getErrorMeaning(exit_code)
                )
            )
            -- (which can have been partly downloaded)
            for _, path in ipairs(missing) do
                FileUtil.removeFile(path)
            end
        end

        local other = not instead and #downloaded == 0 and HttpUtil.transportInstead(batch, exit_code)
        if other then
            startDownloads(urls, paths, parallel_jobs, on_progress, on_done, other)
            return
        end
        on_done(downloaded, statuses)
    end
    checkLater()
end

-- whether a library has turned its login down lately, going by the url of a cover on its site
local function isRefused(url)
    local at = refused[LibrarySites.groupOf(url)]
    return at ~= nil and math.abs(os.time() - at) < REFUSED_FOR
end

-- download the covers of one library, or of none (see LibrarySites.groupOf), the first alone where it takes a login,
-- which may have stopped working since
local function startGroup(urls, paths, parallel_jobs, on_progress, on_done)
    if not LibrarySites.loginFor(urls[1]) then
        startDownloads(urls, paths, parallel_jobs, on_progress, on_done)
        return
    elseif isRefused(urls[1]) then
        LogUtil.debug("not asking", LogUtil.site(urls[1]), "for covers, as it turned the login down")
        on_done({})
        return
    end
    -- (as it's logged in to now, which can be changed while waiting for its answer)
    local group = LibrarySites.groupOf(urls[1])
    startDownloads({ urls[1] }, { paths[1] }, parallel_jobs, on_progress, function(first, statuses)
        if statuses and statuses[paths[1]] == UNAUTHORIZED then
            refused[group] = os.time()
        end
        if #urls == 1 or isRefused(urls[1]) then
            on_done(first)
            return
        end
        local other_urls, other_paths = { unpack(urls, 2) }, { unpack(paths, 2) }
        startDownloads(other_urls, other_paths, parallel_jobs, on_progress, function(others)
            table.insert(others, first[1])
            on_done(others)
        end)
    end)
end

-- download missing covers in the background, shown as they arrive, then on_done(count), or return false if none are
function CoverCache:downloadMultiple(books, parallel_jobs, on_done)
    removeOrphans()

    -- the missing covers' urls and paths, those of each library (see LibrarySites.groupOf) apart from the rest, as curl
    -- is given one login per download
    local groups, group_of = {}, {}
    local id_of = {}
    for _, book in ipairs(books) do
        if book.id and book.image_url and not self:get(book.id) and not downloading[book.id] then
            local site = LibrarySites.groupOf(book.image_url) or ""
            if not group_of[site] then
                group_of[site] = { urls = {}, paths = {} }
                table.insert(groups, group_of[site])
            end
            local path = self:getPath(book.id)
            table.insert(group_of[site].urls, book.image_url)
            table.insert(group_of[site].paths, path)
            id_of[path] = book.id
            downloading[book.id] = true
            unavailable[book.id] = nil
        end
    end
    if #groups == 0 then
        return false
    end

    -- the covers that have arrived (false if not images), put in the cache in memory until they've all finished
    local kept = {}
    local count = 0
    -- keep those at paths, returning whether any are new
    local function keep(paths)
        local count_before = count
        for _, path in ipairs(paths) do
            if kept[path] == nil then
                local id = id_of[path]
                kept[path] = isImage(id, path)
                if kept[path] then
                    downloading[id] = nil
                    persistent_cache:put(path, id)
                    count = count + 1
                end
            end
        end
        return count > count_before
    end

    -- show the covers that have arrived while others are still coming
    local polls_since_shown = PROGRESS_POLLS
    local function onProgress(paths)
        polls_since_shown = polls_since_shown + 1
        if polls_since_shown >= PROGRESS_POLLS and keep(paths) then
            polls_since_shown = 0
            UIManager:broadcastEvent(Event:new("KindleFetchCoversDownloaded"))
        end
    end

    local function finish(paths)
        keep(paths)
        for path, id in pairs(id_of) do
            if not kept[path] then
                downloading[id] = nil
                unavailable[id] = true
            end
        end
        -- once for all of them, rather than writing the cache out for each cover
        if count > 0 then
            persistent_cache:save()
        end

        -- even when none downloaded, as their placeholders then need removing
        UIManager:broadcastEvent(Event:new("KindleFetchCoversDownloaded"))
        if on_done then
            on_done(count)
        end
    end

    -- finishing once every group has
    local remaining, downloaded = #groups, {}
    for _, group in ipairs(groups) do
        startGroup(group.urls, group.paths, parallel_jobs, onProgress, function(paths)
            for _, path in ipairs(paths) do
                table.insert(downloaded, path)
            end
            remaining = remaining - 1
            if remaining == 0 then
                finish(downloaded)
            end
        end)
    end

    return true
end

return CoverCache
