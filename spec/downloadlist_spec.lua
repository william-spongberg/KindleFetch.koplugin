local helper = require("helper")

describe("DownloadList", function()
    local DownloadList, active, finished, shown, read, failed, dialog

    before_each(function()
        helper.reset()
        active, finished, shown, read, failed = {}, {}, {}, {}, {}
        helper.stub("api.downloader", {
            getActiveDownloads = function()
                return active
            end,
            getFinishedDownloads = function()
                return finished
            end,
            showDownload = function(_, id)
                for _, book in ipairs(active) do
                    if book.id == id then
                        table.insert(shown, id)
                        return true
                    end
                end
                return false
            end,
        })
        DownloadList = require("ui.downloadlist")
    end)

    after_each(helper.cleanup)

    local function downloading(title, status_text)
        local book = { id = title:lower(), title = title, widget = { status_text = status_text } }
        table.insert(active, book)
        return book
    end

    -- have a book finish downloading, or without a folder, be cancelled
    local function over(title, folder)
        for i, book in ipairs(active) do
            if book.title == title then
                table.remove(active, i)
            end
        end
        if folder then
            table.insert(finished, 1, { id = title:lower(), title = title, filepath = folder .. title .. ".epub" })
        end
    end

    local function open()
        DownloadList.show(function(title, filepath)
            table.insert(read, { title, filepath })
        end, function(book, err)
            table.insert(failed, { book, err })
        end)
        dialog = helper.lastShown()
        helper.state.refreshes = {}
    end

    local function listed()
        local texts = {}
        for _, row in ipairs(dialog.buttons) do
            -- (whose dot is kept on the same line as what's after it)
            table.insert(texts, (row[1].text:gsub("\u{00A0}", " ")))
        end
        return texts
    end

    it("lists what's downloading, then what has downloaded", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        over("Dune", "/books/")
        open()
        assert.are.equal("Downloads", dialog.title)
        assert.are.same({ "Emma · 45%", "Dune · Downloaded" }, listed())
    end)

    -- as KOReader marks what it hasn't translated, in Arabic and such
    it("says only how far along a book is where that's kept left to right", function()
        downloading("Emma", "\u{2066}76% · 452 / 589 kB\u{2069}")
        open()
        assert.are.same({ "Emma · 76%" }, listed())
    end)

    -- it stayed as it was when it opened, however long it was open
    it("keeps up with how far along each book is", function()
        local emma, dune = downloading("Emma", "Finding a download link..."), downloading("Dune", "2.0 MB")
        open()
        assert.are.same({ "Emma · Finding a download link...", "Dune · 2.0 MB" }, listed())

        emma.widget.status_text = "9% · 0.1 / 1.1 MB"
        helper.tick()
        assert.are.same({ "Emma · 9%", "Dune · 2.0 MB" }, listed())

        emma.widget.status_text, dune.widget.status_text = "10% · 0.1 / 1.1 MB", "2.1 MB"
        helper.tick()
        assert.are.same({ "Emma · 10%", "Dune · 2.1 MB" }, listed())
        assert.is_false(helper.wasClosed(dialog))
    end)

    it("only redraws where it is, and only once something has changed", function()
        local emma = downloading("Emma", "45% · 0.5 / 1.1 MB")
        open()
        helper.tick()
        emma.widget.status_text = "45% · 0.6 / 1.1 MB"
        helper.tick()
        assert.are.same({}, helper.state.refreshes)

        emma.widget.status_text = "46% · 0.6 / 1.1 MB"
        helper.tick()
        assert.are.same({ { "ui", dialog.movable.dimen } }, helper.state.refreshes)
    end)

    -- which still gave how far it had got, as if it was downloading
    it("says what a download that isn't getting further is waiting for", function()
        local emma = downloading("Emma", "45% · 0.5 / 1.1 MB")
        open()
        for _, status_text in ipairs({ "Waiting for Wi-Fi...", "Stalled at 45%, retrying..." }) do
            emma.widget.status_text = status_text
            helper.tick()
            assert.are.same({ "Emma · " .. status_text }, listed())
        end
    end)

    it("only says which mirror is being tried, not how the last one went", function()
        downloading("Emma", "libgen.bz: request timed out\nTrying libgen.li (mirror 2 of 3)...")
        open()
        assert.are.same({ "Emma · Trying libgen.li (mirror 2 of 3)..." }, listed())
    end)

    it("shortens a long title, so there's always room for how far along it is", function()
        downloading(("Volume "):rep(20), "45% · 0.5 / 1.1 MB")
        open()
        assert.are.equal(("Volume "):rep(12) .. "Vo… · 45%", listed()[1])

        active[1].widget.status_text = "The connection dropped, trying again..."
        helper.tick()
        assert.are.equal(("Volume "):rep(7) .. "V… · The connection dropped, trying again...", listed()[1])
    end)

    it("keeps each book where it is once it has downloaded, to read it", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        downloading("Persuasion", "99% · 1.0 / 1.1 MB")
        over("Dune", "/books/")
        open()
        local rows = dialog.buttons
        over("Emma", "/books/")
        helper.tick()
        assert.are.same({ "Emma · Downloaded", "Persuasion · 99%", "Dune · Downloaded" }, listed())
        assert.are.equal(rows, dialog.buttons)

        dialog.buttons[1][1].callback()
        assert.is_true(helper.wasClosed(dialog))
        assert.are.same({ { "Emma", "/books/Emma.epub" } }, read)
        assert.are.same({}, shown)
    end)

    it("shows the progress of a book that's downloading when it's chosen", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        downloading("Dune", "5% · 0.1 / 1.1 MB")
        open()
        dialog.buttons[2][1].callback()
        assert.is_true(helper.wasClosed(dialog))
        assert.are.same({ "dune" }, shown)
        assert.are.same({}, read)
    end)

    it("offers to read a book that has downloaded in the moment before it was chosen", function()
        downloading("Emma", "99% · 1.0 / 1.1 MB")
        downloading("Dune", "5% · 0.1 / 1.1 MB")
        open()
        over("Emma", "/books/")
        dialog.buttons[1][1].callback()
        assert.are.same({ { "Emma", "/books/Emma.epub" } }, read)
    end)

    -- e.g. each volume of a set, looked up while the download was hidden
    it("says that which of several books in one to download is still to be chosen", function()
        table.insert(
            finished,
            { id = "emma", title = "Emma", failed = true, err = require("util.errors").SEVERAL_BOOKS, book = "emma" }
        )
        open()
        assert.are.same({ "Emma · Choose which" }, listed())
    end)

    it("keeps a book that failed, to say why and try it again", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        downloading("Dune", "5% · 0.1 / 1.1 MB")
        open()
        local emma = active[1]
        over("Emma")
        table.insert(finished, { id = "emma", title = "Emma", failed = true, err = "request timed out", book = emma })
        helper.tick()
        assert.are.same({ "Emma · Failed", "Dune · 5%" }, listed())

        dialog.buttons[1][1].callback()
        assert.is_true(helper.wasClosed(dialog))
        assert.are.same({ { emma, "request timed out" } }, failed)
        assert.are.same({}, read)
    end)

    it("doesn't offer anything where a book was cancelled in the moment before it was chosen", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        downloading("Dune", "5% · 0.1 / 1.1 MB")
        open()
        over("Emma")
        dialog.buttons[1][1].callback()
        assert.are.same({ {}, {}, {} }, { shown, read, failed })
    end)

    it("leaves out a book that was cancelled, and lists one that started since", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        downloading("Dune", "5% · 0.1 / 1.1 MB")
        open()
        over("Emma")
        helper.tick()
        assert.are.same({ "Dune · 5%" }, listed())

        downloading("Emma", "Waiting for Wi-Fi...")
        helper.tick()
        assert.are.same({ "Dune · 5%", "Emma · Waiting for Wi-Fi..." }, listed())
        dialog.buttons[2][1].callback()
        assert.are.same({ "emma" }, shown)
    end)

    -- with a Kindle's or a computer's keys, on KOReader before v2024.11 in the dialog's table of buttons
    it("keeps keys on the same book, and showing so, as the others come and go", function()
        for _, holder in ipairs({ "dialog", "table" }) do
            for _, name in ipairs({ "Emma", "Dune", "Persuasion" }) do
                downloading(name, "5% · 0.1 / 1.1 MB")
            end
            open()
            local focus = holder == "dialog" and dialog or dialog.buttontable
            focus.selected = { x = 1, y = 2 }
            dialog:getButtonById("book2").frame = { invert = true }
            local getButtonById = dialog.getButtonById
            dialog.getButtonById = function(self, id)
                local found = getButtonById(self, id)
                found.frame = found.frame or {}
                return found
            end
            over("Emma")
            helper.tick()
            assert.are.same({ x = 1, y = 1 }, dialog.selected or dialog.buttontable.selected, holder)
            assert.is_true(dialog:getButtonById("book1").frame.invert, holder)
            assert.is_nil(dialog:getButtonById("book2").frame.invert, holder)

            -- the book it was on goes
            over("Dune")
            helper.tick()
            assert.are.same({ x = 1, y = 1 }, dialog.selected or dialog.buttontable.selected, holder)
            over("Persuasion")
            helper.tick()
        end
    end)

    it("lists a book downloaded again to the same place once", function()
        over("Dune", "/books/")
        downloading("Dune", "99% · 1.0 / 1.1 MB")
        open()
        assert.are.same({ "Dune · 99%", "Dune · Downloaded" }, listed())
        finished = {}
        over("Dune", "/books/")
        helper.tick()
        assert.are.same({ "Dune · Downloaded" }, listed())
    end)

    -- as only the last few that finished are remembered
    it("keeps those that have downloaded for as long as it's open", function()
        over("Dune", "/books/")
        downloading("Emma", "99% · 1.0 / 1.1 MB")
        open()
        finished = {}
        over("Emma", "/books/")
        helper.tick()
        assert.are.same({ "Emma · Downloaded", "Dune · Downloaded" }, listed())
    end)

    -- which stayed where it was, with its last rows off the screen
    it("is laid out again when the screen turns", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        open()
        local inits, init = 0, dialog.init
        dialog.init = function(...)
            inits = inits + 1
            return init(...)
        end
        dialog:onScreenResize()
        assert.are.equal(1, inits)
        assert.are.same({ "Emma · 45%" }, listed())
    end)

    -- which was pushed off the end of its row, as a long word goes on to the next line whole
    it("has room for how far along a book is after a very long word", function()
        downloading("Harry und die Kunst, ein " .. ("Donau"):rep(9) .. " zu sein, erzählt für Kinder und alle", "5%")
        downloading(("红楼梦"):rep(12), "5%")
        open()
        assert.are.equal("Harry und die Kunst, ein " .. ("Donau"):rep(6) .. "Do… · 5%", listed()[1])
        assert.are.equal(("红楼梦"):rep(12) .. " · 5%", listed()[2])
    end)

    -- which looked the same
    it("says which file type each of two with the same title is", function()
        over("Emma", "/books/")
        over("Dracula", "/books/")
        downloading("Dracula", "5%").filepath = "/books/Dracula.pdf"
        table.insert(finished, { id = "x", title = "Dracula", failed = true, book = { file_type = "mobi" } })
        open()
        assert.are.same({
            "Dracula · PDF · 5%",
            "Dracula · EPUB · Downloaded",
            "Emma · Downloaded",
            "Dracula · MOBI · Failed",
        }, listed())
    end)

    it("says whether it's open", function()
        assert.is_false(DownloadList.isOpen())
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        open()
        assert.is_true(DownloadList.isOpen())
        helper.stubs.uimanager:close(dialog)
        assert.is_false(DownloadList.isOpen())
    end)

    it("closes once there's nothing left to list", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        open()
        over("Emma")
        helper.tick()
        assert.is_true(helper.wasClosed(dialog))
        helper.runScheduled()
    end)

    it("stops keeping up once it's closed", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        open()
        helper.stubs.uimanager:close(dialog)
        helper.runScheduled()
        assert.are.same({}, helper.state.refreshes)
    end)

    it("ignores a second tap on what closes it", function()
        downloading("Emma", "45% · 0.5 / 1.1 MB")
        open()
        helper.tap(dialog, dialog.buttons[1][1].callback)
        assert.are.equal(0.3, helper.state.input_inhibited)
    end)
end)
