local TorrentMeta = require("util.torrentmeta")
local _ = require("gettext")

-- reads magnet links, which name a torrent by its info hash, its metadata then fetched from a peer (see BEP 9)
local Magnet = {}

-- the letters base32 writes 5 bits with, as older magnet links write the info hash
local BASE32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

-- what's written as %XX in a link, as it is (and + as a space in a name, as some write it)
local function unescape(text, plus_is_space)
    if plus_is_space then
        text = text:gsub("+", " ")
    end
    return (text:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

-- the bytes of 32 letters of base32, or nil where it isn't
local function fromBase32(text)
    local bits = {}
    for c in text:upper():gmatch(".") do
        local value = BASE32:find(c, 1, true)
        if not value then
            return nil
        end
        value = value - 1
        for shift = 4, 0, -1 do
            bits[#bits + 1] = math.floor(value / 2 ^ shift) % 2
        end
    end
    local bytes = {}
    for i = 1, #bits - 7, 8 do
        local byte = 0
        for j = 0, 7 do
            byte = byte * 2 + bits[i + j]
        end
        bytes[#bytes + 1] = string.char(byte)
    end
    return table.concat(bytes)
end

-- the info hash of a magnet link's exact topic, as 40 hexadecimal digits, or nil where it isn't a v1 one
local function infoHashOf(topic)
    local hash = topic:match("^urn:btih:(.+)$")
    if hash and #hash == 40 and not hash:find("%X") then
        return hash:lower()
    elseif hash and #hash == 32 then
        local bytes = fromBase32(hash)
        return bytes and TorrentMeta.toHex(bytes)
    end
end

-- whether text is a peer's address, host:port, as the address of the computer a torrent's seeded from is given
function Magnet.isPeerAddress(text)
    if type(text) ~= "string" then
        return false
    end
    local host, port = text:match("^%[([%x:]+)%]:(%d+)$")
    if not host then
        host, port = text:match("^([%w%.%-]+):(%d+)$")
    end
    port = tonumber(port)
    return host ~= nil and port ~= nil and port >= 1 and port <= 65535
end

-- the host and port of a peer's address (see isPeerAddress), e.g. "192.168.1.10", 6881, or "::1" for "[::1]:6881"
function Magnet.splitPeerAddress(address)
    local host, port = address:match("^%[([%x:]+)%]:(%d+)$")
    if not host then
        host, port = address:match("^(.*):(%d+)$")
    end
    return host, tonumber(port)
end

-- what a magnet link says: { info_hash, name, trackers, peers (each host:port, see BEP 9's x.pe) }, or nil and why not
function Magnet.parse(link)
    if type(link) ~= "string" or not link:find("^magnet:%?") then
        return nil, _("it isn't a magnet link")
    end
    local magnet = { trackers = {}, peers = {} }
    local v2_only = false
    for field in link:sub(9):gmatch("[^&]+") do
        local key, value = field:match("^([^=]*)=(.*)$")
        if key then
            -- (where there are several, numbered, as xt.1)
            key = key:gsub("%.%d+$", "")
            if key == "xt" then
                local topic = unescape(value)
                magnet.info_hash = magnet.info_hash or infoHashOf(topic)
                v2_only = v2_only or topic:find("^urn:btmh:") ~= nil
            elseif key == "dn" then
                magnet.name = unescape(value, true)
            elseif key == "tr" then
                table.insert(magnet.trackers, unescape(value))
            elseif key == "x.pe" then
                local peer = unescape(value)
                if Magnet.isPeerAddress(peer) then
                    table.insert(magnet.peers, peer)
                end
            end
        end
    end
    if not magnet.info_hash then
        if v2_only then
            return nil, _("it's for a BitTorrent v2 torrent, which Kindle Fetch can't download. Make it v1 or hybrid")
        end
        return nil, _("the magnet link doesn't say which torrent it's for")
    end
    return magnet
end

return Magnet
