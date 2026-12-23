local helper = require("helper")
local fixtures = require("fixtures")

-- mirrors are looked up live on Open Slum (else Wikipedia), so these need internet access
describe("Downloader", function()
    local MB = 1024 * 1024
    local data_dir, filepath, book, web, mirrors, prompts, spawned, running, killed, results, remote_size
    -- the md5 of what arrived, where it isn't the one the site listed (see FileCheck)
    local arrived_md5
    -- whether curl can fetch, and which downloads were started with KOReader's own HTTP, as they are where it can't
    local can_fetch, koreader_downloads
    local cover_downloads
    local CurlUtil, UrlApi, Downloader

    local function adsUrl(mirror)
        return mirror .. "/ads.php?md5=" .. book.id
    end

    local function getUrl(mirror)
        return mirror .. "/get.php?md5=" .. book.id .. "&key=ABC123"
    end

    local function hasBook(mirror)
        web.pages[adsUrl(mirror)] = fixtures.libgenAds(book.id)
    end

    local saved_filepath, opened_existing, was_hidden, was_renamed

    local function onResult(ok, err, path, hidden, renamed)
        table.insert(results, {
            ok = ok,
            err = err,
        })
        saved_filepath, was_hidden, was_renamed = path, hidden, renamed
    end

    local function onOpenExisting(path)
        opened_existing = path
    end

    -- ask to download the book, then confirm the download prompt
    local function download()
        local shown = #prompts
        Downloader:downloadBook(book, filepath, onResult, onOpenExisting)
        if #prompts > shown then
            prompts[#prompts].on_download(prompts[#prompts].filepath)
        end
    end

    local function progress()
        return Downloader.active_downloads[book.id].progress_widget
    end

    -- simulate curl noting down the headers it was sent, then writing the book and exiting
    local function curlWrote(bytes, exit_code)
        if remote_size then
            helper.writeFile(
                spawned[#spawned].headers_file,
                "HTTP/2 200\r\ncontent-type: application/epub+zip\r\ncontent-length: " .. remote_size .. "\r\n\r\n"
            )
        end
        helper.writeFile(spawned[#spawned].path, fixtures.bookFile(book.file_type, bytes))
        if exit_code then
            helper.writeFile(spawned[#spawned].exit_file, tostring(exit_code))
        end
    end

    -- simulate curl writing the same each time it's started, as the download carries on from there, until it's over
    local function curlKeepsWriting(bytes, exit_code)
        local started = 0
        while #results == 0 do
            if #spawned > started then
                started = #spawned
                curlWrote(bytes, exit_code)
            end
            helper.tick()
        end
    end

    -- what a site sends in place of a book, e.g. to say it's busy
    local PAGE = "<!DOCTYPE html>\n<html><head><title>Please wait</title></head><body>Busy</body></html>"

    -- simulate curl downloading what the site sent in place of the book, all of it, then exiting
    local function curlSent(content)
        helper.writeFile(spawned[#spawned].headers_file, "HTTP/2 200\r\ncontent-length: " .. #content .. "\r\n\r\n")
        helper.writeFile(spawned[#spawned].path, content)
        helper.writeFile(spawned[#spawned].exit_file, "0")
    end

    -- the md5 of the book that arrived, worked out a step at a time: none until the given step, then the md5 listed
    local function checkTakesSteps(steps)
        local checks = { steps = 0 }
        require("util.filecheck").md5 = function()
            return {
                step = function()
                    checks.steps = checks.steps + 1
                    return checks.steps >= steps and book.id:lower() or nil
                end,
                close = function()
                    checks.closed = true
                end,
            }
        end
        return checks
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        helper.run("mkdir -p " .. helper.quote(data_dir .. "/settings"))
        helper.run("mkdir -p " .. helper.quote(data_dir .. "/Books"))
        filepath = data_dir .. "/Dune.epub"
        book = {
            source = "libgen",
            id = fixtures.DUNE.md5,
            title = "Dune",
            display_title = "Dune",
            image_url = fixtures.DUNE.image_url,
            file_type = "epub",
        }

        prompts, spawned, running, killed, results = {}, {}, {}, {}, {}
        opened_existing = nil
        remote_size = MB
        web = fixtures.fakeWeb(helper)

        CurlUtil = require("util.curlutil")
        can_fetch, koreader_downloads = true, {}
        require("util.curlversion").canFetch = function()
            return can_fetch
        end
        CurlUtil.startDownload = function(url, path, _, opts)
            local exit_file = CurlUtil.createExitFile()
            table.insert(spawned, {
                url = url,
                path = path,
                pid = 1000 + #spawned,
                exit_file = exit_file,
                headers_file = opts.headers_file,
                stall_time = opts.stall_time,
                resume = opts.resume,
            })
            return spawned[#spawned].pid, exit_file
        end
        -- which is followed just as curl is (see HttpDownload)
        require("util.httpdownload").start = function(url, path, opts)
            table.insert(koreader_downloads, url)
            return CurlUtil.startDownload(url, path, nil, opts)
        end
        -- book covers, which download in the background (and fail here)
        cover_downloads = {}
        CurlUtil.downloadMultiple = function(urls)
            table.insert(cover_downloads, urls)
            return nil, nil, nil, "unable to launch curl"
        end
        require("util.backgroundprocess").isPidRunning = function(pid)
            return running[pid] ~= false
        end
        require("util.backgroundprocess").killPid = function(pid)
            table.insert(killed, pid)
        end
        -- worked out a piece at a time, all at once here
        arrived_md5 = nil
        require("util.filecheck").md5 = function()
            return {
                step = function()
                    return arrived_md5 or book.id:lower()
                end,
                close = function() end,
            }
        end

        helper.stub("ui.downloadprompt", {
            new = function(prompt_book, prompt_filepath, on_download, on_read)
                return {
                    book = prompt_book,
                    filepath = prompt_filepath,
                    on_download = on_download,
                    on_read = on_read,
                    show = function(self)
                        table.insert(prompts, self)
                    end,
                }
            end,
        })

        UrlApi = require("api.urlapi")
        Downloader = require("api.downloader")
        Downloader.active_downloads = {}

        mirrors = fixtures.scrapeMirrors(web, function(api)
            return api:getLibgenUrls()
        end, "Library Genesis")
        hasBook(mirrors[1])
    end)

    after_each(helper.cleanup)

    describe("downloadBook", function()
        it("asks where to save the book, getting its cover in the background", function()
            Downloader:downloadBook(book, filepath, onResult)

            assert.are.equal(1, #prompts)
            assert.are.equal(filepath, prompts[1].filepath)
            assert.are.same({ { book.image_url } }, cover_downloads)
            assert.are.equal(0, #spawned)
        end)

        it("does not download covers it already has", function()
            fixtures.cacheCover(helper, book.id)
            CurlUtil.downloadMultiple = function()
                error("should not download")
            end

            Downloader:downloadBook(book, filepath, onResult)
            assert.are.equal(1, #prompts)
        end)

        it("does not download covers while they're turned off", function()
            require("settings.settings"):setShowBookCovers(false)
            Downloader:downloadBook(book, filepath, onResult)
            assert.are.same({}, cover_downloads)
            assert.are.equal(1, #prompts)
        end)

        it("still offers the download when the book has no cover", function()
            book.image_url = nil
            Downloader:downloadBook(book, filepath, onResult)

            assert.is_false(require("cache.covercache"):cacheExists(book.id))
            assert.are.equal(1, #prompts)
        end)

        it("still offers the download when the cover cannot be fetched", function()
            Downloader:downloadBook(book, filepath, onResult)
            helper.runScheduled()

            assert.are.equal(1, #prompts)
            assert.is_false(require("cache.covercache"):cacheExists(book.id))
        end)

        it("downloads to the folder chosen in the prompt", function()
            Downloader:downloadBook(book, filepath, onResult)
            prompts[1].on_download(data_dir .. "/Books/Dune.epub")

            assert.are.equal(data_dir .. "/Books/Dune.epub.part", spawned[1].path)
        end)

        it("says where the book was saved", function()
            Downloader:downloadBook(book, filepath, onResult)
            filepath = data_dir .. "/Books/Dune.epub"
            prompts[1].on_download(filepath)

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
            assert.are.equal(data_dir .. "/Books/Dune.epub", saved_filepath)
        end)

        describe("when the book is already there", function()
            local confirm

            before_each(function()
                helper.writeFile(filepath, "another edition of Dune")
                download()
                confirm = helper.lastShown()
            end)

            -- rather than downloading over what may be another edition with the same title
            it("asks before downloading over it", function()
                assert.are.equal(filepath .. " already exists.", confirm.text)
                assert.are.equal("Overwrite", confirm.ok_text)
                assert.are.equal(0, #spawned)
                assert.are.equal("another edition of Dune", helper.readFile(filepath))
            end)

            -- nor what's behind it, tapping its Cancel twice
            it("isn't answered by a second tap on what asked it", function()
                assert.is_true(confirm.flush_events_on_show)
                helper.tap(confirm)
                assert.are.equal(0.3, helper.state.input_inhibited)
            end)

            it("downloads over it once told to", function()
                confirm.ok_callback()
                assert.are.equal(1, #spawned)

                -- keeping it until the new one has all arrived
                curlWrote(MB / 2)
                helper.tick()
                assert.are.equal("another edition of Dune", helper.readFile(filepath))

                curlWrote(MB, 0)
                helper.runScheduled()
                assert.are.same({ { ok = true } }, results)
                assert.are.equal(MB, #helper.readFile(filepath))
                assert.is_false(was_renamed)
            end)

            it("keeps it when downloading over it fails", function()
                confirm.ok_callback()
                curlKeepsWriting(MB / 2, 28)

                assert.are.same(
                    { { ok = false, err = "Library Genesis stopped sending the book (request timed out)" } },
                    results
                )
                assert.are.equal("another edition of Dune", helper.readFile(filepath))
            end)

            it("can be read from the prompt instead", function()
                prompts[1].on_read(filepath)
                assert.are.equal(filepath, opened_existing)
                assert.are.equal(0, #spawned)
                assert.are.same({}, results)
            end)

            it("doesn't ask when another folder is chosen in the prompt", function()
                Downloader:downloadBook(book, filepath, onResult, onOpenExisting)
                prompts[#prompts].on_download(data_dir .. "/Books/Dune.epub")

                assert.is_nil(helper.lastShown().ok_text)
                assert.are.equal(data_dir .. "/Books/Dune.epub.part", spawned[1].path)
            end)
        end)

        -- which was only found out after looking up its link, which can use up one of Z-Library's few downloads a day
        it("doesn't look up the link when the folder chosen can't be found", function()
            Downloader:downloadBook(book, filepath, onResult)
            prompts[1].on_download(data_dir .. "/SD card/Dune.epub")

            assert.are.same({
                {
                    ok = false,
                    err = "books can't be saved in "
                        .. data_dir
                        .. "/SD card, as it doesn't exist, so choose another folder",
                },
            }, results)
            assert.are.equal(0, #spawned)
            assert.are.same({}, Downloader:getActiveDownloads())
            assert.are.equal(0, #web.fetched)
        end)

        -- e.g. another edition with the same title, which shared its .part file, so one was saved as the other
        it("doesn't download two books to the same name at once", function()
            download()
            local other_edition = {
                source = "libgen",
                id = fixtures.DUNE.md5:gsub("^.", "f"),
                title = "Dune",
                file_type = "epub",
            }
            Downloader:downloadBook(other_edition, filepath, onResult)
            prompts[2].on_download(filepath)

            assert.are.same({
                {
                    ok = false,
                    err = "“Dune.epub” is already downloading, so wait for it to finish, or choose "
                        .. "another folder",
                },
            }, results)
            assert.are.equal(1, #spawned)
            assert.is_nil(Downloader.active_downloads[other_edition.id])
        end)

        -- as a FAT card takes them for one name, so both wrote to one .part file, leaving a damaged book
        it("doesn't download two books to names that only differ in capitals at once", function()
            download()
            local other_edition = { source = "libgen", id = fixtures.MESSIAH.md5, title = "DUNE", file_type = "epub" }
            Downloader:downloadBook(other_edition, data_dir .. "/DUNE.epub", onResult)
            prompts[2].on_download(data_dir .. "/DUNE.epub")

            assert.matches("^“DUNE%.epub” is already downloading", results[1].err)
            assert.are.equal(1, #spawned)
        end)

        it("shows the progress again when a book that is already downloading is chosen", function()
            download()
            local widget = progress()
            widget.hide_button.callback()
            assert.is_false(widget.is_visible)

            download()
            assert.is_true(widget.is_visible)
            assert.are.equal(widget.container, helper.lastShown())
            assert.are.equal(1, #spawned)
            assert.are.same({}, results)
        end)

        it("leaves visible progress alone when a book that is already downloading is chosen", function()
            download()
            local shown = #helper.state.shown

            download()
            assert.is_true(progress().is_visible)
            assert.are.equal(shown, #helper.state.shown)
            assert.are.equal(1, #spawned)
        end)
    end)

    describe("downloading", function()
        it("downloads the book through the link on the mirror's ads page", function()
            download()

            assert.are.same({
                url = getUrl(mirrors[1]),
                path = filepath .. ".part",
                pid = 1000,
                exit_file = spawned[1].exit_file,
                headers_file = spawned[1].headers_file,
                -- rather than waiting forever on a download that has stalled
                stall_time = 30,
                -- and when curl tries it again, carrying on from where it stopped rather than from the beginning
                resume = true,
            }, spawned[1])
            assert.is_string(spawned[1].headers_file)
        end)

        -- which can mean trying several mirrors, each taking a while to answer
        describe("while looking up the download link", function()
            local HttpUtil, Trapper, getBody

            before_each(function()
                HttpUtil = require("util.httputil")
                Trapper = require("ui/trapper")
                getBody = HttpUtil.getBody
            end)

            it("doesn't hold KOReader up, letting the progress's Cancel call it off", function()
                local waits = {}
                HttpUtil.getBody = function(url)
                    table.insert(waits, { wrapped = Trapper:isWrapped(), trap_widget = HttpUtil.getTrapWidget() })
                    return getBody(url)
                end

                download()
                -- Open Slum's list of mirrors, then the mirror's download page
                assert.are.equal(2, #waits)
                for _, wait in ipairs(waits) do
                    assert.is_true(wait.wrapped)
                    assert.are.equal(progress(), wait.trap_widget)
                end
                assert.is_nil(HttpUtil.getTrapWidget())
                assert.are.equal(1, #spawned)
            end)

            -- whose taps would only arrive once it's over
            it("can't be cancelled while KOReader's own HTTP holds KOReader up, but can be hidden", function()
                can_fetch = false
                local enabled = {}
                HttpUtil.getBody = function(url)
                    table.insert(enabled, progress().cancel_button.enabled)
                    table.insert(enabled, progress().hide_button.enabled ~= false)
                    return getBody(url)
                end

                download()
                assert.are.same({ false, true, false, true }, enabled)
                assert.is_true(progress().cancel_button.enabled)
            end)

            it("can be cancelled and hidden while curl looks it up in the background", function()
                HttpUtil.canCancel = function()
                    return true
                end
                local enabled = {}
                HttpUtil.getBody = function(url)
                    table.insert(enabled, progress().cancel_button.enabled ~= false)
                    return getBody(url)
                end

                download()
                assert.are.same({ true, true }, enabled)
            end)

            it("can be called off, which says nothing about the mirrors", function()
                HttpUtil.getBody = function(url)
                    if url:find("/ads.php", 1, true) then
                        progress().cancel_button.callback()
                        return nil, HttpUtil.CANCELLED
                    end
                    return getBody(url)
                end

                download()
                assert.are.same({ { ok = false, err = "request cancelled" } }, results)
                assert.are.equal(0, #spawned)
                assert.are.same({}, Downloader:getActiveDownloads())
                assert.is_nil(HttpUtil.getTrapWidget())
                -- none are dropped, or looked up again
                HttpUtil.getBody = getBody
                assert.are.same(mirrors, UrlApi:getLibgenUrls())
                assert.are.equal(1, web.scrapes)
            end)

            -- rather than showing again, as a new download's would
            it("stays hidden when hidden while a mirror fails, and the mirrors are looked up again", function()
                local failed = false
                HttpUtil.getBody = function(url)
                    if url:find("/ads.php", 1, true) and not failed then
                        failed = true
                        progress().hide_button.callback()
                        return nil, "HTTP error response", 500
                    end
                    return getBody(url)
                end

                download()
                assert.are.equal(2, web.scrapes)
                assert.are.equal(1, #spawned)
                assert.is_false(progress().is_visible)
            end)

            it("says something went wrong, rather than leaving the progress showing", function()
                local widget
                HttpUtil.getBody = function()
                    widget = progress()
                    error("unexpected")
                end

                download()
                assert.are.same({ { ok = false, err = "something went wrong, see crash.log" } }, results)
                assert.is_true(helper.wasClosed(widget.container))
                assert.are.same({}, Downloader:getActiveDownloads())
                assert.is_nil(HttpUtil.getTrapWidget())
                assert.is_truthy(helper.logged("err", "^looking up the download link went wrong:.*unexpected"))
            end)
        end)

        -- which KOReader would have exited on, leaving curl running and the progress up
        it("stops the download, and says something went wrong, when checking on it goes wrong", function()
            download()
            local widget = progress()
            CurlUtil.getDownloadSize = function()
                error("unexpected")
            end
            curlWrote(MB / 2)
            helper.tick()

            assert.are.same({ { ok = false, err = "something went wrong, see crash.log" } }, results)
            assert.are.same({ 1000 }, killed)
            assert.is_false(helper.exists(filepath .. ".part"))
            assert.is_false(helper.exists(spawned[1].headers_file))
            assert.is_true(helper.wasClosed(widget.container))
            assert.are.same({}, Downloader:getActiveDownloads())
            assert.is_truthy(helper.logged("err", "^checking on a download went wrong:.*unexpected"))
            -- and isn't checked on again
            assert.are.equal(0, helper.tick())
        end)

        -- e.g. offering to read it: the book did download
        it("doesn't say a download failed once it has finished, when what's done with the book goes wrong", function()
            Downloader:downloadBook(book, filepath, function(ok, err)
                table.insert(results, { ok = ok, err = err })
                if ok then
                    error("unexpected")
                end
            end, onOpenExisting)
            prompts[1].on_download(prompts[1].filepath)
            curlWrote(MB, 0)
            helper.runScheduled()

            assert.are.same({ { ok = true } }, results)
            assert.is_true(helper.exists(filepath))
            -- once it was checked
            assert.is_truthy(helper.logged("err", "^checking a downloaded book went wrong:.*unexpected"))
        end)

        -- which was only lost, as Trapper drops what goes wrong once its function has waited on something
        it("says something went wrong when starting the download goes wrong once its link is found", function()
            CurlUtil.createHeadersFile = function()
                error("unexpected")
            end
            Downloader:downloadBook(book, filepath, onResult)
            local widget
            local show = require("ui.downloadprogress").show
            require("ui.downloadprogress").show = function(self)
                widget = self
                return show(self)
            end
            prompts[1].on_download(filepath)

            assert.are.same({ { ok = false, err = "something went wrong, see crash.log" } }, results)
            assert.is_true(helper.wasClosed(widget.container))
            assert.are.same({}, Downloader:getActiveDownloads())
            assert.is_truthy(helper.logged("err", "^starting the download of Dune went wrong:.*unexpected"))
        end)

        -- as where it has no certificates to check sites' with, which failed the first download
        it("downloads it with KOReader's own HTTP where curl turns out not to work", function()
            download()
            curlWrote(0, 77)
            helper.tick()
            assert.are.same({ getUrl(mirrors[1]) }, koreader_downloads)
            assert.are.equal(2, #spawned)
            assert.is_false(spawned[2].resume)

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        it("fails when KOReader's own HTTP can't download it either", function()
            download()
            curlWrote(0, 139)
            helper.tick()
            curlWrote(0, 35)
            helper.runScheduled()
            assert.are.equal(2, #spawned)
            assert.are.same({ { ok = false, err = "TLS/SSL connection failed" } }, results)
        end)

        -- which failed every download on a device without curl, as a Kobo can be (#63)
        it("downloads with KOReader's own HTTP where curl can't", function()
            can_fetch = false
            download()
            assert.are.same({ getUrl(mirrors[1]) }, koreader_downloads)

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
            assert.are.equal(MB, #helper.readFile(filepath))
            -- collecting its process once it's over
            assert.is_true(helper.state.subprocesses_collected[1000])
        end)

        -- which could be another book entirely, with the same title
        it("doesn't carry on from what's left of an earlier download of a book of the same name", function()
            helper.writeFile(filepath .. ".part", "another book")
            download()
            assert.is_false(helper.exists(filepath .. ".part"))
            assert.is_true(spawned[1].resume)
        end)

        it("starts again from the beginning when the site can't carry on from where the download stopped", function()
            download()
            curlWrote(MB / 2, 33)
            helper.tick()
            assert.are.equal(2, #spawned)
            assert.is_false(spawned[2].resume)
            assert.is_false(helper.exists(filepath .. ".part"))

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        -- so that half a book is never left looking like a whole one
        it("downloads next to where the book is wanted, moving it there once it has all arrived", function()
            download()
            curlWrote(MB / 2)
            helper.tick()
            assert.is_false(helper.exists(filepath))
            assert.is_true(helper.exists(filepath .. ".part"))

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.equal(MB, #helper.readFile(filepath))
            assert.is_false(helper.exists(filepath .. ".part"))
        end)

        -- e.g. by Syncthing, which was replaced without asking
        it("keeps a file put there while the book downloads, saving the book under another name", function()
            helper.writeFile(data_dir .. "/Dune (2).epub", "another")
            download()
            helper.writeFile(filepath, "my notes")
            curlWrote(MB, 0)
            helper.runScheduled()

            assert.are.same({ { ok = true } }, results)
            assert.are.equal("my notes", helper.readFile(filepath))
            assert.are.equal("another", helper.readFile(data_dir .. "/Dune (2).epub"))
            assert.are.equal(data_dir .. "/Dune (3).epub", saved_filepath)
            assert.are.equal(MB, #helper.readFile(saved_filepath))
            assert.is_true(was_renamed)
        end)

        it("fails when the book can't be moved to where it's wanted", function()
            download()
            -- something else is in the way
            helper.run("mkdir -p " .. helper.quote(filepath .. "/folder"))
            curlWrote(MB, 0)
            helper.runScheduled()

            assert.are.same({ { ok = false, err = "could not save the book" } }, results)
            assert.is_false(helper.exists(filepath .. ".part"))
            assert.is_truthy(helper.logged("warn", "^could not move the downloaded book from"))
        end)

        it("shows the download progress", function()
            download()
            local widget = progress()
            assert.are.same(widget.container, helper.lastShown())

            curlWrote(MB / 2)
            helper.tick()
            assert.are.equal(0.5, widget.bar_widget.percentage)
            assert.are.equal("50% · 0.5 / 1.0 MB", widget.status_widget.text)
        end)

        -- rather than in a notification of its own, from what looks them up
        it("says while it's looking the mirrors up", function()
            local HttpUtil = require("util.httputil")
            local getBody = HttpUtil.getBody
            local while_looking_up
            HttpUtil.getBody = function(url)
                if url:find("open-slum.org", 1, true) then
                    while_looking_up = progress().status_text
                end
                return getBody(url)
            end
            require("cache.urlcache"):clear()

            download()
            assert.are.equal("Looking up Library Genesis mirrors...", while_looking_up)
            assert.are.same({}, helper.state.notifications)
        end)

        -- which can take a while
        it("says what it's waiting for until the book starts to arrive", function()
            local HttpUtil = require("util.httputil")
            local getBody = HttpUtil.getBody
            local while_finding_the_link
            HttpUtil.getBody = function(url)
                if url:find("/ads.php", 1, true) then
                    while_finding_the_link = progress().status_text
                end
                return getBody(url)
            end

            download()
            -- once the mirrors had been looked up, which one is being asked
            assert.matches("^Trying libgen%.%S+ %(mirror 1 of %d+%)%.%.%.$", while_finding_the_link)
            assert.are.equal("Waiting for Library Genesis...", progress().status_widget.text)
            helper.tick()
            assert.are.equal("Waiting for Library Genesis...", progress().status_widget.text)

            curlWrote(MB / 2)
            helper.tick()
            assert.are.equal("50% · 0.5 / 1.0 MB", progress().status_widget.text)
        end)

        -- rather than seeming stuck till curl retries: once 20 checks (10 seconds) find nothing, as the clock can jump
        it("says when the download has stalled", function()
            helper.state.time = 1000
            download()
            curlWrote(MB / 2)
            helper.tick()
            helper.state.time = 5000
            for _ = 1, 19 do
                helper.tick()
            end
            assert.are.equal("50% · 0.5 / 1.0 MB", progress().status_widget.text)

            helper.state.time = 10
            helper.tick()
            assert.are.equal("Stalled at 50%, retrying...", progress().status_widget.text)
            assert.are.equal(0.5, progress().bar_widget.percentage)

            -- until more arrives
            curlWrote(MB * 3 / 4)
            helper.tick()
            assert.are.equal("75% · 0.8 / 1.0 MB", progress().status_widget.text)
        end)

        it("says when a download of unknown size has stalled", function()
            remote_size = nil
            download()
            curlWrote(MB / 2)
            for _ = 1, 21 do
                helper.tick()
            end
            assert.are.equal("Stalled at 512 kB, retrying...", progress().status_widget.text)
        end)

        -- rather than asking for it before downloading, and waiting for the answer
        it("works out the book's size from the headers curl notes down as the book starts to arrive", function()
            download()
            local widget = progress()

            helper.tick()
            assert.are.equal("Waiting for Library Genesis...", widget.status_widget.text)

            helper.writeFile(
                spawned[1].headers_file,
                "HTTP/1.1 302 Found\r\nLocation: https://cdn.example/dune\r\nContent-Length: 0\r\n\r\n"
                    .. "HTTP/2 200\r\ncontent-length: "
                    .. 2 * MB
                    .. "\r\n\r\n"
            )
            helper.writeFile(spawned[1].path, fixtures.bookFile(book.file_type, MB / 2))
            helper.tick()
            assert.are.equal("25% · 0.5 / 2.0 MB", widget.status_widget.text)
            assert.is_truthy(helper.logged("info", "^the file is " .. 2 * MB .. " bytes$"))
        end)

        it("removes the headers curl noted down once the download is over", function()
            download()
            curlWrote(MB, 0)
            assert.is_true(helper.exists(spawned[1].headers_file))

            helper.runScheduled()
            assert.is_false(helper.exists(spawned[1].headers_file))
        end)

        it("stays below 100% until curl has finished", function()
            remote_size = 2 * MB
            download()
            local widget = progress()

            curlWrote(2 * MB)
            helper.tick()
            assert.are.equal(0.99, widget.bar_widget.percentage)
        end)

        it("shows how much has downloaded when the file is bigger than its size said", function()
            remote_size = 638
            download()
            local widget = progress()

            curlWrote(2 * MB)
            helper.tick()
            assert.are.equal("2.0 MB", widget.status_widget.text)
        end)

        -- which showed as 0.0 / 0.1 MB
        it("shows how much of a small book has downloaded in kB", function()
            remote_size = 60 * 1024
            download()
            local widget = progress()

            curlWrote(15 * 1024)
            helper.tick()
            assert.are.equal("25% · 15 / 60 kB", widget.status_widget.text)
        end)

        it("shows how much has downloaded when the size is unknown", function()
            remote_size = nil
            download()
            local widget = progress()

            curlWrote(MB / 2)
            helper.tick()
            assert.are.equal("512 kB", widget.status_widget.text)
        end)

        -- as with KOReader's own HTTP, which only says once it's all there
        it("shows about how far it is by the size the site lists, when it's unknown", function()
            remote_size = nil
            book.file_size = "2.0 MB"
            download()
            local widget = progress()

            curlWrote(MB / 2)
            helper.tick()
            assert.are.equal("25% · 0.5 of about 2.0 MB", widget.status_widget.text)

            curlWrote(3 * MB)
            helper.tick()
            assert.are.equal("3.0 MB", widget.status_widget.text)
        end)

        describe("checking what arrived is the book", function()
            it("checks it's the file listed, by its md5", function()
                download()
                curlWrote(MB, 0)
                helper.runScheduled()

                assert.are.same({ { ok = true } }, results)
                assert.is_truthy(helper.logged("info", "^it has the md5 listed$"))
            end)

            it("fails when it isn't the file listed, which may be damaged", function()
                arrived_md5 = string.rep("0", 32)
                download()
                curlWrote(MB, 0)
                helper.runScheduled()

                assert.are.same({
                    { ok = false, err = "the file that downloaded doesn't match the one listed, and may be damaged" },
                }, results)
                assert.is_false(helper.exists(filepath))
                assert.is_false(helper.exists(filepath .. ".part"))
                assert.is_truthy(
                    helper.logged("warn", '^"Dune" has the md5 0+, rather than the ' .. book.id .. " listed$")
                )
            end)

            it("says when a web page arrived in place of the book", function()
                download()
                curlSent(PAGE)
                helper.runScheduled()

                assert.are.same({
                    { ok = false, err = "Library Genesis sent a web page rather than the book, try again later" },
                }, results)
                assert.is_false(helper.exists(filepath))
                assert.is_false(helper.exists(filepath .. ".part"))
                assert.is_truthy(helper.logged("warn", '^a web page arrived in place of "Dune": Please wait$'))
            end)

            it("says when what arrived isn't in the book's file type", function()
                download()
                curlSent(fixtures.bookFile("pdf", MB))
                helper.runScheduled()

                assert.are.same(
                    { { ok = false, err = "the file that downloaded isn't the EPUB it should be" } },
                    results
                )
                assert.is_false(helper.exists(filepath))
            end)

            -- which curl doesn't always notice
            it("fails when less arrived than the site said it would send", function()
                download()
                curlKeepsWriting(MB / 2, 0)

                assert.are.same({ { ok = false, err = "the connection dropped before all of it arrived" } }, results)
                assert.is_false(helper.exists(filepath))
                assert.is_truthy(helper.logged("warn", '^only 524288 of the 1048576 bytes of "Dune" arrived$'))
            end)

            it("says it's checking the book, which takes a while for a large one, and can be cancelled", function()
                local checks = checkTakesSteps(10)
                download()
                local widget = progress()
                curlWrote(MB, 0)
                helper.tick()
                helper.tick()
                assert.are.equal("Checking the book...", widget.status_widget.text)
                assert.are.equal(1, widget.bar_widget.percentage)
                assert.are.same({}, results)

                widget.cancel_button.callback()
                helper.runScheduled()
                assert.are.same({ { ok = false, err = "request cancelled" } }, results)
                -- as curl had finished
                assert.are.same({}, killed)
                assert.is_true(checks.closed)
                assert.is_true(checks.steps < 10)
                assert.is_false(helper.exists(filepath .. ".part"))
                assert.is_false(helper.exists(filepath))
                assert.are.same({}, Downloader:getActiveDownloads())
            end)

            -- as it has all arrived
            it("carries on checking the book while the device sleeps", function()
                checkTakesSteps(3)
                download()
                curlWrote(MB, 0)
                helper.tick()
                Downloader:onSuspend()
                Downloader:onNetworkDisconnected()
                Downloader:onResume()
                helper.runScheduled()

                assert.are.same({ { ok = true } }, results)
                assert.are.equal(1, #spawned)
            end)
        end)

        it("finishes once curl exits successfully", function()
            download()
            local widget = progress()

            curlWrote(MB, 0)
            helper.runScheduled()

            assert.are.same({ { ok = true } }, results)
            assert.are.equal(1, widget.bar_widget.percentage)
            assert.is_true(helper.wasClosed(widget.container))
            assert.are.same({}, Downloader:getActiveDownloads())
            assert.are.equal(MB, #helper.readFile(filepath))
            -- for reading crash.log from a device
            assert.is_truthy(helper.logged("info", '^downloading "Dune" %(epub, .-, id %x+%) to '))
            assert.is_truthy(helper.logged("info", '^downloaded "Dune": ' .. MB .. " bytes in %d+s$"))
        end)

        it("works without knowing the file size", function()
            remote_size = nil
            download()

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        -- rather than forgetting it, as it may only not have for a moment
        it("tries the next mirror, and the one that didn't answer after the others from then on", function()
            web.pages[adsUrl(mirrors[1])] = nil
            hasBook(mirrors[2])

            download()
            assert.are.equal(getUrl(mirrors[2]), spawned[1].url)

            local reordered = {}
            for i = 2, #mirrors do
                table.insert(reordered, mirrors[i])
            end
            table.insert(reordered, mirrors[1])
            assert.are.same(reordered, UrlApi:getLibgenUrls())
        end)

        it("keeps mirrors that just do not have the book", function()
            web.pages[adsUrl(mirrors[1])] = "<html>Not found</html>"
            hasBook(mirrors[2])

            download()
            assert.are.equal(getUrl(mirrors[2]), spawned[1].url)
            local reordered = { mirrors[2], mirrors[1] }
            for i = 3, #mirrors do
                table.insert(reordered, mirrors[i])
            end
            assert.are.same(reordered, UrlApi:getLibgenUrls())
        end)

        -- rather than asking the ones before it every time, which may be too busy for a while
        it("asks the mirror that last gave a download link first", function()
            web.pages[adsUrl(mirrors[1])] = "<html><body>Could not connect to the database 3306. User 'libgen_get' "
                .. "has exceeded the 'max_user_connections' resource (current value: 80)</body></html>"
            hasBook(mirrors[2])
            download()
            curlWrote(MB, 0)
            helper.runScheduled()

            web.fetched = {}
            os.remove(filepath)
            download()
            assert.are.same({ adsUrl(mirrors[2]) }, web.fetched)
            assert.are.equal(getUrl(mirrors[2]), spawned[2].url)
        end)

        -- which went back to the same one, as its page with the link had just answered
        it("asks another mirror for the book first when it's tried again after one's file failed", function()
            hasBook(mirrors[2])
            for i, failure in ipairs({ "an error", "a web page" }) do
                require("cache.urlcache"):clear()
                results = {}
                download()
                assert.are.equal(getUrl(mirrors[1]), spawned[#spawned].url)
                if i == 1 then
                    helper.writeFile(spawned[#spawned].headers_file, "HTTP/2 404 \r\ncontent-length: 9\r\n\r\n")
                    helper.writeFile(spawned[#spawned].exit_file, "22")
                else
                    helper.writeFile(spawned[#spawned].path, "<!DOCTYPE html><html>Too busy</html>")
                    helper.writeFile(spawned[#spawned].exit_file, "0")
                end
                helper.runScheduled()
                assert.is_false(results[1].ok, failure)

                download()
                assert.are.equal(getUrl(mirrors[2]), spawned[#spawned].url)
                assert.are.equal(mirrors[1], UrlApi:getLibgenUrls()[#mirrors])
                curlWrote(MB, 0)
                helper.runScheduled()
                os.remove(filepath)
                -- (as if it had been long enough ago for the mirror to be tried first again)
                helper.state.time = os.time() + 2 * 60 * 60
            end
        end)

        it("scrapes the mirrors again when every mirror fails", function()
            -- every mirror is down until they have been scraped again
            web.pages[adsUrl(mirrors[1])] = function()
                if web.scrapes > 1 then
                    return fixtures.libgenAds(book.id)
                end
            end

            download()
            assert.are.equal(2, web.scrapes)
            assert.are.equal(1, #spawned)
            assert.are.same({}, results)
            assert.are.equal(1, #Downloader:getActiveDownloads())

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        it("fails when no mirror has the book", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = "<html>Not found</html>"
            end

            download()
            assert.are.same({ { ok = false, err = "no Library Genesis download link found" } }, results)
            assert.are.same({}, Downloader:getActiveDownloads())
            -- the mirrors answered, so they aren't looked up again
            assert.are.equal(1, web.scrapes)
        end)

        it("says the Wi-Fi may need logging into when another site answers for every mirror", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = function()
                    return "<html>Welcome</html>", nil, 200, "http://hotspot.hotel/login"
                end
            end

            download()
            assert.are.same({ { ok = false, err = require("util.errors").WIFI_LOGIN } }, results)
        end)

        -- as all mirrors did with their shared database down, taken as no book, so the broken one stayed first
        it("tries the next mirror when one answers with an error page, and forgets it", function()
            web.pages[adsUrl(mirrors[1])] = function()
                return "<html>502 Bad Gateway</html>", nil, 502
            end
            hasBook(mirrors[2])

            download()
            assert.are.equal(getUrl(mirrors[2]), spawned[1].url)
            assert.is_false(UrlApi:getLibgenUrls()[1] == mirrors[1])
        end)

        it("looks the mirrors up again when every one answers with an error page", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = function()
                    return "<html>502 Bad Gateway</html>", nil, 502
                end
            end

            download()
            assert.are.equal(2, web.scrapes)
            assert.are.same({
                { ok = false, err = "Library Genesis answered with an error (HTTP 502), try again later" },
            }, results)
        end)

        it("says when downloads are blocked by DDoS protection, keeping the mirrors", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] =
                    "<html><head><title>DDoS-Guard</title></head><body>Checking your browser</body></html>"
            end

            download()
            assert.are.same({
                { ok = false, err = "Library Genesis is blocking automated downloads right now, try again later" },
            }, results)
            assert.are.same(mirrors, UrlApi:getLibgenUrls())
        end)

        -- which is passed on to curl, as covers' and Z-Library's links are only once they are
        it("won't use a download link that isn't just an address", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = '<a href="get.php?md5=' .. book.id .. '&key=A B">GET</a>'
            end

            download()
            assert.are.equal(0, #spawned)
            assert.are.same({ { ok = false, err = "no Library Genesis download link found" } }, results)
            assert.is_truthy(helper.logged("warn", "^left out a download link from .* that isn't just an address"))
        end)

        it("says when Library Genesis is too busy to send the book", function()
            local busy_page = "<html><body>Could not connect to the database 3306. User 'libgen_get' has exceeded the "
                .. "'max_user_connections' resource (current value: 80) <a href=''>Report an error</a>.</body></html>"
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = busy_page
            end

            download()
            assert.are.same({
                {
                    ok = false,
                    err = "Library Genesis is too busy to send books right now, try again in a few minutes",
                },
            }, results)
            -- the mirrors themselves are fine
            assert.are.same(mirrors, UrlApi:getLibgenUrls())
            assert.are.equal(1, web.scrapes)
        end)

        it("downloads from a mirror that isn't too busy", function()
            web.pages[adsUrl(mirrors[1])] = "<html>Could not connect to the database 3306.</html>"
            hasBook(mirrors[2])

            download()
            assert.are.equal(getUrl(mirrors[2]), spawned[1].url)
        end)

        -- as when the network is blocking them, as many internet providers do (#55)
        it("says when none of the mirrors can be found on this network", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = function()
                    return nil, "could not resolve host"
                end
            end

            download()
            assert.are.same({
                {
                    ok = false,
                    err = "none of Library Genesis' sites can be found on this network, which may be blocking "
                        .. "them. Try another Wi-Fi network or DNS server",
                },
            }, results)
            assert.are.equal(2, web.scrapes)
        end)

        it("says there's no internet connection when neither the mirrors nor their lists answer", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = nil
            end
            web.lookup_down = "failed to connect to server"

            download()
            assert.are.same({ { ok = false, err = "no internet connection" } }, results)
            assert.is_true(helper.wasClosed(helper.lastShown()))
        end)

        -- e.g. where both are blocked
        it("downloads from the mirrors known when the plugin was written when their lists can't be reached", function()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = nil
            end
            hasBook("https://libgen.vg")
            web.lookup_down = true

            download()
            assert.are.equal(getUrl("https://libgen.vg"), spawned[1].url)
        end)

        -- rather than forgetting every mirror while offline
        it("keeps the mirrors when nothing answers", function()
            UrlApi:getLibgenUrls()
            for _, mirror in ipairs(mirrors) do
                web.pages[adsUrl(mirror)] = nil
            end
            web.lookup_down = "failed to connect to server"

            download()
            assert.are.same({ { ok = false, err = "no internet connection" } }, results)
            assert.are.same(mirrors, UrlApi:getLibgenUrls())
        end)

        it("turns on wifi first when offline, then downloads once connected", function()
            hasBook(mirrors[1])
            helper.stubs.network.connected = false

            download()
            assert.are.equal("turn wifi on", helper.stubs.network.prompted)
            assert.are.same({}, spawned)

            helper.stubs.network.connected = true
            helper.stubs.network.when_connected()
            assert.are.equal(getUrl(mirrors[1]), spawned[1].url)
        end)

        -- each download wrote to the same .part file, leaving a damaged book
        it("only downloads a book once when it's chosen again before wifi is on", function()
            helper.stubs.network.connected = false
            download()
            local first = helper.stubs.network.when_connected
            download()
            assert.are.equal(2, #prompts)

            helper.stubs.network.connected = true
            first()
            progress():toggleVisibility()
            helper.stubs.network.when_connected()
            assert.are.equal(1, #spawned)
            assert.are.same({}, results)
            -- (showing the one that's going)
            assert.is_true(progress().is_visible)
        end)

        it("doesn't download another book to the same name once wifi is on", function()
            helper.stubs.network.connected = false
            download()
            local first = helper.stubs.network.when_connected
            local other_edition = { source = "libgen", id = fixtures.MESSIAH.md5, title = "Dune", file_type = "epub" }
            Downloader:downloadBook(other_edition, filepath, onResult)
            prompts[2].on_download(filepath)

            helper.stubs.network.connected = true
            first()
            helper.stubs.network.when_connected()
            assert.are.equal(1, #spawned)
            assert.matches("^“Dune%.epub” is already downloading", results[1].err)
        end)

        -- which KOReader says nothing about, so that Download seemed to do nothing
        describe("when KOReader is set to ignore Wi-Fi being off", function()
            before_each(function()
                helper.state.reader_settings.wifi_enable_action = "ignore"
                helper.stubs.network.connected = false
                download()
            end)

            it("says it's waiting for Wi-Fi, then downloads the book once it's on", function()
                assert.are.equal("Waiting for Wi-Fi...", progress().status_text)
                assert.is_nil(helper.stubs.network.when_connected)
                assert.are.equal(1, #Downloader:getActiveDownloads())
                -- (letting the device sleep until then)
                assert.is_nil(require("pluginshare").pause_auto_suspend)

                -- however long that takes, and shown again rather than started again if the book is chosen again
                for _ = 1, 200 do
                    helper.tick()
                end
                progress():toggleVisibility()
                download()
                assert.is_true(progress().is_visible)
                assert.are.equal(1, #prompts)
                assert.are.same({}, spawned)

                helper.stubs.network.connected = true
                helper.tick()
                assert.are.equal(1, #spawned)
                curlWrote(MB, 0)
                helper.runScheduled()
                assert.are.same({ { ok = true } }, results)
            end)

            it("keeps its progress hidden where it was", function()
                progress():toggleVisibility()
                helper.stubs.network.connected = true
                helper.tick()
                assert.are.equal(1, #spawned)
                assert.is_false(progress().is_visible)
            end)

            it("can be cancelled at once", function()
                progress():cancel()
                assert.are.same({ { ok = false, err = "request cancelled" } }, results)
                assert.are.same({}, spawned)
                assert.are.same({}, Downloader:getActiveDownloads())
            end)
        end)

        describe("when the link can't be looked up", function()
            local network, answers, looked_up

            before_each(function()
                network = helper.stubs.network
                answers, looked_up = {}, 0
                require("api.sites")[book.source].findDownloadLink = function()
                    looked_up = looked_up + 1
                    local answer = table.remove(answers, 1)
                    if type(answer) == "function" then
                        answer = answer()
                    end
                    return not answer and "https://books.example/dune.epub" or nil, answer
                end
            end)

            -- rather than fail, as with the cover closed right after tapping Download
            it("waits for Wi-Fi where it went off meanwhile, staying hidden where it was", function()
                answers = {
                    function()
                        network.connected = false
                        progress():toggleVisibility()
                        return "Library Genesis didn't answer (failed receiving network data)"
                    end,
                }
                download()
                assert.are.same({}, results)
                assert.are.equal("Waiting for Wi-Fi...", progress().status_text)
                assert.is_false(progress().is_visible)
                helper.tick()
                assert.are.equal(1, looked_up)

                network.connected = true
                helper.tick()
                assert.are.equal(2, looked_up)
                assert.is_false(progress().is_visible)
                curlWrote(MB, 0)
                helper.runScheduled()
                assert.are.same({ { ok = true } }, results)
            end)

            -- as names can't be yet
            it("tries a few times more once Wi-Fi is back, or the device awake", function()
                local err = "Library Genesis didn't answer (could not resolve host)"
                local function wake()
                    Downloader:onSuspend()
                    Downloader:onResume()
                    return err
                end
                answers = { wake, err, err }
                download()
                helper.tick()
                helper.tick()
                helper.tick()
                assert.are.equal(4, looked_up)
                assert.are.equal(1, #spawned)
                -- (its server may not be found at first either)
                curlWrote(0, 6)
                helper.tick()
                assert.are.same({}, results)
                progress():cancel()

                results = {}
                answers = { wake, err, err, err, err }
                download()
                helper.runScheduled()
                assert.are.equal(8, looked_up)
                assert.are.same({ { ok = false, err = err } }, results)
            end)

            it("fails at once where that isn't why", function()
                local Errors = require("util.errors")
                answers = {
                    function()
                        Downloader:onSuspend()
                        return Errors.LOGGED_OUT
                    end,
                }
                download()
                assert.are.same({ { ok = false, err = Errors.LOGGED_OUT } }, results)

                results = {}
                answers = { "Library Genesis didn't answer (request timed out)" }
                download()
                assert.are.equal(2, looked_up)
                assert.are.equal(1, #results)
            end)
        end)

        it("fails when curl cannot be started", function()
            CurlUtil.startDownload = function()
                return nil, "could not start curl"
            end

            download()
            assert.are.same({ { ok = false, err = "could not start curl" } }, results)
            assert.are.same({}, Downloader:getActiveDownloads())
        end)

        it("fails and removes the partial file when curl fails", function()
            download()

            curlWrote(MB / 2, 22)
            helper.runScheduled()
            assert.are.same({ { ok = false, err = "HTTP error response" } }, results)
            assert.is_false(helper.exists(filepath))
            assert.is_false(helper.exists(filepath .. ".part"))
            -- with what's needed to work out why from crash.log
            assert.matches(
                'download of "Dune" from [%w%.]+ failed after %d+s: curl exit code 22 %(HTTP error '
                    .. "response%), "
                    .. MB / 2
                    .. " of %d+ bytes",
                helper.logged("warn", "failed after")
            )
        end)

        -- rather than that the TLS connection failed, which doesn't say what to do about it
        it("says when a Kindle's curl is too old to download the book, and how to update it", function()
            helper.stubCommand("curl --version", "curl 7.68.0 (arm-kindle-linux-gnueabi) libcurl/7.68.0\n")
            require("util.curlversion").forgetVersion()
            -- (so KOReader's HTTP is what couldn't)
            can_fetch = false
            download()
            curlWrote(0, 35)
            helper.runScheduled()

            assert.are.same({ { ok = false, err = CurlUtil.OUTDATED_ERROR } }, results)
            assert.matches("Check for updates", CurlUtil.OUTDATED_ERROR, 1, true)
        end)

        -- as happened while this was written: the mirrors linked to the book, then answered with an error
        it("says Library Genesis is too busy when its servers fail to send the book", function()
            download()
            helper.writeFile(spawned[1].headers_file, "HTTP/2 503 \r\ncontent-length: 212\r\n\r\n")
            helper.writeFile(spawned[1].exit_file, "22")
            helper.runScheduled()

            assert.are.same({
                {
                    ok = false,
                    err = "Library Genesis is too busy to send books right now, try again in a few minutes",
                },
            }, results)
            assert.matches("curl exit code 22 %(HTTP error response, HTTP 503%)", helper.logged("warn", "failed after"))
        end)

        -- e.g. once its password has been changed there since the search
        it("says when a library turned its login down", function()
            local OpdsSearch = require("api.opdssearch")
            require("api.multisearch").addSite(
                "library_1",
                OpdsSearch.new("library_1", {
                    name = "Books",
                    kind = OpdsSearch.CALIBRE,
                    url = "http://nas:8080/opds",
                    search_url = "http://nas:8080/opds/search/{searchTerms}",
                })
            )
            book = {
                source = "library_1",
                id = "library_1_emma",
                title = "Emma",
                display_title = "Emma",
                file_type = "epub",
                download_url = "http://nas:8080/get/epub/2/Books",
            }
            download()
            assert.are.equal("http://nas:8080/get/epub/2/Books", spawned[1].url)
            helper.writeFile(spawned[1].headers_file, "HTTP/1.1 401 Unauthorized\r\ncontent-length: 0\r\n\r\n")
            helper.writeFile(spawned[1].exit_file, "22")
            helper.runScheduled()

            assert.are.same({ { ok = false, err = require("util.errors").LIBRARY_LOGIN } }, results)
        end)

        it("says which HTTP error stopped the download when it isn't Library Genesis' servers failing", function()
            download()
            helper.writeFile(spawned[1].headers_file, "HTTP/2 404 \r\ncontent-length: 9\r\n\r\n")
            helper.writeFile(spawned[1].exit_file, "22")
            helper.runScheduled()

            assert.are.same(
                { { ok = false, err = "Library Genesis no longer has this book, so search for it again" } },
                results
            )
        end)

        it("fails when the downloaded file is empty", function()
            download()

            curlWrote(0, 0)
            helper.runScheduled()
            assert.are.same({ { ok = false, err = "Library Genesis sent an empty file, try again later" } }, results)
            -- where it was to go, to try again
            assert.are.equal(filepath, saved_filepath)
        end)

        -- curl can finish just after its exit code was checked, before checking whether it's running
        it("finishes when curl exits between checks", function()
            download()
            require("util.backgroundprocess").isPidRunning = function()
                curlWrote(MB, 0)
                return false
            end
            helper.runScheduled()

            assert.are.same({ { ok = true } }, results)
        end)

        it("fails when curl stops without reporting back", function()
            download()

            running[spawned[1].pid] = false
            helper.runScheduled()
            assert.are.same({ { ok = false, err = "download process ended unexpectedly" } }, results)
        end)

        it("fails when it can't be started again from the beginning", function()
            download()
            CurlUtil.startDownload = function()
                return nil, "could not start curl"
            end

            -- the site can't carry on from where it stopped
            curlWrote(MB / 2, 33)
            helper.runScheduled()
            assert.are.same({ { ok = false, err = "could not start curl" } }, results)
        end)

        it("can be cancelled from the progress widget", function()
            download()
            curlWrote(MB / 2)

            progress().cancel_button.callback()
            helper.runScheduled()

            assert.are.same({ spawned[1].pid, spawned[1].pid }, killed)
            assert.are.same({ { ok = false, err = "request cancelled" } }, results)
            assert.is_false(helper.exists(filepath))
            assert.is_false(helper.exists(filepath .. ".part"))
        end)
    end)

    -- the same way as from Library Genesis, but with the link looked up on the site the book was found on
    describe("a book found on Internet Archive", function()
        before_each(function()
            book = {
                source = "archive",
                id = "archive_emma00aust",
                identifier = "emma00aust",
                title = "Emma",
                display_title = "Emma",
                file_type = "epub",
            }
            web.pages["https://archive.org/metadata/emma00aust/files"] = fixtures.archiveFiles({
                { name = "emma00aust.epub", format = "EPUB" },
            })
        end)

        it("downloads it from there, saying so while it waits", function()
            download()

            assert.are.equal("https://archive.org/download/emma00aust/emma00aust.epub", spawned[1].url)
            assert.are.equal("Waiting for Internet Archive...", progress().status_widget.text)
            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        describe("checking the book is the one it lists", function()
            local LISTED = "0123456789ABCDEF0123456789ABCDEF"

            before_each(function()
                web.pages["https://archive.org/metadata/emma00aust/files"] = fixtures.archiveFiles({
                    { name = "emma00aust.epub", format = "EPUB", md5 = LISTED, size = tostring(2 * MB) },
                })
                remote_size = 2 * MB
            end)

            it("checks its md5", function()
                arrived_md5 = LISTED:lower()
                download()
                curlWrote(2 * MB, 0)
                helper.runScheduled()
                assert.are.same({ { ok = true } }, results)
            end)

            it("fails when its md5 isn't the one listed", function()
                arrived_md5 = string.rep("0", 32)
                download()
                curlWrote(2 * MB, 0)
                helper.runScheduled()
                assert.are.same({
                    { ok = false, err = "the file that downloaded doesn't match the one listed, and may be damaged" },
                }, results)
            end)

            it("fails when it's smaller than listed, where the site sending it doesn't say its size", function()
                remote_size = nil
                download()
                curlKeepsWriting(MB, 0)
                assert.are.same({ { ok = false, err = "the connection dropped before all of it arrived" } }, results)
            end)
        end)

        it("says Internet Archive is too busy when its servers fail to send the book", function()
            download()
            helper.writeFile(spawned[1].headers_file, "HTTP/2 503 \r\ncontent-length: 212\r\n\r\n")
            helper.writeFile(spawned[1].exit_file, "22")
            helper.runScheduled()

            assert.are.same({
                {
                    ok = false,
                    err = "Internet Archive is too busy to send books right now, try again in a few minutes",
                },
            }, results)
        end)

        it("says why it couldn't find the link, without looking it up again", function()
            web.pages["https://archive.org/metadata/emma00aust/files"] = "{}"
            download()

            assert.are.same({ { ok = false, err = "Internet Archive no longer has this book as EPUB" } }, results)
            assert.are.equal(0, #spawned)
            assert.are.equal(1, #web.fetched)
        end)
    end)

    -- whose download links each go to one of its servers, some of which can fail for a while
    describe("a book found on Z-Library", function()
        local links

        -- curl being answered with the HTTP status, and giving up
        local function serverAnswered(status)
            helper.writeFile(spawned[#spawned].headers_file, "HTTP/2 " .. status .. " \r\ncontent-length: 0\r\n\r\n")
            helper.writeFile(spawned[#spawned].exit_file, "22")
        end

        before_each(function()
            local account = { email = "reader@example.com", user_id = 42, user_key = "abc" }
            require("settings.settings"):setZlibAccount(account)
            book = {
                source = "zlib",
                id = "zlib_7",
                zlib_id = 7,
                hash = "abc123",
                title = "1984",
                display_title = "1984",
                file_type = "epub",
            }
            -- Z-Library's address, as if looked up already (see UrlApi)
            require("cache.urlcache"):set({ "https://z-lib.example" }, "zlib")
            web.pages["https://z-lib.example/eapi/user/profile"] =
                '{"success":1,"user":{"downloads_today":1,"downloads_limit":10}}'
            links = 0
            web.pages["https://z-lib.example/eapi/book/7/abc123/file"] = function()
                links = links + 1
                return string.format('{"success":1,"file":{"downloadLink":"https://dl%d.example/1984.epub"}}', links)
            end
        end)

        it("asks for another link once the server the link went to fails", function()
            download()
            assert.are.equal("https://dl1.example/1984.epub", spawned[1].url)
            serverAnswered(522)
            helper.tick()

            assert.are.equal(2, links)
            assert.are.equal("https://dl2.example/1984.epub", spawned[2].url)
            assert.are.same({}, results)
            assert.is_truthy(helper.logged("info", "^asking for another download link"))
            assert.are.equal("Waiting for Z-Library...", progress().status_widget.text)

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
            assert.are.equal(MB, #helper.readFile(filepath))
        end)

        it("asks for another link once the server the link went to sends a web page in place of the book", function()
            download()
            curlSent(PAGE)
            helper.tick()

            assert.are.equal(2, links)
            assert.are.equal("https://dl2.example/1984.epub", spawned[2].url)
            assert.are.same({}, results)
            assert.is_truthy(helper.logged("info", "^asking for another download link, .* didn't send the book$"))

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        -- which can count as another of the few downloads Z-Library allows a day
        it("doesn't ask for another link when Wi-Fi went off, carrying on with the same one once it's back", function()
            download()
            require("ui/network/manager").connected = false
            curlWrote(MB / 2, 6)
            helper.tick()
            assert.are.equal(1, links)

            require("ui/network/manager").connected = true
            helper.tick()
            assert.are.equal(1, links)
            assert.are.equal("https://dl1.example/1984.epub", spawned[2].url)
        end)

        -- which was said to be the book no longer being there, though trying again downloaded it
        it("asks for another link when the one it had has run out by the time it carries on", function()
            download()
            require("ui/network/manager").connected = false
            curlWrote(MB / 2, 6)
            helper.tick()
            require("ui/network/manager").connected = true
            helper.tick()
            assert.are.equal(2, #spawned)
            serverAnswered(404)
            helper.tick()

            assert.are.equal(2, links)
            assert.are.equal("https://dl2.example/1984.epub", spawned[3].url)
            assert.is_truthy(
                helper.logged("info", "^asking for another download link, as this one seems to have run out")
            )
            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        -- rather than showing again, as a new download's would
        it("keeps a hidden download's progress hidden while it asks for another link", function()
            download()
            progress().hide_button.callback()
            local shown = #helper.state.shown
            serverAnswered(522)
            helper.tick()

            assert.are.equal(2, #spawned)
            assert.is_false(progress().is_visible)
            assert.are.equal(shown, #helper.state.shown)
            -- and can still be shown again
            assert.is_true(Downloader:showDownload(book.id))
            assert.are.equal(progress().container, helper.lastShown())
        end)

        it("asks for another link when the server doesn't answer at all", function()
            download()
            helper.writeFile(spawned[1].exit_file, "7")
            helper.tick()

            assert.are.equal(2, #spawned)
        end)

        it("gives up when the server the second link went to fails too", function()
            download()
            serverAnswered(522)
            helper.tick()
            serverAnswered(522)
            helper.runScheduled()

            assert.are.equal(2, links)
            assert.are.same({
                { ok = false, err = "Z-Library is too busy to send books right now, try again in a few minutes" },
            }, results)
        end)

        -- which another link to it wouldn't change
        it("doesn't ask for another link when the book isn't there", function()
            download()
            serverAnswered(404)
            helper.runScheduled()

            assert.are.equal(1, links)
            assert.are.same(
                { { ok = false, err = "Z-Library no longer has this book, so search for it again" } },
                results
            )
        end)
    end)

    -- which failed downloads as if the site had, removing what had arrived, and could cost another Z-Library download
    describe("when Wi-Fi goes off, or the device goes to sleep", function()
        local network

        before_each(function()
            network = require("ui/network/manager")
            download()
            curlWrote(MB / 2)
            helper.tick()
        end)

        local function progressText()
            return progress().status_text
        end

        it("waits for Wi-Fi to come back, then carries on from what had arrived with the same link", function()
            network.connected = false
            curlWrote(MB / 2, 6)
            helper.tick()
            assert.are.same({}, results)
            assert.are.equal("Waiting for Wi-Fi...", progressText())
            assert.are.equal(MB / 2, #helper.readFile(filepath .. ".part"))
            assert.are.same({}, killed)
            -- still waiting
            helper.tick()
            assert.are.equal(1, #spawned)

            -- found to be back, as KOReader doesn't say so on every device
            network.connected = true
            helper.tick()
            assert.are.equal(2, #spawned)
            assert.are.equal(spawned[1].url, spawned[2].url)
            assert.is_true(spawned[2].resume)
            assert.are.equal("Waiting for Library Genesis...", progressText())

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
            assert.are.equal(MB, #helper.readFile(filepath))
        end)

        it("stops curl as soon as KOReader says Wi-Fi went off, and starts it again once it says it's back", function()
            Downloader:onNetworkDisconnected()
            assert.are.same({ 1000 }, killed)
            assert.are.equal("Waiting for Wi-Fi...", progressText())
            helper.tick()
            assert.are.same({}, results)

            Downloader:onNetworkConnected()
            assert.are.equal(2, #spawned)
            assert.is_true(spawned[2].resume)
        end)

        it("stops curl while the device sleeps, carrying on once it's awake", function()
            Downloader:onSuspend()
            assert.are.same({ 1000 }, killed)
            assert.is_true(helper.exists(filepath .. ".part"))
            -- not while it's asleep, whatever it says about Wi-Fi
            Downloader:onNetworkConnected()
            helper.tick()
            assert.are.equal(1, #spawned)

            Downloader:onResume()
            assert.are.equal(2, #spawned)
            assert.is_true(spawned[2].resume)
        end)

        it("waits once the device is awake for Wi-Fi to reconnect", function()
            Downloader:onSuspend()
            network.connected = false
            Downloader:onResume()
            helper.tick()
            assert.are.equal(1, #spawned)

            network.connected = true
            Downloader:onNetworkConnected()
            assert.are.equal(2, #spawned)
        end)

        it("can be cancelled while it waits", function()
            Downloader:onNetworkDisconnected()
            progress().cancel_button.callback()
            helper.runScheduled()
            assert.are.same({ { ok = false, err = "request cancelled" } }, results)
            assert.is_false(helper.exists(filepath .. ".part"))
        end)

        it("fails when curl can't be started again", function()
            Downloader:onNetworkDisconnected()
            CurlUtil.startDownload = function()
                return nil, "could not start curl"
            end
            Downloader:onNetworkConnected()
            assert.are.same({ { ok = false, err = "could not start curl" } }, results)
            assert.is_false(helper.exists(filepath .. ".part"))
            assert.are.same({}, Downloader:getActiveDownloads())
        end)
    end)

    -- as going to sleep turns Wi-Fi off, which stopped the download
    describe("keeping the device awake", function()
        local PluginShare

        before_each(function()
            PluginShare = require("pluginshare")
        end)

        it("while a book downloads, letting it sleep again once it has", function()
            download()
            assert.are.equal(1, helper.state.standby_prevented)
            assert.is_true(PluginShare.pause_auto_suspend)
            assert.are.same({ "lipc-set-prop com.lab126.powerd preventScreenSaver 1" }, helper.state.lipc)

            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
            assert.are.equal(0, helper.state.standby_prevented)
            assert.is_nil(PluginShare.pause_auto_suspend)
            assert.are.equal("lipc-set-prop com.lab126.powerd preventScreenSaver 0", helper.state.lipc[2])
        end)

        it("until every book has downloaded", function()
            download()
            local first = book
            book = {
                source = "libgen",
                id = fixtures.DUNE.md5:gsub("^.", "f"),
                title = "Dune Messiah",
                file_type = "epub",
            }
            hasBook(mirrors[1])
            filepath = data_dir .. "/Dune Messiah.epub"
            download()
            assert.are.equal(2, #spawned)
            assert.are.equal(1, helper.state.standby_prevented)
            assert.are.equal(1, #helper.state.lipc)

            curlWrote(MB, 0)
            helper.tick()
            assert.are.equal(1, helper.state.standby_prevented)
            assert.is_not_nil(Downloader.active_downloads[first.id])
        end)

        -- which drained the battery while it waited, e.g. away from home
        it("but not while every one waits for Wi-Fi", function()
            download()
            local first = book
            book = { source = "libgen", id = fixtures.DUNE.md5:gsub("^.", "f"), title = "Emma", file_type = "epub" }
            hasBook(mirrors[1])
            filepath = data_dir .. "/Emma.epub"
            download()

            Downloader.active_downloads[first.id]:pause("Wi-Fi went off")
            assert.are.equal(1, helper.state.standby_prevented)
            Downloader:onNetworkDisconnected()
            assert.are.equal(0, helper.state.standby_prevented)
            assert.is_nil(PluginShare.pause_auto_suspend)
            assert.are.equal("lipc-set-prop com.lab126.powerd preventScreenSaver 0", helper.state.lipc[2])

            Downloader:onNetworkConnected()
            assert.are.equal(1, helper.state.standby_prevented)
            assert.is_true(PluginShare.pause_auto_suspend)
            Downloader:cancelAllDownloads()
            assert.are.equal(0, helper.state.standby_prevented)
        end)

        it("putting auto-suspend back as it was, unless something else has changed it since", function()
            PluginShare.pause_auto_suspend = false
            download()
            curlWrote(MB, 0)
            helper.runScheduled()
            assert.is_false(PluginShare.pause_auto_suspend)

            -- e.g. AutoTurn, which was turned off meanwhile
            PluginShare.pause_auto_suspend = nil
            download()
            PluginShare.pause_auto_suspend = false
            curlWrote(MB, 0)
            helper.runScheduled()
            assert.is_false(PluginShare.pause_auto_suspend)
        end)

        -- which its battery drained with, as nothing else undoes it until the Kindle restarts
        it("but not after a crash, once KOReader starts again", function()
            download()
            Downloader:allowSleepAfterCrash()
            assert.are.equal(1, #helper.state.lipc)

            package.loaded["api.downloader"] = nil
            local restarted = require("api.downloader")
            restarted:allowSleepAfterCrash()
            assert.are.equal("lipc-set-prop com.lab126.powerd preventScreenSaver 0", helper.state.lipc[2])
            -- once
            restarted:allowSleepAfterCrash()
            assert.are.equal(2, #helper.state.lipc)
        end)

        it("leaving nothing to undo at the next start once books have downloaded", function()
            download()
            curlWrote(MB, 0)
            helper.runScheduled()
            Downloader:allowSleepAfterCrash()
            assert.are.equal(2, #helper.state.lipc)
        end)

        it("leaving a Kindle's screensaver to Keep alive, when that's keeping it awake", function()
            PluginShare.keepalive = true
            download()
            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({}, helper.state.lipc)
        end)

        it("only holding off a Kindle's own screensaver on a Kindle", function()
            helper.stubs.device.kindle = false
            download()
            assert.are.equal(1, helper.state.standby_prevented)
            assert.are.same({}, helper.state.lipc)
        end)

        it("letting it sleep again however downloads end", function()
            -- no link
            web.pages[adsUrl(mirrors[1])] = "<html>nothing</html>"
            download()
            assert.are.equal(0, helper.state.standby_prevented)

            -- cancelled
            hasBook(mirrors[1])
            download()
            progress().cancel_button.callback()
            helper.runScheduled()
            assert.are.equal(0, helper.state.standby_prevented)

            -- all cancelled at once, as when KOReader closes
            download()
            Downloader:cancelAllDownloads()
            assert.are.equal(0, helper.state.standby_prevented)
            assert.is_nil(PluginShare.pause_auto_suspend)
        end)
    end)

    describe("active downloads", function()
        it("lists downloads in progress", function()
            download()

            local downloads = Downloader:getActiveDownloads()
            assert.are.equal(1, #downloads)
            assert.are.equal(book.id, downloads[1].id)
            assert.are.equal("Dune", downloads[1].title)
            assert.are.equal(filepath, downloads[1].filepath)
            assert.are.equal(progress(), downloads[1].widget)
        end)

        -- even once the clock has been put back, as an e-reader's can be when its battery runs flat
        it("are listed in the order they were started", function()
            helper.state.time = 3000
            for i, title in ipairs({ "Zebra", "Apple" }) do
                Downloader:track("other" .. i, {
                    book = { id = "other" .. i, title = title },
                    progress_widget = {},
                })
                helper.state.time = helper.state.time - 1000
            end
            download()

            local titles = {}
            for _, active_download in ipairs(Downloader:getActiveDownloads()) do
                table.insert(titles, active_download.title)
            end
            assert.are.same({ "Zebra", "Apple", "Dune" }, titles)
        end)

        -- e.g. from the Downloads entry in KindleFetch's menu
        it("can have their progress shown again once hidden", function()
            download()
            local widget = progress()
            widget.hide_button.callback()

            assert.is_true(Downloader:showDownload(book.id))
            assert.is_true(widget.is_visible)
            assert.are.equal(widget.container, helper.lastShown())

            -- and nothing happens when it's showing already
            local shown = #helper.state.shown
            assert.is_true(Downloader:showDownload(book.id))
            assert.are.equal(shown, #helper.state.shown)
        end)

        it("say whether their progress was hidden once they're over", function()
            download()
            curlWrote(MB, 0)
            helper.runScheduled()
            assert.is_false(was_hidden)

            os.remove(filepath)
            download()
            progress().hide_button.callback()
            curlWrote(MB, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true }, { ok = true } }, results)
            assert.is_true(was_hidden)
        end)

        -- whose message would otherwise show over whatever else is being done
        it("say so however they fail", function()
            local HttpUtil = require("util.httputil")
            local getBody, startDownload = HttpUtil.getBody, CurlUtil.startDownload
            local function hide()
                if progress().is_visible then
                    progress().hide_button.callback()
                end
            end
            local ways = {
                ["no link is found"] = function()
                    HttpUtil.getBody = function()
                        hide()
                        return nil, "request timed out"
                    end
                end,
                ["curl can't be started"] = function()
                    CurlUtil.startDownload = function()
                        hide()
                        return nil, "could not start curl"
                    end
                end,
                ["something goes wrong"] = function()
                    CurlUtil.createHeadersFile = function()
                        hide()
                        error("unexpected")
                    end
                end,
            }
            for name, breakIt in pairs(ways) do
                HttpUtil.getBody, CurlUtil.startDownload = getBody, startDownload
                was_hidden, results = nil, {}
                breakIt()
                download()
                assert.are.equal(1, #results, name)
                assert.is_false(results[1].ok, name)
                assert.is_true(was_hidden, name)
            end
        end)

        it("can't have their progress shown once they're over", function()
            assert.is_false(Downloader:showDownload(book.id))
        end)

        it("can all be cancelled at once", function()
            download()
            local widget = progress()
            curlWrote(MB / 2)

            Downloader:cancelAllDownloads()
            assert.is_true(widget.cancelled)
            assert.are.same({ spawned[1].pid }, killed)
            assert.is_true(helper.wasClosed(widget.container))
            assert.is_false(helper.exists(filepath .. ".part"))
            assert.is_false(helper.exists(spawned[1].headers_file))
            assert.are.same({}, Downloader:getActiveDownloads())

            helper.runScheduled()
            assert.are.same({ { ok = false, err = "request cancelled" } }, results)
        end)
    end)

    describe("finished downloads", function()
        local dir

        local function finish(title)
            local path = dir .. "/" .. title .. ".epub"
            helper.writeFile(path, title)
            Downloader:addFinished({ id = title:lower(), title = title }, path)
            return path
        end

        local function titles()
            local found = {}
            for _, finished in ipairs(Downloader:getFinishedDownloads()) do
                table.insert(found, finished.title)
            end
            return found
        end

        before_each(function()
            dir = helper.tmpdir("finished")
            Downloader.finished_downloads = {}
        end)

        it("are listed with the last first, each once, while they're still there", function()
            local dune = finish("Dune")
            finish("Emma")
            assert.are.same({ "Emma", "Dune" }, titles())
            assert.are.same({ id = "dune", title = "Dune", filepath = dune }, Downloader:getFinishedDownloads()[2])

            finish("Dune")
            assert.are.same({ "Dune", "Emma" }, titles())
            os.remove(dune)
            assert.are.same({ "Emma" }, titles())
        end)

        it("say where a book is, while it's still there", function()
            local dune = finish("Dune")
            Downloader:addFailed({ id = "emma", title = "Emma" }, "request timed out", dir)
            assert.are.equal(dune, Downloader:downloadedTo("dune"))
            assert.is_nil(Downloader:downloadedTo("emma"))
            os.remove(dune)
            assert.is_nil(Downloader:downloadedTo("dune"))
        end)

        -- while hidden, which is said briefly then
        it("have those that failed too, however many, until they're tried again", function()
            finish("Dune")
            for i = 1, 12 do
                Downloader:addFailed({ id = "failed" .. i, title = "Failed " .. i }, "request timed out")
            end
            finish("Emma")
            assert.are.equal(14, #Downloader:getFinishedDownloads())
            local failed = Downloader:getFinishedDownloads()[2]
            assert.are.equal("Failed 12", failed.title)
            assert.is_true(failed.failed)
            assert.are.equal("request timed out", failed.err)
            assert.are.equal("failed12", failed.book.id)

            Downloader:track("failed12", { book = failed.book, progress_widget = {} })
            assert.are.equal(13, #Downloader:getFinishedDownloads())
            Downloader:untrack("failed12")
            for i = 1, 10 do
                finish("Book " .. i)
            end
            assert.are.equal(21, #Downloader:getFinishedDownloads())
        end)

        it("are only the last 10", function()
            for i = 1, 12 do
                finish("Book " .. i)
            end
            local found = titles()
            assert.are.equal(10, #found)
            assert.are.equal("Book 12", found[1])
            assert.are.equal("Book 3", found[10])
        end)
    end)
end)
