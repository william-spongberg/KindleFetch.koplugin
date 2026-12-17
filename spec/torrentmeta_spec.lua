local helper = require("helper")
local fixtures = require("fixtures")

-- what a torrent holds, from its .torrent file: its files, laid end to end, cut into pieces
describe("TorrentMeta", function()
    local Bencode, TorrentMeta

    before_each(function()
        helper.reset()
        Bencode = require("util.bencode")
        TorrentMeta = require("util.torrentmeta")
    end)

    after_each(helper.cleanup)

    -- the paths of the torrent's files, joined with /, that aren't padding
    local function paths(torrent)
        local found = {}
        for __, file in ipairs(torrent.files) do
            if not file.pad then
                table.insert(found, TorrentMeta.pathText(file))
            end
        end
        return found
    end

    -- a torrent's metainfo with info's fields, the rest as a small one-file torrent has them
    local function metainfo(info)
        local fields = { name = "book.epub", ["piece length"] = 16384, length = 1000, pieces = string.rep("x", 20) }
        for key, value in pairs(info or {}) do
            fields[key] = value
        end
        return Bencode.encode({ announce = "http://tracker.example/announce", info = fields })
    end

    it("reads a torrent of one file, with the info hash Transmission gives it", function()
        local torrent = assert(TorrentMeta.parse(fixtures.torrent("single")))
        assert.are.equal(fixtures.TORRENTS.single, torrent.info_hash)
        assert.are.equal("Persuasion.epub", torrent.name)
        assert.is_false(torrent.multi_file)
        assert.are.equal(16384, torrent.piece_length)
        assert.are.equal(3, torrent.piece_count)
        assert.are.equal(40000, torrent.total_length)
        assert.are.same({ "Persuasion.epub" }, paths(torrent))
        assert.are.same({ 0, 2 }, { TorrentMeta.pieceSpan(torrent, torrent.files[1]) })
        -- the last piece being what's left
        assert.are.equal(40000 - 2 * 16384, TorrentMeta.pieceSize(torrent, 2))
    end)

    it("reads the torrent's trackers, those of each tier of announce-list first, each once", function()
        local info = Bencode.encode({ name = "a", ["piece length"] = 16384, length = 1, pieces = string.rep("x", 20) })
        local data = "d8:announce17:http://a/announce13:announce-list"
            .. Bencode.encode(Bencode.list({
                Bencode.list({ "udp://b:1", "http://a/announce" }),
                Bencode.list({ "https://c/x", "not a tracker" }),
            }))
            .. "4:info"
            .. info
            .. "e"
        local torrent = assert(TorrentMeta.parse(data))
        assert.are.same({ "udp://b:1", "http://a/announce", "https://c/x" }, torrent.trackers)
        assert.are.same({}, TorrentMeta.parse(fixtures.torrent("single")).trackers)
    end)

    it("reads a torrent of a folder, each file at its place in the run of bytes", function()
        local torrent = assert(TorrentMeta.parse(fixtures.torrent("calibre")))
        assert.are.equal(fixtures.TORRENTS.calibre, torrent.info_hash)
        assert.are.equal("Books", torrent.name)
        assert.is_true(torrent.multi_file)
        assert.are.same({
            "Jane Austen/Emma (2)/Emma - Jane Austen.azw3",
            "Jane Austen/Pride and Prejudice (1)/cover.jpg",
            "Jane Austen/Pride and Prejudice (1)/metadata.opf",
            "Jane Austen/Pride and Prejudice (1)/Pride and Prejudice - Jane Austen.epub",
            "Loose Books/Dracula.epub",
            "Mary Shelley/Frankenstein (3)/Frankenstein - Mary Shelley.pdf",
            "Émile Zola/Germinal (4)/Germinal - Émile Zola.epub",
        }, paths(torrent))
        local offset = 0
        for i, file in ipairs(torrent.files) do
            assert.are.equal(i, file.index)
            assert.are.equal(offset, file.offset)
            offset = offset + file.length
        end
        assert.are.equal(offset, torrent.total_length)

        -- Pride and Prejudice starts in piece 1, after the 24500 bytes of the files before it, and ends in piece 4
        local pride = torrent.files[4]
        assert.are.equal(24500, pride.offset)
        assert.are.same({ 1, 4 }, { TorrentMeta.pieceSpan(torrent, pride) })
        assert.are.same({ 24500 - 16384, 2 * 16384 - 24500 }, { TorrentMeta.sliceOf(torrent, pride, 1) })
        assert.are.same({ 0, 16384 }, { TorrentMeta.sliceOf(torrent, pride, 2) })
        assert.are.same({ 0, 74500 - 4 * 16384 }, { TorrentMeta.sliceOf(torrent, pride, 4) })
        -- and the piece its 30000th byte is in
        assert.are.equal(3, TorrentMeta.pieceAt(torrent, pride, 30000))
    end)

    -- as qBittorrent makes them, with pad files, so each file starts at a piece of its own
    it("reads a hybrid torrent's v1 part, telling its pad files apart", function()
        local torrent = assert(TorrentMeta.parse(fixtures.torrent("hybrid")))
        assert.are.equal(fixtures.TORRENTS.hybrid, torrent.info_hash)
        assert.is_true(torrent.hybrid)
        assert.are.same({
            ".DS_Store",
            "Jane Austen/Emma (2)/Emma - Jane Austen.azw3",
            "Jane Austen/Pride and Prejudice (1)/Pride and Prejudice - Jane Austen.epub",
            "Jane Austen/Pride and Prejudice (1)/cover.jpg",
            "Jane Austen/Pride and Prejudice (1)/metadata.opf",
            "Loose Books/Dracula.epub",
            "Mary Shelley/Frankenstein (3)/Frankenstein - Mary Shelley.pdf",
            "Émile Zola/Germinal (4)/Germinal - Émile Zola.epub",
        }, paths(torrent))
        for __, file in ipairs(torrent.files) do
            if not file.pad then
                assert.are.equal(0, file.offset % torrent.piece_length, TorrentMeta.pathText(file))
            end
        end
    end)

    it("turns down a v2-only torrent, saying to make it v1 or hybrid", function()
        local torrent, err = TorrentMeta.parse(fixtures.torrent("v2-only"))
        assert.is_nil(torrent)
        assert.matches("v1 or hybrid", err)
    end)

    it("checks a piece against its hash", function()
        local torrent = assert(TorrentMeta.parse(fixtures.torrent("single")))
        local data = fixtures.torrentFile("Persuasion.epub", 40000)
        assert.is_true(TorrentMeta.checkPiece(torrent, 0, data:sub(1, 16384)))
        assert.is_true(TorrentMeta.checkPiece(torrent, 2, data:sub(32769)))
        assert.is_false(TorrentMeta.checkPiece(torrent, 1, data:sub(1, 16384)))
        assert.is_false(TorrentMeta.checkPiece(torrent, 2, data:sub(32769) .. "x"))
    end)

    it("hashes the info dictionary as it was written, not as it would be written again", function()
        -- with its keys not quite as the specification would have them, as some clients write them
        local info = "d6:lengthi1000e4:name9:book.epub12:piece lengthi16384e6:pieces20:" .. string.rep("x", 20) .. "e"
        local data = "d4:info" .. info .. "e"
        local torrent = assert(TorrentMeta.parse(data))
        assert.are.equal(require("ffi/sha2").sha1(info), torrent.info_hash)
        -- and as BEP 9 sends it alone
        assert.are.equal(torrent.info_hash, TorrentMeta.parseInfo(info).info_hash)
        assert.are.equal(data, TorrentMeta.wrapInfo(info))
    end)

    it("prefers UTF-8 names, and makes the parts of paths harmless", function()
        local torrent = assert(TorrentMeta.parse(metainfo({
            name = "B\233cher",
            ["name.utf-8"] = "Bücher",
            length = nil,
            files = {
                { length = 600, path = { "..", "a/b.epub" } },
                { length = 400, path = { "x" }, ["path.utf-8"] = { "é.epub" } },
            },
        })))
        assert.are.equal("Bücher", torrent.name)
        assert.are.same({ "_/a_b.epub", "é.epub" }, paths(torrent))
    end)

    it("turns down what isn't a torrent, or a damaged one", function()
        for what, data in pairs({
            ["not bencode"] = "hello",
            ["no info"] = Bencode.encode({ announce = "x" }),
            ["no name"] = metainfo({ name = "" }),
            ["no pieces"] = metainfo({ pieces = 5 }),
            ["pieces cut short"] = metainfo({ pieces = string.rep("x", 19) }),
            ["no piece length"] = metainfo({ ["piece length"] = 0 }),
            ["a hash too few"] = metainfo({ length = 20000 }),
            ["a hash too many"] = metainfo({ pieces = string.rep("x", 40) }),
            ["no length"] = metainfo({ length = -1 }),
            ["a file with no path"] = metainfo({ length = nil, files = { { length = 5, path = {} } } }),
            ["no files"] = metainfo({ length = nil, files = {} }),
        }) do
            local torrent, err = TorrentMeta.parse(data)
            assert.is_nil(torrent, what)
            assert.is_string(err, what)
        end
    end)

    it("turns down pieces too big to hold on an e-reader", function()
        local torrent, err = TorrentMeta.parse(metainfo({ ["piece length"] = 32 * 1024 * 1024 }))
        assert.is_nil(torrent)
        assert.matches("256 KiB to 1 MiB", err)
    end)

    it("writes bytes as hexadecimal and back", function()
        assert.are.equal("00ff10", TorrentMeta.toHex("\0\255\16"))
        assert.are.equal("\0\255\16", TorrentMeta.fromHex("00FF10"))
        assert.is_nil(TorrentMeta.fromHex("0g"))
        assert.is_nil(TorrentMeta.fromHex("abc"))
        assert.is_true(TorrentMeta.isInfoHash(fixtures.TORRENTS.single))
        assert.is_false(TorrentMeta.isInfoHash(fixtures.TORRENTS.single:upper()))
        assert.is_false(TorrentMeta.isInfoHash("abc"))
    end)
end)
