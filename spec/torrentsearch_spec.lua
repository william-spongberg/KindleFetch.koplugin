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

    it("downloads each book over BitTorrent, from the computers seeding the library", function()
        local FakePeer = require("fakepeer")
        local TorrentMeta = require("util.torrentmeta")
        local Request = require("util.request")
        local CurlUtil = require("util.curlutil")
        local torrent = TorrentMeta.parse(fixtures.torrent("calibre"))
        local content = {}
        for __, file in ipairs(torrent.files) do
            table.insert(content, fixtures.torrentFile(TorrentMeta.pathText(file), file.length))
        end
        local peer = FakePeer.new(torrent, table.concat(content))
        package.loaded["socket"] = FakePeer.socketModule({ ["192.168.1.10:6881"] = peer })

        local pride = site:search("pride", 1)[1]
        local found = { site:findDownloadLink(pride) }
        local link = found[1]
        assert.are.equal("torrent:" .. fixtures.TORRENTS.calibre .. "/4", link)
        assert.are.same({ bytes = 50000 }, found[4])

        local path = helper.state.data_dir .. "/pride.epub.part"
        local headers_file = helper.state.data_dir .. "/headers"
        local pid, exit_file = site:transport().startDownload(Request.new(link), path, {
            headers_file = headers_file,
            stall_time = 30,
        })
        assert.is_number(pid)
        assert.are.equal(0, require("util.backgroundprocess").getExitCode(exit_file))
        assert.are.equal(50000, CurlUtil.getDownloadSize(headers_file))
        assert.are.equal(fixtures.torrentFile(pride.torrent_path, 50000), helper.readFile(path))
        package.loaded["socket"] = nil
    end)

    it("says what went wrong for a download to end as it did, in words for a torrent", function()
        local Errors = require("util.errors")
        local TorrentDownload = require("util.torrentdownload")
        assert.are.equal(Errors.TORRENT_UNREACHABLE, site:explainDownloadFailure(TorrentDownload.UNREACHABLE))
        assert.are.equal(Errors.TORRENT_NOT_SEEDED, site:explainDownloadFailure(TorrentDownload.WRONG_TORRENT))
        assert.are.equal(Errors.TORRENT_MISSING_PIECE, site:explainDownloadFailure(TorrentDownload.MISSING_PIECE))
        -- and curl's words for the rest, e.g. the e-reader being out of space
        assert.are.equal(
            require("util.curlutil").explainExitCode(TorrentDownload.WRITE_FAILED),
            site:explainDownloadFailure(TorrentDownload.WRITE_FAILED)
        )
    end)

    -- as others in the torrent then see the device, so only where its library says to
    it(
        "finds peers with the torrent's trackers only where the library says to, saying so when none can be reached",
        function()
            local Request = require("util.request")
            local Errors = require("util.errors")
            local TorrentDownload = require("util.torrentdownload")
            local TorrentMeta = require("util.torrentmeta")
            local started = {}
            TorrentDownload.start = function(...)
                table.insert(started, (select(4, ...)))
                return 1, "exit"
            end
            local Bencode = require("util.bencode")
            local spans = {}
            local data = fixtures.torrent("calibre")
            local metainfo = Bencode.decode(data, { spans = spans })
            local info = data:sub(spans[metainfo.info][1], spans[metainfo.info][2])
            assert(TorrentFiles.save(fixtures.TORRENTS.calibre, TorrentMeta.wrapInfo(info, { "udp://t.example:1" })))
            local link = site:findDownloadLink(site:search("pride", 1)[1])
            site:transport().startDownload(Request.new(link), helper.state.data_dir .. "/p.part", {})
            assert.are.same({}, started[1].trackers)
            assert.are.equal(Errors.TORRENT_UNREACHABLE, site:explainDownloadFailure(TorrentDownload.UNREACHABLE))

            site.library.trackers = true
            site:transport().startDownload(Request.new(link), helper.state.data_dir .. "/p.part", {})
            assert.are.same({ "udp://t.example:1" }, started[2].trackers)
            assert.are.equal(Errors.TORRENT_NO_PEERS, site:explainDownloadFailure(TorrentDownload.UNREACHABLE))
            assert.are.equal(Errors.TORRENT_NO_SEEDER, site:explainDownloadFailure(TorrentDownload.MISSING_PIECE))
            -- and not of the user's computer, where one of the torrent's peers turned it down
            assert.are.equal(Errors.TORRENT_NO_PEERS, site:explainDownloadFailure(TorrentDownload.WRONG_TORRENT))
            assert.are.equal(Errors.TORRENT_PEERS_BUSY, site:explainDownloadFailure(TorrentDownload.STALLED))
            assert.are.equal(Errors.TORRENT_PEERS_DROPPED, site:explainDownloadFailure(TorrentDownload.DROPPED))
        end
    )

    -- as Anna's Archive's torrents name their files by AACID, without an extension, or Library Genesis' by md5
    it("names the books as the metadata imported for the torrent says, finding those without extensions", function()
        local Bencode = require("util.bencode")
        local TorrentMeta = require("util.torrentmeta")
        local aacid = "aacid__zlib3_files__20230808T051503Z__22433983__NRgUGwTJYJpkQjTbz2jA3M"
        local md5 = "0123456789abcdef0123456789abcdef"
        local data = Bencode.encode({
            info = {
                name = "annas_archive_data__aacid__zlib3_files",
                ["piece length"] = 4 * 1024 * 1024,
                pieces = string.rep("\0", 20),
                files = {
                    { length = 2 * 1024 * 1024, path = { aacid } },
                    { length = 1000, path = { md5 .. ".cbz" } },
                    { length = 1000, path = { "aacid__zlib3_files__20230808T051503Z__1__AAAAAAAAAAAAAAAAAAAAAA" } },
                },
            },
        })
        local info_hash = assert(TorrentMeta.parse(data)).info_hash
        assert(TorrentFiles.save(info_hash, data))
        local records = helper.state.data_dir .. "/records.jsonl"
        helper.writeFile(
            records,
            '{"aacid":"aacid__zlib3_records__20230808T014342Z__22433983__URsJNGy5CjokTsNT6hUmmj",'
                .. '"metadata":{"title":"Dune","author":"Frank Herbert","extension":"epub","year":"1965",'
                .. '"language":"english"}}\n'
                .. string.format('{"md5":"%s","title":"Lolly","author":"Ann"}\n', md5)
        )
        assert.are.same({ 2, 3 }, { require("util.torrentindex").import(info_hash, records) })

        site = TorrentSearch.new("library_t2", {
            id = "t2",
            name = "Anna",
            kind = "torrent",
            info_hash = info_hash,
            peers = {},
            trackers = true,
        })
        local books = site:search("dune herbert", 1)
        assert.are.same({ "Dune" }, titles(books))
        assert.are.equal("Frank Herbert", books[1].authors)
        assert.are.equal("epub", books[1].file_type)
        assert.are.equal("1965", books[1].year)
        assert.are.equal("English", books[1].language)
        assert.are.equal("2.0 MB", books[1].file_size)
        -- the comic by its own extension, and the file nothing's known of not at all
        assert.are.same({ "Lolly" }, titles(site:search("lolly", 1)))
        assert.are.same({}, titles(site:search("AAAAAAAAAAAAAAAAAAAAAA", 1)))
    end)

    it("says why a book can't be downloaded where the torrent has gone", function()
        local pride = site:search("pride", 1)[1]
        TorrentFiles.remove(fixtures.TORRENTS.calibre)
        local Request = require("util.request")
        local link = site:findDownloadLink(pride)
        local pid, err = site:transport().startDownload(Request.new(link), helper.state.data_dir .. "/p.part", {})
        assert.is_nil(pid)
        assert.matches("torrent is missing", err)
    end)

    -- as it's searched on the device, and its books change with each torrent
    it("doesn't save its searches", function()
        site:search("emma", 1)
        assert.is_false(site:isCached("emma", 1))
    end)
end)
