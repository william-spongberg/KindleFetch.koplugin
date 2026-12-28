local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local KindleFetchSettings = require("settings.settings")
local MultiSearch = require("api.multisearch")
local Sites = require("api.sites")
local OpdsSearch = require("api.opdssearch")
local LibrarySites = require("util.librarysites")
local LogUtil = require("util.logutil")
local StringUtil = require("util.stringutil")

-- the libraries the user has added, each an OPDS catalogue searched as its own site, offered first, with its own login
local Libraries = {}

-- the sites offered (see register), by their names in Sites, each with what it was made from (see signature)
local registered = {}

-- the name a library is searched as in Sites, which the books found in it are saved with
function Libraries.source(library)
    return "library_" .. library.id
end

-- what a library is searched with, to tell when it has changed
local function signature(library)
    return table.concat({
        library.name,
        library.url,
        library.kind,
        library.search_url,
        library.username,
        library.password,
    }, "\n")
end

-- offer the libraries in the settings, not those removed, keeping an unchanged one's site, and the pages it linked to
-- while it's at the same address
function Libraries.register()
    LibrarySites.clear()
    local current = {}
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        -- (logging in with its username and password, if it has them)
        LibrarySites.addBeside(library.url, library)
        -- (in case its search is on another of its sites)
        LibrarySites.addBeside(library.search_url, library)
        local source = Libraries.source(library)
        current[source] = signature(library)
        if registered[source] ~= current[source] then
            local site, before = OpdsSearch.new(source, library), Sites[source]
            if before and before.library.url == library.url then
                site.next_urls = before.next_urls
            end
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

-- save the libraries and offer them, then tick sources in the search box, where given: true, or nil and why not
local function save(libraries, sources)
    local ok, err = KindleFetchSettings:setLibraries(libraries)
    if not ok then
        return nil, err
    end
    Libraries.register()
    if sources then
        KindleFetchSettings:setSearchSources(sources)
    end
    -- have the search box say which sites it searches now, where it's open (see SearchBox)
    UIManager:broadcastEvent(Event:new("KindleFetchLibrariesChanged"))
    return true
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
local function newId()
    local id
    repeat
        id = string.format("%x%04x", os.time(), math.random(0, 0xffff))
    until not Libraries.find(id)
    return id
end

-- add the library OpdsSearch.discover found, with login and name where given, ticked so it's searched straight away
function Libraries.add(found, login, name)
    name = StringUtil.trim(name)
    local library = {
        id = newId(),
        name = name ~= "" and name or found.name,
        url = found.url,
        kind = found.kind,
        search_url = found.search_url,
        username = login and login.username or "",
        password = login and login.password or "",
    }
    local libraries, sources = KindleFetchSettings:getLibraries(), KindleFetchSettings:getSearchSources()
    table.insert(libraries, library)
    table.insert(sources, Libraries.source(library))
    local ok, err = save(libraries, sources)
    if not ok then
        return nil, err
    end
    LogUtil.info(string.format("added the %s library %q", library.kind, library.name))
    return library
end

-- put library in place of the one with its id, e.g. once it has been renamed. returns true, or nil and why not
function Libraries.update(library)
    local libraries = KindleFetchSettings:getLibraries()
    for i, saved in ipairs(libraries) do
        if saved.id == library.id then
            libraries[i] = library
        end
    end
    local ok, err = save(libraries)
    if ok then
        LogUtil.info(string.format("changed the library %q", library.name))
    end
    return ok, err
end

-- remove the library with this id, which is no longer searched. returns true, or nil and why not
function Libraries.remove(id)
    local libraries, sources = {}, {}
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        if library.id ~= id then
            table.insert(libraries, library)
        end
    end
    -- and untick it in the search box, where it would otherwise stay ticked for good
    local source = Libraries.source({ id = id })
    for __, ticked in ipairs(KindleFetchSettings:getSearchSources()) do
        if ticked ~= source then
            table.insert(sources, ticked)
        end
    end
    local ok, err = save(libraries, sources)
    if ok then
        LogUtil.info("removed a library")
    end
    return ok, err
end

return Libraries
