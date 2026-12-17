local sha2 = require("ffi/sha2")
local Bencode = require("util.bencode")
local _ = require("gettext")

-- what a torrent holds, from its metainfo (its .torrent file): its files laid end to end as one run of bytes, cut into
-- pieces of equal size, each with its SHA-1 hash (see BEP 3); pieces are counted from 0, as BitTorrent does
local TorrentMeta = {}

-- the biggest metainfo read, as a big library's can be megabytes, but no more than that
TorrentMeta.MAX_SIZE = 32 * 1024 * 1024
-- the biggest piece downloaded, as each is held whole until it's checked, and e-readers haven't much memory
TorrentMeta.MAX_PIECE_LENGTH = 16 * 1024 * 1024
-- what a piece's hash is, in bytes
local HASH_LENGTH = 20

-- bytes as hexadecimal, in small letters, e.g. an info hash as magnet links and the settings have it
function TorrentMeta.toHex(bytes)
    return (bytes:gsub(".", function(c)
        return string.format("%02x", c:byte())
    end))
end

-- hexadecimal as the bytes it's written for, or nil where it isn't hexadecimal
function TorrentMeta.fromHex(hex)
    if type(hex) ~= "string" or #hex % 2 ~= 0 or hex:find("%X") then
        return nil
    end
    return (hex:gsub("%x%x", function(pair)
        return string.char(tonumber(pair, 16))
    end))
end

-- whether text is an info hash as it's kept: 40 hexadecimal digits in small letters
function TorrentMeta.isInfoHash(text)
    return type(text) == "string" and #text == 40 and text:find("^[%da-f]+$") ~= nil
end

-- the SHA-1 hash of data, in hexadecimal
local function sha1(data)
    return sha2.sha1(data):lower()
end

-- whether n is a whole number from 0 up
local function isCount(n)
    return type(n) == "number" and n >= 0 and n == math.floor(n)
end

-- the UTF-8 version of a field where it has one of the same kind (as name.utf-8), as older clients wrote names in
-- their own encoding
local function utf8Field(dictionary, key)
    local value = dictionary[key .. ".utf-8"]
    if value ~= nil and type(value) == type(dictionary[key]) then
        return value
    end
    return dictionary[key]
end

-- a file's path in the torrent as its parts, as written, or nil where it isn't one: each part a name of its own, as
-- they're only shown (never used to decide where to write), with "." and ".." in theirs written as _
local function pathOf(entry)
    local parts = utf8Field(entry, "path")
    if type(parts) ~= "table" or #parts == 0 then
        return nil
    end
    local path = {}
    for i, part in ipairs(parts) do
        if type(part) ~= "string" then
            return nil
        end
        part = part:gsub("[%c/\\]", "_")
        if part == "" or part == "." or part == ".." then
            part = "_"
        end
        path[i] = part
    end
    return path
end

-- whether a file is padding, there only so the next starts at a piece (see BEP 47), as hybrid torrents have
local function isPadding(entry, path)
    local attr = entry.attr
    if type(attr) == "string" and attr:find("p", 1, true) then
        return true
    end
    -- as older clients name them, without saying so
    return path[1] == ".pad" or (path[#path] or ""):find("^_____padding_file_") ~= nil
end

-- the torrent's files from its info dictionary, each with where it starts in the run of bytes, and their total length,
-- or nil and what's wrong
local function filesOf(info, name)
    if info.files == nil then
        if not isCount(info.length) then
            return nil
        end
        return { { index = 1, path = { name }, length = info.length, offset = 0, pad = false } }, info.length
    end
    if type(info.files) ~= "table" or #info.files == 0 then
        return nil
    end
    local files, offset = {}, 0
    for i, entry in ipairs(info.files) do
        local path = type(entry) == "table" and pathOf(entry)
        if not path or not isCount(entry.length) then
            return nil
        end
        files[i] = { index = i, path = path, length = entry.length, offset = offset, pad = isPadding(entry, path) }
        offset = offset + entry.length
    end
    return files, offset
end

-- the torrent from its info dictionary's bytes as they were sent (whose SHA-1 hash is its info hash), its values read
-- from them, or nil and what's wrong (to say why it can't be added)
local function fromInfo(info, info_bytes)
    if type(info) ~= "table" then
        return nil, _("it isn't a torrent")
    end
    local name = utf8Field(info, "name")
    if type(name) ~= "string" or name == "" then
        return nil, _("it isn't a torrent")
    end
    -- (only a v2 torrent's info has a file tree in place of its files and piece hashes)
    local version = info["meta version"]
    if info.pieces == nil and version == 2 then
        return nil, _("it's a BitTorrent v2 torrent, which Kindle Fetch can't download. Make it v1 or hybrid")
    end
    local piece_length, pieces = info["piece length"], info.pieces
    if not isCount(piece_length) or piece_length == 0 or type(pieces) ~= "string" or #pieces % HASH_LENGTH ~= 0 then
        return nil, _("it isn't a torrent")
    end
    if piece_length > TorrentMeta.MAX_PIECE_LENGTH then
        return nil,
            _("its pieces are too big to download on an e-reader. Create it with pieces of 256 KiB to 1 MiB instead")
    end
    name = name:gsub("[%c/\\]", "_")
    local files, total_length = filesOf(info, name)
    if not files then
        return nil, _("it isn't a torrent")
    end
    local piece_count = #pieces / HASH_LENGTH
    if piece_count ~= math.ceil(total_length / piece_length) then
        return nil, _("the torrent is damaged, as it doesn't have a hash for each of its pieces")
    end
    return {
        info_hash = sha1(info_bytes),
        name = name,
        -- whether it has a v2 part too (see BEP 52), which isn't needed, as its v1 part is downloaded
        hybrid = version == 2,
        files = files,
        multi_file = info.files ~= nil,
        total_length = total_length,
        piece_length = piece_length,
        piece_count = piece_count,
        pieces = pieces,
    }
end

-- the addresses of the metainfo's trackers, those in announce-list's tiers first (see BEP 12), each once
local function trackersOf(metainfo)
    local trackers, seen = {}, {}
    local function add(url)
        if type(url) == "string" and url:find("^%a[%w+.-]*://") and not seen[url] then
            seen[url] = true
            table.insert(trackers, url)
        end
    end
    if type(metainfo["announce-list"]) == "table" then
        for __, tier in ipairs(metainfo["announce-list"]) do
            for __, url in ipairs(type(tier) == "table" and tier or {}) do
                add(url)
            end
        end
    end
    add(metainfo.announce)
    return trackers
end

-- the torrent in the metainfo data (a .torrent file's), or nil and what's wrong, to say why it can't be added; its
-- trackers too, where it has any
function TorrentMeta.parse(data)
    if type(data) ~= "string" or #data > TorrentMeta.MAX_SIZE then
        return nil, _("it isn't a torrent")
    end
    local spans = {}
    local metainfo = Bencode.decode(data, { spans = spans })
    if type(metainfo) ~= "table" or type(metainfo.info) ~= "table" or not spans[metainfo.info] then
        return nil, _("it isn't a torrent")
    end
    -- the hash of the info dictionary as it was written, not written again, as that may change it
    local span = spans[metainfo.info]
    local torrent, err = fromInfo(metainfo.info, data:sub(span[1], span[2]))
    if torrent then
        torrent.trackers = trackersOf(metainfo)
    end
    return torrent, err
end

-- the torrent from its info dictionary's bytes alone, as BEP 9 sends them for a magnet link, or nil and what's wrong
function TorrentMeta.parseInfo(info_bytes)
    if type(info_bytes) ~= "string" or #info_bytes > TorrentMeta.MAX_SIZE then
        return nil, _("it isn't a torrent")
    end
    return fromInfo(Bencode.decode(info_bytes), info_bytes)
end

-- the metainfo for a torrent's info dictionary's bytes, to save as a .torrent file, with its trackers where given
function TorrentMeta.wrapInfo(info_bytes, trackers)
    if not trackers or #trackers == 0 then
        return "d4:info" .. info_bytes .. "e"
    end
    local tiers = {}
    for __, url in ipairs(trackers) do
        table.insert(tiers, Bencode.list({ url }))
    end
    return "d13:announce-list" .. Bencode.encode(Bencode.list(tiers)) .. "4:info" .. info_bytes .. "e"
end

-- the first and last pieces holding the file's bytes, or nil for a file with none
function TorrentMeta.pieceSpan(torrent, file)
    if file.length == 0 then
        return nil
    end
    return math.floor(file.offset / torrent.piece_length),
        math.floor((file.offset + file.length - 1) / torrent.piece_length)
end

-- the piece holding the file's byte at position (from 0), as when carrying on from that many bytes
function TorrentMeta.pieceAt(torrent, file, position)
    return math.floor((file.offset + position) / torrent.piece_length)
end

-- how many bytes the piece has: all but the last have the piece length, and the last what's left
function TorrentMeta.pieceSize(torrent, piece)
    if piece == torrent.piece_count - 1 then
        return torrent.total_length - piece * torrent.piece_length
    end
    return torrent.piece_length
end

-- where the file's part of the piece starts in it (from 0), and how many bytes it is
function TorrentMeta.sliceOf(torrent, file, piece)
    local piece_start = piece * torrent.piece_length
    local first = math.max(piece_start, file.offset)
    local last = math.min(piece_start + TorrentMeta.pieceSize(torrent, piece), file.offset + file.length)
    return first - piece_start, math.max(0, last - first)
end

-- the piece's SHA-1 hash, as 20 bytes
function TorrentMeta.pieceHash(torrent, piece)
    return torrent.pieces:sub(piece * HASH_LENGTH + 1, (piece + 1) * HASH_LENGTH)
end

-- whether data is the piece, by its hash, as nothing a peer sends is trusted
function TorrentMeta.checkPiece(torrent, piece, data)
    return #data == TorrentMeta.pieceSize(torrent, piece)
        and sha1(data) == TorrentMeta.toHex(TorrentMeta.pieceHash(torrent, piece))
end

-- the file's path in the torrent, its parts joined with /, as it's shown and searched
function TorrentMeta.pathText(file)
    return table.concat(file.path, "/")
end

return TorrentMeta
