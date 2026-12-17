local LogUtil = require("util.logutil")
local TorrentFiles = require("util.torrentfiles")
local TorrentDownload = require("util.torrentdownload")
local Errors = require("util.errors")

-- downloads a torrent library's books (see TorrentSearch) over BitTorrent, as HttpUtil.transport() does other sites'
local TorrentTransport = {}

-- the link to the file with the index in the torrent with the info hash, as a book's download link is
function TorrentTransport.link(info_hash, file_index)
    return string.format("torrent:%s/%d", info_hash, file_index)
end

-- the info hash and file index a link (see link) is to, or nil where it isn't one
function TorrentTransport.parseLink(url)
    local info_hash, index = tostring(url):match("^torrent:(%x+)/(%d+)$")
    return info_hash, tonumber(index)
end

-- download the file the request's link is to (see link) from the library's peers to path in the background, as
-- CurlTransport.startDownload does: its pid and exit file, or nil and why not
function TorrentTransport.startDownload(library, request, path, opts)
    local info_hash, index = TorrentTransport.parseLink(request.url)
    if not info_hash then
        LogUtil.warn("not a link to a torrent's file:", request.url)
        return nil, Errors.UNEXPECTED
    end
    local torrent, err = TorrentFiles.load(info_hash)
    if not torrent then
        return nil, err
    end
    if not torrent.files[index] then
        LogUtil.warn("the torrent", info_hash, "has no file", index)
        return nil, Errors.UNEXPECTED
    end
    -- (the torrent's trackers only where the library says to use them, as others in the torrent then see the device)
    local trackers = library.trackers and torrent.trackers or {}
    LogUtil.info("downloading over BitTorrent from", table.concat(library.peers, ", "), "and", #trackers, "trackers")
    return TorrentDownload.start(torrent, index, path, {
        headers_file = opts.headers_file,
        stall_time = opts.stall_time,
        resume = opts.resume,
        peers = library.peers,
        trackers = trackers,
    })
end

-- the transport for the library's books, as HttpUtil.transport() gives (see Site:transport)
function TorrentTransport.forLibrary(library)
    return {
        startDownload = function(request, path, opts)
            return TorrentTransport.startDownload(library, request, path, opts)
        end,
    }
end

return TorrentTransport
