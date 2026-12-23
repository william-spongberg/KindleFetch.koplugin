local helper = require("helper")
local fixtures = require("fixtures")

describe("DownloadPrompt", function()
    local data_dir, book, downloads, DownloadPrompt

    local function newPrompt()
        return DownloadPrompt.new(book, "/mnt/us/documents/Dune.epub", function(filepath)
            table.insert(downloads, filepath)
        end)
    end

    local function cacheCover()
        fixtures.cacheCover(helper, book.id)
    end

    -- the book's details, as label and value pairs, from the group with its title and authors (beside any cover)
    local function details(prompt)
        local rows = {}
        for _, row in ipairs(prompt.details_group) do
            if row[1] and row[3] then
                table.insert(rows, { row[1].text, row[3].text })
            end
        end
        return rows
    end

    -- tap one of the buttons along the bottom
    local function tapButton(prompt, id)
        for _, button in ipairs(prompt.button_table.buttons[1]) do
            if button.id == id then
                return button.callback()
            end
        end
        error("no button " .. id)
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        book = {
            id = fixtures.DUNE.md5,
            display_title = "Dune",
            authors = "Frank Herbert",
            year = "1990",
            language = "English [en]",
            book_type = "Book (fiction)",
            file_type = "epub",
            file_size = "1.2MB",
        }
        downloads = {}
        DownloadPrompt = require("ui.downloadprompt")
    end)

    after_each(helper.cleanup)

    it("shows the book's details and where it will be saved", function()
        local prompt = newPrompt()

        assert.are.equal("Dune", prompt.title.text)
        assert.are.equal("Frank Herbert", prompt.author.text)
        -- the folder, which can be tapped to choose another, and the name the book is saved as
        assert.are.equal("/mnt/us/documents", prompt.path_widget.text)
        assert.are.equal("Dune.epub", prompt.filename_widget.text)
        assert.are.same({
            { "Format", "EPUB · 1.2MB" },
            { "Language", "English [en]" },
            { "Year", "1990" },
            { "Type", "Book (fiction)" },
        }, details(prompt))
    end)

    -- which KOReader mixes up in Hebrew and Arabic
    it("shows the title, authors and path in their own direction, whichever KOReader's language is read in", function()
        helper.state.marks_direction = true
        local prompt = newPrompt()
        assert.are.equal("<Dune>", prompt.title.text)
        assert.are.equal("<Frank Herbert>", prompt.author.text)
        assert.are.equal("</mnt/us/documents>", prompt.path_widget.text)
        assert.are.equal("<Dune.epub>", prompt.filename_widget.text)
    end)

    -- in greys dark enough to read on e-ink (#3)
    it("shows the title and details in black, and the author and labels in grey", function()
        local prompt = newPrompt()
        assert.are.equal("gray 4", prompt.author.fgcolor)
        assert.are.equal("gray 6", prompt.details_group[1][1].fgcolor)
        assert.are.equal("black", prompt.details_group[1][3].fgcolor)
        assert.is_true(prompt.title.bold)
    end)

    -- so the prompt fits on the screen whatever the book is called
    it("shows at most 4 lines of a long title, and 2 of a long list of authors", function()
        local prompt = newPrompt()
        assert.is_nil(prompt.title.height)
        assert.is_nil(prompt.author.height)

        book.display_title = string.rep("A very long title ", 20)
        book.authors = string.rep("Author, Another; ", 20)
        prompt = newPrompt()
        assert.are.equal(string.rep("A very long title ", 20), prompt.title.text)
        assert.are.equal(4 * 20, prompt.title.height)
        assert.is_true(prompt.title.height_overflow_show_ellipsis)
        assert.are.equal(2 * 20, prompt.author.height)
        assert.is_true(prompt.author.height_overflow_show_ellipsis)
    end)

    it("leaves out missing details", function()
        book.year = nil
        book.file_size = nil
        local prompt = newPrompt()
        assert.are.same(
            { { "Format", "EPUB" }, { "Language", "English [en]" }, { "Type", "Book (fiction)" } },
            details(prompt)
        )
    end)

    it("shows and closes", function()
        local prompt = newPrompt()
        prompt:show()
        assert.are.equal(prompt.outer_container, helper.lastShown())

        prompt:close()
        assert.is_true(helper.wasClosed(prompt.outer_container))
    end)

    it(
        "ignores taps for a moment once it, or its cover enlarged, is showing, as the book may be tapped twice",
        function()
            cacheCover()
            local prompt = newPrompt()
            prompt:show()
            assert.is_true(helper.state.input_inhibited)

            helper.state.input_inhibited = nil
            prompt:showFullscreenCover()
            assert.is_true(helper.state.input_inhibited)
        end
    )

    -- which would open the book behind it, for one
    it("ignores taps for a moment once closed with one, but not keys once closed with Back", function()
        helper.stubs.device.keys = true
        cacheCover()
        local outside = { pos = helper.stubs.geometry:new { outside = true } }
        for name, close in pairs({
            cancel = function(prompt)
                tapButton(prompt, "cancel")
            end,
            download = function(prompt)
                tapButton(prompt, "download")
            end,
            outside = function(prompt)
                prompt.outer_container:onTapOutside(nil, outside)
            end,
            cover = function(prompt)
                prompt:showFullscreenCover()
                prompt.fullscreen_container:onTapClose()
            end,
        }) do
            local prompt = newPrompt()
            prompt:show()
            close(prompt)
            assert.are.equal(0.3, helper.state.input_inhibited, name)
        end

        local prompt = newPrompt()
        prompt:show()
        helper.state.input_inhibited = nil
        prompt.outer_container:onClose()
        assert.is_nil(helper.state.input_inhibited)
    end)

    it("closes on Back, or only the cover where that's enlarged", function()
        assert.is_nil(newPrompt().outer_container.key_events)
        helper.stubs.device.keys = true
        cacheCover()
        local prompt = newPrompt()
        prompt:show()
        prompt:showFullscreenCover()
        assert.are.same({ { { "Back" } } }, prompt.outer_container.key_events.Close)
        assert.are.same({ { { "Back" } } }, prompt.fullscreen_container.key_events.Close)

        assert.is_true(prompt.fullscreen_container:onClose())
        assert.is_true(helper.wasClosed(prompt.fullscreen_container))
        assert.is_false(helper.wasClosed(prompt.outer_container))

        assert.is_true(prompt.outer_container:onClose())
        assert.is_true(helper.wasClosed(prompt.outer_container))
    end)

    -- where only the buttons could be
    it("has the cover, folder and buttons to move between with keys, starting from the buttons", function()
        assert.is_nil(newPrompt().outer_container.layout)

        helper.stubs.device.dpad = true
        local prompt = newPrompt()
        local manager = prompt.outer_container
        assert.are.same({ x = 1, y = 2 }, manager.selected)
        assert.are.equal(prompt.path_widget, manager.layout[1][1])
        assert.are.equal("Cancel", manager.layout[2][1].text)
        assert.is_nil(prompt.button_table.layout)
        assert.is_true(manager.layout[2][1].focused)

        -- the folder stays the one that's chosen once the cover comes
        manager.selected.y = 1
        cacheCover()
        prompt:refreshCover()
        assert.are.equal(prompt.cover_container, manager.layout[1][1])
        assert.are.equal(prompt.path_widget, manager.layout[manager.selected.y][1])
    end)

    -- as KOReader's own dialogs do, rather than flashing the whole screen each time
    it("only refreshes the part of the screen it takes up when shown and closed", function()
        local prompt = newPrompt()
        prompt.frame.dimen = { x = 50, y = 200, w = 500, h = 400 }

        prompt:show()
        assert.are.same({ "ui", prompt.frame.dimen }, helper.state.refreshes[#helper.state.refreshes])

        helper.state.refreshes = {}
        prompt:close()
        assert.are.same({ { "ui", prompt.frame.dimen } }, helper.state.refreshes)
    end)

    it("downloads to the chosen path when confirmed", function()
        local prompt = newPrompt()
        prompt:show()
        tapButton(prompt, "download")

        assert.are.same({ "/mnt/us/documents/Dune.epub" }, downloads)
        assert.is_true(helper.wasClosed(prompt.outer_container))
    end)

    it("closes without downloading when cancelled", function()
        local prompt = newPrompt()
        prompt:show()
        tapButton(prompt, "cancel")

        assert.are.same({}, downloads)
        assert.is_true(helper.wasClosed(prompt.outer_container))
    end)

    it("lets the download folder be changed", function()
        local books = helper.tmpdir("books")
        local prompt = newPrompt()
        prompt.path_widget.callback()
        helper.state.dir_choosers[1].onConfirm(books)

        assert.are.equal(books .. "/Dune.epub", prompt.filepath)
        assert.are.equal(books, prompt.path_widget.text)
        assert.are.equal("Dune.epub", prompt.filename_widget.text)

        tapButton(prompt, "download")
        assert.are.same({ books .. "/Dune.epub" }, downloads)
    end)

    describe("when the book is in the folder already", function()
        local filepath, read

        local function buttonTexts(prompt)
            local texts = {}
            for _, button in ipairs(prompt.button_table.buttons[1]) do
                table.insert(texts, button.text)
            end
            return texts
        end

        local function promptFor(on_read)
            return DownloadPrompt.new(book, filepath, function(path)
                table.insert(downloads, path)
            end, on_read)
        end

        before_each(function()
            filepath = helper.tmpdir("books") .. "/Dune.epub"
            helper.writeFile(filepath, "Dune")
            read = {}
        end)

        it("offers to read it, or download it again", function()
            local function onRead(path)
                table.insert(read, path)
            end
            local prompt = promptFor(onRead)
            prompt:show()
            assert.are.same({ "Cancel", "Download again", "Read now" }, buttonTexts(prompt))
            tapButton(prompt, "read")
            assert.is_true(helper.wasClosed(prompt.outer_container))
            assert.are.same({ filepath }, read)
            assert.are.same({}, downloads)

            tapButton(promptFor(onRead), "download")
            assert.are.same({ filepath }, downloads)
            -- where it can't be read from here
            assert.are.same({ "Cancel", "Download again" }, buttonTexts(promptFor()))
        end)

        it("just offers to download it once a folder it isn't in is chosen", function()
            local prompt = promptFor(function() end)
            prompt.path_widget.callback()
            helper.state.dir_choosers[1].onConfirm(helper.tmpdir("other books"))
            assert.are.same({ "Cancel", "Download" }, buttonTexts(prompt))
            assert.are.equal(prompt.button_table, prompt.frame[1][2])
        end)
    end)

    -- a FAT card can't have some names other file systems can, which the name kept for the folder before could have
    -- e.g. with its SD card out, where it went to another without a word
    it("says when the folder chosen in the settings can't be found, until another's chosen", function()
        local Settings = require("settings.settings")
        local folder = helper.tmpdir("books")
        Settings:setDownloadDir(folder)
        os.remove(folder)
        local prompt = DownloadPrompt.new(book, Settings:getDownloadDir() .. "/Dune.epub", function() end)
        assert.are.equal(folder .. " can't be found, so download to", prompt:folderLabel())

        prompt = DownloadPrompt.new(book, helper.tmpdir("others") .. "/Dune.epub", function() end)
        assert.are.equal("Download to", prompt:folderLabel())
    end)

    it("says when the folder it was to be downloaded to again can't be found, until another's chosen", function()
        local folder = helper.tmpdir("books")
        require("settings.settings"):setDownloadDir(folder)
        local prompt = DownloadPrompt.new(book, folder .. "/Dune.epub", function() end, nil, "/gone")
        assert.are.equal("/gone can't be found, so download to", prompt:folderLabel())
        prompt.filepath = helper.tmpdir("others") .. "/Dune.epub"
        assert.are.equal("Download to", prompt:folderLabel())
    end)

    it("names the book safely for the folder chosen", function()
        local folders = {}
        require("util").getSafeFilename = function(name, folder)
            table.insert(folders, folder)
            return (name:gsub(":", "_"))
        end
        book.title = "Dune: Messiah"
        local fat = helper.tmpdir("fat")
        local prompt = newPrompt()
        prompt.path_widget.callback()
        helper.state.dir_choosers[1].onConfirm(fat)

        assert.are.same({ fat }, folders)
        assert.are.equal(fat .. "/Dune_ Messiah.epub", prompt.filepath)
    end)

    -- which was only found out once the download had started, after its link had been looked up
    it("keeps the folder it was when the one chosen can't be written to", function()
        local prompt = newPrompt()
        prompt.path_widget.callback()
        helper.state.dir_choosers[1].onConfirm("/proc")

        assert.are.equal("/mnt/us/documents/Dune.epub", prompt.filepath)
        assert.matches("^Books can't be downloaded to /proc: it can't be written to", helper.lastError())
    end)

    -- which used to share a button with the folder, and be cut off by a long one
    it("shows the name the book is saved as on its own, however long the folder", function()
        local folder = "/mnt/us/documents/" .. string.rep("a folder with a long name/", 6)
        local prompt = DownloadPrompt.new(book, folder .. "Dune Messiah.epub", function() end)
        assert.are.equal("Dune Messiah.epub", prompt.filename_widget.text)
        assert.are.equal(folder:gsub("/$", ""), prompt.path_widget.text)
        -- which is cut short at its start, as its end says more
        assert.is_true(prompt.path_widget.label_widget.truncate_left)

        prompt = DownloadPrompt.new(book, "/Dune.epub", function() end)
        assert.are.equal("/", prompt.path_widget.text)
        assert.are.equal("Dune.epub", prompt.filename_widget.text)
    end)

    it("lets the download folder be changed more than once", function()
        local comics = helper.tmpdir("comics")
        local prompt = newPrompt()
        prompt.path_widget.callback()
        helper.state.dir_choosers[1].onConfirm(helper.tmpdir("books"))
        prompt.path_widget.callback()
        helper.state.dir_choosers[2].onConfirm(comics)

        assert.are.equal(comics .. "/Dune.epub", prompt.filepath)
    end)

    it("closes when tapping outside of it", function()
        local prompt = newPrompt()
        prompt:show()

        local inside = helper.stubs.geometry:new { outside = false }
        assert.is_false(prompt.outer_container:onTapOutside(nil, { pos = inside }))
        assert.is_false(helper.wasClosed(prompt.outer_container))

        local outside = helper.stubs.geometry:new { outside = true }
        assert.is_true(prompt.outer_container:onTapOutside(nil, { pos = outside }))
        assert.is_true(helper.wasClosed(prompt.outer_container))
    end)

    describe("as the screen changes size", function()
        it("is laid out in the same window, with the folder chosen", function()
            local prompt = newPrompt()
            prompt:show()
            local window = prompt.outer_container
            prompt.filepath = "/mnt/sd/books/Dune.epub"
            helper.state.screen_size = { w = 800, h = 600 }
            window:onScreenResize()

            assert.are.equal(window, prompt.outer_container)
            assert.are.equal(prompt.frame, window[1][1])
            assert.are.same({ 800, 600 }, { window[1].dimen.w, window[1].dimen.h })
            assert.are.equal("/mnt/sd/books", prompt.path_widget.text)
            assert.are.equal(1, #helper.state.shown)
        end)

        it("is no wider than the screen, leaving the cover out where there's no room for it", function()
            cacheCover()
            local prompt = newPrompt()
            helper.state.screen_size = { w = 340, h = 600 }
            prompt.outer_container:onScreenResize()
            assert.is_true(prompt.content_width < 340)
            assert.is_truthy(prompt.cover)

            helper.state.screen_size = { w = 250, h = 600 }
            prompt.outer_container:onScreenResize()
            assert.is_nil(prompt.cover)
            assert.are.equal(prompt.content_width, prompt.title.width)
        end)

        it("shows the enlarged cover again to fit it", function()
            cacheCover()
            local prompt = newPrompt()
            prompt:showFullscreenCover()
            local enlarged = prompt.fullscreen_container
            helper.state.screen_size = { w = 800, h = 600 }
            prompt.outer_container:onScreenResize()
            assert.is_true(helper.wasClosed(enlarged))
            assert.are.equal(800, prompt.fullscreen_container.dimen.w)
            assert.are.equal(prompt.fullscreen_container, helper.lastShown())
        end)
    end)

    describe("cover", function()
        it("is left out when the book doesn't have one, giving its details the whole width", function()
            local prompt = newPrompt()
            assert.is_nil(prompt.cover)
            assert.are.equal(380, prompt.title.width)

            prompt:showFullscreenCover()
            assert.is_false(prompt.fullscreen_cover_shown)
        end)

        it("is left out with covers turned off, even one that's here", function()
            require("settings.settings"):setShowBookCovers(false)
            book.image_url = "https://covers.example/dune.jpg"
            assert.is_nil(newPrompt().cover)

            cacheCover()
            local prompt = newPrompt()
            assert.is_nil(prompt.cover)
            assert.are.equal(380, prompt.title.width)
        end)

        it("is a placeholder while it downloads", function()
            book.image_url = "https://covers.example/dune.jpg"
            local prompt = newPrompt()

            assert.is_true(prompt.cover.is_cover_placeholder)
            assert.is_nil(prompt.cover_container)
            assert.are.equal(380 - 128 - 10, prompt.title.width)
        end)

        it("is shown once it has downloaded", function()
            book.image_url = "https://covers.example/dune.jpg"
            local prompt = newPrompt()
            prompt:show()

            cacheCover()
            prompt.outer_container:onKindleFetchCoversDownloaded()
            assert.are.equal(prompt.cover_container, prompt.cover)
            assert.are.equal(prompt.cover, prompt.header[1])
        end)

        it("only refreshes where the prompt is as it arrives", function()
            book.image_url = "https://covers.example/dune.jpg"
            local prompt = newPrompt()
            prompt:show()
            prompt.frame.dimen = { x = 100, y = 200, w = 400, h = 350 }
            cacheCover()
            prompt.outer_container:onKindleFetchCoversDownloaded()
            assert.are.same({ "ui", prompt.frame.dimen }, helper.state.refresh)
        end)

        -- which arrive several times a second while the search results behind it load theirs
        it("isn't redrawn when other books' covers arrive", function()
            book.image_url = "https://covers.example/dune.jpg"
            local prompt = newPrompt()
            prompt:show()
            helper.state.refreshes = {}

            fixtures.cacheCover(helper, "another-book")
            prompt.outer_container:onKindleFetchCoversDownloaded()
            assert.are.equal(0, #helper.state.refreshes)

            cacheCover()
            prompt.outer_container:onKindleFetchCoversDownloaded()
            assert.are.equal(1, #helper.state.refreshes)
            assert.are.equal(prompt.cover_container, prompt.cover)
        end)

        it("is taken away when it couldn't be downloaded", function()
            book.image_url = "https://covers.example/dune.jpg"
            local prompt = newPrompt()
            require("util.curlversion").canFetch = function()
                return true
            end
            require("util.curlutil").downloadMultiple = function()
                return nil, nil, nil, "unable to launch curl"
            end
            require("cache.covercache"):downloadMultiple({ book }, 1)

            prompt.outer_container:onKindleFetchCoversDownloaded()
            assert.is_nil(prompt.cover)
            assert.are.equal(380, prompt.title.width)
        end)

        it("is shown when it has been downloaded", function()
            cacheCover()
            local prompt = newPrompt()
            assert.are.equal(prompt.cover_container, prompt.cover)
        end)

        it("opens fullscreen when tapped, and closes when tapped again", function()
            cacheCover()
            local prompt = newPrompt()

            prompt.cover_container:onTapCover()
            assert.is_true(prompt.fullscreen_cover_shown)
            assert.are.equal(prompt.fullscreen_container, helper.lastShown())

            prompt.cover_container:onTapCover()
            assert.is_false(prompt.fullscreen_cover_shown)
            prompt:toggleFullscreenCover()
            assert.is_true(prompt.fullscreen_cover_shown)

            prompt.fullscreen_container:onTapClose()
            assert.is_false(prompt.fullscreen_cover_shown)
            assert.is_true(helper.wasClosed(prompt.fullscreen_container))

            local closed = #helper.state.closed
            prompt:closeFullscreenCover()
            assert.are.equal(closed, #helper.state.closed)
        end)

        describe("full-size", function()
            local CoverCache, runs

            -- the notices saying the full-size cover is loading that have been shown
            local function loadingNotices()
                local notices = {}
                for _, widget in ipairs(helper.state.shown) do
                    if widget.is_notification and widget.text == "Loading full-size cover..." then
                        table.insert(notices, widget)
                    end
                end
                return notices
            end

            before_each(function()
                CoverCache = require("cache.covercache")
                runs = {}
                local CurlUtil = require("util.curlutil")
                require("util.curlversion").canFetch = function()
                    return true
                end
                CurlUtil.downloadMultiple = function(urls, paths)
                    local run = {
                        urls = urls,
                        paths = paths,
                        exit_file = CurlUtil.createExitFile(),
                    }
                    table.insert(runs, run)
                    return 4000, run.exit_file, data_dir .. "/curl_config.txt"
                end
                require("util.backgroundprocess").isPidRunning = function()
                    return true
                end
                book.image_url = "https://libgen.example/fictioncovers/1000/dune_small.jpg"
                cacheCover()
            end)

            it("is only downloaded once the cover is enlarged, showing the thumbnail until then", function()
                local prompt = newPrompt()
                assert.are.equal(0, #runs)

                prompt.cover_container:onTapCover()
                assert.are.same({ "https://libgen.example/fictioncovers/1000/dune.jpg" }, runs[1].urls)
                assert.are.equal(CoverCache:get(book.id), prompt.fullscreen_file)
                -- saying so until it arrives, as the thumbnail shows until then
                local notice = loadingNotices()[1]
                assert.is_false(notice.timeout)
                assert.is_false(helper.wasClosed(notice))
            end)

            it("replaces the thumbnail once it arrives", function()
                local prompt = newPrompt()
                prompt.cover_container:onTapCover()
                local thumbnail = prompt.fullscreen_container

                fixtures.cacheCover(helper, book.id .. "_full")
                prompt.outer_container:onKindleFetchCoversDownloaded()
                assert.is_true(helper.wasClosed(thumbnail))
                assert.is_true(prompt.fullscreen_cover_shown)
                assert.are.equal(prompt.fullscreen_container, helper.lastShown())
                assert.are.equal(CoverCache:getFullSize(book), prompt.fullscreen_file)
                assert.are.equal(CoverCache:getFullSize(book), prompt.cover_container[1][1][1].file)
                assert.are.equal(1, #runs)
                -- no longer saying it's loading
                assert.is_true(helper.wasClosed(loadingNotices()[1]))

                -- and says nothing once it's there
                prompt:closeFullscreenCover()
                prompt.cover_container:onTapCover()
                assert.are.equal(1, #loadingNotices())
            end)

            it("keeps saying it's loading while other covers download", function()
                local prompt = newPrompt()
                prompt.cover_container:onTapCover()
                local thumbnail = prompt.fullscreen_container

                prompt.outer_container:onKindleFetchCoversDownloaded()
                assert.is_false(helper.wasClosed(thumbnail))
                assert.are.equal(CoverCache:get(book.id), prompt.fullscreen_file)
                assert.is_false(helper.wasClosed(loadingNotices()[1]))
            end)

            it("leaves the thumbnail showing when it couldn't be downloaded, no longer saying it's loading", function()
                local prompt = newPrompt()
                prompt.cover_container:onTapCover()

                helper.writeFile(runs[1].exit_file, "22")
                helper.tick()
                prompt.outer_container:onKindleFetchCoversDownloaded()
                assert.is_true(prompt.fullscreen_cover_shown)
                assert.are.equal(CoverCache:get(book.id), prompt.fullscreen_file)
                assert.is_true(helper.wasClosed(loadingNotices()[1]))
            end)

            -- which said it was loading for good, as nothing would say it had stopped
            it("doesn't say it's loading when it couldn't even be started", function()
                require("util.curlutil").downloadMultiple = function()
                    return nil, nil, nil, "could not start curl"
                end
                local prompt = newPrompt()
                prompt.cover_container:onTapCover()
                assert.is_true(prompt.fullscreen_cover_shown)
                assert.are.same({}, loadingNotices())
            end)

            it("stops saying it's loading when the cover is closed", function()
                local prompt = newPrompt()
                prompt.cover_container:onTapCover()
                prompt:closeFullscreenCover()
                assert.is_true(helper.wasClosed(loadingNotices()[1]))
            end)
        end)

        it("closes along with the prompt", function()
            cacheCover()
            local prompt = newPrompt()
            prompt:toggleFullscreenCover()

            prompt:close()
            assert.is_true(helper.wasClosed(prompt.fullscreen_container))
            assert.is_true(helper.wasClosed(prompt.outer_container))
        end)
    end)
end)
