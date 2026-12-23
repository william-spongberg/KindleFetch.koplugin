local helper = require("helper")

describe("LibrarySites", function()
    local LibrarySites

    before_each(function()
        helper.reset()
        LibrarySites = require("util.librarysites")
    end)

    it("knows a library's login on its own site alone", function()
        LibrarySites.add("http://nas:8080/opds", { username = "will", password = "secret" })

        assert.is_true(LibrarySites.isLibrary("http://NAS:8080/get/epub/1"))
        assert.are.same(
            { username = "will", password = "secret" },
            LibrarySites.loginFor("http://nas:8080/opds/search")
        )
        -- another port, scheme or host is another site
        assert.is_nil(LibrarySites.loginFor("http://nas:8083/opds"))
        assert.is_nil(LibrarySites.loginFor("https://nas:8080/opds"))
        assert.is_nil(LibrarySites.loginFor("https://covers.example/1.jpg"))
        assert.is_false(LibrarySites.isLibrary("https://covers.example/1.jpg"))
    end)

    -- e.g. so that a certificate problem on it isn't passed over (see HttpUtil.requestBody)
    it("knows a library's site that needs no login", function()
        LibrarySites.add("http://nas:8080/opds")
        assert.is_true(LibrarySites.isLibrary("http://nas:8080/opds"))
        assert.is_nil(LibrarySites.loginFor("http://nas:8080/opds"))

        LibrarySites.add("http://nas:8083/opds", { username = "", password = "secret" })
        assert.is_nil(LibrarySites.loginFor("http://nas:8083/opds"))
    end)

    it("puts a site added again in place of what it had, and forgets them all when cleared", function()
        LibrarySites.add("http://nas:8080/opds", { username = "will", password = "old" })
        LibrarySites.add("http://nas:8080/", { username = "will", password = "new" })
        assert.are.equal("new", LibrarySites.loginFor("http://nas:8080/opds").password)

        LibrarySites.clear()
        assert.is_false(LibrarySites.isLibrary("http://nas:8080/opds"))
    end)

    describe("with several libraries on one site", function()
        local WILL = { username = "will", password = "secret" }
        local GUEST = { username = "guest", password = "guest" }

        it("logs in to each with its own login, or none", function()
            LibrarySites.addBeside("https://nas/calibre/opds?library_id=Books", WILL)
            LibrarySites.addBeside("https://nas/comics/opds")
            LibrarySites.addBeside("https://nas/magazines/opds", GUEST)

            assert.are.same(WILL, LibrarySites.loginFor("https://nas/calibre/opds/search/dune"))
            assert.is_nil(LibrarySites.loginFor("https://nas/comics/opds"))
            assert.is_nil(LibrarySites.loginFor("https://nas/comics?search=dune"))
            assert.are.same(GUEST, LibrarySites.loginFor("https://nas/magazines/opds"))
            -- and to its files and covers, which aren't under its catalogue
            assert.are.same(WILL, LibrarySites.loginFor("https://nas/calibre/get/epub/2/Books"))
            assert.is_nil(LibrarySites.loginFor("https://nas/comics/get/thumb/2"))
            -- (as a folder, rather than any address starting the same)
            LibrarySites.addBeside("https://nas/com", WILL)
            assert.is_nil(LibrarySites.loginFor("https://nas/comics/get/thumb/2"))
        end)

        it("logs in where it can't tell which one's it is, to the least deep of those with a login", function()
            LibrarySites.addBeside("http://nas:8080/opds")
            LibrarySites.addBeside("http://nas:8080/comics/opds", GUEST)
            assert.are.same(GUEST, LibrarySites.loginFor("http://nas:8080/get/epub/2/Books"))

            LibrarySites.addBeside("http://nas:8080/opds", WILL)
            assert.are.same(WILL, LibrarySites.loginFor("http://nas:8080/get/epub/2/Books"))
            assert.are.same(WILL, LibrarySites.loginFor("http://nas:8080/opds"))
            assert.are.same(GUEST, LibrarySites.loginFor("http://nas:8080/comics/get/epub/2"))
        end)

        it("tells apart what's sent different logins", function()
            LibrarySites.addBeside("https://nas/calibre/opds", WILL)
            LibrarySites.addBeside("https://nas/calibre/opds/search/{searchTerms}", WILL)
            LibrarySites.addBeside("https://nas/comics/opds")

            local calibre = LibrarySites.groupOf("https://nas/calibre/opds")
            assert.are.equal(calibre, LibrarySites.groupOf("https://nas/calibre/opds/search/dune"))
            assert.are.equal(calibre, LibrarySites.groupOf("https://nas/calibre/get/epub/2/Books"))
            assert.are_not.equal(calibre, LibrarySites.groupOf("https://nas/comics/opds"))
            assert.is_nil(LibrarySites.groupOf("https://covers.example/1.jpg"))
        end)
    end)

    it("doesn't add what isn't a web address", function()
        assert.is_false(LibrarySites.add("nas:8080", { username = "will", password = "secret" }))
    end)

    it("never logs a password", function()
        LibrarySites.add("http://nas:8080/opds", { username = "will", password = "hunter22" })
        require("util.logutil").warn("could not log in with hunter22")
        assert.are.same({ "warn", "KindleFetch:", "could not log in with ***" }, helper.state.logs[1])
    end)

    -- e.g. in a page that says there's nothing at the address it was asked for
    it("never logs a key in an address", function()
        LibrarySites.add("http://nas:5000/api/opds/5f0b2c3d-1a2b-4c5d/series?apikey=0123456789abcdef0123")
        require("util.logutil").warn(
            "Cannot GET /api/opds/5f0b2c3d-1a2b-4c5d/series?apikey=0123456789abcdef0123 on nas"
        )
        assert.are.same(
            { "warn", "KindleFetch:", "Cannot GET /api/opds/***/series?apikey=*** on nas" },
            helper.state.logs[1]
        )
    end)
end)
