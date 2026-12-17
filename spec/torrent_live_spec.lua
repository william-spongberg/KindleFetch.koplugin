local helper = require("helper")

-- against a real torrent app seeding a torrent, as the fake peer can't show what a real one does differently: tagged
-- #torrent, and skipped unless KINDLEFETCH_TORRENT_FILE is the .torrent file and KINDLEFETCH_TORRENT_PEER the
-- host:port of the app seeding it (or of several, separated by commas, each file then downloaded from all of them),
-- with KINDLEFETCH_TORRENT_DATA the folder its files are in, to check them against;
-- e.g. e2e/.tmp/torrent, once e2e/run.sh has made it, seeded with transmission-daemon (see DEVELOPMENT.md)
describe("A torrent app seeding a torrent #torrent", function()
    local torrent_path = os.getenv("KINDLEFETCH_TORRENT_FILE")
    local peers = {}
    for address in (os.getenv("KINDLEFETCH_TORRENT_PEER") or ""):gmatch("[^,%s]+") do
        table.insert(peers, address)
    end
    local peer = peers[1]
    local data_dir = os.getenv("KINDLEFETCH_TORRENT_DATA")
    if not (torrent_path and peer) then
        pending("needs KINDLEFETCH_TORRENT_FILE and KINDLEFETCH_TORRENT_PEER")
        return
    end

    local TorrentMeta, PeerWire, PeerConnection, torrent, tmp_dir

    before_each(function()
        helper.reset()
        local FFISocket = require("ffisocket")
        package.loaded["socket"] = { tcp = FFISocket.tcp, select = FFISocket.select, gettime = FFISocket.gettime }
        TorrentMeta = require("util.torrentmeta")
        PeerWire = require("util.peerwire")
        PeerConnection = require("util.peerconnection")
        torrent = assert(TorrentMeta.parse(helper.readFile(torrent_path)))
        tmp_dir = helper.tmpdir("torrent")
        helper.state.data_dir = tmp_dir
    end)

    after_each(function()
        package.loaded["socket"] = nil
        helper.cleanup()
    end)

    it("swaps handshakes, saying it takes extensions, and says which pieces it has", function()
        local connection =
            assert(PeerConnection.connect(peer, TorrentMeta.fromHex(torrent.info_hash), PeerWire.peerId(), {
                timeout = 10,
            }))
        assert.is_true(connection:handshake(true))
        assert.is_true(connection.extensions)
        while not (connection.extended and (connection.has_all or connection.bitfield ~= "")) do
            assert(connection:receive())
        end
        for piece = 0, torrent.piece_count - 1 do
            assert.is_true(connection:hasPiece(piece), "it has piece " .. piece)
        end
        assert.is_number(connection.extended.m.ut_metadata)
        connection:close()
    end)

    it("sends the torrent's details for its magnet link", function()
        local data = assert(require("util.torrentmetadata").fetch(torrent.info_hash, { peer }))
        assert.are.equal(torrent.info_hash, TorrentMeta.parse(data).info_hash)
    end)

    it("turns down a torrent it isn't seeding, as one it isn't seeding", function()
        local connection = assert(PeerConnection.connect(peer, string.rep("\1", 20), PeerWire.peerId(), {
            timeout = 10,
        }))
        local ok, err = connection:handshake()
        assert.is_nil(ok)
        assert.are.equal(PeerConnection.WRONG_TORRENT, err)
    end)

    it("sends each file, as each is in its folder", function()
        local TorrentDownload = require("util.torrentdownload")
        for __, file in ipairs(torrent.files) do
            if not file.pad and file.length > 0 then
                local path = tmp_dir .. "/" .. file.index .. ".part"
                local code = TorrentDownload.download(torrent, file, path, {
                    peers = peers,
                    peer_id = PeerWire.peerId(),
                    stall_time = 30,
                })
                assert.are.equal(TorrentDownload.OK, code, TorrentMeta.pathText(file))
                local downloaded = helper.readFile(path)
                assert.are.equal(file.length, #downloaded)
                if data_dir then
                    local seeded = data_dir .. "/" .. torrent.name .. "/" .. TorrentMeta.pathText(file)
                    assert.is_true(downloaded == helper.readFile(seeded), TorrentMeta.pathText(file))
                end
            end
        end
    end)
end)
