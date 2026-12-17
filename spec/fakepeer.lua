-- a peer seeding a torrent, standing in for a torrent app in specs: a socket (as luasocket's) that answers what's sent
-- to it as a seeder would, each answer then read back with receive, with no network

local PeerWire = require("util.peerwire")
local Bencode = require("util.bencode")

local FakePeer = {}
FakePeer.__index = FakePeer

-- the peer, seeding content (the torrent's files laid end to end) as torrent (see TorrentMeta) says, with opts:
--   info_hash      the info hash it says it's seeding (the torrent's, as 20 bytes, unless set)
--   not_seeding    close the connection at the handshake, as torrent apps do when asked for a torrent they don't seed
--   missing        pieces it doesn't have, by piece
--   corrupt        how many times each piece is sent damaged, by piece
--   choke_after    the blocks it sends before choking, once, then unchoking when next waited on
--   close_after    the blocks it sends before closing the connection
--   split          send each message in two, its second part only once the socket has timed out waiting for it
--   never_unchoke  stay choking, however long it's waited on
--   metadata       the info dictionary's bytes, to send by BEP 9 (it says it takes extensions where given)
--   metadata_size  what it says the metadata's size is, where not metadata's
--   refuse_metadata  answer each request for metadata with a refusal
--   refuse         refuse the connection
function FakePeer.new(torrent, content, opts)
    opts = opts or {}
    return setmetatable({
        torrent = torrent,
        content = content,
        opts = opts,
        -- what it has sent that hasn't been read yet, and what's to be sent once it has (see split)
        inbound = "",
        later = {},
        -- what it has been sent that it hasn't made sense of yet
        outbound = "",
        handshaken = false,
        choking = true,
        blocks_sent = 0,
        pipelined = 0,
        requests = {},
        sent = {},
        closed = false,
        corrupted = {},
    }, FakePeer)
end

-- queue a message to be read, in two parts where opts.split says, the first with its length and part of the rest
function FakePeer:queue(data)
    if self.opts.split and #data > 5 then
        local split = math.floor(#data / 2) + 1
        self.inbound = self.inbound .. data:sub(1, split)
        table.insert(self.later, data:sub(split + 1))
    else
        self.inbound = self.inbound .. data
    end
end

-- the bitfield of the pieces it has
function FakePeer:bitfield()
    local bytes = {}
    for i = 0, math.ceil(self.torrent.piece_count / 8) - 1 do
        local byte = 0
        for bit = 0, 7 do
            local piece = i * 8 + bit
            if piece < self.torrent.piece_count and not (self.opts.missing or {})[piece] then
                byte = byte + 2 ^ (7 - bit)
            end
        end
        bytes[#bytes + 1] = string.char(byte)
    end
    return table.concat(bytes)
end

-- the metadata's bytes, or what it says their size is
function FakePeer:metadataSize()
    return self.opts.metadata_size or #self.opts.metadata
end

-- answer the handshake sent to it with its own, its bitfield, and (where it takes extensions) its extended handshake
function FakePeer:answerHandshake(data)
    local handshake = PeerWire.parseHandshake(data)
    if self.opts.not_seeding then
        self.closed = true
        return
    end
    self.client_extensions = handshake.extensions
    local info_hash = self.opts.info_hash or require("util.torrentmeta").fromHex(self.torrent.info_hash)
    self:queue(PeerWire.handshake(info_hash, "-TR4150-fakepeer0001", self.opts.metadata ~= nil))
    self:queue(PeerWire.message(PeerWire.BITFIELD, self:bitfield()))
    if self.opts.metadata and handshake.extensions then
        self:queue(
            PeerWire.extended(
                PeerWire.EXTENDED_HANDSHAKE,
                Bencode.encode({ m = { ut_metadata = 3 }, metadata_size = self:metadataSize(), v = "Fake 1.0" })
            )
        )
    end
end

-- answer a request for a block, unless choking, or (where opts say) choke, close or damage it
function FakePeer:answerRequest(message)
    if self.choking then
        return
    end
    if self.opts.close_after and self.blocks_sent >= self.opts.close_after then
        self.closed = true
        return
    end
    local start = message.piece * self.torrent.piece_length + message.begin
    local block = self.content:sub(start + 1, start + message.length)
    local times = (self.opts.corrupt or {})[message.piece] or 0
    if times > (self.corrupted[message.piece] or 0) and message.begin == 0 then
        self.corrupted[message.piece] = (self.corrupted[message.piece] or 0) + 1
        block = "X" .. block:sub(2)
    end
    self:queue(
        PeerWire.message(PeerWire.PIECE, PeerWire.uint32(message.piece) .. PeerWire.uint32(message.begin) .. block)
    )
    self.blocks_sent = self.blocks_sent + 1
    if self.opts.choke_after and self.blocks_sent == self.opts.choke_after then
        self.choking = true
        self.choked_once = true
        self:queue(PeerWire.message(PeerWire.CHOKE))
    end
end

-- answer a BEP 9 message, a request for a piece of the metadata
function FakePeer:answerMetadata(payload)
    local request = Bencode.decode(payload)
    local piece = request.piece
    if self.opts.refuse_metadata then
        self:queue(PeerWire.extended(self.client_metadata_id or 0, Bencode.encode({ msg_type = 2, piece = piece })))
        return
    end
    local data = self.opts.metadata:sub(piece * 16384 + 1, (piece + 1) * 16384)
    local header = Bencode.encode({ msg_type = 1, piece = piece, total_size = self:metadataSize() })
    -- (to the id the client named for ut_metadata in its extended handshake)
    self:queue(PeerWire.extended(self.client_metadata_id or 0, header .. data))
end

-- make sense of what's been sent to it, a message at a time, answering each
function FakePeer:answer()
    if not self.handshaken then
        if #self.outbound < PeerWire.HANDSHAKE_LENGTH then
            return
        end
        self:answerHandshake(self.outbound:sub(1, PeerWire.HANDSHAKE_LENGTH))
        self.outbound = self.outbound:sub(PeerWire.HANDSHAKE_LENGTH + 1)
        self.handshaken = true
    end
    while #self.outbound >= 4 do
        local length = PeerWire.readUint32(self.outbound)
        if #self.outbound < 4 + length then
            return
        end
        local message = PeerWire.parse(self.outbound:sub(5, 4 + length))
        self.outbound = self.outbound:sub(5 + length)
        table.insert(self.sent, message)
        if message.id == PeerWire.INTERESTED and not self.opts.never_unchoke then
            self.choking = false
            self:queue(PeerWire.message(PeerWire.UNCHOKE))
        elseif message.id == PeerWire.REQUEST then
            table.insert(self.requests, message)
            -- (asked for before what was asked for last has been read)
            if #self.inbound > 0 then
                self.pipelined = self.pipelined + 1
            end
            self:answerRequest(message)
        elseif message.id == PeerWire.EXTENDED and message.extended_id == PeerWire.EXTENDED_HANDSHAKE then
            local handshake = Bencode.decode(message.payload)
            self.client_metadata_id = handshake.m and handshake.m.ut_metadata
        elseif message.id == PeerWire.EXTENDED and message.extended_id == 3 then
            self:answerMetadata(message.payload)
        end
    end
end

-- the socket the client connects through
function FakePeer:socket()
    local peer = self
    local sock = {}
    function sock.settimeout() end
    function sock.connect()
        if peer.opts.refuse then
            return nil, "connection refused"
        end
        peer.connected = true
        return 1
    end
    function sock.send(_, data, i)
        if peer.closed then
            return nil, "closed", (i or 1) - 1
        end
        peer.outbound = peer.outbound .. data:sub(i or 1)
        peer:answer()
        return #data
    end
    function sock.receive(_, n)
        -- what was held back, once the socket has timed out waiting for it, or an unchoke after a choke
        if #peer.inbound == 0 and #peer.later > 0 and peer.timed_out then
            peer.timed_out = false
            peer.inbound = table.remove(peer.later, 1)
        elseif #peer.inbound == 0 and peer.choked_once and peer.choking then
            peer.choking = false
            peer:queue(PeerWire.message(PeerWire.UNCHOKE))
        end
        if #peer.inbound >= n then
            local data = peer.inbound:sub(1, n)
            peer.inbound = peer.inbound:sub(n + 1)
            return data
        end
        local partly = peer.inbound
        peer.inbound = ""
        peer.timed_out = true
        return nil, peer.closed and "closed" or "timeout", partly
    end
    function sock.close()
        peer.disconnected = true
    end
    -- whether there's anything to read, as select would say
    function sock.readable()
        return #peer.inbound > 0 or #peer.later > 0 or peer.closed or (peer.choked_once and peer.choking)
    end
    return sock
end

-- what reads sockets of these peers, as luasocket's socket.select does, the clock ({ now }) moved on by the time it
-- would have waited where none can be read
function FakePeer.select(clock)
    return function(reading, writing, timeout)
        local readable = {}
        for __, sock in ipairs(reading or {}) do
            if sock.readable() then
                table.insert(readable, sock)
            end
        end
        local writable = {}
        for __, sock in ipairs(writing or {}) do
            if not sock.writable or sock.writable() then
                table.insert(writable, sock)
            end
        end
        if #readable == 0 and #writable == 0 then
            clock.now = clock.now + (timeout or 0)
        end
        return readable, writable
    end
end

-- luasocket's socket module, as far as TorrentDownload uses it, reaching these peers (see network, which takes opts),
-- with a clock
function FakePeer.socketModule(peers, opts)
    local clock = { now = 0 }
    return {
        tcp = FakePeer.network(peers, opts),
        select = FakePeer.select(clock),
        gettime = function()
            return clock.now
        end,
        clock = clock,
    }
end

-- a peer that's there, but never answers, as most of a public torrent's are (see network)
FakePeer.SILENT = "silent"

-- what makes sockets for PeerConnection.connect (as luasocket's socket.tcp), reaching these peers by their addresses
-- (and never connecting to those SILENT), and refusing connections to any other; opts.on_connect(address, sock) is
-- told of each tried
function FakePeer.network(peers, opts)
    opts = opts or {}
    return function()
        local socket, silent
        local sock = {}
        function sock.settimeout() end
        function sock.connect(_, host, port)
            local address = (host:find(":", 1, true) and "[" .. host .. "]" or host) .. ":" .. port
            if opts.on_connect then
                opts.on_connect(address, sock)
            end
            if peers[address] == FakePeer.SILENT then
                silent = true
                return nil, "timeout"
            elseif not peers[address] then
                return nil, "connection refused"
            end
            socket = peers[address]:socket()
            return socket.connect()
        end
        -- whether it's connected, so can be written to, as select would say
        function sock.writable()
            return not silent
        end
        function sock.send(...)
            return socket.send(...)
        end
        function sock.receive(...)
            return socket.receive(...)
        end
        function sock.close()
            sock.closed = true
            if socket then
                socket.close()
            end
        end
        function sock.readable()
            return socket ~= nil and socket.readable()
        end
        return sock
    end
end

return FakePeer
