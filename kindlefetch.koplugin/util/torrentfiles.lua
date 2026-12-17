local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local LogUtil = require("util.logutil")
local TorrentMeta = require("util.torrentmeta")
local T = require("ffi/util").template
local _ = require("gettext")

-- the torrents of the libraries added (see Libraries), each kept as its .torrent file in KOReader's settings folder, by
-- its info hash, as one can be megabytes, and isn't text; not in the plugin's folder, which updates replace
local TorrentFiles = {}

-- the torrents read so far, by info hash, as reading a big library's takes a moment
local loaded = {}

-- the folder they're kept in
function TorrentFiles.dir()
    return DataStorage:getSettingsDir() .. "/kindlefetch/torrents"
end

-- where the torrent with the info hash is kept
function TorrentFiles.path(info_hash)
    return TorrentFiles.dir() .. "/" .. info_hash .. ".torrent"
end

-- where what's known of the books of the torrent with the info hash is kept (see TorrentIndex)
function TorrentFiles.indexPath(info_hash)
    return TorrentFiles.dir() .. "/" .. info_hash .. ".index"
end

-- write data to path in the folder, making it where need be: true, or nil and why not
local function writeFile(path, data)
    local dir = TorrentFiles.dir()
    local parent = dir:match("^(.*)/[^/]*$")
    for __, folder in ipairs({ parent, dir }) do
        if lfs.attributes(folder, "mode") ~= "directory" then
            lfs.mkdir(folder)
        end
    end
    local file, err = io.open(path, "wb")
    local written = file and file:write(data)
    -- (where storage is full, it may only be said on closing)
    local closed = file and file:close()
    if not (written and closed) then
        LogUtil.warn("could not save", path, "as", tostring(err))
        os.remove(path)
        return nil, tostring(err or _("storage may be full"))
    end
    return true
end

-- keep what's known of the torrent's books, data, by its info hash: true, or nil and why not
function TorrentFiles.saveIndex(info_hash, data)
    local ok, err = writeFile(TorrentFiles.indexPath(info_hash), data)
    if not ok then
        return nil, T(_("what's known of its books couldn't be saved: %1"), err)
    end
    return true
end

-- what's known of the torrent's books, as it was saved, or nil where there's nothing
function TorrentFiles.readIndex(info_hash)
    local file = io.open(TorrentFiles.indexPath(info_hash), "rb")
    if not file then
        return nil
    end
    local data = file:read("*a")
    file:close()
    return data
end

-- keep the torrent's metainfo, data, by its info hash: true, or nil and why not
function TorrentFiles.save(info_hash, data)
    local ok, err = writeFile(TorrentFiles.path(info_hash), data)
    if not ok then
        return nil, T(_("the torrent couldn't be saved: %1"), err)
    end
    loaded[info_hash] = nil
    return true
end

-- the metainfo of the torrent with the info hash, as it was saved, or nil where it isn't there
function TorrentFiles.read(info_hash)
    local file = io.open(TorrentFiles.path(info_hash), "rb")
    if not file then
        return nil
    end
    local data = file:read("*a")
    file:close()
    return data
end

-- the torrent with the info hash (see TorrentMeta), read once, or nil and why not
function TorrentFiles.load(info_hash)
    if loaded[info_hash] then
        return loaded[info_hash]
    end
    local data = TorrentFiles.read(info_hash)
    if not data then
        LogUtil.warn("the torrent", info_hash, "isn't in", TorrentFiles.dir())
        return nil, _("the library's torrent is missing, so add the library again")
    end
    local torrent, err = TorrentMeta.parse(data)
    if not torrent or torrent.info_hash ~= info_hash then
        LogUtil.warn("the torrent kept as", info_hash, "can't be read:", tostring(err))
        return nil, _("the library's torrent is damaged, so add the library again")
    end
    loaded[info_hash] = torrent
    return torrent
end

-- forget the torrent with the info hash, and what's known of its books, once no library has it
function TorrentFiles.remove(info_hash)
    loaded[info_hash] = nil
    os.remove(TorrentFiles.path(info_hash))
    os.remove(TorrentFiles.indexPath(info_hash))
end

return TorrentFiles
