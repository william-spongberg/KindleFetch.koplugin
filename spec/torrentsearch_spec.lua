local helper = require("helper")
local fixtures = require("fixtures")

-- a torrent seeded from the user's own computer, its files searched as books on the device
describe("TorrentSearch", function()
    local Settings, TorrentFiles, TorrentSearch, site

    -- the torrent fixture name as a library's site, kept as Libraries keeps it
    local function library(name)
        local info_hash = fixtures.TORRENTS[name]
        assert(TorrentFiles.save(info_hash, fixtures.torrent(name)))
        return TorrentSearch.new("library_t1", {
            id = "t1",
            name = "Home Books",
            kind = "torrent",
            info_hash = info_hash,
            peers = { "192.168.1.10:6881" },
        })
    end

    -- the titles of the books found
    local function titles(books)
        local found = {}
        for __, book in ipairs(books) do
            table.insert(found, book.display_title)
        end
        return found
    end

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.run("mkdir -p " .. helper.quote(helper.state.data_dir .. "/settings"))
        helper.state.fs["/mnt/us/documents"] = false
        Settings = require("settings.settings")
        TorrentFiles = require("util.torrentfiles")
        TorrentSearch = require("api.torrentsearch")
        site = library("calibre")
    end)

    after_each(helper.cleanup)

    it("finds the books whose title, author or path has each word, ignoring capitals", function()
        local books = site:search("AUSTEN pride", 1)
        assert.are.same({ "Pride and Prejudice" }, titles(books))
        local pride = books[1]
        assert.are.equal("Jane Austen", pride.authors)
        assert.are.equal("epub", pride.file_type)
        assert.are.equal(50000, pride.bytes)
        assert.are.equal("49 kB", pride.file_size)
        assert.are.equal("library_t1", pride.source)
        -- by the torrent and the file's place in it, as its download is followed by
        assert.are.equal(fixtures.TORRENTS.calibre .. "_4", pride.id)
        assert.are.equal(4, pride.file_index)

        assert.are.same({ "Emma", "Pride and Prejudice" }, titles(site:search("jane", 1)))
        -- by the folders it's in, too
        assert.are.same({ "Dracula" }, titles(site:search("loose", 1)))
        assert.are.same({}, titles(site:search("persuasion", 1)))
    end)

    it("takes the title and author from Calibre's folders, or else the file's name", function()
        assert.are.same({ "Dune", "Frank Herbert" }, {
            TorrentSearch.describe({ "Frank Herbert", "Dune (12)", "Dune - Frank Herbert.epub" }),
        })
        assert.are.same({ "Dracula" }, { TorrentSearch.describe({ "Loose Books", "Dracula.epub" }) })
        assert.are.same({ "Dracula" }, { TorrentSearch.describe({ "Dracula.epub" }) })
        assert.are.same({ "README" }, { TorrentSearch.describe({ "README" }) })
        -- with an unknown author where it doesn't say
        local dracula = site:search("dracula", 1)[1]
        assert.are.equal("Unknown author", dracula.authors)
        -- in any alphabet
        local germinal = site:search("zola", 1)[1]
        assert.are.equal("Germinal", germinal.display_title)
        assert.are.equal("Émile Zola", germinal.authors)
    end)

    it("narrows the search to titles or authors, where asked", function()
        assert.are.same({}, titles(site:search("austen", 1, "title")))
        assert.are.same({ "Emma", "Pride and Prejudice" }, titles(site:search("austen", 1, "author")))
        assert.are.same({ "Emma" }, titles(site:search("emma", 1, "title")))
    end)

    -- so a Calibre library's covers and metadata aren't offered as books, nor a Mac's hidden files
    it("lists only the file types chosen, leaving out Calibre's own files", function()
        Settings:setPreferredFileTypes({ "pdf", "azw", "jpg" })
        assert.are.same({ "Emma", "Frankenstein" }, titles(site:search("a", 1)))
        -- (an AZW3, which KOReader opens saved as an AZW)
        assert.are.equal("azw", site:search("emma", 1)[1].file_type)
    end)

    it("leaves out a hybrid torrent's pad files and hidden files", function()
        local hybrid = library("hybrid")
        Settings:setPreferredFileTypes({ "epub", "pdf", "azw" })
        assert.are.same(
            { "Emma", "Pride and Prejudice", "Dracula", "Frankenstein", "Germinal" },
            titles(hybrid:search("e", 1))
        )
        assert.are.same({}, titles(hybrid:search("pad", 1)))
        assert.are.same({}, titles(hybrid:search("DS_Store", 1)))
    end)

    it("shows 50 books a page", function()
        TorrentSearch.PAGE_SIZE = 2
        -- the titles of the books on a page, and the page after
        local function page(number)
            local books, err, next_page = site:search("e", number)
            assert.is_nil(err)
            return titles(books), next_page
        end
        assert.are.same({ { "Emma", "Pride and Prejudice" }, 2 }, { page(1) })
        assert.are.same({ { "Dracula", "Frankenstein" }, 3 }, { page(2) })
        assert.are.same({ { "Germinal" } }, { page(3) })
    end)

    -- which only happens if the settings folder is changed by hand
    it("says when the library's torrent is missing", function()
        TorrentFiles.remove(fixtures.TORRENTS.calibre)
        local books, err = site:search("emma", 1)
        assert.is_nil(books)
        assert.matches("torrent is missing", err)
    end)

    -- as it's searched on the device, and its books change with each torrent
    it("doesn't save its searches", function()
        site:search("emma", 1)
        assert.is_false(site:isCached("emma", 1))
    end)
end)
