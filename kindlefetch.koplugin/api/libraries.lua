local KindleFetchSettings = require("settings.settings")
local MultiSearch = require("api.multisearch")
local OpdsSearch = require("api.opdssearch")
local TorrentSearch = require("api.torrentsearch")
local SavedLibrary = require("settings.savedlibrary")
local LibrarySites = require("util.librarysites")
local TorrentFiles = require("util.torrentfiles")
local TorrentMeta = require("util.torrentmeta")
local LogUtil = require("util.logutil")
local StringUtil = require("util.stringutil")

-- the libraries the user has added, each searched as its own site, offered first: an OPDS catalogue, with its own
-- login, or a torrent seeded from the user's own computer (see TorrentSearch)
local Libraries = {}

-- the sites offered (see register), by their names in Sites, each with what it was made from (see signature)
local registered = {}

-- the name a library is searched as in Sites, which the books found in it are saved with
function Libraries.source(library)
    return "library_" .. library.id
end

-- what a library is searched with, to tell when it has changed
local function signature(library)
    if library.kind == SavedLibrary.TORRENT then
        return table.concat({ library.name, library.kind, library.info_hash, table.concat(library.peers, " ") }, "\n")
    end
    return table.concat({
        library.name,
        library.url,
        library.kind,
        library.search_url,
        library.username,
        library.password,
    }, "\n")
end

-- the site a library is searched as
local function siteOf(source, library)
    if library.kind == SavedLibrary.TORRENT then
        return TorrentSearch.new(source, library)
    end
    local login = library.username ~= "" and { username = library.username, password = library.password } or nil
    LibrarySites.add(library.url, login)
    -- (in case its search is on another of its sites)
    LibrarySites.add(library.search_url, login)
    return OpdsSearch.new(source, library)
end

-- offer the libraries in the settings, not those removed, keeping an unchanged one's site, with the pages it linked to
function Libraries.register()
    LibrarySites.clear()
    local current = {}
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        local source = Libraries.source(library)
        local site = siteOf(source, library)
        current[source] = signature(library)
        if registered[source] ~= current[source] then
            MultiSearch.addSite(source, site)
        end
    end
    for source in pairs(registered) do
        if not current[source] then
            MultiSearch.removeSite(source)
        end
    end
    registered = current
end

-- the library with this id, or nil
function Libraries.find(id)
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        if library.id == id then
            return library
        end
    end
end

-- a new library's id, which isn't another's, as its site's name in Sites is made from it (see source)
local function newId(libraries)
    local taken = {}
    for __, library in ipairs(libraries) do
        taken[library.id] = true
    end
    local id
    repeat
        id = string.format("%x%04x", os.time(), math.random(0, 0xffff))
    until not taken[id]
    return id
end

-- save library (without its id, which it's given), ticked so it's searched straight away: it, or nil and why not
local function addLibrary(library)
    local libraries = KindleFetchSettings:getLibraries()
    library.id = newId(libraries)
    table.insert(libraries, library)
    local ok, err = KindleFetchSettings:setLibraries(libraries)
    if not ok then
        return nil, err
    end
    Libraries.register()
    local sources = KindleFetchSettings:getSearchSources()
    table.insert(sources, Libraries.source(library))
    KindleFetchSettings:setSearchSources(sources)
    LogUtil.info(string.format("added the %s library %q", library.kind, library.name))
    return library
end

-- add the library OpdsSearch.discover found, with login and name where given, ticked so it's searched straight away
function Libraries.add(found, login, name)
    name = StringUtil.trim(name or "")
    return addLibrary({
        name = name ~= "" and name or found.name,
        url = found.url,
        kind = found.kind,
        search_url = found.search_url,
        username = login and login.username or "",
        password = login and login.password or "",
    })
end

-- the torrent in data (a .torrent file's), kept for a library to search (see TorrentFiles), or nil and why not
local function keepTorrent(data)
    local torrent, err = TorrentMeta.parse(data)
    if not torrent then
        return nil, err
    end
    local ok, save_err = TorrentFiles.save(torrent.info_hash, data)
    if not ok then
        return nil, save_err
    end
    return torrent
end

-- forget the torrent with the info hash, unless a library still has it
local function forgetTorrent(info_hash)
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        if library.info_hash == info_hash then
            return
        end
    end
    TorrentFiles.remove(info_hash)
end

-- add the torrent in data (a .torrent file's), seeded from peers (each host:port), with more found with its trackers
-- where trackers, named name or as the torrent is: the library, or nil and why not
function Libraries.addTorrent(data, peers, name, trackers)
    local torrent, err = keepTorrent(data)
    if not torrent then
        return nil, err
    end
    name = StringUtil.trim(name or "")
    local library, add_err = addLibrary({
        name = name ~= "" and name or torrent.name,
        kind = SavedLibrary.TORRENT,
        info_hash = torrent.info_hash,
        peers = peers,
        trackers = trackers or nil,
    })
    if not library then
        forgetTorrent(torrent.info_hash)
    end
    return library, add_err
end

-- put the torrent in data in place of the library's, as once books have been added to the folder it's of, which
-- makes a torrent of its own: true, or nil and why not
function Libraries.replaceTorrent(library, data)
    local torrent, err = keepTorrent(data)
    if not torrent then
        return nil, err
    end
    local old = library.info_hash
    local changed = {}
    for key, value in pairs(library) do
        changed[key] = value
    end
    changed.info_hash = torrent.info_hash
    local ok, update_err = Libraries.update(changed)
    forgetTorrent(ok and old or torrent.info_hash)
    if ok then
        library.info_hash = torrent.info_hash
    end
    return ok, update_err
end

-- put library in place of the one with its id, e.g. once it has been renamed. returns true, or nil and why not
function Libraries.update(library)
    local libraries = KindleFetchSettings:getLibraries()
    for i, saved in ipairs(libraries) do
        if saved.id == library.id then
            libraries[i] = library
        end
    end
    local ok, err = KindleFetchSettings:setLibraries(libraries)
    if not ok then
        return nil, err
    end
    Libraries.register()
    LogUtil.info(string.format("changed the library %q", library.name))
    return true
end

-- remove the library with this id, which is no longer searched. returns true, or nil and why not
function Libraries.remove(id)
    local libraries, removed = {}, nil
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        if library.id ~= id then
            table.insert(libraries, library)
        else
            removed = library
        end
    end
    local ok, err = KindleFetchSettings:setLibraries(libraries)
    if not ok then
        return nil, err
    end
    if removed and removed.info_hash then
        forgetTorrent(removed.info_hash)
    end
    Libraries.register()
    -- and untick it in the search box, where it would otherwise stay ticked for good
    local source = Libraries.source({ id = id })
    local sources = {}
    for __, ticked in ipairs(KindleFetchSettings:getSearchSources()) do
        if ticked ~= source then
            table.insert(sources, ticked)
        end
    end
    KindleFetchSettings:setSearchSources(sources)
    LogUtil.info("removed a library")
    return true
end

return Libraries
