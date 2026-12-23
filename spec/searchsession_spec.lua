local helper = require("helper")

describe("SearchSession", function()
    local SearchSession, data_dir

    local function book(id, title, source)
        return {
            id = id,
            title = title,
            display_title = title,
            authors = "Frank Herbert",
            file_type = "epub",
            source = source,
        }
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        SearchSession = require("api.searchsession")
    end)

    after_each(helper.cleanup)

    it("keeps the books found, saying when they're the first", function()
        local session = SearchSession.new("dune", { "libgen" })
        assert.is_nil(session.books)
        assert.is_true(session:addBooks({ book("1", "Dune", "libgen") }))
        assert.is_false(session:addBooks({ book("2", "Dune Messiah", "libgen") }))
        assert.are.same({ "Dune", "Dune Messiah" }, { session.books[1].title, session.books[2].title })
    end)

    -- whose books wouldn't be shown anyway
    it("loads more from the sites with more, but not those whose books are hidden", function()
        local session = SearchSession.new("dune", { "libgen", "archive" })
        assert.is_false(session:hasMore())
        session.next_pages = { libgen = 2, archive = 3 }
        assert.are.same({ libgen = 2, archive = 3 }, session:pagesToLoad())

        session.hidden.site = { archive = true }
        assert.are.same({ libgen = 2 }, session:pagesToLoad())
        session.hidden.site = { archive = true, libgen = true }
        assert.is_false(session:hasMore())
    end)

    it("names each book's site where several were searched", function()
        assert.are.equal(
            "Dune · Frank Herbert · EPUB",
            SearchSession.new("dune", { "libgen" }):bookItemText(book("1", "Dune", "libgen"))
        )
        assert.are.equal(
            "Dune · Frank Herbert · EPUB · Library Genesis",
            SearchSession.new("dune", { "libgen", "archive" }):bookItemText(book("1", "Dune", "libgen"))
        )
    end)

    it("shows only the books with the text looked for, whatever its capitals, until all are shown again", function()
        local session = SearchSession.new("dune", { "libgen" })
        session:addBooks({ book("1", "Dune", "libgen"), book("2", "Dune Messiah", "libgen") })
        assert.is_false(session:isFiltering())

        session.filter = "MESSIAH"
        assert.is_true(session:isFiltering())
        assert.is_false(session:isShown(session.books[1]))
        assert.is_true(session:isShown(session.books[2]))
        assert.are.equal(1, session:countShown())
        assert.are.equal(1, session:countShown(2))

        session:showAll()
        assert.is_false(session:isFiltering())
        assert.are.equal(2, session:countShown())
    end)

    -- which it said weren't there while they were on the screen
    it("shows the books with each word looked for, in any order, and with or without its accents", function()
        local session = SearchSession.new("bronte", { "libgen" })
        local wuthering_heights = book("1", "Wuthering Heights", "libgen")
        wuthering_heights.authors, wuthering_heights.file_type = "Emily Brontë", "epub"
        session:addBooks({ wuthering_heights })
        for text, shown in pairs({
            ["emily bronte"] = 1,
            ["Brontë wuthering"] = 1,
            ["heights epub"] = 1,
            ["charlotte bronte"] = 0,
        }) do
            session.filter = text
            assert.are.equal(shown, session:countShown())
        end
    end)

    it("can leave out a filter, to count what there'd be without it", function()
        local BookFilter = require("ui.bookfilter")
        local session = SearchSession.new("dune", { "libgen" })
        local dune = book("1", "Dune", "libgen")
        session.hidden.file_type = { epub = true }
        assert.is_false(session:isShown(dune))
        for _, filter in ipairs(BookFilter.FILTERS) do
            assert.are.equal(filter.id == "file_type", session:isShown(dune, filter))
        end
        session.filter = "emma"
        assert.is_false(session:isShown(dune, BookFilter.FILTERS[3]))
    end)

    -- as naming it reads the file systems mounted
    it("remembers whether each book is downloaded until told to look again", function()
        local settings = require("settings.settings")
        settings:setDownloadDir(data_dir)
        local session = SearchSession.new("dune", { "libgen" })
        local dune = book("1", "Dune", "libgen")
        assert.is_false(session:isDownloaded(dune))

        helper.writeFile(data_dir .. "/Dune.epub", "PK")
        assert.is_false(session:isDownloaded(dune))
        session:forgetDownloaded()
        assert.is_true(session:isDownloaded(dune))
    end)

    -- as its prompt can be told to
    it("has a book downloaded to another folder as downloaded, while it's still there", function()
        require("settings.settings"):setDownloadDir(data_dir)
        local session = SearchSession.new("dune", { "libgen" })
        local dune = book("1", "Dune", "libgen")
        local path = helper.tmpdir("novels") .. "/Dune.epub"
        helper.writeFile(path, "PK")
        require("api.downloader"):addFinished(dune, path)
        assert.is_true(session:isDownloaded(dune))

        os.remove(path)
        session:forgetDownloaded()
        assert.is_false(session:isDownloaded(dune))
    end)
end)
