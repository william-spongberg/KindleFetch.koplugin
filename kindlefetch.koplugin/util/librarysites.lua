local StringUtil = require("util.stringutil")
local LogUtil = require("util.logutil")

-- the added libraries' sites and their logins, looked up by site so each is only sent to its own, and never logged
local LibrarySites = {}

-- each site's libraries, each { path = ..., login = { username = ..., password = ... } }, or no login if it needs none
local sites = {}

-- how long a part of a library's address has to be to be hidden as if it were a key, e.g. Kavita's "/api/opds/<key>"
local MIN_KEY_LENGTH = 16

-- where url is on its site, without what's asked of it, e.g. "/opds" of "http://nas:8080/opds?library_id=Books"
local function pathOf(url)
    return (StringUtil.pathOf(url):gsub("?.*$", ""))
end

-- add the library at url beside others on its site, with login where it has a username; false if not a web address
function LibrarySites.addBeside(url, login)
    local site = StringUtil.siteOf(url)
    if not site then
        return false
    end
    -- hidden wherever it's logged, as sites can say the address they were asked for back
    for part in StringUtil.pathOf(url):gmatch("[^/?&=]+") do
        if #part >= MIN_KEY_LENGTH then
            LogUtil.hide(part)
        end
    end
    local library = { path = pathOf(url) }
    if type(login) == "table" and StringUtil.assertValidString(login.username) then
        LogUtil.hide(login.password)
        library.login = { username = login.username, password = login.password or "" }
    end
    sites[site] = sites[site] or {}
    table.insert(sites[site], library)
    return true
end

-- add the library at url as addBeside does, but in place of others on its site, e.g. while it's looked for there
function LibrarySites.add(url, login)
    local site = StringUtil.siteOf(url)
    if site then
        sites[site] = nil
    end
    return LibrarySites.addBeside(url, login)
end

-- forget the sites added, e.g. before adding those of the libraries again once they've changed
function LibrarySites.clear()
    sites = {}
end

-- whether url is on the site of one of the libraries added
function LibrarySites.isLibrary(url)
    local site = StringUtil.siteOf(url)
    return site ~= nil and sites[site] ~= nil
end

-- how many folders two paths on a site start with the same
local function sharedFolders(path, other)
    local shared = 0
    local others = other:gmatch("[^/]+")
    for folder in path:gmatch("[^/]+") do
        if folder ~= others() then
            break
        end
        shared = shared + 1
    end
    return shared
end

-- the login of the library on url's site that's nearest it, not always above it: Calibre's files are at /get, not /opds
function LibrarySites.loginFor(url)
    local site = StringUtil.siteOf(url)
    local nearest, most_shared
    for __, library in ipairs(site and sites[site] or {}) do
        local shared = sharedFolders(library.path, pathOf(url))
        -- where several are as near, one with a login, then the least deep
        if
            not nearest
            or shared > most_shared
            or shared == most_shared and library.login and (not nearest.login or #library.path < #nearest.path)
        then
            nearest, most_shared = library, shared
        end
    end
    return nearest and nearest.login
end

-- what urls sent the same login share, their site and it, or nil where url isn't on a library's site
function LibrarySites.groupOf(url)
    if not LibrarySites.isLibrary(url) then
        return nil
    end
    local login = LibrarySites.loginFor(url) or {}
    return table.concat({ StringUtil.siteOf(url), login.username or "", login.password or "" }, "\n")
end

return LibrarySites
