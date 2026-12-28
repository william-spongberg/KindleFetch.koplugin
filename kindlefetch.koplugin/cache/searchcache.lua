local KindleFetchCache = require("cache.cache")
local KindleFetchSettings = require("settings.settings")

return KindleFetchCache:new {
    filename = "kindlefetch_searchcache.lua",
    expiry = function()
        return KindleFetchSettings:getSearchCacheExpiryDays() * 24 * 60 * 60
    end,
    -- each search is around 25KB, and the whole cache is read and written at once
    max_entries = 100,
    -- (with the site's source, see Sites, as each finds different books)
    makeKey = function(source, query, page, languages, file_types, book_types)
        return table.concat({
            source,
            query,
            page,
            table.concat(languages, ","),
            table.concat(file_types, ","),
            table.concat(book_types, ","),
        }, "|")
    end,
}
