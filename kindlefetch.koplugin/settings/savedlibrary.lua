local StringUtil = require("util.stringutil")
local TorrentMeta = require("util.torrentmeta")
local Magnet = require("util.magnet")

-- a library added (see Libraries) as it's saved in the settings: an OPDS catalogue, how it's searched and its login,
-- or a torrent (see TorrentSearch), by its info hash, the addresses of the computers seeding it, and whether peers are
-- also found with its trackers, where they can't be downloaded from (or there are none)
local SavedLibrary = {}
SavedLibrary.__index = SavedLibrary

-- the kind a torrent is, whose fields are its own; the others are kinds of OPDS catalogue (see OpdsSearch)
SavedLibrary.TORRENT = "torrent"

-- the addresses of a torrent's peers (see Magnet.isPeerAddress), as a list of its own, or nil where there are none
local function peersOf(saved)
    if type(saved) ~= "table" then
        return nil
    end
    local peers = {}
    for __, peer in ipairs(saved) do
        if Magnet.isPeerAddress(peer) then
            table.insert(peers, peer)
        end
    end
    return #peers > 0 and peers or nil
end

-- the torrent library as it was saved, or nil where it isn't one: one with no peers needs its trackers
local function torrentFromTable(saved)
    local peers = peersOf(saved.peers)
    local trackers = saved.trackers == true or nil
    if not (TorrentMeta.isInfoHash(saved.info_hash) and (peers or trackers)) then
        return nil
    end
    return setmetatable({
        id = saved.id,
        name = saved.name,
        kind = saved.kind,
        info_hash = saved.info_hash,
        peers = peers or {},
        trackers = trackers,
    }, SavedLibrary)
end

-- the library as it was saved, or nil where it isn't one, e.g. edited by hand, which what reads it would fail on
function SavedLibrary.fromTable(saved)
    if
        type(saved) ~= "table"
        or not StringUtil.assertValidString(saved.id)
        or not StringUtil.assertValidString(saved.name)
        or not StringUtil.assertValidString(saved.kind)
    then
        return nil
    end
    if saved.kind == SavedLibrary.TORRENT then
        return torrentFromTable(saved)
    end
    if not StringUtil.isSafeUrl(saved.url) or not StringUtil.assertValidString(saved.search_url) then
        return nil
    end
    return setmetatable({
        id = saved.id,
        name = saved.name,
        url = saved.url,
        kind = saved.kind,
        search_url = saved.search_url,
        -- with no login, where it needs none
        username = type(saved.username) == "string" and saved.username or "",
        password = type(saved.password) == "string" and saved.password or "",
    }, SavedLibrary)
end

-- as a plain table, as it's saved and handed to what searches it (see OpdsSearch and TorrentSearch)
function SavedLibrary:toTable()
    if self.kind == SavedLibrary.TORRENT then
        return {
            id = self.id,
            name = self.name,
            kind = self.kind,
            info_hash = self.info_hash,
            peers = { unpack(self.peers) },
            trackers = self.trackers,
        }
    end
    return {
        id = self.id,
        name = self.name,
        url = self.url,
        kind = self.kind,
        search_url = self.search_url,
        username = self.username,
        password = self.password,
    }
end

return SavedLibrary
