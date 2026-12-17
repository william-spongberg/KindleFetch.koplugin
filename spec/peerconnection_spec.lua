local helper = require("helper")
local fixtures = require("fixtures")
local FakePeer = require("fakepeer")

-- a connection to a peer, here a fake one seeding the single-file fixture torrent
describe("PeerConnection", function()
    local PeerConnection, PeerWire, TorrentMeta, torrent, content, info_hash

    -- a connection to a peer with opts (see FakePeer.new), handshaken, and the peer
    local function connected(opts)
        local peer = FakePeer.new(torrent, content, opts)
        local connection = assert(PeerConnection.connect("192.168.1.10:6881", info_hash, PeerWire.peerId(), {
            connect_timeout = 5,
            timeout = 30,
            tcp = FakePeer.network({ ["192.168.1.10:6881"] = peer }),
        }))
        return connection, peer
    end

    before_each(function()
        helper.reset()
        PeerConnection = require("util.peerconnection")
        PeerWire = require("util.peerwire")
        TorrentMeta = require("util.torrentmeta")
        torrent = TorrentMeta.parse(fixtures.torrent("single"))
        content = fixtures.torrentFile("Persuasion.epub", 40000)
        info_hash = TorrentMeta.fromHex(torrent.info_hash)
    end)

    after_each(helper.cleanup)

    it("swaps handshakes, then reads what pieces the peer has", function()
        local connection, peer = connected({ missing = { [1] = true } })
        assert.is_true(connection:handshake())
        assert.is_false(connection.extensions)
        assert.are.equal(PeerWire.BITFIELD, connection:receive().id)
        assert.is_true(connection:hasPiece(0))
        assert.is_false(connection:hasPiece(1))
        assert.is_true(connection:hasPiece(2))
        assert.is_true(connection.choked)

        -- then whatever it says it has since
        peer:queue(PeerWire.message(PeerWire.HAVE, PeerWire.uint32(1)))
        assert.are.same({ id = PeerWire.HAVE, piece = 1 }, connection:receive())
        assert.is_true(connection:hasPiece(1))
    end)

    it("is unchoked once interested, and sent what it asks for", function()
        local connection = connected()
        connection:handshake()
        connection:receive()
        assert.is_true(connection:send(PeerWire.interested()))
        assert.are.equal(PeerWire.UNCHOKE, connection:receive().id)
        assert.is_false(connection.choked)
        assert.is_true(connection:send(PeerWire.request(1, 0, 16384)))
        local piece = connection:receive()
        assert.are.equal(PeerWire.PIECE, piece.id)
        assert.are.equal(content:sub(16385, 32768), piece.block)
    end)

    it("reads the extension protocol's handshake, where the peer takes extensions", function()
        local connection = connected({ metadata = "d4:name1:xe" })
        assert.is_true(connection:handshake(true))
        assert.is_true(connection.extensions)
        connection:receive()
        connection:receive()
        assert.are.same({ ut_metadata = 3 }, connection.extended.m)
        assert.are.equal(11, connection.extended.metadata_size)
    end)

    it("turns down a peer seeding another torrent", function()
        local connection = connected({ info_hash = string.rep("\1", 20) })
        local ok, err = connection:handshake()
        assert.is_nil(ok)
        assert.are.equal(PeerConnection.WRONG_TORRENT, err)
    end)

    -- as Transmission and qBittorrent do
    it("takes the peer closing the connection at the handshake as its not seeding the torrent", function()
        local connection = connected({ not_seeding = true })
        local ok, err = connection:handshake()
        assert.is_nil(ok)
        assert.are.equal(PeerConnection.WRONG_TORRENT, err)
    end)

    it("turns down what isn't a BitTorrent client", function()
        local connection, peer = connected()
        peer.handshaken = true
        peer:queue("HTTP/1.1 400 Bad Request\r\n" .. string.rep(" ", 50))
        connection.sock.send = function(_, data)
            return #data
        end
        local ok, err = connection:handshake()
        assert.is_nil(ok)
        assert.are.equal(PeerConnection.NOT_BITTORRENT, err)
    end)

    -- as a message can arrive in pieces over TCP, the rest after the socket has timed out
    it("reads a message split across reads, carrying on from the part that arrived", function()
        local connection, peer = connected()
        connection:handshake()
        connection:receive()
        peer.opts.split = true
        peer:queue(PeerWire.message(PeerWire.HAVE, PeerWire.uint32(2)))
        local message, err = connection:receive()
        assert.is_nil(message)
        assert.are.equal(PeerConnection.TIMEOUT, err)
        assert.are.same({ id = PeerWire.HAVE, piece = 2 }, connection:receive())
    end)

    it("turns down a message longer than a peer should send", function()
        local connection, peer = connected()
        connection:handshake()
        connection:receive()
        peer:queue(PeerWire.uint32(PeerConnection.MAX_MESSAGE_LENGTH + 1) .. "\7")
        local message, err = connection:receive()
        assert.is_nil(message)
        assert.are.equal(PeerConnection.CLOSED, err)
    end)

    it("says when the connection closes partway through a message", function()
        local connection, peer = connected()
        connection:handshake()
        connection:receive()
        peer:queue(PeerWire.uint32(100) .. "\7part")
        peer.closed = true
        local message, err = connection:receive()
        assert.is_nil(message)
        assert.are.equal(PeerConnection.CLOSED, err)
        local sent, send_err = connection:send(PeerWire.interested())
        assert.is_nil(sent)
        assert.are.equal(PeerConnection.CLOSED, send_err)
    end)

    it("says when the peer refuses the connection", function()
        local connection, err = PeerConnection.connect("192.168.1.10:6881", info_hash, PeerWire.peerId(), {
            connect_timeout = 5,
            timeout = 30,
            tcp = FakePeer.network({}),
        })
        assert.is_nil(connection)
        assert.are.equal(PeerConnection.REFUSED, err)
    end)
end)
