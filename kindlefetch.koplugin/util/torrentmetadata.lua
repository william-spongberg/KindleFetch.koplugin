local Bencode = require("util.bencode")
local TorrentMeta = require("util.torrentmeta")
local PeerWire = require("util.peerwire")
local PeerConnection = require("util.peerconnection")
local LogUtil = require("util.logutil")
local Errors = require("util.errors")
local Tracker = require("util.tracker")
local sha2 = require("ffi/sha2")
local _ = require("gettext")

-- fetches a torrent's info dictionary from a peer seeding it, as a magnet link has only its info hash, using the
-- extension protocol (BEP 10) to ask for it a piece at a time (BEP 9)
local TorrentMetadata = {}

-- how big each piece of the metadata is, the last aside
TorrentMetadata.PIECE_SIZE = 16384
-- the id the peer's to send the metadata with, said in the extended handshake
TorrentMetadata.LOCAL_ID = 1
-- how many pieces are asked for at once
local PIPELINE = 8
-- how long the peer can take to send each message
TorrentMetadata.TIMEOUT = 20

TorrentMetadata.NO_EXTENSIONS =
    _("your computer's torrent app can't send torrents' details, so choose the torrent's .torrent file instead")
TorrentMetadata.NOT_SEEDED = _("your computer isn't seeding the magnet link's torrent. Start it in its torrent app")
TorrentMetadata.REFUSED = _("your computer's torrent app wouldn't send the torrent's details")
TorrentMetadata.DAMAGED = _("the torrent's details arrived damaged")

-- each way a peer can fail, the most telling first, with what's said for those PeerConnection gives
local FAILURES = {
    PeerConnection.WRONG_TORRENT,
    PeerConnection.NOT_BITTORRENT,
    TorrentMetadata.NO_EXTENSIONS,
    TorrentMetadata.REFUSED,
    TorrentMetadata.DAMAGED,
}
local SAID = {
    [PeerConnection.WRONG_TORRENT] = TorrentMetadata.NOT_SEEDED,
    [PeerConnection.NOT_BITTORRENT] = Errors.TORRENT_NOT_BITTORRENT,
}

-- read messages until the peer's extended handshake arrives: what it said (see BEP 10), or nil and what went wrong
local function awaitExtendedHandshake(connection)
    while not connection.extended do
        local message, err = connection:receive()
        if not message then
            return nil, err
        end
    end
    return connection.extended
end

-- the metadata's bytes from a peer that's said it has size bytes of it, to ask for with ut_id: or nil and why not
local function fetchPieces(connection, ut_id, size)
    local count = math.ceil(size / TorrentMetadata.PIECE_SIZE)
    local pieces, received, next_piece, waiting = {}, 0, 0, 0
    while received < count do
        while waiting < PIPELINE and next_piece < count do
            local request = Bencode.encode({ msg_type = 0, piece = next_piece })
            local sent, err = connection:send(PeerWire.extended(ut_id, request))
            if not sent then
                return nil, err
            end
            next_piece, waiting = next_piece + 1, waiting + 1
        end
        local message, err = connection:receive()
        if not message then
            return nil, err
        end
        if message.id == PeerWire.EXTENDED and message.extended_id == TorrentMetadata.LOCAL_ID then
            local header, data_start = Bencode.decode(message.payload, { trailing = true, max_depth = 2 })
            local piece = type(header) == "table" and header.piece
            if type(header) ~= "table" or type(piece) ~= "number" or piece < 0 or piece >= count then
                LogUtil.warn("the peer", connection.address, "sent metadata that isn't any piece of it")
                return nil, TorrentMetadata.DAMAGED
            elseif header.msg_type == 2 then
                LogUtil.warn("the peer", connection.address, "wouldn't send piece", piece, "of the metadata")
                return nil, TorrentMetadata.REFUSED
            elseif header.msg_type == 1 and not pieces[piece] then
                local data = message.payload:sub(data_start)
                local expected = math.min(TorrentMetadata.PIECE_SIZE, size - piece * TorrentMetadata.PIECE_SIZE)
                if #data ~= expected then
                    LogUtil.warn("piece", piece, "of the metadata is", #data, "bytes, not", expected)
                    return nil, TorrentMetadata.DAMAGED
                end
                pieces[piece] = data
                received, waiting = received + 1, waiting - 1
            end
        end
    end
    return table.concat(pieces, "", 0, count - 1)
end

-- the info dictionary's bytes from the peer at address, or nil and why not
local function fetchFrom(address, info_hash, peer_id, opts)
    local connection, err = PeerConnection.connect(address, TorrentMeta.fromHex(info_hash), peer_id, opts)
    if not connection then
        return nil, err
    end
    local info, fetch_err
    local ok, handshake_err = connection:handshake(true)
    if not ok then
        fetch_err = handshake_err
    elseif not connection.extensions then
        fetch_err = TorrentMetadata.NO_EXTENSIONS
    else
        local handshake = Bencode.encode({ m = { ut_metadata = TorrentMetadata.LOCAL_ID }, v = "Kindle Fetch" })
        ok, fetch_err = connection:send(PeerWire.extended(PeerWire.EXTENDED_HANDSHAKE, handshake))
        local extended
        if ok then
            extended, fetch_err = awaitExtendedHandshake(connection)
        end
        local ut_id = extended and type(extended.m) == "table" and extended.m.ut_metadata
        local size = extended and extended.metadata_size
        if extended and (type(ut_id) ~= "number" or ut_id < 1 or ut_id > 255) then
            fetch_err = TorrentMetadata.NO_EXTENSIONS
        elseif extended and (type(size) ~= "number" or size < 1 or size > TorrentMeta.MAX_SIZE) then
            LogUtil.warn("the peer", address, "says the metadata is", size, "bytes")
            fetch_err = TorrentMetadata.DAMAGED
        elseif extended then
            info, fetch_err = fetchPieces(connection, ut_id, size)
        end
    end
    connection:close()
    if info and sha2.sha1(info) ~= info_hash then
        LogUtil.warn("the metadata from", address, "doesn't match the info hash")
        return nil, TorrentMetadata.DAMAGED
    end
    return info, fetch_err
end

-- the most peers a tracker gives that are asked for the metadata, as most of a public torrent's can't be reached
local MAX_TRACKER_PEERS = 20

-- the .torrent file for the info hash, its metadata fetched from the first of the peers (each host:port) that sends
-- it, with opts as PeerConnection.connect takes, or nil and why not, as said to the user; with opts.trackers saved in
-- it, and asked for more peers where opts.ask_trackers and none of those given sends it
function TorrentMetadata.fetch(info_hash, peers, opts)
    local peer_id = PeerWire.peerId()
    local failures = {}
    opts = opts or {}
    opts.timeout = opts.timeout or TorrentMetadata.TIMEOUT
    local tried, queue = {}, {}
    for __, address in ipairs(peers) do
        table.insert(queue, address)
    end
    local next_tracker = 1
    local trackers = opts.ask_trackers and opts.trackers or {}
    while #queue > 0 or next_tracker <= #trackers do
        if #queue == 0 then
            local announce = opts.announce or Tracker.announce
            local found = announce(trackers[next_tracker], TorrentMeta.fromHex(info_hash), peer_id, 0, {
                fetch = opts.fetch,
            })
            next_tracker = next_tracker + 1
            for i = 1, math.min(#(found or {}), MAX_TRACKER_PEERS) do
                table.insert(queue, found[i])
            end
        end
        local address = table.remove(queue, 1)
        if address and not tried[address] then
            tried[address] = true
            local info, err = fetchFrom(address, info_hash, peer_id, opts)
            if info then
                LogUtil.info("fetched the metadata of", info_hash, "from", address, #info, "bytes")
                return TorrentMeta.wrapInfo(info, opts.trackers)
            end
            LogUtil.info("couldn't fetch the metadata of", info_hash, "from", address .. ":", err)
            failures[err] = true
        end
    end
    for __, failure in ipairs(FAILURES) do
        if failures[failure] then
            return nil, SAID[failure] or failure
        end
    end
    return nil, #trackers > 0 and Errors.TORRENT_NO_PEERS or Errors.TORRENT_UNREACHABLE
end

return TorrentMetadata
