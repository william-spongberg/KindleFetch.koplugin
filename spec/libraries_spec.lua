local helper = require("helper")

describe("Libraries", function()
    local Libraries, Settings, MultiSearch, Sites, LibrarySites

    local CALIBRE = {
        url = "http://nas:8080/opds?library_id=Books",
        name = "Books",
        kind = "calibre",
        search_url = "http://nas:8080/opds/search/{searchTerms}?library_id=Books",
    }
    local CALIBRE_WEB = {
        url = "https://books.example/opds",
        name = "Will's Books",
        kind = "calibre-web",
        search_url = "https://books.example/opds/search/{searchTerms}",
    }

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.state.fs["/mnt/us/documents"] = false
        Settings = require("settings.settings")
        Settings:setSearchSources({ "libgen", "archive" })
        Libraries = require("api.libraries")
        MultiSearch = require("api.multisearch")
        Sites = require("api.sites")
        LibrarySites = require("util.librarysites")
    end)

    after_each(helper.cleanup)

    it("adds a library, offering it to search before the other sites, and ticking it in the search box", function()
        local library = Libraries.add(CALIBRE, { username = "will", password = "secret" })

        local source = Libraries.source(library)
        assert.are.equal(source, MultiSearch.sources()[1])
        assert.are.equal("Books", Sites[source].NAME)
        assert.are.same({ "title", "author", "isbn" }, Sites[source].SCOPES)
        assert.are.same({ "libgen", "archive", source }, Settings:getSearchSources())
        -- logging in to its site, and only there
        assert.are.same({ username = "will", password = "secret" }, LibrarySites.loginFor("http://nas:8080/get/epub/1"))
        assert.are.equal("will", Settings:getLibraries()[1].username)
    end)

    it("names a library as it's given, or what it calls itself", function()
        assert.are.equal("Home", Libraries.add(CALIBRE_WEB, nil, "  Home ").name)
        assert.are.equal("Will's Books", Libraries.add(CALIBRE_WEB, nil, "").name)
    end)

    it("gives each library an id of its own", function()
        local first = Libraries.add(CALIBRE)
        local second = Libraries.add(CALIBRE)
        assert.are_not.equal(first.id, second.id)
        assert.are.equal(2, #MultiSearch.sources() - 4)
    end)

    it("offers the libraries in the settings once registered, as when KOReader starts", function()
        Settings:setLibraries({
            {
                id = "a1",
                name = "Books",
                url = CALIBRE.url,
                kind = CALIBRE.kind,
                search_url = CALIBRE.search_url,
                username = "",
                password = "",
            },
        })
        Libraries.register()
        assert.are.same({ "library_a1", "zlib", "libgen", "archive", "gutenberg" }, MultiSearch.sources())
        assert.is_true(LibrarySites.isLibrary("http://nas:8080/opds"))
        assert.is_nil(LibrarySites.loginFor("http://nas:8080/opds"))
    end)

    -- so the pages its results link to are kept (see OpdsSearch)
    it("keeps a library's site while it hasn't changed", function()
        local library = Libraries.add(CALIBRE)
        local source = Libraries.source(library)
        local site = Sites[source]
        Libraries.register()
        assert.are.equal(site, Sites[source])

        library.name = "My Books"
        assert.is_true(Libraries.update(library))
        assert.are_not.equal(site, Sites[source])
        assert.are.equal("My Books", Sites[source].NAME)
        assert.are.equal("My Books", Libraries.find(library.id).name)
    end)

    it("removes a library, which is no longer offered, logged into, or ticked", function()
        local library = Libraries.add(CALIBRE, { username = "will", password = "secret" })
        local other = Libraries.add(CALIBRE_WEB)
        assert.is_true(Libraries.remove(library.id))

        assert.are.same({ Libraries.source(other), "zlib", "libgen", "archive", "gutenberg" }, MultiSearch.sources())
        assert.is_false(LibrarySites.isLibrary("http://nas:8080/opds"))
        assert.are.same({ "libgen", "archive", Libraries.source(other) }, Settings:getSearchSources())
        assert.is_nil(Libraries.find(library.id))
    end)

    describe("a torrent", function()
        local fixtures = require("fixtures")
        local TorrentFiles, PEERS

        before_each(function()
            helper.run("mkdir -p " .. helper.quote(helper.state.data_dir .. "/settings"))
            TorrentFiles = require("util.torrentfiles")
            PEERS = { "192.168.1.10:6881" }
        end)

        it("is added, kept in the settings folder, and searched as a site of its own", function()
            local library = assert(Libraries.addTorrent(fixtures.torrent("calibre"), PEERS))
            assert.are.equal("Books", library.name)
            assert.are.equal("torrent", library.kind)
            assert.are.equal(fixtures.TORRENTS.calibre, library.info_hash)

            local source = Libraries.source(library)
            assert.are.equal(source, MultiSearch.sources()[1])
            assert.are.equal("Books", Sites[source].NAME)
            assert.are.same({ "libgen", "archive", source }, Settings:getSearchSources())
            assert.are.same(PEERS, Settings:getLibraries()[1].peers)
            assert.are.equal(fixtures.torrent("calibre"), TorrentFiles.read(library.info_hash))
            assert.matches(
                "/settings/kindlefetch/torrents/" .. library.info_hash .. "%.torrent$",
                TorrentFiles.path(library.info_hash)
            )
            -- without logging in to anything
            assert.is_false(LibrarySites.isLibrary("http://192.168.1.10:6881/"))
        end)

        it("is named as it's given", function()
            assert.are.equal("Home", Libraries.addTorrent(fixtures.torrent("calibre"), PEERS, " Home ").name)
        end)

        it("isn't added where it isn't a torrent, or is v2 only, keeping nothing", function()
            local library, err = Libraries.addTorrent("not a torrent", PEERS)
            assert.is_nil(library)
            assert.are.equal("it isn't a torrent", err)
            library, err = Libraries.addTorrent(fixtures.torrent("v2-only"), PEERS)
            assert.is_nil(library)
            assert.matches("v1 or hybrid", err)
            assert.are.same({}, Settings:getLibraries())
            assert.is_nil(TorrentFiles.read(fixtures.TORRENTS["v2-only"]))
        end)

        it("is searched again once its addresses change", function()
            local library = Libraries.addTorrent(fixtures.torrent("calibre"), PEERS)
            local source = Libraries.source(library)
            local site = Sites[source]
            library.peers = { "192.168.1.11:6881" }
            assert.is_true(Libraries.update(library))
            assert.are_not.equal(site, Sites[source])
            assert.are.same({ "192.168.1.11:6881" }, Sites[source].library.peers)
        end)

        -- as adding books to the folder makes a torrent of its own
        it("is replaced, forgetting the torrent it had", function()
            local library = Libraries.addTorrent(fixtures.torrent("calibre"), PEERS)
            assert.is_true(Libraries.replaceTorrent(library, fixtures.torrent("hybrid")))
            assert.are.equal(fixtures.TORRENTS.hybrid, library.info_hash)
            assert.are.equal(fixtures.TORRENTS.hybrid, Settings:getLibraries()[1].info_hash)
            assert.are.equal(fixtures.TORRENTS.hybrid, Sites[Libraries.source(library)].library.info_hash)
            assert.is_nil(TorrentFiles.read(fixtures.TORRENTS.calibre))

            local ok, err = Libraries.replaceTorrent(library, "not a torrent")
            assert.is_nil(ok)
            assert.are.equal("it isn't a torrent", err)
            assert.is_not_nil(TorrentFiles.read(fixtures.TORRENTS.hybrid))
        end)

        it("is forgotten once removed, unless another library has it", function()
            local first = Libraries.addTorrent(fixtures.torrent("calibre"), PEERS)
            local second = Libraries.addTorrent(fixtures.torrent("calibre"), PEERS, "Again")
            assert.is_true(Libraries.remove(first.id))
            assert.is_not_nil(TorrentFiles.read(fixtures.TORRENTS.calibre))
            assert.is_true(Libraries.remove(second.id))
            assert.is_nil(TorrentFiles.read(fixtures.TORRENTS.calibre))
            assert.are.same({ "zlib", "libgen", "archive", "gutenberg" }, MultiSearch.sources())
        end)
    end)

    it("says when a library couldn't be saved", function()
        helper.state.settings_unwritable = true
        local library, err = Libraries.add(CALIBRE)
        assert.is_nil(library)
        assert.are.equal("Kindle Fetch's settings couldn't be saved", err)
        assert.are.same({ "zlib", "libgen", "archive", "gutenberg" }, MultiSearch.sources())
    end)
end)
