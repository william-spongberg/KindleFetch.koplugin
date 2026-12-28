local BackgroundTask = require("ui.backgroundtask")
local Sites = require("api.sites")
local HttpUtil = require("util.httputil")
local ListUtil = require("util.listutil")
local Guard = require("util.guard")
local ZlibAccount = require("api.zlibaccount")
local T = require("ffi/util").template
local _ = require("gettext")

-- searches sites at once in coroutines, to show each one's books when found, or in turn where KOReader's HTTP blocks
local MultiSearch = {}
MultiSearch.__index = MultiSearch

-- the sites Kindle Fetch knows, in the order they're offered, and those added since KOReader started, offered first
local KNOWN_SOURCES = { "zlib", "libgen", "archive", "gutenberg" }
local added_sources = {}

-- the sites by name, in the order they're offered and searched in turn: those added, then those Kindle Fetch knows
function MultiSearch.sources()
    local sources = { unpack(added_sources) }
    for __, source in ipairs(KNOWN_SOURCES) do
        table.insert(sources, source)
    end
    return sources
end

-- offer site to search as source (its name in Sites) before those Kindle Fetch knows, replacing any site added as it
function MultiSearch.addSite(source, site)
    Sites[source] = site
    if not ListUtil.indexOf(added_sources, source) then
        table.insert(added_sources, source)
    end
end

-- stop offering the site added as source, but keep it in Sites, so books already found on it can still be downloaded
function MultiSearch.removeSite(source)
    local i = ListUtil.indexOf(added_sources, source)
    if i then
        table.remove(added_sources, i)
    end
end

-- whether it can be searched now: one needing an account only once logged into, not asking to log in for every search
function MultiSearch.canSearch(source)
    return not Sites[source].NEEDS_LOGIN or ZlibAccount:isLoggedIn()
end

-- whether any of the sites has trait, e.g. HAS_BOOK_TYPES (see Site)
function MultiSearch.anyHas(sources, trait)
    for __, source in ipairs(sources) do
        if Sites[source][trait] then
            return true
        end
    end
    return false
end

-- the sites' names, as they're said together, e.g. "Library Genesis and Internet Archive"
function MultiSearch.sitesName(sources)
    local names = {}
    for __, source in ipairs(sources) do
        table.insert(names, Sites[source].NAME)
    end
    if #names <= 1 then
        return names[1] or ""
    end
    local last = table.remove(names)
    -- (apart from KOReader's own "%1 and %2", which some languages have as from one to another)
    return T(_.pgettext("names of sites", "%1 and %2"), table.concat(names, ", "), last)
end

-- the sites in pages (see start), in the order they're offered
function MultiSearch.sourcesOf(pages)
    local sources = {}
    for __, source in ipairs(MultiSearch.sources()) do
        if pages[source] then
            table.insert(sources, source)
        end
    end
    return sources
end

-- the first page of each site's results, to search from (see start)
function MultiSearch.firstPages(sources)
    local pages = {}
    for __, source in ipairs(sources) do
        pages[source] = 1
    end
    return pages
end

-- those of pages (see start) saved from an earlier search, to show straight away, even offline
function MultiSearch.savedPages(query, pages)
    local saved = {}
    for source, page in pairs(pages) do
        if Sites[source]:isCached(query, page) then
            saved[source] = page
        end
    end
    return saved
end

-- whether every one of pages is saved (see savedPages)
function MultiSearch.isCached(query, pages)
    for source, page in pairs(pages) do
        if not Sites[source]:isCached(query, page) then
            return false
        end
    end
    return true
end

-- search each site in pages from its page; handlers.on_start as each starts where it holds KOReader up, on_result as
-- each finishes, then on_done; returns it, to cancel
function MultiSearch.start(query, pages, handlers)
    local search = setmetatable({
        query = query,
        pages = pages,
        handlers = handlers,
        -- the sites still being searched, each with what calls it off (see add), and those of them not started yet
        pending = {},
        queue = {},
    }, MultiSearch)
    for __, source in ipairs(MultiSearch.sourcesOf(pages)) do
        search:add(source, pages[source])
    end
    if search:isDone() then
        Guard.nextTick("finishing a search of no sites", handlers.on_done)
    elseif not HttpUtil.canCancel() then
        search:startNext()
    end
    return search
end

-- search another site too, from page: at once, or where waiting for it holds KOReader up, once those before it are done
-- (see finish)
function MultiSearch:add(source, page)
    self.pages[source] = page
    -- a stand-in for the search's message, as Trapper gives each wait its own way to be called off (see cancel)
    self.pending[source] = {
        setStatus = function(__, status)
            self.handlers.on_status(status)
        end,
    }
    table.insert(self.queue, source)
    if HttpUtil.canCancel() then
        self:startNext()
    end
end

-- start searching the next site not started yet, once KOReader has shown what's been found so far
function MultiSearch:startNext()
    local source = table.remove(self.queue, 1)
    if not source then
        return
    end
    Guard.nextTick("starting a search of " .. Sites[source].NAME, function()
        self:searchSite(source)
    end, function(err)
        self:finish(source, nil, err)
    end)
end

function MultiSearch:searchSite(source)
    if self.cancelled then
        self:finish(source, nil, HttpUtil.CANCELLED)
        return
    end
    if self.handlers.on_start and not HttpUtil.canCancel() then
        self.handlers.on_start(source)
    end
    local site = Sites[source]
    local what = string.format("search of %s for %q", site.NAME, self.query)
    -- (pending as what calls it off, see add)
    local trap = self.pending[source]
    BackgroundTask.run(what, trap, function()
        return site:search(self.query, self.pages[source])
    end, function(...)
        self:finish(source, ...)
    end, function(err)
        self:finish(source, nil, err)
    end)
end

-- pass on what the site's search returned (see Site.search), starting the next where they're searched one after another
function MultiSearch:finish(source, ...)
    if not self.pending[source] then
        return
    end
    -- (which also keeps cancel from calling its wait off again, as Trapper leaves its way to on the stand-in)
    self.pending[source] = nil
    Guard.call("showing what a search found", self.handlers.on_result, nil, source, ...)
    if self:isDone() then
        Guard.call("finishing a search", self.handlers.on_done)
    else
        self:startNext()
    end
end

-- the sites still being searched, in the order they're offered
function MultiSearch:pendingSources()
    return MultiSearch.sourcesOf(self.pending)
end

-- whether the site is still being searched
function MultiSearch:isPending(source)
    return self.pending[source] ~= nil
end

-- whether sites are still being searched, and it hasn't been called off, so others can be too (see add)
function MultiSearch:isGoing()
    return not self.cancelled and not self:isDone()
end

function MultiSearch:isDone()
    return next(self.pending) == nil
end

-- call off the searches still going (the message's Cancel): each says so once it stops, or passes on what it had found
function MultiSearch:cancel()
    if self.cancelled then
        return
    end
    self.cancelled = true
    for __, trap in pairs(self.pending) do
        trap.cancelled = true
        if trap.dismiss_callback then
            trap.dismiss_callback()
        end
    end
end

return MultiSearch
