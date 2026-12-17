local helper = require("helper")
local fixtures = require("fixtures")
local FakePeer = require("fakepeer")

-- fetching a torrent's details from the computer seeding it, as a magnet link has only its info hash (BEP 9/10)
describe("TorrentMetadata", function()
    local TorrentMetadata, TorrentMeta, Bencode, Errors, info, torrent
    local ADDRESS = "192.168.1.10:6881"

    -- the info dictionary's bytes in the .torrent file data
    local function infoOf(data)
        local spans = {}
        local metainfo = Bencode.decode(data, { spans = spans })
        local span = spans[metainfo.info]
        return data:sub(span[1], span[2])
    end

    -- fetch the metadata of the torrent from peers (by address, see FakePeer.network), each seeding with opts
    local function fetch(peers_opts, addresses)
        local peers = {}
        for address, opts in pairs(peers_opts) do
            opts.metadata = opts.metadata == nil and info or opts.metadata or nil
            peers[address] = FakePeer.new(torrent, "", opts)
        end
        return TorrentMetadata.fetch(torrent.info_hash, addresses or { ADDRESS }, {
            connect_timeout = 5,
            timeout = 30,
            tcp = FakePeer.network(peers),
        })
    end

    before_each(function()
        helper.reset()
        TorrentMetadata = require("util.torrentmetadata")
        TorrentMeta = require("util.torrentmeta")
        Bencode = require("util.bencode")
        Errors = require("util.errors")
        -- a torrent of 2000 pieces, whose details are 3 of the metadata's pieces
        info = Bencode.encode({
            name = "Big Library",
            ["piece length"] = 16384,
            length = 16384 * 2000,
            pieces = string.rep("\1", 20 * 2000),
        })
        torrent = TorrentMeta.parseInfo(info)
    end)

    after_each(helper.cleanup)

    it("fetches the details a piece at a time, as a .torrent file", function()
        assert.are.equal(3, math.ceil(#info / TorrentMetadata.PIECE_SIZE))
        local data = fetch({ [ADDRESS] = {} })
        local fetched = assert(TorrentMeta.parse(data))
        assert.are.equal(torrent.info_hash, fetched.info_hash)
        assert.are.equal("Big Library", fetched.name)
        assert.are.equal(2000, fetched.piece_count)
    end)

    it("fetches details that fit in one piece", function()
        info = infoOf(fixtures.torrent("calibre"))
        torrent = TorrentMeta.parseInfo(info)
        assert.are.equal(fixtures.TORRENTS.calibre, torrent.info_hash)
        local fetched = assert(TorrentMeta.parse(fetch({ [ADDRESS] = {} })))
        assert.are.equal(7, #fetched.files)
    end)

    it("tries each computer in turn until one sends them", function()
        local data = fetch({ [ADDRESS] = {} }, { "192.168.1.9:6881", ADDRESS })
        assert.are.equal(torrent.info_hash, TorrentMeta.parse(data).info_hash)
    end)

    it("turns down details that don't match the info hash", function()
        local damaged = info:sub(1, -3) .. "Xe"
        local data, err = fetch({ [ADDRESS] = { metadata = damaged } })
        assert.is_nil(data)
        assert.are.equal(TorrentMetadata.DAMAGED, err)

        data, err = fetch({ [ADDRESS] = { metadata_size = 40 * 1024 * 1024 } })
        assert.is_nil(data)
        assert.are.equal(TorrentMetadata.DAMAGED, err)
    end)

    it("asks the magnet link's trackers for peers, where asked to and those given don't send them", function()
        local announced = {}
        local peers = { ["203.0.113.5:51413"] = FakePeer.new(torrent, "", { metadata = info }) }
        local trackers = { "udp://tracker.example:1337", "http://tracker.example/announce" }
        local data = TorrentMetadata.fetch(torrent.info_hash, { ADDRESS }, {
            trackers = trackers,
            ask_trackers = true,
            tcp = FakePeer.network(peers),
            announce = function(url)
                table.insert(announced, url)
                return url == trackers[2] and { "198.51.100.1:6881", "203.0.113.5:51413" } or nil
            end,
        })
        assert.are.same(trackers, announced)
        local fetched = assert(TorrentMeta.parse(data))
        assert.are.equal(torrent.info_hash, fetched.info_hash)
        -- with the trackers saved in it
        assert.are.same(trackers, fetched.trackers)

        local none, err = TorrentMetadata.fetch(torrent.info_hash, {}, {
            trackers = trackers,
            ask_trackers = true,
            tcp = FakePeer.network({}),
            announce = function() end,
        })
        assert.is_nil(none)
        assert.are.equal(Errors.TORRENT_NO_PEERS, err)
    end)

    it("says why none of the computers sent them", function()
        local data, err = fetch({ [ADDRESS] = { metadata = false } })
        assert.is_nil(data)
        assert.are.equal(TorrentMetadata.NO_EXTENSIONS, err)

        data, err = fetch({ [ADDRESS] = { refuse_metadata = true } })
        assert.is_nil(data)
        assert.are.equal(TorrentMetadata.REFUSED, err)

        data, err = fetch({ [ADDRESS] = { info_hash = string.rep("\2", 20) } })
        assert.is_nil(data)
        assert.are.equal(TorrentMetadata.NOT_SEEDED, err)
        data, err = fetch({ [ADDRESS] = { not_seeding = true } })
        assert.is_nil(data)
        assert.are.equal(TorrentMetadata.NOT_SEEDED, err)

        data, err = fetch({})
        assert.is_nil(data)
        assert.are.equal(Errors.TORRENT_UNREACHABLE, err)
    end)
end)
