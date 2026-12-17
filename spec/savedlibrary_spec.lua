local helper = require("helper")

describe("SavedLibrary", function()
    local SavedLibrary

    -- as Libraries.add saves one
    local function saved()
        return {
            id = "a1",
            name = "Books",
            url = "http://nas:8080/opds?library_id=Books",
            kind = "calibre",
            search_url = "http://nas:8080/opds/search/{searchTerms}?library_id=Books",
            username = "will",
            password = "secretpassword",
        }
    end

    before_each(function()
        helper.reset()
        SavedLibrary = require("settings.savedlibrary")
    end)

    after_each(helper.cleanup)

    it("is the library as it was saved", function()
        assert.are.same(saved(), SavedLibrary.fromTable(saved()):toTable())
    end)

    -- which is what's saved, and handed to what searches it
    it("is given as a plain table of its own, without anything else it was saved with", function()
        local library = saved()
        library.extra = "left out"
        local record = SavedLibrary.fromTable(library)
        local plain = record:toTable()
        assert.is_nil(getmetatable(plain))
        assert.is_nil(plain.extra)
        plain.name = "Comics"
        assert.are.equal("Books", record.name)
    end)

    -- where it needs none
    it("has no login where none was saved, or one that isn't text", function()
        local library = saved()
        library.username, library.password = nil, 1234
        local plain = SavedLibrary.fromTable(library):toTable()
        assert.are.equal("", plain.username)
        assert.are.equal("", plain.password)
    end)

    -- e.g. edited by hand, which what reads it would fail on
    it("isn't one without its id, name, kind and search, each as text", function()
        for _, field in ipairs({ "id", "name", "kind", "search_url" }) do
            for _, value in ipairs({ "", 7, false }) do
                local library = saved()
                library[field] = value
                assert.is_nil(SavedLibrary.fromTable(library), field)
            end
            local library = saved()
            library[field] = nil
            assert.is_nil(SavedLibrary.fromTable(library), field)
        end
    end)

    it("isn't one at an address that isn't a web page's", function()
        for _, url in ipairs({ "javascript:alert(1)", "ftp://nas/opds", "http://nas/my books", 'http://nas/"opds' }) do
            local library = saved()
            library.url = url
            assert.is_nil(SavedLibrary.fromTable(library), url)
        end
        local library = saved()
        library.url = nil
        assert.is_nil(SavedLibrary.fromTable(library))
    end)

    describe("a torrent", function()
        -- as Libraries.addTorrent saves one
        local function torrent()
            return {
                id = "t1",
                name = "Home Books",
                kind = "torrent",
                info_hash = "06fdc786be6e8f9e4ff808f5f80fc5fff71c662d",
                peers = { "192.168.1.10:6881", "[fe80::1]:51413" },
            }
        end

        it("is the library as it was saved, without a catalogue's fields", function()
            local library = torrent()
            library.url, library.username = "http://nas:8080/opds", "will"
            assert.are.same(torrent(), SavedLibrary.fromTable(library):toTable())
        end)

        it("keeps only the addresses that are host:port", function()
            local library = torrent()
            library.peers = { "192.168.1.10", "nas.local:6881", 7 }
            assert.are.same({ "nas.local:6881" }, SavedLibrary.fromTable(library):toTable().peers)
        end)

        it("isn't one without its info hash, or an address to download from", function()
            for field, value in pairs({
                info_hash = "06FDC786",
                peers = { "nowhere" },
            }) do
                local library = torrent()
                library[field] = value
                assert.is_nil(SavedLibrary.fromTable(library), field)
                library[field] = nil
                assert.is_nil(SavedLibrary.fromTable(library), field)
            end
        end)

        -- where it's a public torrent, as one from Anna's Archive, which only its trackers can find peers for
        it("needs no address where its trackers are used", function()
            local library = torrent()
            library.peers, library.trackers = {}, true
            assert.are.same(library, SavedLibrary.fromTable(library):toTable())
            library.trackers = "yes"
            assert.is_nil(SavedLibrary.fromTable(library))
        end)

        it("gives its addresses as a list of its own", function()
            local record = SavedLibrary.fromTable(torrent())
            local plain = record:toTable()
            table.insert(plain.peers, "other:1")
            assert.are.equal(2, #record.peers)
        end)
    end)

    it("isn't one where what's saved isn't a table", function()
        assert.is_nil(SavedLibrary.fromTable("not a library"))
        assert.is_nil(SavedLibrary.fromTable(7))
        assert.is_nil(SavedLibrary.fromTable(nil))
    end)
end)
