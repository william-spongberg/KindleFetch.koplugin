local helper = require("helper")

-- the messages BitTorrent's peers send each other, as bytes and back (see BEP 3)
describe("PeerWire", function()
    local PeerWire
    local INFO_HASH = string.rep("\171", 20)
    local PEER_ID = "-KF0100-abcdefghijkl"

    before_each(function()
        helper.reset()
        PeerWire = require("util.peerwire")
    end)

    after_each(helper.cleanup)

    it("writes numbers as 4 bytes, the most significant first, and reads them back", function()
        assert.are.equal("\0\0\0\0", PeerWire.uint32(0))
        assert.are.equal("\0\0\64\0", PeerWire.uint32(16384))
        assert.are.equal("\255\255\255\255", PeerWire.uint32(2 ^ 32 - 1))
        for __, n in ipairs({ 0, 1, 255, 256, 16384, 2 ^ 31, 2 ^ 32 - 1 }) do
            assert.are.equal(n, PeerWire.readUint32(PeerWire.uint32(n)))
        end
        assert.are.equal(5, PeerWire.readUint32("xx\0\0\0\5", 3))
    end)

    it("writes a handshake of 68 bytes, setting the extension bit only where asked", function()
        local handshake = PeerWire.handshake(INFO_HASH, PEER_ID)
        assert.are.equal(68, #handshake)
        assert.are.equal("\19BitTorrent protocol", handshake:sub(1, 20))
        assert.are.equal(string.rep("\0", 8), handshake:sub(21, 28))
        assert.are.equal(INFO_HASH, handshake:sub(29, 48))
        assert.are.equal(PEER_ID, handshake:sub(49, 68))
        -- reserved byte 5, counting from 0, as BEP 10 says
        assert.are.equal("\0\0\0\0\0\16\0\0", PeerWire.handshake(INFO_HASH, PEER_ID, true):sub(21, 28))

        assert.are.same(
            { extensions = true, info_hash = INFO_HASH, peer_id = PEER_ID },
            PeerWire.parseHandshake(PeerWire.handshake(INFO_HASH, PEER_ID, true))
        )
        assert.is_false(PeerWire.parseHandshake(handshake).extensions)
        assert.is_nil(PeerWire.parseHandshake("HTTP/1.1 400 Bad Request\r\n" .. string.rep(" ", 42)))
        assert.is_nil(PeerWire.parseHandshake(handshake:sub(1, 67)))
    end)

    it("makes a peer id of 20 characters, starting as Kindle Fetch's (see BEP 20)", function()
        local id = PeerWire.peerId()
        assert.are.equal(20, #id)
        assert.matches("^%-KF%d%d%d%d%-[%w]+$", id)
    end)

    it("writes each message after its length and id", function()
        assert.are.equal("\0\0\0\0", PeerWire.keepAlive())
        assert.are.equal("\0\0\0\1\2", PeerWire.interested())
        assert.are.equal("\0\0\0\1\3", PeerWire.notInterested())
        assert.are.equal("\0\0\0\13\6\0\0\0\3\0\0\64\0\0\0\64\0", PeerWire.request(3, 16384, 16384))
        assert.are.equal("\0\0\0\13\8\0\0\0\3\0\0\0\0\0\0\64\0", PeerWire.cancel(3, 0, 16384))
        assert.are.equal("\0\0\0\4\20\0de", PeerWire.extended(0, "de"))
    end)

    it("reads each message back", function()
        local function parse(data)
            return PeerWire.parse(data:sub(5))
        end
        assert.are.same({ keep_alive = true }, parse(PeerWire.keepAlive()))
        assert.are.same({ id = PeerWire.UNCHOKE }, parse(PeerWire.message(PeerWire.UNCHOKE)))
        assert.are.same({ id = PeerWire.CHOKE }, parse(PeerWire.message(PeerWire.CHOKE)))
        assert.are.same(
            { id = PeerWire.HAVE, piece = 2911 },
            parse(PeerWire.message(PeerWire.HAVE, PeerWire.uint32(2911)))
        )
        assert.are.same(
            { id = PeerWire.BITFIELD, bitfield = "\255\128" },
            parse(PeerWire.message(PeerWire.BITFIELD, "\255\128"))
        )
        assert.are.same(
            { id = PeerWire.REQUEST, piece = 3, begin = 16384, length = 16384 },
            parse(PeerWire.request(3, 16384, 16384))
        )
        assert.are.same(
            { id = PeerWire.PIECE, piece = 1, begin = 32768, block = "data" },
            parse(PeerWire.message(PeerWire.PIECE, PeerWire.uint32(1) .. PeerWire.uint32(32768) .. "data"))
        )
        assert.are.same({ id = PeerWire.EXTENDED, extended_id = 3, payload = "de" }, parse(PeerWire.extended(3, "de")))
        -- and one it doesn't use, as it is
        assert.are.same({ id = 9, payload = "\26\225" }, parse(PeerWire.message(9, "\26\225")))
    end)

    it("turns down a message whose length doesn't fit its kind", function()
        for __, body in ipairs({
            "\0x",
            "\4\0\0\1",
            "\6\0\0\0\0",
            "\7\0\0\0\1\0\0",
            "\20",
        }) do
            local message, err = PeerWire.parse(body)
            assert.is_nil(message)
            assert.is_string(err)
        end
    end)

    it("says which pieces a bitfield has, the first piece the highest bit", function()
        local bitfield = "\160\1"
        local had = {}
        for piece = 0, 17 do
            if PeerWire.bitfieldHas(bitfield, piece) then
                table.insert(had, piece)
            end
        end
        assert.are.same({ 0, 2, 15 }, had)
    end)
end)
