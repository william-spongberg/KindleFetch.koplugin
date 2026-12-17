local Bencode = require("util.bencode")
local Magnet = require("util.magnet")
local PeerWire = require("util.peerwire")
local LogUtil = require("util.logutil")
local StringUtil = require("util.stringutil")

-- a connection to a peer of a torrent (see PeerWire), over a TCP socket, or anything with luasocket's send, receive and
-- close, keeping what the peer has said: which pieces it has, whether it's choking this end, and its extensions
local PeerConnection = {}
PeerConnection.__index = PeerConnection

-- the longest message read, as one longer is a peer gone wrong: enough for a block, or a big torrent's bitfield
PeerConnection.MAX_MESSAGE_LENGTH = 1024 * 1024
-- what went wrong, as luasocket says it, or as the peer did
PeerConnection.TIMEOUT = "timeout"
PeerConnection.CLOSED = "closed"
PeerConnection.REFUSED = "refused"
PeerConnection.WRONG_TORRENT = "wrong torrent"
PeerConnection.NOT_BITTORRENT = "not bittorrent"
-- how long a peer can take to connect: one on the local network quickly answers or never will (as Request has it), but
-- one on the internet can take a while
PeerConnection.LOCAL_CONNECT_TIMEOUT = 5
PeerConnection.CONNECT_TIMEOUT = 15

-- how long the peer at address can take to connect (see CONNECT_TIMEOUT)
function PeerConnection.connectTimeout(address)
    return StringUtil.isLocalUrl("http://" .. address) and PeerConnection.LOCAL_CONNECT_TIMEOUT
        or PeerConnection.CONNECT_TIMEOUT
end

-- the connection over sock to the peer at address, for the torrent with the info hash (20 bytes), as peer_id
function PeerConnection.new(sock, address, info_hash, peer_id)
    return setmetatable({
        sock = sock,
        address = address,
        info_hash = info_hash,
        peer_id = peer_id,
        -- the pieces it has said it has since its bitfield, by piece
        have = {},
        bitfield = "",
        has_all = false,
        -- as every peer starts out choking the other
        choked = true,
        -- the bytes of a message read before the socket timed out, to carry on from
        buffered = "",
    }, PeerConnection)
end

-- connect to the peer at address (host:port), waiting opts.connect_timeout seconds (or as connectTimeout says), then
-- opts.timeout for each message: the connection, or nil and what went wrong (see TIMEOUT); opts.tcp makes the socket,
-- as specs give
function PeerConnection.connect(address, info_hash, peer_id, opts)
    local host, port = Magnet.splitPeerAddress(address)
    local sock, err = (opts.tcp or require("socket").tcp)()
    if not sock then
        return nil, err
    end
    sock:settimeout(opts.connect_timeout or PeerConnection.connectTimeout(address))
    local ok, connect_err = sock:connect(host, port)
    if not ok then
        sock:close()
        LogUtil.info("couldn't connect to the peer", address .. ":", tostring(connect_err))
        return nil, connect_err == "timeout" and PeerConnection.TIMEOUT or PeerConnection.REFUSED
    end
    sock:settimeout(opts.timeout)
    return PeerConnection.new(sock, address, info_hash, peer_id)
end

-- start connecting to the peer at address without waiting for it (see finishConnecting), as connect says: the
-- connection, connected or still connecting (as its connecting says), or nil and what went wrong; its socket never
-- waits from then on, so it's read once select (as luasocket's socket.select, opts.select) says it can be
function PeerConnection.start(address, info_hash, peer_id, opts)
    local host, port = Magnet.splitPeerAddress(address)
    local sock, err = (opts.tcp or require("socket").tcp)()
    if not sock then
        return nil, err
    end
    sock:settimeout(0)
    local ok, connect_err = sock:connect(host, port)
    if not ok and connect_err ~= "timeout" then
        sock:close()
        LogUtil.info("couldn't connect to the peer", address .. ":", tostring(connect_err))
        return nil, PeerConnection.REFUSED
    end
    local connection = PeerConnection.new(sock, address, info_hash, peer_id)
    connection.connecting = not ok
    connection.host, connection.port = host, port
    connection.select = opts.select
    return connection
end

-- once its socket can be written to, whether it connected: true, or nil and REFUSED
function PeerConnection:finishConnecting()
    local ok, err = self.sock:connect(self.host, self.port)
    if ok or err == "already connected" then
        self.connecting = false
        return true
    end
    LogUtil.info("couldn't connect to the peer", self.address .. ":", tostring(err))
    return nil, PeerConnection.REFUSED
end

-- how long a send can wait for the socket to take more, when it never waits otherwise (see start)
local SEND_WAIT = 5

-- send data: true, or nil and what went wrong
function PeerConnection:send(data)
    local sent, waited = 0, 0
    while sent < #data do
        local last, err, partly = self.sock:send(data, sent + 1)
        if not last then
            if not partly or partly < sent + 1 then
                -- (where its socket never waits, waiting for it to take more)
                if err ~= "timeout" or not self.select or waited >= SEND_WAIT then
                    return nil, err == "timeout" and PeerConnection.TIMEOUT or PeerConnection.CLOSED
                end
                self.select(nil, { self.sock }, 1)
                waited = waited + 1
                partly = sent
            end
            last = partly
        end
        sent = last
    end
    return true
end

-- the next n bytes from the peer, keeping those read when it times out for next time, or nil and what went wrong
function PeerConnection:read(n)
    while #self.buffered < n do
        local data, err, partly = self.sock:receive(n - #self.buffered)
        self.buffered = self.buffered .. (data or partly or "")
        if not data then
            if #self.buffered >= n then
                break
            end
            return nil, err == "timeout" and PeerConnection.TIMEOUT or PeerConnection.CLOSED
        end
    end
    local read = self.buffered:sub(1, n)
    self.buffered = self.buffered:sub(n + 1)
    return read
end

-- swap handshakes, the peer's saying it's of the same torrent, saying this end takes extensions where asked:
-- true, or nil and what went wrong
function PeerConnection:handshake(extensions)
    local sent, err = self:startHandshake(extensions)
    if not sent then
        return nil, err
    end
    return self:finishHandshake()
end

-- send the handshake, saying this end takes extensions where asked: true, or nil and what went wrong
function PeerConnection:startHandshake(extensions)
    return self:send(PeerWire.handshake(self.info_hash, self.peer_id, extensions))
end

-- read the peer's handshake, saying it's of the same torrent: true, or nil and what went wrong (TIMEOUT where it
-- hasn't all arrived yet, what has kept for next time)
function PeerConnection:finishHandshake()
    local data, read_err = self:read(PeerWire.HANDSHAKE_LENGTH)
    if read_err == PeerConnection.CLOSED and self.buffered == "" then
        -- (as torrent apps close the connection, saying nothing, to a peer asking for a torrent they aren't seeding)
        LogUtil.warn("the peer", self.address, "closed the connection at the handshake, so isn't seeding this torrent")
        return nil, PeerConnection.WRONG_TORRENT
    elseif not data then
        return nil, read_err
    end
    local handshake = PeerWire.parseHandshake(data)
    if not handshake then
        LogUtil.warn("the peer", self.address, "didn't answer as a BitTorrent client does")
        return nil, PeerConnection.NOT_BITTORRENT
    elseif handshake.info_hash ~= self.info_hash then
        LogUtil.warn("the peer", self.address, "isn't seeding this torrent")
        return nil, PeerConnection.WRONG_TORRENT
    end
    self.extensions = handshake.extensions
    return true
end

-- note what a message the peer sent says about it
function PeerConnection:note(message)
    local id = message.id
    if id == PeerWire.CHOKE then
        self.choked = true
    elseif id == PeerWire.UNCHOKE then
        self.choked = false
    elseif id == PeerWire.HAVE then
        self.have[message.piece] = true
        self.said_pieces = true
    elseif id == PeerWire.BITFIELD then
        self.bitfield = message.bitfield
        self.said_pieces = true
    elseif id == PeerWire.HAVE_ALL then
        self.has_all = true
        self.said_pieces = true
    elseif id == PeerWire.EXTENDED and message.extended_id == PeerWire.EXTENDED_HANDSHAKE then
        local extended = Bencode.decode(message.payload, { max_depth = 8 })
        self.extended = type(extended) == "table" and extended or {}
    end
end

-- the next message from the peer (see PeerWire.parse), noting what it says, or nil and what went wrong
function PeerConnection:receive()
    -- (its length kept where only part of it arrived before the socket timed out, as read keeps that part)
    if not self.pending_length then
        local length_bytes, err = self:read(4)
        if not length_bytes then
            return nil, err
        end
        self.pending_length = PeerWire.readUint32(length_bytes)
    end
    local length = self.pending_length
    if length > PeerConnection.MAX_MESSAGE_LENGTH then
        LogUtil.warn("the peer", self.address, "sent a message of", length, "bytes, more than a peer should")
        return nil, PeerConnection.CLOSED
    end
    local body, read_err = self:read(length)
    if not body then
        return nil, read_err
    end
    self.pending_length = nil
    local message, parse_err = PeerWire.parse(body)
    if not message then
        LogUtil.warn("the peer", self.address, "sent", parse_err)
        return nil, PeerConnection.CLOSED
    end
    self:note(message)
    return message
end

-- whether the peer has said it has the piece
function PeerConnection:hasPiece(piece)
    return self.has_all or self.have[piece] == true or PeerWire.bitfieldHas(self.bitfield, piece)
end

function PeerConnection:close()
    self.sock:close()
end

return PeerConnection
