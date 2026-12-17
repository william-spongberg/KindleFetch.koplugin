local Bencode = require("util.bencode")
local PeerWire = require("util.peerwire")
local LogUtil = require("util.logutil")

-- asks a torrent's trackers for peers seeding it: over HTTP (BEP 3, with compact peers as BEP 23 says), or UDP
-- (BEP 15); as it only ever downloads, it says it has nothing, and that its port is one nothing listens on
local Tracker = {}

-- the port said to be listened on, as trackers turn down an announce without one, though nothing listens
Tracker.PORT = 6881
-- how many peers are asked for
Tracker.NUM_WANT = 50
-- how long a UDP tracker can take to answer, and how many times it's asked (BEP 15 waits far longer, for servers)
Tracker.UDP_TIMEOUT = 5
-- how long an HTTP tracker can take to answer, then to send all of it, in seconds: less than a site, as most of a
-- public torrent's trackers are long gone, and a download waits on each
Tracker.HTTP_ANSWER_TIMEOUT = 5
Tracker.HTTP_TIMEOUT = 10

-- the page at url, with KOReader's own HTTP and the tracker's timeouts: its body, or nil and why not
local function fetchPage(url)
    local Request = require("util.request")
    local request = Request.new(url, { answer_timeout = Tracker.HTTP_ANSWER_TIMEOUT, timeout = Tracker.HTTP_TIMEOUT })
    return require("util.koreadertransport").fetchPage(request)
end
Tracker.UDP_TRIES = 2
-- the most peers taken from one answer, as one that's hostile could send a great many
local MAX_PEERS = 200

-- what BEP 15's connect request starts with, 0x41727101980, as two 32-bit halves
local UDP_PROTOCOL_ID = PeerWire.uint32(0x417) .. PeerWire.uint32(0x27101980)
local UDP_CONNECT, UDP_ANNOUNCE, UDP_ERROR = 0, 1, 3
-- the event BEP 15 numbers "started" as
local UDP_STARTED = 2

-- a number as 8 bytes, the most significant first, as lengths can be over 4 GiB
local function uint64(n)
    return PeerWire.uint32(math.floor(n / 2 ^ 32)) .. PeerWire.uint32(n % 2 ^ 32)
end

-- bytes escaped for a URL's query, as info hashes and peer ids are binary
local function escape(bytes)
    return (bytes:gsub("[^%w%-%._~]", function(char)
        return string.format("%%%02X", char:byte())
    end))
end

-- the peers in a compact list (BEP 23): 4 bytes of IPv4 address and 2 of port each, or with ipv6 16 bytes of address
local function compactPeers(data, ipv6)
    local size = ipv6 and 18 or 6
    local peers = {}
    for i = 1, math.min(#data - size + 1, MAX_PEERS * size), size do
        local port = data:byte(i + size - 2) * 256 + data:byte(i + size - 1)
        local host
        if ipv6 then
            local groups = {}
            for g = 0, 7 do
                table.insert(groups, string.format("%x", data:byte(i + g * 2) * 256 + data:byte(i + g * 2 + 1)))
            end
            host = "[" .. table.concat(groups, ":") .. "]"
        else
            host = string.format("%d.%d.%d.%d", data:byte(i, i + 3))
        end
        if port > 0 then
            table.insert(peers, host .. ":" .. port)
        end
    end
    return peers
end
Tracker.compactPeers = compactPeers

-- the address to announce to an HTTP tracker at url for the torrent with the info hash (20 bytes), as peer_id, with
-- left bytes still to download
function Tracker.httpUrl(url, info_hash, peer_id, left)
    return string.format(
        "%s%sinfo_hash=%s&peer_id=%s&port=%d&uploaded=0&downloaded=0&left=%d&compact=1&numwant=%d&event=started",
        url,
        url:find("?", 1, true) and "&" or "?",
        escape(info_hash),
        escape(peer_id),
        Tracker.PORT,
        left,
        Tracker.NUM_WANT
    )
end

-- the peers in an HTTP tracker's answer, each host:port, and how long to wait before asking again; or nil and why not
function Tracker.parseHttpAnswer(body)
    local answer = Bencode.decode(body or "", { max_depth = 4 })
    if type(answer) ~= "table" then
        return nil, "it didn't answer as a tracker does"
    elseif answer["failure reason"] then
        return nil, tostring(answer["failure reason"])
    end
    local peers = {}
    if type(answer.peers) == "string" then
        peers = compactPeers(answer.peers)
    elseif type(answer.peers) == "table" then
        -- (the original, longer list of dictionaries)
        for __, peer in ipairs(answer.peers) do
            if #peers >= MAX_PEERS then
                break
            end
            if type(peer) == "table" and type(peer.ip) == "string" and type(peer.port) == "number" then
                local host = peer.ip:find(":", 1, true) and "[" .. peer.ip .. "]" or peer.ip
                table.insert(peers, host .. ":" .. peer.port)
            end
        end
    end
    if type(answer.peers6) == "string" then
        for __, peer in ipairs(compactPeers(answer.peers6, true)) do
            table.insert(peers, peer)
        end
    end
    return peers, tonumber(answer.interval)
end

-- the peers an HTTP tracker gives, fetched with fetch(url) (which answers as HttpUtil.getBody does)
local function announceHttp(url, info_hash, peer_id, left, fetch)
    local body, err = fetch(Tracker.httpUrl(url, info_hash, peer_id, left))
    if not body then
        return nil, err
    end
    return Tracker.parseHttpAnswer(body)
end

-- send request to a UDP tracker, then read its answer to the action, which has transaction_id: the answer, or nil and
-- why not
local function udpExchange(sock, request, action, transaction_id)
    for __ = 1, Tracker.UDP_TRIES do
        sock:send(request)
        local answer, err = sock:receive()
        if answer and #answer >= 8 and answer:sub(5, 8) == transaction_id then
            local answered = PeerWire.readUint32(answer)
            if answered == UDP_ERROR then
                return nil, answer:sub(9)
            elseif answered == action then
                return answer
            end
        elseif not answer and err ~= "timeout" then
            return nil, err
        end
    end
    return nil, "timeout"
end

-- the peers a UDP tracker gives (see BEP 15), over a socket udp() makes, as luasocket's socket.udp does
local function announceUdp(url, info_hash, peer_id, left, udp)
    local host, port = url:match("^udp://%[?([^/%]]+)%]?:(%d+)")
    if not host then
        return nil, "it isn't a tracker's address"
    end
    local sock = udp()
    sock:settimeout(Tracker.UDP_TIMEOUT)
    local ok, err = sock:setpeername(host, tonumber(port))
    if not ok then
        sock:close()
        return nil, err
    end
    local transaction_id = PeerWire.uint32(math.random(0, 2 ^ 31))
    local answer, connect_err = udpExchange(
        sock,
        UDP_PROTOCOL_ID .. PeerWire.uint32(UDP_CONNECT) .. transaction_id,
        UDP_CONNECT,
        transaction_id
    )
    if not answer or #answer < 16 then
        sock:close()
        return nil, connect_err or "it didn't answer as a tracker does"
    end
    local connection_id = answer:sub(9, 16)
    transaction_id = PeerWire.uint32(math.random(0, 2 ^ 31))
    local announce = connection_id
        .. PeerWire.uint32(UDP_ANNOUNCE)
        .. transaction_id
        .. info_hash
        .. peer_id
        .. uint64(0)
        .. uint64(left)
        .. uint64(0)
        .. PeerWire.uint32(UDP_STARTED)
        -- (its address as the tracker sees it, a key, and how many peers it wants)
        .. PeerWire.uint32(0)
        .. PeerWire.uint32(math.random(0, 2 ^ 31))
        .. PeerWire.uint32(Tracker.NUM_WANT)
        .. string.char(math.floor(Tracker.PORT / 256), Tracker.PORT % 256)
    local announced, announce_err = udpExchange(sock, announce, UDP_ANNOUNCE, transaction_id)
    sock:close()
    if not announced or #announced < 20 then
        return nil, announce_err or "it didn't answer as a tracker does"
    end
    return compactPeers(announced:sub(21)), PeerWire.readUint32(announced, 9)
end

-- the peers the tracker at url gives for the torrent with the info hash (20 bytes), as peer_id, with left bytes still
-- to download, each host:port; or nil and why not. opts.fetch fetches HTTP's (as HttpUtil.getBody, KOReader's own
-- HTTP by default), and opts.udp makes UDP sockets (as luasocket's socket.udp)
function Tracker.announce(url, info_hash, peer_id, left, opts)
    opts = opts or {}
    local peers, err
    if url:find("^https?://") then
        peers, err = announceHttp(url, info_hash, peer_id, left, opts.fetch or fetchPage)
    elseif url:find("^udp://") then
        peers, err = announceUdp(url, info_hash, peer_id, left, opts.udp or require("socket").udp)
    else
        err = "it isn't a tracker Kindle Fetch can ask"
    end
    if peers then
        LogUtil.info("the tracker", LogUtil.site(url), "gave", #peers, "peers")
    else
        LogUtil.info("couldn't ask the tracker", LogUtil.site(url) .. ":", err)
    end
    return peers, err
end

return Tracker
