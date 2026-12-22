local helper = require("helper")

describe("KindleFetchCache", function()
    local data_dir, KindleFetchCache

    local function newCache(opts)
        opts = opts or {}
        opts.filename = opts.filename or "test_cache.lua"
        return KindleFetchCache:new(opts)
    end

    local function cacheFile()
        return helper.state.settings_files[data_dir .. "/settings/test_cache.lua"]
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        helper.state.time = 1000000
        KindleFetchCache = require("cache.cache")
    end)

    after_each(helper.cleanup)

    it("stores and returns values", function()
        local cache = newCache()
        cache:set({ "https://libgen.example" }, "libgen")

        assert.are.same({ "https://libgen.example" }, cache:get("libgen"))
        assert.is_nil(cache:get("missing"))
    end)

    -- as books found in a library have its address, which can have a key in it
    it("logs what's looked up, but not what's stored", function()
        local cache = newCache()
        local books = { { image_url = "http://nas:5000/api/opds/KEY/cover.jpg" } }
        cache:set(books, "dune")
        cache:get("dune")
        assert.is_truthy(helper.logged("dbg", "^cache hit for key: dune$"))
        for _, log in ipairs(helper.state.logs) do
            for i = 3, #log do
                assert.are_not.equal("table", type(log[i]))
            end
        end
    end)

    it("saves entries to its settings file", function()
        newCache():set("value", "key")
        assert.are.same({ key = { timestamp = 1000000, seq = 1, value = "value" } }, cacheFile())
    end)

    -- as the whole file is written each time, which held KOReader up for each site of a search
    describe("saving soon", function()
        local cache, saved

        before_each(function()
            cache = newCache()
            saved = 0
            local save = cache.save
            cache.save = function(...)
                saved = saved + 1
                return save(...)
            end
            for _, key in ipairs({ "libgen", "archive", "gutenberg" }) do
                cache:put("books", key)
                cache:saveSoon()
            end
        end)

        it("saves once for all that's stored until then", function()
            assert.are.equal("books", cache:get("libgen"))
            assert.are.equal(0, saved)
            helper.runScheduled()
            assert.are.equal(1, saved)
            assert.are.equal("books", cacheFile().libgen.value)
            assert.are.equal("books", cacheFile().gutenberg.value)
        end)

        it("can be done now instead, and isn't then done again", function()
            cache:saveNow()
            assert.are.equal("books", cacheFile().gutenberg.value)
            cache:saveNow()
            helper.runScheduled()
            assert.are.equal(1, saved)
        end)
    end)

    it("loads entries saved by an earlier session", function()
        newCache():set("value", "key")
        assert.are.equal("value", newCache():get("key"))
    end)

    it("builds keys with makeKey", function()
        local cache = newCache {
            makeKey = function(query, page)
                return query .. "#" .. page
            end,
        }
        cache:set("results", "dune", 2)

        assert.are.equal("results", cache:get("dune", 2))
        assert.is_nil(cache:get("dune", 1))
    end)

    it("expires entries older than the expiry", function()
        local cache = newCache { expiry = 60 }
        cache:set("value", "key")

        helper.state.time = 1000060
        assert.are.equal("value", cache:get("key"))

        helper.state.time = 1000061
        assert.is_nil(cache:get("key"))
        assert.is_nil(cacheFile().key)
    end)

    -- e.g. the mirrors looked up before, for when they can't be looked up again
    describe("keeping entries once they've expired", function()
        it("keeps them, for peek, rather than get, to return", function()
            local cache = newCache { expiry = 60, keep_expired = true }
            cache:set("value", "key")
            cache:set("other", "other key")
            helper.state.time = 1000061

            assert.is_nil(cache:get("key"))
            -- however often the cache is saved
            cache:save()
            assert.are.equal("value", cache:peek("key"))
            assert.are.equal("value", cacheFile().key.value)
            assert.is_nil(cache:peek("missing"))
        end)

        it("peeks at entries that haven't expired too", function()
            local cache = newCache { expiry = 60 }
            cache:set("value", "key")
            assert.are.equal("value", cache:peek("key"))
        end)
    end)

    it("can work out the expiry when checking an entry", function()
        local expiry = 60
        local cache = newCache {
            expiry = function()
                return expiry
            end,
        }
        cache:set("value", "key")

        helper.state.time = 1000061
        expiry = 120
        assert.are.equal("value", cache:get("key"))
        expiry = 60
        assert.is_nil(cache:get("key"))
    end)

    it("keeps entries forever without an expiry", function()
        local cache = newCache()
        cache:set("value", "key")
        helper.state.time = 1000000 + 10 * 365 * 24 * 60 * 60
        assert.are.equal("value", cache:get("key"))
    end)

    it("removes the oldest entries once over the limit", function()
        local cache = newCache { max_entries = 2 }
        cache:set("first", "a")
        helper.state.time = 1000001
        cache:set("second", "b")
        helper.state.time = 1000002
        cache:set("third", "c")

        assert.are.equal(2, cache:count())
        assert.is_nil(cache:get("a"))
        assert.are.equal("second", cache:get("b"))
        assert.are.equal("third", cache:get("c"))
    end)

    -- e.g. saved by hand, or by a file that was cut short, which raised an error
    it("takes an entry saved without a time to have expired", function()
        helper.state.settings_files[data_dir .. "/settings/test_cache.lua"] = {
            key = { value = "value" },
            broken = "value",
        }
        local cache = newCache { expiry = 60 }
        assert.is_nil(cache:get("key"))
        assert.is_nil(cache:get("broken"))
        assert.are.same({}, cacheFile())
    end)

    -- which never happened, as no entry without a time was the oldest
    it("makes room by dropping the entries saved without a time first", function()
        helper.state.settings_files[data_dir .. "/settings/test_cache.lua"] = {
            a = { value = "first" },
            b = 5,
        }
        local cache = newCache { max_entries = 1 }
        cache:set("third", "c")
        assert.are.equal(1, cache:count())
        assert.are.equal("third", cache:get("c"))
    end)

    -- as when an e-reader's battery runs flat: what was stored since would expire at once or be pushed out first
    describe("once the clock has been put back", function()
        it("takes what was stored before to have expired, as how long ago can't be known", function()
            local cache = newCache { expiry = 60 }
            cache:set("value", "key")
            helper.state.time = 1000000 - 365 * 24 * 60 * 60
            assert.is_nil(cache:get("key"))
        end)

        it("still pushes out what was stored first", function()
            local cache = newCache { max_entries = 2 }
            cache:set("first", "a")
            helper.state.time = 500
            cache:set("second", "b")
            helper.state.time = 501
            cache:set("third", "c")

            assert.is_nil(cache:get("a"))
            assert.are.equal("second", cache:get("b"))
            assert.are.equal("third", cache:get("c"))
        end)
    end)

    describe("with an owner to tell about the entries it drops", function()
        local evicted

        local function newTrackedCache(opts)
            evicted = {}
            opts.onEvict = function(key, value)
                table.insert(evicted, { key, value })
            end
            return newCache(opts)
        end

        it("tells it about entries pushed out by newer ones", function()
            local cache = newTrackedCache { max_entries = 1 }
            cache:set("first", "a")
            helper.state.time = 1000001
            cache:set("second", "b")

            assert.are.same({ { "a", "first" } }, evicted)
        end)

        it("tells it about entries that expire", function()
            local cache = newTrackedCache { expiry = 60 }
            cache:set("first", "a")
            cache:set("second", "b")
            helper.state.time = 1000061

            assert.is_nil(cache:get("a"))
            table.sort(evicted, function(x, y)
                return x[1] < y[1]
            end)
            assert.are.same({ { "a", "first" }, { "b", "second" } }, evicted)
        end)

        it("leaves entries it was asked to delete or clear to it", function()
            local cache = newTrackedCache {}
            cache:set("first", "a")
            cache:set("second", "b")
            cache:delete("a")
            cache:clear()

            assert.are.same({}, evicted)
        end)
    end)

    it("deletes and clears entries", function()
        local cache = newCache()
        cache:set("value", "a")
        cache:set("value", "b")

        cache:delete("a")
        assert.is_nil(cache:get("a"))

        cache:clear()
        assert.are.equal(0, cache:count())
        assert.are.same({}, cacheFile())
    end)

    it("can be cleared before it has been read", function()
        newCache():set("value", "a")

        newCache():clear()
        assert.are.same({}, cacheFile())
    end)

    it("reads its settings file from storage once", function()
        local opens = 0
        local open = helper.stubs.luasettings.open
        helper.stubs.luasettings.open = function(...)
            opens = opens + 1
            return open(...)
        end

        local cache = newCache()
        cache:set("value", "a")
        cache:set("value", "b")
        cache:get("a")
        cache:deleteValueFromKey("value", "b")

        assert.are.equal(1, opens)
        assert.are.equal("value", cacheFile().a.value)
    end)

    it("stores entries without saving them until asked to", function()
        local cache = newCache()
        cache:put("first", "a")
        cache:put("second", "b")

        assert.are.equal("first", cache:get("a"))
        assert.is_nil(cacheFile())

        cache:save()
        assert.are.equal("first", cacheFile().a.value)
        assert.are.equal("second", cacheFile().b.value)
    end)

    it("drops expired entries when saving, even if they aren't looked up again", function()
        local cache = newCache { expiry = 60 }
        cache:set("old", "a")

        helper.state.time = 1000061
        cache:set("new", "b")

        assert.is_nil(cacheFile().a)
        assert.are.equal("new", cacheFile().b.value)
        assert.are.equal(1, cache:count())
    end)

    describe("deleteValueFromKey", function()
        it("removes one value from a cached list", function()
            local cache = newCache()
            cache:set({ "https://a.example", "https://b.example" }, "mirrors")

            cache:deleteValueFromKey("https://a.example", "mirrors")
            assert.are.same({ "https://b.example" }, cache:get("mirrors"))
            assert.are.same({ "https://b.example" }, cacheFile().mirrors.value)
        end)

        it("does not change lists already returned by get", function()
            local cache = newCache()
            cache:set({ "https://a.example", "https://b.example" }, "mirrors")
            local mirrors = cache:get("mirrors")

            cache:deleteValueFromKey("https://a.example", "mirrors")
            assert.are.same({ "https://a.example", "https://b.example" }, mirrors)
        end)

        it("removes the entry once the list is empty", function()
            local cache = newCache()
            cache:set({ "https://a.example" }, "mirrors")

            cache:deleteValueFromKey("https://a.example", "mirrors")
            assert.is_nil(cache:get("mirrors"))
        end)

        it("ignores missing keys and values that are not lists", function()
            local cache = newCache()
            cache:set("https://a.example", "mirror")

            cache:deleteValueFromKey("https://a.example", "missing")
            cache:deleteValueFromKey("https://a.example", "mirror")
            assert.are.equal("https://a.example", cache:get("mirror"))
        end)
    end)

    -- so the mirror that last worked is tried first
    describe("moveValueToFront", function()
        it("puts one value first in a cached list, keeping when it was cached", function()
            local cache = newCache { expiry = 60 }
            cache:set({ "https://a.example", "https://b.example", "https://c.example" }, "mirrors")
            helper.state.time = 1000030

            cache:moveValueToFront("https://c.example", "mirrors")
            assert.are.same({ "https://c.example", "https://a.example", "https://b.example" }, cache:get("mirrors"))
            assert.are.same(
                { "https://c.example", "https://a.example", "https://b.example" },
                cacheFile().mirrors.value
            )
            -- it expires when it would have
            assert.are.equal(1000000, cacheFile().mirrors.timestamp)
        end)

        it("does not change lists already returned by get", function()
            local cache = newCache()
            cache:set({ "https://a.example", "https://b.example" }, "mirrors")
            local mirrors = cache:get("mirrors")

            cache:moveValueToFront("https://b.example", "mirrors")
            assert.are.same({ "https://a.example", "https://b.example" }, mirrors)
        end)

        it("leaves the list alone when the value is already first, or isn't in it", function()
            local cache = newCache()
            cache:set({ "https://a.example", "https://b.example" }, "mirrors")
            helper.state.settings_files[data_dir .. "/settings/test_cache.lua"] = nil

            cache:moveValueToFront("https://a.example", "mirrors")
            cache:moveValueToFront("https://z.example", "mirrors")
            cache:moveValueToFront("https://a.example", "missing")
            assert.are.same({ "https://a.example", "https://b.example" }, cache:get("mirrors"))
            -- without writing the cache out
            assert.is_nil(cacheFile())
        end)
    end)

    -- so a mirror that didn't answer is tried after the others
    describe("moveValueToBack", function()
        it("puts one value last in a cached list, keeping when it was cached", function()
            local cache = newCache { expiry = 60 }
            cache:set({ "https://a.example", "https://b.example", "https://c.example" }, "mirrors")
            helper.state.time = 1000030
            local mirrors = cache:get("mirrors")

            cache:moveValueToBack("https://a.example", "mirrors")
            assert.are.same({ "https://b.example", "https://c.example", "https://a.example" }, cache:get("mirrors"))
            assert.are.equal(1000000, cacheFile().mirrors.timestamp)
            -- leaving lists already returned as they were
            assert.are.same({ "https://a.example", "https://b.example", "https://c.example" }, mirrors)
        end)

        it("leaves the list alone when the value is already last, or isn't in it", function()
            local cache = newCache()
            cache:set({ "https://a.example", "https://b.example" }, "mirrors")
            helper.state.settings_files[data_dir .. "/settings/test_cache.lua"] = nil

            cache:moveValueToBack("https://b.example", "mirrors")
            cache:moveValueToBack("https://z.example", "mirrors")
            cache:moveValueToBack("https://a.example", "missing")
            assert.are.same({ "https://a.example", "https://b.example" }, cache:get("mirrors"))
            assert.is_nil(cacheFile())
        end)
    end)
end)

describe("SearchCache", function()
    local SearchCache

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.state.time = 1000000
        SearchCache = require("cache.searchcache")
    end)

    after_each(helper.cleanup)

    it("keys results by site, query, page and filters", function()
        SearchCache:set({ "book" }, "libgen", "dune", 1, { "en" }, { "epub" }, { "fiction" })

        assert.are.same({ "book" }, SearchCache:get("libgen", "dune", 1, { "en" }, { "epub" }, { "fiction" }))
        -- another site finds other books
        assert.is_nil(SearchCache:get("archive", "dune", 1, { "en" }, { "epub" }, { "fiction" }))
        assert.is_nil(SearchCache:get("libgen", "dune", 2, { "en" }, { "epub" }, { "fiction" }))
        assert.is_nil(SearchCache:get("libgen", "dune", 1, { "en", "fr" }, { "epub" }, { "fiction" }))
        assert.is_nil(SearchCache:get("libgen", "dune", 1, { "en" }, { "pdf" }, { "fiction" }))
        assert.is_nil(SearchCache:get("libgen", "dune", 1, { "en" }, { "epub" }, { "comics" }))
    end)

    it("expires results after two weeks", function()
        SearchCache:set({ "book" }, "libgen", "dune", 1, { "en" }, { "epub" }, { "fiction" })
        helper.state.time = 1000000 + 14 * 24 * 60 * 60 + 1
        assert.is_nil(SearchCache:get("libgen", "dune", 1, { "en" }, { "epub" }, { "fiction" }))
    end)

    it("keeps searches for as long as set in the settings", function()
        require("settings.settings"):setSearchCacheExpiryDays(1)
        SearchCache:set({ "book" }, "libgen", "dune", 1, { "en" }, { "epub" }, { "fiction" })

        helper.state.time = 1000000 + 24 * 60 * 60 + 1
        assert.is_nil(SearchCache:get("libgen", "dune", 1, { "en" }, { "epub" }, { "fiction" }))
    end)

    -- the whole cache is read and written at once, so it's kept small
    it("keeps at most 100 searches", function()
        assert.are.equal(100, SearchCache.max_entries)
    end)
end)

describe("UrlCache", function()
    local UrlCache

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.state.time = 1000000
        UrlCache = require("cache.urlcache")
    end)

    after_each(helper.cleanup)

    it("expires mirrors after a week", function()
        UrlCache:set({ "https://libgen.example" }, "libgen")

        helper.state.time = 1000000 + 7 * 24 * 60 * 60
        assert.are.same({ "https://libgen.example" }, UrlCache:get("libgen"))

        helper.state.time = 1000000 + 7 * 24 * 60 * 60 + 1
        assert.is_nil(UrlCache:get("libgen"))
    end)

    it("keeps mirrors for as long as set in the settings", function()
        UrlCache:set({ "https://libgen.example" }, "libgen")
        helper.state.time = 1000000 + 7 * 24 * 60 * 60 + 1
        require("settings.settings"):setMirrorCacheExpiryDays(30)

        assert.are.same({ "https://libgen.example" }, UrlCache:get("libgen"))
    end)
end)
