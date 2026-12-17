local CurlUtil = require("util.curlutil")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local BackgroundProcess = require("util.backgroundprocess")
local TorrentMeta = require("util.torrentmeta")
local PeerWire = require("util.peerwire")
local PeerConnection = require("util.peerconnection")
local Tracker = require("util.tracker")

-- downloads one file of a torrent from its peers, in a process of its own, as HttpDownload does, leaving the files curl
-- would: the file's bytes appended to the .part file in order, a headers file with its size, and an exit code, so
-- Transfer follows it as it does any download; only the pieces holding the file are downloaded, each checked by its
-- hash, from several peers at once where there are several, and nothing is ever uploaded
local TorrentDownload = {}

-- what it exits with: curl's exit codes where curl has one for what went wrong, so Transfer treats them as it does
-- curl's (e.g. pausing while Wi-Fi's off), and others of its own (see TorrentSearch:explainDownloadFailure)
TorrentDownload.OK = 0
TorrentDownload.UNREACHABLE = 7
TorrentDownload.WRITE_FAILED = 23
TorrentDownload.STALLED = 28
TorrentDownload.DROPPED = 56
TorrentDownload.MISSING_PIECE = 201
TorrentDownload.BAD_PIECES = 202
TorrentDownload.WRONG_TORRENT = 203
TorrentDownload.NOT_BITTORRENT = 204

-- how many blocks are asked of each peer at once, as one at a time would wait a round trip for each, slow on
-- e-readers' Wi-Fi
TorrentDownload.PIPELINE = 8
-- how many times a piece can arrive damaged before it's given up on
TorrentDownload.MAX_BAD_PIECES = 3
-- how many times a peer that was sending can be connected to again once it drops
TorrentDownload.MAX_RECONNECTS = 3
-- how many peers are connected to at once
TorrentDownload.MAX_PEERS = 5
-- and how many can be connecting at once, as most of a public torrent's peers can't be reached, each taking a while
TorrentDownload.MAX_CONNECTING = 10
-- how long a peer a tracker gave can take to unchoke, in seconds: longer than the user's own computer, as one that's
-- busy only sends to a peer that never uploads in turns ("optimistic unchoking", every 30 seconds)
TorrentDownload.PUBLIC_UNCHOKE_TIME = 120
-- how many damaged pieces a peer can send before it's dropped
local MAX_STRIKES = 2
-- the longest wait for any peer, in seconds, before checking whether any has taken too long
local TICK = 1
-- the most messages read from a peer at a time, so one sending fast doesn't hold the others up
local MAX_MESSAGES = 64

-- what a peer that answered, but kept choking, is dropped with
local NEVER_UNCHOKED = "never unchoked"
-- the exit code for each way peers can fail before any sent anything, the most telling first
local FAILURES = {
    { PeerConnection.WRONG_TORRENT, TorrentDownload.WRONG_TORRENT },
    { PeerConnection.NOT_BITTORRENT, TorrentDownload.NOT_BITTORRENT },
    { NEVER_UNCHOKED, TorrentDownload.STALLED },
}

-- what a peer's connection is doing
local CONNECTING, HANDSHAKING, INTERESTED, READY = "connecting", "handshaking", "interested", "ready"

-- the exit code for a peer that was sending which stopped with err
local function droppedCode(err)
    return err == PeerConnection.TIMEOUT and TorrentDownload.STALLED or TorrentDownload.DROPPED
end

-- note down the headers curl would have been sent, with the file's size, so Transfer shows how much has arrived
local function writeHeaders(headers_file, length)
    if headers_file then
        FileUtil.writeFile(headers_file, string.format("HTTP/1.1 200 OK\r\ncontent-length: %d\r\n\r\n", length))
    end
end

-- the pieces first to last of a torrent, asked of peers a block at a time, several blocks at once, and running on
-- into the pieces after the one being waited on; the blocks are kept until their piece is whole, so only the piece
-- being waited on and a few blocks after it for each peer are ever held
local Fetch = {}
Fetch.__index = Fetch

-- (blocks are numbered across the torrent, so a block of a piece is piece * BLOCKS_PER_PIECE + its place in it)
local BLOCKS_PER_PIECE = TorrentMeta.MAX_PIECE_LENGTH / PeerWire.BLOCK_SIZE

function Fetch.new(torrent, first, last, pipeline)
    return setmetatable({
        torrent = torrent,
        last = last,
        pipeline = pipeline,
        -- the piece being waited on, the next to be handed over
        piece = first,
        -- the blocks asked for that haven't arrived, by number, each the peer it was asked of
        asked = {},
        -- the blocks that have arrived, and the peers that sent them, by piece then place in it
        held = {},
        senders = {},
        -- by piece, its first block that may not yet have arrived or been asked for
        hint = {},
    }, Fetch)
end

-- the number of blocks in the piece
function Fetch:blockCount(piece)
    return math.ceil(TorrentMeta.pieceSize(self.torrent, piece) / PeerWire.BLOCK_SIZE)
end

-- whether the block has arrived
function Fetch:has(piece, block)
    return self.held[piece] ~= nil and self.held[piece][block] ~= nil
end

-- how far into the torrent blocks can be asked for, in bytes: not far past the piece waited on, as each peer asks
-- for a few blocks ahead
function Fetch:reach(peers)
    return (self.piece + 1) * self.torrent.piece_length + self.pipeline * PeerWire.BLOCK_SIZE * math.max(1, peers)
end

-- the first block of the piece neither arrived nor asked for, or nil where there's none
function Fetch:freeBlock(piece)
    local count = self:blockCount(piece)
    local block = self.hint[piece] or 0
    while block < count and (self:has(piece, block) or self.asked[piece * BLOCKS_PER_PIECE + block]) do
        block = block + 1
    end
    self.hint[piece] = block
    return block < count and block or nil
end

-- the next block to ask of the peer: one of a piece it has, within reach, or nil where there's none
function Fetch:nextBlockFor(peer, reach)
    local plen = self.torrent.piece_length
    for piece = self.piece, self.last do
        if piece * plen >= reach then
            return nil
        end
        if peer.connection:hasPiece(piece) then
            local block = self:freeBlock(piece)
            if block and piece * plen + block * PeerWire.BLOCK_SIZE < reach then
                return piece, block
            end
        end
    end
end

-- ask the peer for blocks until as many are waited on as the pipeline takes, with peers the number sending: true, or
-- nil and what went wrong
function Fetch:ask(peer, peers)
    local reach = self:reach(peers)
    while peer.waiting < self.pipeline do
        local piece, block = self:nextBlockFor(peer, reach)
        if not piece then
            return true
        end
        local begin = block * PeerWire.BLOCK_SIZE
        local length = math.min(PeerWire.BLOCK_SIZE, TorrentMeta.pieceSize(self.torrent, piece) - begin)
        local sent, err = peer.connection:send(PeerWire.request(piece, begin, length))
        if not sent then
            return nil, err
        end
        self.asked[piece * BLOCKS_PER_PIECE + block] = peer
        peer.waiting = peer.waiting + 1
    end
    return true
end

-- forget what the peer was asked for, to ask for it again, as a peer does once it chokes, or of another peer
function Fetch:forget(peer)
    for number, asked in pairs(self.asked) do
        if asked == peer then
            self.asked[number] = nil
            local piece, block = math.floor(number / BLOCKS_PER_PIECE), number % BLOCKS_PER_PIECE
            self.hint[piece] = math.min(self.hint[piece] or 0, block)
        end
    end
    peer.waiting = 0
end

-- keep a block the peer sent, where it's one still wanted (one asked for before a choke, or of another peer, can still
-- arrive)
function Fetch:keep(message, peer)
    local piece, begin = message.piece, message.begin
    if piece < self.piece or piece > self.last or begin % PeerWire.BLOCK_SIZE ~= 0 then
        return
    end
    local block = begin / PeerWire.BLOCK_SIZE
    local size = TorrentMeta.pieceSize(self.torrent, piece)
    if self:has(piece, block) or begin >= size or #message.block ~= math.min(PeerWire.BLOCK_SIZE, size - begin) then
        return
    end
    self.held[piece] = self.held[piece] or {}
    self.senders[piece] = self.senders[piece] or {}
    self.held[piece][block] = message.block
    self.senders[piece][block] = peer
    local number = piece * BLOCKS_PER_PIECE + block
    local asked = self.asked[number]
    if asked then
        self.asked[number] = nil
        asked.waiting = asked.waiting - 1
    end
end

-- the piece waited on, where all of it has arrived, then whether it matched its hash, and its bytes where it did or
-- the peers that sent it where it didn't; the piece after it is then waited on where it did, or the piece is asked for
-- again where it didn't
function Fetch:take()
    local piece = self.piece
    local count = self:blockCount(piece)
    local blocks = self.held[piece]
    for block = 0, count - 1 do
        if not blocks or not blocks[block] then
            return nil
        end
    end
    local data = table.concat(blocks, "", 0, count - 1)
    local senders = self.senders[piece]
    self.held[piece], self.senders[piece], self.hint[piece] = nil, nil, nil
    if not TorrentMeta.checkPiece(self.torrent, piece, data) then
        local peers = {}
        for __, peer in pairs(senders) do
            peers[peer] = true
        end
        return piece, false, peers
    end
    self.piece = piece + 1
    return piece, true, data
end

-- the peers of a download, those connected to and those still to try, found where need be by asking trackers
local Swarm = {}
Swarm.__index = Swarm

function Swarm.new(torrent, fetch, left, opts)
    local socket = (opts.select and opts.clock) and {} or require("socket")
    local swarm = setmetatable({
        torrent = torrent,
        fetch = fetch,
        left = left,
        opts = opts,
        info_hash = TorrentMeta.fromHex(torrent.info_hash),
        select = opts.select or socket.select,
        clock = opts.clock or socket.gettime,
        -- the peers connected to (or connecting), and the addresses still to try, the given ones first
        active = {},
        candidates = {},
        tried = {},
        given = {},
        trackers = opts.trackers or {},
        next_tracker = 1,
        -- what went wrong for peers, and for the last that was sending, and how many times one was tried again
        failures = {},
        reconnects = 0,
        banned = {},
    }, Swarm)
    for __, address in ipairs(opts.peers or {}) do
        swarm.given[address] = true
        swarm:addCandidate(address)
    end
    return swarm
end

function Swarm:addCandidate(address)
    if not self.tried[address] and not self.banned[address] then
        self.tried[address] = true
        table.insert(self.candidates, address)
    end
end

-- whether every address given has been tried and dropped, so trackers are asked, or there were none
function Swarm:givenFailed()
    for __, address in ipairs(self.candidates) do
        if self.given[address] then
            return false
        end
    end
    for __, peer in ipairs(self.active) do
        if self.given[peer.address] then
            return false
        end
    end
    return true
end

-- whether no peer is part of the way through connecting or handshaking, whose time to would run out while a tracker's
-- waited for
function Swarm:settled()
    for __, peer in ipairs(self.active) do
        if peer.state == CONNECTING or peer.state == HANDSHAKING then
            return false
        end
    end
    return true
end

-- how long the peer can take to unchoke: a while longer where a tracker gave it (see PUBLIC_UNCHOKE_TIME)
function Swarm:unchokeTime(peer)
    if self.given[peer.address] then
        return self.opts.stall_time
    end
    return math.max(self.opts.stall_time, TorrentDownload.PUBLIC_UNCHOKE_TIME)
end

-- ask the next tracker for peers, where the given ones have all failed and none is being waited for: whether there
-- was one to ask
function Swarm:announce()
    if self.next_tracker > #self.trackers or not self:givenFailed() or not self:settled() then
        return false
    end
    local url = self.trackers[self.next_tracker]
    self.next_tracker = self.next_tracker + 1
    local announce = self.opts.announce or Tracker.announce
    local peers = announce(url, self.info_hash, self.opts.peer_id, self.left, { fetch = self.opts.fetch })
    for __, address in ipairs(peers or {}) do
        self:addCandidate(address)
    end
    return true
end

-- start connecting to the address
function Swarm:start(address)
    local connection, err = PeerConnection.start(address, self.info_hash, self.opts.peer_id, {
        tcp = self.opts.tcp,
        select = self.select,
    })
    if not connection then
        self.failures[err] = true
        return
    end
    local peer = { address = address, connection = connection, waiting = 0, strikes = 0 }
    table.insert(self.active, peer)
    if connection.connecting then
        peer.state, peer.deadline = CONNECTING, self.clock() + PeerConnection.connectTimeout(address)
    else
        self:startHandshake(peer)
    end
end

function Swarm:startHandshake(peer)
    local ok, err = peer.connection:startHandshake()
    if not ok then
        return self:drop(peer, err)
    end
    peer.state, peer.deadline = HANDSHAKING, self.clock() + self.opts.stall_time
end

-- stop downloading from the peer, as err says, to try again where it was sending, unless banned
function Swarm:drop(peer, err, banned)
    for i, active in ipairs(self.active) do
        if active == peer then
            table.remove(self.active, i)
            break
        end
    end
    peer.connection:close()
    peer.dropped = true
    self.fetch:forget(peer)
    -- (and whether it had the piece waited on, as a public torrent's peers may not)
    local has = peer.connection.said_pieces and peer.connection:hasPiece(self.fetch.piece)
    LogUtil.info(
        "stopped downloading from the peer",
        peer.address .. ":",
        err,
        has and "(it had the piece needed)" or ""
    )
    if banned then
        self.banned[peer.address] = true
    elseif peer.was_ready then
        self.lost_err = err
        if self.reconnects < TorrentDownload.MAX_RECONNECTS then
            self.reconnects = self.reconnects + 1
            table.insert(self.candidates, peer.address)
        end
    else
        self.failures[err] = true
    end
end

-- read what the peer has sent, as far as it's arrived
function Swarm:read(peer)
    local connection = peer.connection
    if peer.state == HANDSHAKING then
        local ok, err = connection:finishHandshake()
        if not ok then
            if err ~= PeerConnection.TIMEOUT then
                self:drop(peer, err)
            end
            return
        end
        local sent, send_err = connection:send(PeerWire.interested())
        if not sent then
            return self:drop(peer, send_err)
        end
        LogUtil.info("connected to the peer", peer.address)
        peer.state, peer.deadline = INTERESTED, self.clock() + self:unchokeTime(peer)
    end
    for __ = 1, MAX_MESSAGES do
        local message, err = connection:receive()
        if not message then
            if err ~= PeerConnection.TIMEOUT then
                self:drop(peer, err)
            end
            return
        end
        peer.heard = self.clock()
        if message.id == PeerWire.PIECE then
            self.fetch:keep(message, peer)
        elseif message.id == PeerWire.CHOKE then
            self.fetch:forget(peer)
            peer.state, peer.deadline = INTERESTED, self.clock() + self:unchokeTime(peer)
        elseif message.id == PeerWire.UNCHOKE and peer.state == INTERESTED then
            peer.state, peer.was_ready = READY, true
        end
    end
end

-- drop the peers that have taken too long: to connect, handshake or unchoke, or to send what they were asked for
function Swarm:dropSlow()
    local now = self.clock()
    for i = #self.active, 1, -1 do
        local peer = self.active[i]
        if peer.state == READY then
            if peer.waiting > 0 and now - peer.heard > self.opts.stall_time then
                self:drop(peer, PeerConnection.TIMEOUT)
            end
        elseif now > peer.deadline then
            self:drop(peer, peer.state == INTERESTED and NEVER_UNCHOKED or PeerConnection.TIMEOUT)
        end
    end
end

-- whether a peer can still be heard from or tried, or trackers asked
function Swarm:hasHope()
    return #self.active > 0 or #self.candidates > 0 or (self.next_tracker <= #self.trackers and self:givenFailed())
end

-- whether none of the peers that may be has the piece: none still connecting, none yet to say what it has, none to
-- try, and none that has it
function Swarm:nobodyHas(piece)
    if #self.candidates > 0 or (self.next_tracker <= #self.trackers and self:givenFailed()) then
        return false
    end
    for __, peer in ipairs(self.active) do
        local connection = peer.connection
        if peer.state == CONNECTING or peer.state == HANDSHAKING or connection:hasPiece(piece) then
            return false
        elseif peer.state == INTERESTED and not connection.said_pieces then
            return false
        end
    end
    return #self.active > 0
end

-- the exit code for having no peers left to download from
function Swarm:failureCode()
    if self.lost_err then
        return droppedCode(self.lost_err)
    end
    for __, failure in ipairs(FAILURES) do
        if self.failures[failure[1]] then
            return failure[2]
        end
    end
    return TorrentDownload.UNREACHABLE
end

-- connect to more peers, ask those sending for blocks, and wait for any to send something: nil, or an exit code once
-- whether to connect to another peer: fewer than MAX_PEERS have connected, and fewer than MAX_CONNECTING are connecting
function Swarm:wantsPeers()
    local connecting = 0
    for __, peer in ipairs(self.active) do
        connecting = connecting + (peer.state == CONNECTING and 1 or 0)
    end
    return #self.active - connecting < TorrentDownload.MAX_PEERS and connecting < TorrentDownload.MAX_CONNECTING
end

-- it can't carry on
function Swarm:step()
    while self:wantsPeers() and (#self.candidates > 0 or self:announce()) do
        if #self.candidates > 0 then
            self:start(table.remove(self.candidates, 1))
        end
    end
    if not self:hasHope() then
        return self:failureCode()
    elseif self:nobodyHas(self.fetch.piece) then
        LogUtil.warn("none of the peers has piece", self.fetch.piece)
        return TorrentDownload.MISSING_PIECE
    end

    local sending = 0
    for __, peer in ipairs(self.active) do
        sending = sending + (peer.state == READY and 1 or 0)
    end
    local reading, writing, by_socket = {}, {}, {}
    for __, peer in ipairs(self.active) do
        if peer.state == READY then
            local ok, err = self.fetch:ask(peer, sending)
            if not ok then
                self:drop(peer, err)
            end
        end
    end
    for __, peer in ipairs(self.active) do
        by_socket[peer.connection.sock] = peer
        table.insert(peer.state == CONNECTING and writing or reading, peer.connection.sock)
    end
    local readable, writable = self.select(reading, writing, TICK)
    for __, sock in ipairs(writable or {}) do
        local peer = by_socket[sock]
        local ok, err = peer.connection:finishConnecting()
        if ok then
            self:startHandshake(peer)
        else
            self:drop(peer, err)
        end
    end
    for __, sock in ipairs(readable or {}) do
        local peer = by_socket[sock]
        -- (unless dropped since)
        if peer and not peer.dropped and peer.state ~= CONNECTING then
            self:read(peer)
        end
    end
    self:dropSlow()
end

-- download the torrent's file (see TorrentMeta) to part_path in this process, from opts.peers (each host:port), then
-- the peers opts.trackers give where those can't be downloaded from, as start says: the exit code
function TorrentDownload.download(torrent, file, part_path, opts)
    local position = opts.resume and FileUtil.getSize(part_path) or 0
    if position > file.length then
        position = 0
    end
    local out = io.open(part_path, position > 0 and "ab" or "wb")
    if not out then
        LogUtil.warn("could not write", part_path, "to download to")
        return TorrentDownload.WRITE_FAILED
    end
    writeHeaders(opts.headers_file, file.length)
    if position == file.length then
        out:close()
        return TorrentDownload.OK
    end

    local first = TorrentMeta.pieceAt(torrent, file, position)
    local last = select(2, TorrentMeta.pieceSpan(torrent, file))
    LogUtil.info(
        string.format(
            "downloading pieces %d to %d of %d for %s, from byte %d",
            first,
            last,
            torrent.piece_count,
            TorrentMeta.pathText(file),
            position
        )
    )
    local fetch = Fetch.new(torrent, first, last, opts.pipeline or TorrentDownload.PIPELINE)
    local swarm = Swarm.new(torrent, fetch, file.length - position, opts)
    local bad, code = {}, TorrentDownload.OK
    while fetch.piece <= last and code == TorrentDownload.OK do
        code = swarm:step() or code
        -- hand over the file's bytes in each piece that's whole, from where it got to
        -- (data being the piece's bytes where it matched its hash, or the peers that sent it where it didn't)
        local piece, matched, data = fetch:take()
        while piece and code == TorrentDownload.OK do
            if matched then
                local from, length = TorrentMeta.sliceOf(torrent, file, piece)
                local skip = math.max(0, position - (piece * torrent.piece_length + from - file.offset))
                if not out:write(data:sub(from + skip + 1, from + length)) or not out:flush() then
                    LogUtil.warn("could not write the downloaded book to", part_path)
                    code = TorrentDownload.WRITE_FAILED
                end
                position = piece * torrent.piece_length + from + length - file.offset
                piece, matched, data = fetch:take()
            else
                bad[piece] = (bad[piece] or 0) + 1
                LogUtil.warn("piece", piece, "didn't match its hash,", bad[piece], "times")
                if bad[piece] >= TorrentDownload.MAX_BAD_PIECES then
                    code = TorrentDownload.BAD_PIECES
                end
                -- (each peer that sent part of it struck, and dropped once it's sent too many)
                for peer in pairs(data) do
                    peer.strikes = peer.strikes + 1
                    if peer.strikes >= MAX_STRIKES and #swarm.active > 1 then
                        swarm:drop(peer, "sent damaged pieces", true)
                    end
                end
                piece = nil
            end
        end
    end
    for __, peer in ipairs(swarm.active) do
        peer.connection:close()
    end
    out:close()
    return code
end

-- download the file with the index from the torrent to part_path in the background, as CurlUtil.startDownload does,
-- from opts.peers, carrying on from what's in part_path where opts.resume: its pid and exit file, or nil and why
function TorrentDownload.start(torrent, file_index, part_path, opts)
    local file = torrent.files[file_index]
    local exit_file = CurlUtil.createExitFile()
    local pid, err = BackgroundProcess.run("downloading over BitTorrent", function()
        math.randomseed(os.time())
        opts.peer_id = opts.peer_id or PeerWire.peerId()
        return TorrentDownload.download(torrent, file, part_path, opts)
    end, exit_file)
    if not pid then
        return nil, err
    end
    return pid, exit_file
end

return TorrentDownload
