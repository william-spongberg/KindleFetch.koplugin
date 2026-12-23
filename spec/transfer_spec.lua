local helper = require("helper")
local fixtures = require("fixtures")

describe("Transfer", function()
    local data_dir, spawned, killed, results, over, pauses, widget
    local CurlUtil, Transfer

    -- a progress widget that remembers being closed, as DownloadProgress's would be
    local function progressWidget()
        return {
            update = function(self, _, text)
                self.text = text or self.text
            end,
            close = function(self)
                self.closed = true
            end,
        }
    end

    -- the download of an EPUB of Dune to the data folder, from a site whose links can be asked for again where relink
    local function transfer(relink)
        widget = progressWidget()
        return Transfer.new {
            book = { id = "dune", title = "Dune", file_type = "epub", source = "test" },
            site = { NAME = "Test Site" },
            filepath = data_dir .. "/Dune.epub",
            progress_widget = widget,
            callback = function(ok, err)
                table.insert(results, { ok = ok, err = err })
            end,
            on_over = function()
                over = over + 1
            end,
            on_pause = function()
                pauses = pauses + 1
            end,
            on_relink = relink,
        }
    end

    -- curl writing the book, all bytes of it (or of size, where the site says it's another), and exiting with exit_code
    local function curlWrote(bytes, exit_code, size)
        helper.writeFile(
            spawned[#spawned].headers_file,
            "HTTP/2 200\r\ncontent-length: " .. (size or bytes) .. "\r\n\r\n"
        )
        helper.writeFile(spawned[#spawned].path, fixtures.bookFile("epub", bytes))
        helper.writeFile(spawned[#spawned].exit_file, tostring(exit_code))
    end

    -- write with curl each time it's started, as the download carries on, until it's over
    local function failEachTime(dune, write)
        local started = 0
        while not dune:isOver() do
            if #spawned > started then
                started = #spawned
                write()
            end
            helper.tick()
        end
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        helper.run("mkdir -p " .. helper.quote(data_dir .. "/settings"))
        spawned, results, over, pauses = {}, {}, 0, 0
        CurlUtil = require("util.curlutil")
        require("util.curlversion").canFetch = function()
            return true
        end
        CurlUtil.startDownload = function(url, path, _, opts)
            local exit_file = CurlUtil.createExitFile()
            table.insert(spawned, {
                url = url,
                path = path,
                exit_file = exit_file,
                headers_file = opts.headers_file,
                resume = opts.resume,
            })
            return 1000 + #spawned, exit_file
        end
        require("util.backgroundprocess").isPidRunning = function()
            return true
        end
        killed = {}
        require("util.backgroundprocess").killPid = function(pid)
            table.insert(killed, pid)
        end
        Transfer = require("api.transfer")
    end)

    after_each(helper.cleanup)

    it("finds its link, downloads, then is done once what arrived is moved into place", function()
        local dune = transfer()
        assert.are.equal(Transfer.FINDING_LINK, dune.state)

        dune:download("https://books.example/dune.epub", { bytes = 1000 })
        assert.are.equal(Transfer.DOWNLOADING, dune.state)
        assert.are.equal("https://books.example/dune.epub", spawned[1].url)
        assert.are.equal(dune.part_path, spawned[1].path)

        curlWrote(1000, 0)
        helper.runScheduled()
        assert.are.equal(Transfer.DONE, dune.state)
        assert.are.same({ { ok = true } }, results)
        assert.are.equal(1, over)
        assert.is_true(widget.closed)
        assert.is_true(helper.exists(data_dir .. "/Dune.epub"))
        assert.is_false(helper.exists(dune.part_path))
    end)

    it("notes down what it's downloading to until it's over, to remove if KOReader crashes", function()
        local tmp_dir = data_dir .. "/settings/tmp"
        for _, finish in ipairs({
            function()
                curlWrote(1000, 0)
                helper.runScheduled()
            end,
            function()
                widget.cancelled = true
                helper.runScheduled()
            end,
        }) do
            local dune = transfer()
            dune:download("https://books.example/dune.epub")
            assert.are.equal(dune.part_path, helper.readFile(dune.part_note))
            finish()
            assert.is_false(helper.exists(dune.part_note))
        end
        for _, name in ipairs(helper.readDir(tmp_dir)) do
            assert.is_nil(name:find("%.part$"))
        end
    end)

    it("pauses while Wi-Fi is off, then carries on from what arrived", function()
        local dune = transfer()
        dune:download("https://books.example/dune.epub")
        dune:pause("Wi-Fi went off")
        assert.are.equal(Transfer.PAUSED, dune.state)

        assert.is_true(dune:resume())
        assert.are.equal(Transfer.DOWNLOADING, dune.state)
        assert.are.equal(2, #spawned)
    end)

    it("isn't paused before it has a link, or once it's over", function()
        local dune = transfer()
        dune:pause("Wi-Fi went off")
        assert.are.equal(Transfer.FINDING_LINK, dune.state)

        dune:download("https://books.example/dune.epub")
        curlWrote(1000, 0)
        helper.runScheduled()
        dune:pause("Wi-Fi went off")
        assert.are.equal(Transfer.DONE, dune.state)
    end)

    it("fails where the book doesn't arrive whole, or asks for another link where it can", function()
        local dune = transfer()
        dune:download("https://books.example/dune.epub")
        failEachTime(dune, function()
            curlWrote(1000, 0, 2000)
        end)
        assert.are.equal(Transfer.FAILED, dune.state)
        assert.is_false(results[1].ok)

        local relinked = {}
        local persuasion = transfer(function(failed_url)
            table.insert(relinked, failed_url)
        end)
        persuasion:download("https://books.example/dune.epub")
        helper.writeFile(spawned[#spawned].exit_file, "56")
        helper.runScheduled()
        assert.are.equal(Transfer.FAILED, persuasion.state)
        assert.are.same({ "https://books.example/dune.epub" }, relinked)
        -- (with no say of how it went, as the download carries on with the new link)
        assert.are.equal(1, #results)
    end)

    describe("when the connection drops partway", function()
        local LINK = "https://books.example/dune.epub"

        it("carries on from what arrived in a moment, with the same link", function()
            for _, exit_code in ipairs({ 16, 18, 52, 56, 92 }) do
                spawned, results = {}, {}
                local dune = transfer()
                dune:download(LINK)
                curlWrote(1000, exit_code, 2000)
                helper.tick()
                assert.are.equal(Transfer.PAUSED, dune.state)
                assert.are.equal("The connection dropped, trying again...", widget.text)
                assert.is_true(helper.exists(dune.part_path))
                assert.are.equal(1, #spawned)

                helper.tick()
                assert.are.equal(Transfer.DOWNLOADING, dune.state)
                assert.are.equal(LINK, spawned[2].url)
                assert.is_true(spawned[2].resume)
                curlWrote(2000, 0)
                helper.runScheduled()
                assert.are.same({ { ok = true } }, results)
            end
        end)

        it("fails once it has a couple of times more, keeping nothing", function()
            local dune = transfer()
            dune:download(LINK)
            failEachTime(dune, function()
                curlWrote(1000, 56, 2000)
            end)
            assert.are.equal(3, #spawned)
            assert.are.same(
                { { ok = false, err = "Test Site stopped sending the book (failed receiving network data)" } },
                results
            )
            assert.is_false(helper.exists(dune.part_path))
            assert.are.equal(0, #helper.state.scheduled)
        end)

        -- as names can't be looked up yet, or its server is still starting, whatever had arrived when Wi-Fi went off
        it("tries again where the server can't be reached on carrying on, but not to begin with", function()
            for _, exit_code in ipairs({ 6, 7 }) do
                for _, arrived in ipairs({ 1000, 0 }) do
                    spawned, results = {}, {}
                    local dune = transfer()
                    dune:download(LINK)
                    curlWrote(arrived)
                    dune:pause("Wi-Fi went off")
                    dune:resume()
                    curlWrote(arrived, exit_code)
                    helper.tick()
                    assert.are.equal("The connection dropped, trying again...", widget.text)
                    helper.tick()
                    assert.is_true(spawned[3].resume)
                    curlWrote(2000, 0)
                    helper.runScheduled()
                    assert.are.same({ { ok = true } }, results)
                end

                spawned, results = {}, {}
                transfer():download(LINK)
                curlWrote(0, exit_code)
                helper.runScheduled()
                assert.are.equal(1, #spawned)
                assert.is_false(results[1].ok)
            end
        end)

        -- rather than once it would have, when it was still listed until then
        it("can be cancelled at once before it carries on", function()
            local dune = transfer()
            dune:download(LINK)
            curlWrote(1000, 56, 2000)
            helper.tick()
            dune:onCancel()
            assert.are.same({ { ok = false, err = "request cancelled" } }, results)
            assert.is_false(helper.exists(dune.part_path))
            helper.runScheduled()
            assert.are.equal(1, #spawned)
            assert.are.equal(1, #results)
        end)

        -- have curl end with exit_code each time, until it fails: how many seconds were waited, and what was said
        local function waitedOut(dune, exit_code)
            local waited, said = 0, nil
            local scheduleIn = dune.pollIn
            dune.pollIn = function(self, seconds)
                if self.state == Transfer.PAUSED then
                    waited, said = waited + seconds, widget.text
                end
                scheduleIn(self, seconds)
            end
            failEachTime(dune, function()
                curlWrote(1000, exit_code, 2000)
            end)
            return waited, said
        end

        -- as with a phone's Wi-Fi in a tunnel
        it("waits a few minutes for the site to be reached again", function()
            for _, exit_code in ipairs({ 6, 7, 28 }) do
                spawned, results = {}, {}
                local dune = transfer()
                dune:download(LINK)
                local waited, said = waitedOut(dune, exit_code)
                assert.is_true(waited >= 120 and waited <= 300)
                assert.are.equal("The connection dropped, trying again...", said)
                assert.is_false(results[1].ok)
            end
        end)

        it("says a library can't be reached as a search does", function()
            local dune = transfer()
            dune.site = { NAME = "Home Library", library = {} }
            dune:download(LINK)
            curlWrote(0, 7)
            helper.runScheduled()
            assert.are.same({ { ok = false, err = require("util.errors").LIBRARY_UNREACHABLE } }, results)
        end)

        it("has as many goes again once more has arrived", function()
            local dune = transfer()
            dune:download(LINK)
            for arrived = 1000, 8000, 1000 do
                curlWrote(arrived, 56, 10000)
                helper.tick()
                assert.are.equal(Transfer.PAUSED, dune.state)
                helper.tick()
            end
            curlWrote(10000, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)

        -- whose page has another certificate than the site's, rather than curl being at fault
        it("says the Wi-Fi may need logging into where another page comes in the site's place", function()
            local dune = transfer()
            dune:download(LINK)
            local _, said = waitedOut(dune, 60)
            assert.are.equal("The Wi-Fi may need logging into, trying again...", said)
            assert.are.same({ { ok = false, err = require("util.errors").WIFI_LOGIN } }, results)
            for _, curl in ipairs(spawned) do
                assert.are.equal(LINK, curl.url)
            end
        end)

        -- as the link may have stopped working since
        it("asks for another link where it can, if the same one can't be carried on with", function()
            local relinked = {}
            local dune = transfer(function(failed_url)
                table.insert(relinked, failed_url)
            end)
            dune:download(LINK)
            curlWrote(1000, 56, 2000)
            helper.tick()
            helper.tick()
            helper.writeFile(spawned[2].headers_file, "HTTP/2 403\r\n\r\n")
            helper.writeFile(spawned[2].exit_file, "22")
            helper.runScheduled()
            assert.are.same({ LINK }, relinked)
            assert.are.same({}, results)
        end)

        it("waits for Wi-Fi where that's why", function()
            local dune = transfer()
            dune:download(LINK)
            require("ui/network/manager").connected = false
            curlWrote(1000, 18, 2000)
            helper.tick()
            assert.are.equal("Waiting for Wi-Fi...", widget.text)
            assert.are.equal(0, dune.drops)
            assert.are.equal(1, pauses)
        end)

        it("waits for Wi-Fi where it turns out that's why", function()
            local dune = transfer()
            dune:download(LINK)
            curlWrote(1000, 18, 2000)
            helper.tick()
            -- (only for a moment, which the device isn't to sleep in)
            assert.are.equal(0, pauses)
            require("ui/network/manager").connected = false
            helper.tick()
            helper.tick()
            assert.are.equal("Waiting for Wi-Fi...", widget.text)
            assert.are.equal(1, pauses)
            assert.are.equal(1, #spawned)

            require("ui/network/manager").connected = true
            helper.tick()
            assert.are.equal(2, #spawned)
            assert.are.equal(2, pauses)
        end)
    end)

    describe("when the site is too busy, and asks curl to try again later", function()
        local dune

        local function siteAnswered(status)
            helper.writeFile(spawned[1].headers_file, "HTTP/1.1 " .. status .. "\r\nretry-after: 3600\r\n\r\n")
        end

        local function ticks(count)
            for _ = 1, count do
                helper.tick()
            end
        end

        local function start()
            spawned, results, killed = {}, {}, {}
            dune = transfer()
            dune:download("https://books.example/dune.epub")
        end

        -- rather than for as long as it asks
        it("waits half a minute, then says so", function()
            for _, status in ipairs({ 503, 429 }) do
                start()
                siteAnswered(status)
                ticks(60)
                assert.are.same({}, results)
                assert.are.same({}, killed)
                ticks(1)
                assert.are.same({
                    { ok = false, err = "Test Site is too busy to send books right now, try again in a few minutes" },
                }, results)
                assert.are.same({ 1001 }, killed)
                assert.is_false(helper.exists(dune.part_path))
            end
        end)

        it("downloads the book where it isn't by then", function()
            start()
            siteAnswered(503)
            ticks(50)
            -- (still going)
            curlWrote(500, "", 1000)
            ticks(50)
            assert.are.same({}, killed)
            curlWrote(1000, 0)
            helper.runScheduled()
            assert.are.same({ { ok = true } }, results)
        end)
    end)

    it("goes by the size the site sends with the book, or the one listed where it doesn't say", function()
        local dune = transfer()
        dune:download("https://books.example/dune.epub", { bytes = 2000 })
        curlWrote(1000, 0)
        helper.runScheduled()
        assert.are.equal(Transfer.DONE, dune.state)

        dune = transfer()
        dune:download("https://books.example/dune.epub", { bytes = 2000 })
        failEachTime(dune, function()
            curlWrote(1000, 0)
            helper.writeFile(spawned[#spawned].headers_file, "HTTP/1.1 200 OK\r\n\r\n")
        end)
        assert.are.equal(Transfer.FAILED, dune.state)
        assert.are.equal("the connection dropped before all of it arrived", results[2].err)
    end)

    describe("when the book can't be saved", function()
        local full
        local dune

        before_each(function()
            full = {}
            local FileUtil = require("util.fileutil")
            FileUtil.checkWritableDir = function(folder)
                if not FileUtil.isValidDirectory(folder) then
                    return nil, "it doesn't exist"
                end
                return not full[folder:gsub("/$", "")] or nil, "it's full"
            end
            helper.run("mkdir " .. helper.quote(data_dir .. "/Books"))
            dune = transfer()
            dune.filepath = data_dir .. "/Books/Dune.epub"
            dune.part_path = dune.filepath .. ".part"
            dune:download("https://books.example/dune.epub")
        end)

        local function saysFolderIs(what, instead)
            local err = string.format("books can't be saved in %s/Books, as %s, so %s", data_dir, what, instead)
            assert.are.same({ { ok = false, err = err } }, results)
        end

        it("says when the storage is full, however it ends", function()
            for _, exit_code in ipairs({ 23, "" }) do
                results = {}
                full = { [data_dir .. "/Books"] = true }
                curlWrote(1000, exit_code, 2000)
                -- (with nowhere to write its exit code)
                require("util.backgroundprocess").isPidRunning = function()
                    return false
                end
                helper.runScheduled()
                saysFolderIs("it's full", "make some room or choose another folder")
                assert.is_false(helper.exists(dune.part_path))
                dune:download("https://books.example/dune.epub")
            end
        end)

        -- as it was removed, what had arrived of one leaves room again
        it("says it's full to those that fail along with one that found it so", function()
            for _, exit_code in ipairs({ 23, "", 18 }) do
                results = {}
                curlWrote(1000, exit_code, 2000)
                require("util.backgroundprocess").isPidRunning = function()
                    return false
                end
                dune.drops = 2
                helper.runScheduled()
                saysFolderIs("it's full", "make some room or choose another folder")
                dune:download("https://books.example/dune.epub")
            end
            -- but not later
            results = {}
            local time = os.time
            os.time = function()
                return time() + 60
            end
            curlWrote(1000, "", 2000)
            helper.runScheduled()
            os.time = time
            assert.are.equal("download process ended unexpectedly", results[1].err)
        end)

        it("says when KOReader's own storage is full", function()
            full = { [data_dir .. "/settings/tmp"] = true }
            curlWrote(1000, "")
            require("util.backgroundprocess").isPidRunning = function()
                return false
            end
            helper.runScheduled()
            assert.are.equal("KOReader's own storage is full, so make some room on it", results[1].err)
        end)

        -- rather than once the rest of the book has downloaded, to nowhere
        it("stops as soon as the folder is gone, as with its SD card", function()
            curlWrote(1000, "", 2000)
            helper.tick()
            assert.are.same({}, results)
            helper.run("rm -r " .. helper.quote(data_dir .. "/Books"))
            helper.tick()
            assert.are.same({ 1001 }, killed)
            saysFolderIs("it doesn't exist", "choose another folder")
        end)
    end)

    describe("when there isn't room for all of them", function()
        local ROOM = 64 * 1024
        local downloads

        -- start downloading a book of 100000 bytes, the first 1000 of which have arrived
        local function start(name)
            local download = transfer()
            download.filepath = data_dir .. "/" .. name .. ".epub"
            download.part_path = download.filepath .. ".part"
            download.others = function()
                return downloads
            end
            downloads[name] = download
            download:download("https://books.example/" .. name)
            curlWrote(1000, "", 100000)
            return download
        end

        before_each(function()
            downloads = {}
        end)

        -- rather than all of them filling it up partway, and none being left
        it("stops those there's none left for, as soon as it's known how big they are", function()
            helper.state.free_space = 2 * 99000 + ROOM
            local books = { start("Emma"), start("Persuasion"), start("Lady Susan") }
            helper.tick()
            assert.is_false(books[1]:isOver())
            assert.is_false(books[2]:isOver())
            assert.are.equal(Transfer.FAILED, books[3].state)
            assert.are.same({
                {
                    ok = false,
                    err = "there isn't enough room for it in " .. data_dir .. ", so make some or choose another folder",
                },
            }, results)
            assert.is_false(helper.exists(books[3].part_path))
            assert.are.same({ 1003 }, killed)
        end)

        it("goes on where it isn't known how much there is, or all of it has arrived", function()
            start("Emma")
            helper.tick()
            assert.is_false(downloads["Emma"]:isOver())

            helper.state.free_space = 0
            start("Persuasion")
            curlWrote(100000, 0)
            helper.tick()
            assert.are.equal(Transfer.DONE, downloads["Persuasion"].state)
        end)
    end)

    -- (the site saying how big it is, unless unsized)
    local function halfArrived(unsized)
        curlWrote(1000, 0)
        if unsized then
            helper.writeFile(spawned[#spawned].headers_file, "HTTP/1.1 200 OK\r\n\r\n")
        end
        helper.writeFile(spawned[#spawned].path, fixtures.bookFile("epub", 2000):sub(1, 1000))
    end

    it("carries on with a book that stops partway where the site doesn't say how big it is", function()
        local dune = transfer()
        dune:download("https://books.example/dune.epub")
        halfArrived(true)
        helper.tick()
        assert.are.equal(Transfer.PAUSED, dune.state)
        helper.tick()
        assert.is_true(spawned[2].resume)
        curlWrote(2000, 0)
        helper.runScheduled()
        assert.are.same({ { ok = true } }, results)

        -- or fails, where that's all it sends
        dune = transfer()
        dune:download("https://books.example/dune.epub")
        failEachTime(dune, function()
            halfArrived(true)
        end)
        assert.are.equal("the connection dropped before all of it arrived", results[2].err)
        assert.is_false(helper.exists(dune.part_path))
    end)

    it("doesn't take a book that stops partway for whole where it's as big as the site said", function()
        local dune = transfer()
        dune:download("https://books.example/dune.epub")
        halfArrived()
        helper.runScheduled()
        assert.are.same({ { ok = false, err = "the file that downloaded stops partway, so it's damaged" } }, results)

        -- unless it's just as the site lists it, as then there's no better one there
        dune = transfer()
        local listed = require("ffi/sha2").md5(fixtures.bookFile("epub", 2000):sub(1, 1000))
        dune:download("https://books.example/dune.epub", { md5 = listed })
        halfArrived()
        helper.runScheduled()
        assert.are.equal(Transfer.DONE, dune.state)
    end)

    -- as when two downloads wrote to one file, which was said to have downloaded
    it("doesn't take more than was sent for the book", function()
        local dune = transfer()
        dune:download("https://books.example/dune.epub")
        curlWrote(1100, 0, 1000)
        helper.runScheduled()
        assert.are.equal(Transfer.FAILED, dune.state)
        assert.are.equal("the file that downloaded is bigger than the one sent, and may be damaged", results[1].err)
        assert.is_false(helper.exists(dune.part_path))
        assert.is_false(helper.exists(data_dir .. "/Dune.epub"))

        -- (but a site can send more than it listed, as Calibre does)
        dune = transfer()
        dune:download("https://books.example/dune.epub", { bytes = 1000 })
        curlWrote(1100, 0)
        helper.runScheduled()
        assert.are.equal(Transfer.DONE, dune.state)
    end)

    it("is abandoned after a mistake, cleaning up, but not once it's over", function()
        local dune = transfer()
        dune:abandon("broken")
        assert.are.equal(Transfer.FAILED, dune.state)
        assert.are.same({ { ok = false, err = "broken" } }, results)

        dune:abandon("broken again")
        assert.are.equal(1, #results)
        assert.are.equal(1, over)
    end)
end)
