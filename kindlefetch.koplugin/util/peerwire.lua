-- the messages BitTorrent's peers send each other over TCP (see BEP 3), as bytes and back, with nothing sent or read
local PeerWire = {}

-- how a handshake starts: the protocol's name, after its length
PeerWire.PROTOCOL = "\19BitTorrent protocol"
PeerWire.HANDSHAKE_LENGTH = 68
-- what a piece is asked for in, as most clients refuse bigger requests, and some drop the connection
PeerWire.BLOCK_SIZE = 16 * 1024
-- how Kindle Fetch's peer id starts (see BEP 20): its two letters, then its version
PeerWire.CLIENT = "-KF0100-"

-- each message's id, after its length
PeerWire.CHOKE = 0
PeerWire.UNCHOKE = 1
PeerWire.INTERESTED = 2
PeerWire.NOT_INTERESTED = 3
PeerWire.HAVE = 4
PeerWire.BITFIELD = 5
PeerWire.REQUEST = 6
PeerWire.PIECE = 7
PeerWire.CANCEL = 8
-- (the Fast extension's, which a peer sends only if both say they can, see BEP 6; handled in case one does anyway)
PeerWire.HAVE_ALL = 14
PeerWire.HAVE_NONE = 15
-- the extension protocol's (see BEP 10), whose handshake is extended message 0
PeerWire.EXTENDED = 20
PeerWire.EXTENDED_HANDSHAKE = 0

-- the reserved byte, and its bit, saying a peer can take the extension protocol's messages (see BEP 10)
local EXTENSION_BYTE, EXTENSION_BIT = 6, 0x10

-- n as 4 bytes, the most significant first, as lengths and numbers are sent (without string.pack, as LuaJIT is 5.1)
function PeerWire.uint32(n)
    return string.char(
        math.floor(n / 0x1000000) % 0x100,
        math.floor(n / 0x10000) % 0x100,
        math.floor(n / 0x100) % 0x100,
        n % 0x100
    )
end

-- the number in the 4 bytes of data at pos
function PeerWire.readUint32(data, pos)
    pos = pos or 1
    local a, b, c, d = data:byte(pos, pos + 3)
    return ((a * 0x100 + b) * 0x100 + c) * 0x100 + d
end

-- a peer id for a session: Kindle Fetch's, then 12 letters and digits chosen at random (see BEP 20)
function PeerWire.peerId()
    local chars = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    local id = { PeerWire.CLIENT }
    for i = 1, 12 do
        local n = math.random(1, #chars)
        id[i + 1] = chars:sub(n, n)
    end
    return table.concat(id)
end

-- the handshake for the torrent with the info hash (20 bytes), from peer_id, saying where extensions are taken
-- (and no other reserved bit, as each means handling other messages, e.g. the Fast extension's)
function PeerWire.handshake(info_hash, peer_id, extensions)
    local reserved = { 0, 0, 0, 0, 0, 0, 0, 0 }
    if extensions then
        reserved[EXTENSION_BYTE] = EXTENSION_BIT
    end
    return PeerWire.PROTOCOL .. string.char(unpack(reserved)) .. info_hash .. peer_id
end

-- what a peer's handshake says: { info_hash, peer_id, extensions }, or nil where it isn't one
function PeerWire.parseHandshake(data)
    if type(data) ~= "string" or #data ~= PeerWire.HANDSHAKE_LENGTH or data:sub(1, 20) ~= PeerWire.PROTOCOL then
        return nil
    end
    local reserved = data:byte(20 + EXTENSION_BYTE)
    return {
        extensions = math.floor(reserved / EXTENSION_BIT) % 2 == 1,
        info_hash = data:sub(29, 48),
        peer_id = data:sub(49, 68),
    }
end

-- the message with the id and payload, as it's sent, after its length
function PeerWire.message(id, payload)
    payload = payload or ""
    return PeerWire.uint32(#payload + 1) .. string.char(id) .. payload
end

-- a message with nothing in it, sent to keep a connection open
function PeerWire.keepAlive()
    return PeerWire.uint32(0)
end

function PeerWire.interested()
    return PeerWire.message(PeerWire.INTERESTED)
end

function PeerWire.notInterested()
    return PeerWire.message(PeerWire.NOT_INTERESTED)
end

-- asking for length bytes of the piece from begin
function PeerWire.request(piece, begin, length)
    return PeerWire.message(
        PeerWire.REQUEST,
        PeerWire.uint32(piece) .. PeerWire.uint32(begin) .. PeerWire.uint32(length)
    )
end

-- no longer asking for what was asked for with request
function PeerWire.cancel(piece, begin, length)
    return PeerWire.message(
        PeerWire.CANCEL,
        PeerWire.uint32(piece) .. PeerWire.uint32(begin) .. PeerWire.uint32(length)
    )
end

-- an extension protocol message (see BEP 10): its id, as the peer named it in its extended handshake, and payload
function PeerWire.extended(extended_id, payload)
    return PeerWire.message(PeerWire.EXTENDED, string.char(extended_id) .. payload)
end

-- how long each message's payload is, by its id, where that's fixed
local PAYLOAD_LENGTHS = {
    [PeerWire.CHOKE] = 0,
    [PeerWire.UNCHOKE] = 0,
    [PeerWire.INTERESTED] = 0,
    [PeerWire.NOT_INTERESTED] = 0,
    [PeerWire.HAVE] = 4,
    [PeerWire.REQUEST] = 12,
    [PeerWire.CANCEL] = 12,
    [PeerWire.HAVE_ALL] = 0,
    [PeerWire.HAVE_NONE] = 0,
}

-- the message in body (what follows its length) as a table: { id } and what its kind has, e.g. { id = HAVE, piece },
-- { id = PIECE, piece, begin, block }, or { keep_alive = true } for an empty one; or nil and what's wrong with it
function PeerWire.parse(body)
    if body == "" then
        return { keep_alive = true }
    end
    local id, payload = body:byte(1), body:sub(2)
    local length = PAYLOAD_LENGTHS[id]
    if length and #payload ~= length then
        return nil, string.format("message %d with %d bytes rather than %d", id, #payload, length)
    end
    local message = { id = id }
    if id == PeerWire.HAVE then
        message.piece = PeerWire.readUint32(payload)
    elseif id == PeerWire.BITFIELD then
        message.bitfield = payload
    elseif id == PeerWire.REQUEST or id == PeerWire.CANCEL then
        message.piece, message.begin, message.length =
            PeerWire.readUint32(payload, 1), PeerWire.readUint32(payload, 5), PeerWire.readUint32(payload, 9)
    elseif id == PeerWire.PIECE then
        if #payload < 8 then
            return nil, "a piece message too short to say which piece"
        end
        message.piece, message.begin, message.block =
            PeerWire.readUint32(payload, 1), PeerWire.readUint32(payload, 5), payload:sub(9)
    elseif id == PeerWire.EXTENDED then
        if #payload < 1 then
            return nil, "an extended message without its id"
        end
        message.extended_id, message.payload = payload:byte(1), payload:sub(2)
    elseif not length then
        -- (one this doesn't use, e.g. a DHT port, kept as it is)
        message.payload = payload
    end
    return message
end

-- whether the bitfield (as a bitfield message sends it) says the peer has the piece
function PeerWire.bitfieldHas(bitfield, piece)
    local byte = bitfield:byte(math.floor(piece / 8) + 1)
    return byte ~= nil and math.floor(byte / 2 ^ (7 - piece % 8)) % 2 == 1
end

return PeerWire
