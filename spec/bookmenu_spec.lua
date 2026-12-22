local helper = require("helper")
local fixtures = require("fixtures")

describe("BookMenu", function()
    local data_dir, selected, BookMenu, CoverCache

    local function book(n, overrides)
        local b = {
            id = "book-" .. n,
            display_title = "Book " .. n,
            authors = "Author " .. n,
            year = "1990",
            language = "English [en]",
            book_type = "Book (fiction)",
            file_type = "epub",
            file_size = "1.2MB",
            image_url = "https://covers.example/" .. n .. ".jpg",
        }
        for k, v in pairs(overrides or {}) do
            b[k] = v
        end
        return b
    end

    -- the parts of a laid out Menu that BookMenu relies on
    local function newMenu(count)
        local Widget = helper.widgetClass()
        local items = {}
        for n = 1, count do
            table.insert(items, {
                book = book(n),
                callback = function()
                    table.insert(selected, n)
                end,
            })
        end
        table.insert(items, {
            text = "Load more",
            callback = function()
                table.insert(selected, "more")
            end,
        })

        local menu = BookMenu:new {
            item_table = items,
            available_height = 520, -- room for 5 rows of 100px, with a little over
            page = 1,
            dimen = helper.stubs.geometry:new { w = 600, h = 800 },
            inner_dimen = helper.stubs.geometry:new { w = 580, h = 780 },
            item_group = Widget:new {},
            page_info = Widget:new {},
            return_button = Widget:new {},
            content_group = Widget:new {},
            _recalculateDimen = function() end,
            mergeTitleBarIntoLayout = function() end,
            updatePageInfo = function(self, select_number)
                self.select_number = select_number
            end,
        }
        menu:setupItemHeights()
        return menu
    end

    -- what's in a book's row: its cover, where it has one, then its title, authors and details, with spaces before each
    local function rowOf(menu, b, height)
        return menu:createBookItemWidget(b, height or 100)[1][1]
    end

    local function cacheCover(id)
        fixtures.cacheCover(helper, id)
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        selected = {}
        -- covers are downloaded with curl, which is stood in for where they are
        require("util.curlversion").canFetch = function()
            return true
        end
        CoverCache = require("cache.covercache")
        BookMenu = require("ui.bookmenu")
    end)

    after_each(helper.cleanup)

    describe("pages", function()
        it("fit as many books as the screen allows", function()
            local menu = newMenu(11)
            assert.are.equal(5, menu:getRowsPerPage())
            assert.are.same({ { 1, 2, 3, 4, 5 }, { 6, 7, 8, 9, 10 }, { 11, 12 } }, menu.page_items)
        end)

        -- which left a blank strip beneath them, and cut the bottom of each off
        it("share out the height between the rows, with covers that fit in theirs", function()
            local menu = newMenu(2)
            for _, item in ipairs(menu.item_table) do
                assert.are.equal(104, item.height)
            end
            cacheCover("book-1")
            assert.are.equal(100, rowOf(menu, book(1), 104)[2][1].height)
        end)

        it("are empty without any items", function()
            local menu = newMenu(0)
            menu.item_table = {}
            menu:setupItemHeights()
            assert.are.same({ {} }, menu.page_items)
        end)

        it("load covers when turned to", function()
            local menu = newMenu(2)
            local pages = {}
            menu.onPageChange = function(page)
                table.insert(pages, page)
            end

            assert.is_true(menu:onGotoPage(2))
            assert.are.equal(2, menu.page)
            assert.are.same({ 2 }, pages)
        end)

        it("can be turned without a page change callback", function()
            local menu = newMenu(2)
            assert.is_true(menu:onGotoPage(2))
        end)
    end)

    describe("updateItems", function()
        it("shows the books on the current page", function()
            local menu = newMenu(11)
            menu.page = 3
            menu:updateItems()

            assert.are.equal(2, #menu.item_group)
            assert.are.equal("book-11", menu.item_group[1].entry.book.id)
            assert.are.equal("Load more", menu.item_group[2].entry.text)
            assert.are.equal(2, #menu.layout)
            assert.are.equal("ui", helper.state.refresh[1])
            assert.are.same({ 600, 800 }, { helper.state.refresh[2].w, helper.state.refresh[2].h })
        end)

        it("selects the current item", function()
            local menu = newMenu(11)
            menu.page = 2
            menu.itemnumber = 7
            menu:updateItems()
            assert.are.equal(2, menu.select_number)
        end)

        -- which KOReader moves the end of to its start in Hebrew, as for "Proof: 100%"
        it(
            "shows the title, authors and details in their own direction, whichever KOReader's language is read in",
            function()
                helper.state.marks_direction = true
                local menu = newMenu(1)
                menu:updateItems()
                local content = menu.item_group[1][1][1][1]
                content = content[#content]
                assert.are.equal("<Book 1>", content[1].text)
                assert.matches("^<.+>$", content[3].text)
                assert.matches("^<.+>$", content[5].text)
            end
        )

        it("does nothing for pages that do not exist", function()
            local menu = newMenu(2)
            menu.page = 5
            menu:updateItems()
            assert.are.equal(0, #menu.item_group)
        end)
    end)

    describe("book items", function()
        local function details(widget)
            local content = widget[1][1][#widget[1][1]]
            return content[1].text, content[3].text, content[5].text
        end

        it("show the title, authors and details", function()
            local menu = newMenu(1)
            local title, authors, info = details(menu:createBookItemWidget(book(1), 100))

            assert.are.equal("Book 1", title)
            assert.are.equal("Author 1", authors)
            assert.are.equal("1990 · English [en] · Book (fiction) · epub · 1.2MB", info)
        end)

        -- cutting them off after 50 bytes split letters in other alphabets, and didn't fit every screen
        it("shorten the title and authors to the room there is beside the cover", function()
            local menu = newMenu(1)
            local long = book(1, {
                display_title = string.rep("Мастер и Маргарита ", 10),
                authors = string.rep("Булгаков, Михаил; ", 10),
            })

            -- 580px wide, less the padding around the book and beside the cover, and the cover (or its placeholder)
            local content = rowOf(menu, long)
            content = content[#content]
            assert.are.equal(string.rep("Мастер и Маргарита ", 10), content[1].text)
            assert.are.equal(496, content[1].max_width)
            assert.are.equal(496, content[3].max_width)
            -- and the details wrap in that room, rather than running off the edge of the screen
            assert.are.equal(496, content[5].width)
            -- each line is only as wide as its text, so they'd be centred otherwise
            assert.are.equal("left", content.align)

            -- with more room when the book has no cover
            long.image_url = nil
            content = rowOf(menu, long)
            content = content[#content]
            assert.are.equal(560, content[1].max_width)
            assert.are.equal(560, content[3].max_width)
            assert.are.equal(560, content[5].width)
        end)

        -- gray text is hard to read on e-ink screens (#3)
        it("show authors and details in black", function()
            local menu = newMenu(1)
            local content = rowOf(menu, book(1))
            content = content[#content]

            assert.are.equal("black", content[3].fgcolor)
            assert.are.equal("black", content[5].fgcolor)
        end)

        -- in bold, after the rest
        it("say when the book has been downloaded already", function()
            local menu = newMenu(2)
            menu.is_downloaded = function(b)
                return b.id == "book-1"
            end
            local _, _, info = details(menu:createBookItemWidget(book(1), 100))
            assert.are.equal(
                "\u{FFF1}1990 · English [en] · Book (fiction) · epub · 1.2MB · \u{FFF2}Downloaded\u{FFF3}",
                info
            )
            _, _, info = details(menu:createBookItemWidget(book(2), 100))
            assert.are.equal("1990 · English [en] · Book (fiction) · epub · 1.2MB", info)
        end)

        -- where books from several sites are shown
        it("say which site the book was found on, where asked to", function()
            local menu = newMenu(1)
            menu.source_name = function()
                return "Internet Archive"
            end
            local _, _, info = details(menu:createBookItemWidget(book(1), 100))
            assert.are.equal("1990 · English [en] · Book (fiction) · epub · 1.2MB · Internet Archive", info)
        end)

        it("leave out missing details", function()
            local menu = newMenu(1)
            local b = book(1, { year = "" })
            b.file_size = nil
            local _, _, info = details(menu:createBookItemWidget(b, 100))
            assert.are.equal("English [en] · Book (fiction) · epub", info)
        end)

        it("show a placeholder while the cover downloads", function()
            local menu = newMenu(1)
            local item = rowOf(menu, book(1))

            assert.are.equal(4, #item)
            assert.is_true(item[2][1].is_cover_placeholder)
        end)

        it("show the cover once it has been downloaded", function()
            local menu = newMenu(1)
            cacheCover("book-1")
            local item = rowOf(menu, book(1))

            assert.are.equal(4, #item)
            assert.are.equal(CoverCache:getPath("book-1"), item[2][1].file)
        end)

        it("leave the cover out when the book doesn't have one", function()
            local menu = newMenu(1)
            local b = book(1)
            b.image_url = nil

            assert.are.equal(2, #rowOf(menu, b))
        end)

        it("leave the cover out when it couldn't be downloaded", function()
            local menu = newMenu(1)
            require("util.curlutil").downloadMultiple = function()
                return nil, nil, nil, "unable to launch curl"
            end
            CoverCache:downloadMultiple({ book(1) }, 6)

            assert.are.equal(2, #rowOf(menu, book(1)))
        end)

        it("leave out placeholders when covers are turned off", function()
            local menu = newMenu(1)
            require("settings.settings"):setShowBookCovers(false)

            assert.are.equal(2, #rowOf(menu, book(1)))
        end)

        it("leave out covers already downloaded when covers are turned off", function()
            local menu = newMenu(1)
            cacheCover("book-1")
            require("settings.settings"):setShowBookCovers(false)

            assert.are.equal(2, #rowOf(menu, book(1)))
        end)
    end)

    describe("selecting", function()
        it("runs the item's callback", function()
            local menu = newMenu(2)
            menu:onMenuSelect(menu.item_table[2])
            menu:onMenuSelect(menu.item_table[3])
            assert.are.same({ 2, "more" }, selected)
        end)

        it("ignores items without a callback", function()
            assert.is_true(newMenu(0):onMenuSelect({ text = "nothing" }))
        end)

        it("happens when an item is tapped", function()
            local menu = newMenu(1)
            menu:updateItems()
            local item = menu.item_group[1]
            item[1].dimen = helper.stubs.geometry:new { x = 0, y = 0, w = 580, h = 100 }

            assert.is_true(item:onTapSelect())
            assert.are.same({ 1 }, selected)

            helper.state.reader_settings.flash_ui = false
            item:onTapSelect()
            assert.are.same({ 1, 1 }, selected)
        end)

        it("ignores taps before the item has been drawn", function()
            local menu = newMenu(1)
            menu:updateItems()
            assert.is_nil(menu.item_group[1]:onTapSelect())
            assert.are.same({}, selected)
        end)
    end)

    -- older versions of KOReader's menu lack what laying the books out builds on
    it("says whether KOReader's menu can lay the books out", function()
        local Menu = require("ui/widget/menu")
        Menu.setupItemHeights = function() end
        Menu._recalculateDimen = function() end
        Menu.updatePageInfo = function() end
        Menu.mergeTitleBarIntoLayout = function() end
        assert.is_true(BookMenu.isSupported())
        Menu.setupItemHeights = nil
        assert.is_false(BookMenu.isSupported())
    end)

    describe("redrawing as covers arrive", function()
        -- covers arrive several times a page, and each redraw refreshes the screen
        it("doesn't redraw the page until one of its own covers has downloaded, or been given up on", function()
            local menu = newMenu(11)
            menu:updateItems()
            helper.state.refreshes = {}

            cacheCover("book-6")
            menu:onKindleFetchCoversDownloaded()
            assert.are.equal(0, #helper.state.refreshes)

            cacheCover("book-2")
            menu:onKindleFetchCoversDownloaded()
            assert.are.equal(1, #helper.state.refreshes)

            -- its placeholder is taken away
            require("util.curlutil").downloadMultiple = function()
                return nil, nil, nil, "unable to launch curl"
            end
            CoverCache:downloadMultiple({ menu.item_table[3].book }, 1)
            menu:onKindleFetchCoversDownloaded()
            assert.are.equal(2, #helper.state.refreshes)
        end)

        -- which wasn't shown, so what the arrow keys were on couldn't be told
        it("keeps the border around the row the arrow keys are on", function()
            local menu = newMenu(11)
            menu:updateItems()
            local row = menu.item_group[2]
            row:onFocus()
            assert.is_true(row[1].inner_bordersize > 0)

            cacheCover("book-2")
            menu:onKindleFetchCoversDownloaded()
            assert.is_true(row[1].inner_bordersize > 0)

            row:onUnfocus()
            assert.are.equal(0, row[1].inner_bordersize)
        end)

        -- KOReader doesn't catch errors in it, and covers arrive several times a page
        it("only logs what goes wrong redrawing", function()
            local menu = newMenu(11)
            menu:updateItems()
            cacheCover("book-2")
            menu.createBookItemWidget = function()
                error("unexpected")
            end

            assert.is_nil(menu:onKindleFetchCoversDownloaded())
            assert.is_truthy(helper.logged("err", "^showing the covers that arrived went wrong:.*unexpected"))
            assert.is_nil(helper.lastError())
        end)
    end)

    describe("loadCoversForPage", function()
        local requested

        before_each(function()
            requested = nil
            CoverCache.downloadMultiple = function(_, books, parallel_jobs, on_done)
                requested = {
                    parallel_jobs = parallel_jobs,
                    on_done = on_done,
                }
                for _, b in ipairs(books) do
                    table.insert(requested, b.id)
                end
                return true
            end
        end)

        it("downloads the covers missing from that page in the background", function()
            local menu = newMenu(11)
            cacheCover("book-7")
            menu.item_table[8].book.image_url = nil

            menu.page = 2
            menu:loadCoversForPage(2)
            assert.are.same({ "book-6", "book-9", "book-10" }, { requested[1], requested[2], requested[3] })
            assert.are.equal(3, #requested)
            assert.are.equal(5, requested.parallel_jobs)
            -- the menu isn't redrawn until they have downloaded
            assert.are.equal(0, #menu.item_group)
        end)

        describe("once that page's covers have downloaded", function()
            local menu

            before_each(function()
                menu = newMenu(11)
                menu.page = 2
                menu:loadCoversForPage(2)
            end)

            -- so they're there by the time it's turned to
            it("downloads the next page's covers", function()
                requested.on_done(5)

                assert.are.same({ "book-11" }, { requested[1], requested[2] })
                assert.are.equal(5, requested.parallel_jobs)
                -- and stops there, rather than going on through every page
                assert.is_nil(requested.on_done)
            end)

            it("leaves the next page's covers when another page has been turned to, which gets its own", function()
                local first = requested
                menu.page = 1
                first.on_done(5)

                assert.are.equal(first, requested)
            end)

            it("leaves the next page's covers when the books have been closed", function()
                local first = requested
                menu:onCloseWidget()
                first.on_done(5)

                assert.are.equal(first, requested)
                assert.is_true(menu.close_widget_handled)
            end)
        end)

        it("goes straight on to the next page's covers when that page has all of its own", function()
            local menu = newMenu(11)
            for n = 1, 5 do
                cacheCover("book-" .. n)
            end

            menu:loadCoversForPage(1)
            assert.are.same({ "book-6", "book-7", "book-8", "book-9", "book-10" }, {
                requested[1],
                requested[2],
                requested[3],
                requested[4],
                requested[5],
            })
            assert.is_nil(requested.on_done)
        end)

        it("goes on to the next page's covers when that page's are downloading already", function()
            local menu = newMenu(11)
            local requests = {}
            CoverCache.downloadMultiple = function(_, books)
                table.insert(requests, books[1].id)
                return false
            end

            menu:loadCoversForPage(1)
            assert.are.same({ "book-1", "book-6" }, requests)
        end)

        -- covers another search started downloading still show up once they download
        it("redraws only the rows whose covers have downloaded", function()
            local menu = newMenu(11)
            menu.page = 3
            menu:updateItems()
            helper.state.refreshes = {}
            cacheCover("book-11")
            menu:onKindleFetchCoversDownloaded()

            assert.are.equal(2, #menu.item_group)
            assert.are.equal("book-11", menu.item_group[1].entry.book.id)
            -- once, and without the flash of a full refresh
            assert.are.equal(1, #helper.state.refreshes)
            assert.are.equal("ui", helper.state.refreshes[1][1])
            assert.are.equal(menu.item_group[1].dimen, helper.state.refreshes[1][2])
            assert.are.equal(CoverCache:getPath("book-11"), menu.item_group[1][1][1][1][2][1].file)

            -- and not again, once they're all there
            menu:onKindleFetchCoversDownloaded()
            assert.are.equal(1, #helper.state.refreshes)
        end)

        -- such as the next page's, which are downloaded ahead of it being turned to
        it("doesn't redraw the page when the covers that downloaded are all for another one", function()
            local menu = newMenu(11)
            for n = 1, 5 do
                cacheCover("book-" .. n)
            end
            menu:updateItems()
            helper.state.refreshes = {}

            menu:onKindleFetchCoversDownloaded()
            assert.are.equal(0, #helper.state.refreshes)
        end)

        it("does nothing when every cover is there", function()
            local menu = newMenu(1)
            cacheCover("book-1")
            CoverCache.downloadMultiple = function()
                error("should not download")
            end

            menu:loadCoversForPage(1)
            assert.are.equal(0, #menu.item_group)
        end)
    end)
end)
