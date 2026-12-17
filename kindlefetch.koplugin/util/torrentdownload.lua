local CurlUtil = require("util.curlutil")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local BackgroundProcess = require("util.backgroundprocess")
local TorrentMeta = require("util.torrentmeta")
local PeerWire = require("util.peerwire")
local PeerConnection = require("util.peerconnection")

-- downloads one file of a torrent from its peers, in a process of its own, as HttpDownload does, leaving the files curl
-- would: the file's bytes appended to the .part file in order, a headers file with its size, and an exit code, so
-- Transfer follows it as it does any download; only the pieces holding the file are downloaded, each checked by its
-- hash, and nothing is ever uploaded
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

-- how many blocks are asked for at once, as one at a time would wait a round trip for each, slow on e-readers' Wi-Fi
TorrentDownload.PIPELINE = 8
-- how many times a piece can arrive damaged before it's given up on
TorrentDownload.MAX_BAD_PIECES = 3
-- how many times the connection can be made again once it drops
TorrentDownload.MAX_RECONNECTS = 3

-- what connecting failed with when a peer answered, but kept choking (see connect)
local NEVER_UNCHOKED = "never unchoked"
-- the exit code for each way connecting can fail, the most telling first (see connect)
local CONNECT_FAILURES = {
    { PeerConnection.WRONG_TORRENT, TorrentDownload.WRONG_TORRENT },
    { PeerConnection.NOT_BITTORRENT, TorrentDownload.NOT_BITTORRENT },
    { NEVER_UNCHOKED, TorrentDownload.STALLED },
}

-- read what the peer says (its bitfield first) until it unchokes this end: true, or nil and what went wrong
local function awaitUnchoke(connection)
    while connection.choked do
        local message, err = connection:receive()
        if not message then
            return nil, err == PeerConnection.TIMEOUT and NEVER_UNCHOKED or err
        end
    end
    return true
end

-- a connection to the first of the peers that answers, handshaken, told it's wanted and unchoking, or nil and the
-- exit code for why none could be connected to
local function connect(torrent, peers, opts)
    local failures = {}
    local info_hash = TorrentMeta.fromHex(torrent.info_hash)
    for __, address in ipairs(peers) do
        local connection, err = PeerConnection.connect(address, info_hash, opts.peer_id, {
            timeout = opts.stall_time,
            tcp = opts.tcp,
        })
        if connection then
            local ok, handshake_err = connection:handshake()
            if ok then
                ok, handshake_err = connection:send(PeerWire.interested())
            end
            if ok then
                ok, handshake_err = awaitUnchoke(connection)
            end
            if ok then
                LogUtil.info("connected to the peer", address)
                return connection
            end
            connection:close()
            err = handshake_err
        end
        LogUtil.info("couldn't download from the peer", address .. ":", err)
        failures[err] = true
    end
    for __, failure in ipairs(CONNECT_FAILURES) do
        if failures[failure[1]] then
            return nil, failure[2]
        end
    end
    return nil, TorrentDownload.UNREACHABLE
end

-- the exit code for a connection that stopped with err
local function droppedCode(err)
    return err == PeerConnection.TIMEOUT and TorrentDownload.STALLED or TorrentDownload.DROPPED
end

-- note down the headers curl would have been sent, with the file's size, so Transfer shows how much has arrived
local function writeHeaders(headers_file, length)
    if headers_file then
        FileUtil.writeFile(headers_file, string.format("HTTP/1.1 200 OK\r\ncontent-length: %d\r\n\r\n", length))
    end
end

-- the pieces first to last of a torrent, asked for from a peer a block at a time, several blocks at once and running
-- on into the pieces after the one being waited on, as one at a time would wait a round trip for each, slow on
-- e-readers' Wi-Fi; the blocks are kept until their piece is whole, so only the piece being waited on and a few blocks
-- after it are ever held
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
        -- the next block not yet asked for, and those to ask for again first, in order
        next_piece = first,
        next_block = 0,
        again = {},
        -- the blocks asked for that haven't arrived, by number, and how many
        asked = {},
        waiting = 0,
        -- the blocks that have arrived, by piece then place in it
        held = {},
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

-- whether a block can be asked for yet: it's in the pieces still to fetch, and not far past the piece waited on
function Fetch:withinReach(piece, block)
    local reach = (self.piece + 1) * self.torrent.piece_length + self.pipeline * PeerWire.BLOCK_SIZE
    return piece <= self.last and piece * self.torrent.piece_length + block * PeerWire.BLOCK_SIZE < reach
end

-- the next block to ask for, or nil where there's none yet
function Fetch:nextBlock()
    while #self.again > 0 do
        local number = table.remove(self.again, 1)
        local piece, block = math.floor(number / BLOCKS_PER_PIECE), number % BLOCKS_PER_PIECE
        if piece >= self.piece and not self:has(piece, block) and not self.asked[number] then
            return piece, block
        end
    end
    if not self:withinReach(self.next_piece, self.next_block) then
        return nil
    end
    local piece, block = self.next_piece, self.next_block
    self.next_block = block + 1
    if self.next_block >= self:blockCount(piece) then
        self.next_piece, self.next_block = piece + 1, 0
    end
    return piece, block
end

-- ask the peer for blocks until as many are waited on as the pipeline takes: true, or nil and what went wrong (or
-- MISSING_PIECE where the peer doesn't have one)
function Fetch:ask(connection)
    while not connection.choked and self.waiting < self.pipeline do
        local piece, block = self:nextBlock()
        if not piece then
            return true
        end
        if not connection:hasPiece(piece) then
            LogUtil.warn("the peer", connection.address, "doesn't have piece", piece)
            return nil, TorrentDownload.MISSING_PIECE
        end
        local begin = block * PeerWire.BLOCK_SIZE
        local length = math.min(PeerWire.BLOCK_SIZE, TorrentMeta.pieceSize(self.torrent, piece) - begin)
        local sent, err = connection:send(PeerWire.request(piece, begin, length))
        if not sent then
            return nil, err
        end
        self.asked[piece * BLOCKS_PER_PIECE + block] = true
        self.waiting = self.waiting + 1
    end
    return true
end

-- forget what was asked for, to ask for it again, as a peer does once it chokes, or of another connection
function Fetch:forgetAsked()
    local numbers = {}
    for number in pairs(self.asked) do
        table.insert(numbers, number)
    end
    table.sort(numbers)
    for i = #numbers, 1, -1 do
        table.insert(self.again, 1, numbers[i])
    end
    self.asked, self.waiting = {}, 0
end

-- keep a block that's arrived, where it's one still wanted (one asked for before a choke can still arrive)
function Fetch:keep(message)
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
    self.held[piece][block] = message.block
    local number = piece * BLOCKS_PER_PIECE + block
    if self.asked[number] then
        self.asked[number] = nil
        self.waiting = self.waiting - 1
    end
end

-- the piece waited on, where all of it has arrived, then whether it matched its hash; the piece after it is then
-- waited on where it did, or the piece is asked for again where it didn't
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
    self.held[piece] = nil
    if not TorrentMeta.checkPiece(self.torrent, piece, data) then
        for block = count - 1, 0, -1 do
            table.insert(self.again, 1, piece * BLOCKS_PER_PIECE + block)
        end
        return piece, false
    end
    self.piece = piece + 1
    return piece, true, data
end

-- download the torrent's file (see TorrentMeta) to part_path in this process, from opts.peers (each host:port), as
-- start says: the exit code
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

    local connection, code = connect(torrent, opts.peers, opts)
    if not connection then
        out:close()
        return code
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
    local bad, reconnects = {}, 0
    code = TorrentDownload.OK
    while fetch.piece <= last do
        local ok, err = fetch:ask(connection)
        local message
        if ok then
            message, err = connection:receive()
        end
        if err == TorrentDownload.MISSING_PIECE then
            code = err
            break
        elseif message and message.id == PeerWire.PIECE then
            fetch:keep(message)
        elseif message and message.id == PeerWire.CHOKE then
            fetch:forgetAsked()
        elseif not message then
            LogUtil.warn("lost the peer", connection.address, "at piece", fetch.piece .. ":", err)
            connection:close()
            fetch:forgetAsked()
            reconnects = reconnects + 1
            connection = reconnects <= TorrentDownload.MAX_RECONNECTS and connect(torrent, opts.peers, opts) or nil
            if not connection then
                code = droppedCode(err)
                break
            end
        end
        -- hand over the file's bytes in each piece that's whole, from where it got to
        local piece, matched, data = fetch:take()
        while piece do
            if matched then
                local from, length = TorrentMeta.sliceOf(torrent, file, piece)
                local skip = math.max(0, position - (piece * torrent.piece_length + from - file.offset))
                if not out:write(data:sub(from + skip + 1, from + length)) or not out:flush() then
                    LogUtil.warn("could not write the downloaded book to", part_path)
                    code = TorrentDownload.WRITE_FAILED
                    break
                end
                position = piece * torrent.piece_length + from + length - file.offset
                piece, matched, data = fetch:take()
            else
                bad[piece] = (bad[piece] or 0) + 1
                LogUtil.warn("piece", piece, "from", connection.address, "didn't match its hash,", bad[piece], "times")
                if bad[piece] >= TorrentDownload.MAX_BAD_PIECES then
                    code = TorrentDownload.BAD_PIECES
                end
                piece = nil
            end
        end
        if code ~= TorrentDownload.OK then
            break
        end
    end
    if connection then
        connection:close()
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
