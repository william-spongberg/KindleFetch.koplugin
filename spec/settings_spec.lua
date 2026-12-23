local helper = require("helper")

describe("KindleFetchSettings", function()
    local data_dir, Settings

    local function pluginSettings()
        return helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"]
    end

    local function setReaderHomeDir(path)
        helper.state.reader_settings.home_dir = path
    end

    -- count how often the settings file is read from and written to storage
    local function countFileAccess()
        local count = {
            opens = 0,
            flushes = 0,
        }
        local open = helper.stubs.luasettings.open
        helper.stubs.luasettings.open = function(...)
            count.opens = count.opens + 1
            local file = open(...)
            local flush = file.flush
            function file:flush()
                count.flushes = count.flushes + 1
                return flush(self)
            end
            return file
        end
        return count
    end

    before_each(function()
        helper.reset()
        data_dir = helper.tmpdir("data")
        helper.state.data_dir = data_dir
        -- don't let the host machine decide whether the kindle documents folder exists
        helper.state.fs["/mnt/us/documents"] = false
        Settings = require("settings.settings")
    end)

    after_each(helper.cleanup)

    -- e.g. by hand, which what reads them failed on, possibly as KOReader started
    it("ignores settings saved as something they can't be", function()
        helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
            show_book_covers = "yes",
            search_cache_expiry_days = {},
            preferred_languages = "en",
            preferred_file_types = { "epub", 7, { "pdf" } },
            recent_searches = { "dune", false, "emma" },
            last_update_check = "yesterday",
        }
        assert.is_true(Settings:getShowBookCovers())
        assert.are.equal(14, Settings:getSearchCacheExpiryDays())
        assert.are.same({ "en" }, Settings:getPreferredLanguages())
        assert.are.same({ "epub" }, Settings:getPreferredFileTypes())
        assert.are.same({ "dune", "emma" }, Settings:getRecentSearches())
        assert.is_nil(Settings:getLastUpdateCheck())
        assert.is_truthy(
            helper.logged("warn", "^ignoring show_book_covers as it's saved as a string rather than a boolean")
        )
    end)

    -- which started safe mode rather than Kindle Fetch
    it("goes back to the defaults when the file holds something other than settings", function()
        helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = 5
        Settings:load()
        assert.is_true(Settings:getShowBookCovers())
        assert.is_true(Settings:setShowBookCovers(false))
        assert.is_false(pluginSettings().show_book_covers)
    end)

    -- which LuaSettings doesn't say, so a setting that hadn't been saved was said to have been
    it("says when a setting couldn't be saved, as when the storage is full", function()
        assert.is_true(Settings:setShowBookCovers(false))
        helper.state.settings_unwritable = true
        local ok, err = Settings:setShowBookCovers(true)
        assert.is_nil(ok)
        assert.are.equal("Kindle Fetch's settings couldn't be saved", err)
        assert.is_truthy(helper.logged("warn", "^could not save show_book_covers"))
    end)

    -- Z-Library once logged into (see KindleFetch:sitesToSearch)
    it("ticks every site to search to begin with", function()
        assert.are.same({ "zlib", "libgen", "archive", "gutenberg" }, Settings:getSearchSources())
        assert.is_true(Settings:setSearchSources({ "archive" }))
        assert.are.same({ "archive" }, Settings:getSearchSources())
    end)

    -- as the search box always searches at least one
    it("ticks every site again once none are", function()
        assert.is_true(Settings:setSearchSources({}))
        assert.are.same({ "zlib", "libgen", "archive", "gutenberg" }, Settings:getSearchSources())
    end)

    -- each made from the settings' schema: with its default, something else it can be, and something it can't
    describe("with a getter and setter of their own", function()
        local all_file_types = {
            "epub",
            "mobi",
            "azw",
            "fb2",
            "prc",
            "cbr",
            "cbz",
            "pdf",
            "txt",
            "rtf",
            "doc",
            "docx",
            "odt",
            "djvu",
            "jpg",
            "tif",
            "pdb",
            "chm",
            "htm",
            "html",
            "htmlz",
        }
        local all_book_types = { "fiction", "nonfiction", "comics", "magazines", "articles", "standards" }
        local settings = {
            { name = "ShowBookCovers", key = "show_book_covers", default = true, value = false, wrong = "yes" },
            { name = "EncryptedDns", key = "encrypted_dns", default = false, value = true, wrong = 1 },
            { name = "CheckForUpdates", key = "check_for_updates", default = true, value = false, wrong = "no" },
            {
                name = "SearchCacheExpiryDays",
                key = "search_cache_expiry_days",
                default = 14,
                value = 30,
                wrong = "30",
            },
            { name = "MirrorCacheExpiryDays", key = "mirror_cache_expiry_days", default = 7, value = 1, wrong = {} },
            { name = "LastVersion", key = "last_version", value = "0.8", wrong = 0.8 },
            { name = "LastUpdateCheck", key = "last_update_check", value = 1234567, wrong = "yesterday" },
            { name = "SkippedVersion", key = "skipped_version", value = "0.9", wrong = true },
            {
                name = "SearchSources",
                key = "search_sources",
                default = { "zlib", "libgen", "archive", "gutenberg" },
                value = { "archive", "library_a1" },
                wrong = "archive",
            },
            {
                name = "RecentSearches",
                key = "recent_searches",
                default = {},
                value = { "dune", "emma" },
                wrong = "dune",
            },
            {
                name = "PreferredLanguages",
                key = "preferred_languages",
                default = { "en" },
                value = { "fr", "de" },
                wrong = "en",
            },
            {
                name = "PreferredFileTypes",
                key = "preferred_file_types",
                default = all_file_types,
                value = { "mobi", "pdf" },
                wrong = "epub",
            },
            {
                name = "PreferredBookTypes",
                key = "preferred_book_types",
                default = all_book_types,
                value = { "nonfiction" },
                wrong = true,
            },
        }

        local function get(setting)
            return Settings["get" .. setting.name](Settings)
        end
        local function set(setting, value)
            return Settings["set" .. setting.name](Settings, value)
        end

        it("are their defaults until they're saved", function()
            for _, setting in ipairs(settings) do
                assert.are.same(setting.default, get(setting), setting.key)
            end
        end)

        it("are saved as they're given, by their names", function()
            for _, setting in ipairs(settings) do
                assert.is_true(set(setting, setting.value), setting.key)
                assert.are.same(setting.value, get(setting), setting.key)
                assert.are.same(setting.value, pluginSettings()[setting.key], setting.key)
            end
        end)

        -- e.g. by hand, which what reads them would fail on
        it("are their defaults while saved as something they can't be, saying so", function()
            local saved = {}
            for _, setting in ipairs(settings) do
                saved[setting.key] = setting.wrong
            end
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = saved
            for _, setting in ipairs(settings) do
                assert.are.same(setting.default, get(setting), setting.key)
                local warning = string.format(
                    "^ignoring %s as it's saved as a %s rather than a %s",
                    setting.key,
                    type(setting.wrong),
                    type(setting.value)
                )
                assert.is_truthy(helper.logged("warn", warning), setting.key)
            end
        end)

        it("say when they couldn't be saved", function()
            helper.state.settings_unwritable = true
            for _, setting in ipairs(settings) do
                local ok, err = set(setting, setting.value)
                assert.is_nil(ok, setting.key)
                assert.are.equal("Kindle Fetch's settings couldn't be saved", err)
            end
        end)

        -- which changing doesn't change the setting, nor its default
        it("give lists of their own", function()
            for _, setting in ipairs(settings) do
                if type(setting.value) == "table" then
                    table.insert(get(setting), "changed")
                    assert.are.same(setting.default, get(setting), setting.key)
                    set(setting, setting.value)
                    table.insert(get(setting), "changed")
                    assert.are.same(setting.value, get(setting), setting.key)
                end
            end
        end)
    end)

    describe("getDownloadDir", function()
        it("uses the saved download folder", function()
            helper.state.fs["/mnt/us/books"] = "directory"
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                download_dir = "/mnt/us/books",
            }
            assert.are.equal("/mnt/us/books", Settings:getDownloadDir())
        end)

        -- e.g. deleted, or on an SD card taken out, which was still downloaded to, failing once its link was looked up
        it("uses the default while the saved download folder can't be found, keeping it for when it's back", function()
            local home = helper.tmpdir("home")
            setReaderHomeDir(home)
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                download_dir = "/mnt/sd/books",
            }
            assert.are.equal(home, Settings:getDownloadDir())
            assert.are.equal("/mnt/sd/books", pluginSettings().download_dir)
            assert.is_truthy(helper.logged("warn", "^the download folder /mnt/sd/books can't be found"))

            helper.state.fs["/mnt/sd/books"] = "directory"
            assert.are.equal("/mnt/sd/books", Settings:getDownloadDir())
        end)

        it("defaults to koreader's home folder", function()
            local home = helper.tmpdir("home")
            setReaderHomeDir(home)
            assert.are.equal(home, Settings:getDownloadDir())
        end)

        it("uses the kindle documents folder when no home folder is set", function()
            helper.state.fs["/mnt/us/documents"] = "directory"
            assert.are.equal("/mnt/us/documents", Settings:getDownloadDir())
        end)

        it("falls back to the device home dir when the home folder is missing", function()
            setReaderHomeDir("/storage/emulated/0/Books")
            helper.stubs.device.home_dir = "/storage/emulated/0"
            assert.are.equal("/storage/emulated/0", Settings:getDownloadDir())
        end)

        it("falls back to the koreader dir on devices without a home dir", function()
            helper.stubs.device.home_dir = nil
            assert.are.equal(helper.ROOT, Settings:getDownloadDir())
        end)
    end)

    describe("setDownloadDir", function()
        it("saves folders that exist", function()
            local books = helper.tmpdir("books")
            assert.is_true(Settings:setDownloadDir(books))
            assert.are.equal(books, Settings:getDownloadDir())
        end)

        it("refuses folders that do not exist", function()
            local ok, err = Settings:setDownloadDir(data_dir .. "/missing")
            assert.is_nil(ok)
            assert.are.equal("it doesn't exist", err)
        end)

        it("refuses folders books can't be saved in", function()
            local ok, err = Settings:setDownloadDir("/proc")
            assert.is_nil(ok)
            assert.matches("^it can't be written to", err)
        end)
    end)

    describe("preferences", function()
        it("are saved", function()
            Settings:setShowBookCovers(false)
            Settings:setCheckForUpdates(false)
            Settings:setPreferredLanguages({ "fr", "de" })
            Settings:setPreferredFileTypes({ "mobi" })
            Settings:setPreferredBookTypes({ "nonfiction" })

            assert.is_false(Settings:getShowBookCovers())
            assert.is_false(Settings:getCheckForUpdates())
            assert.are.same({ "fr", "de" }, Settings:getPreferredLanguages())
            assert.are.same({ "mobi" }, Settings:getPreferredFileTypes())
            assert.are.same({ "nonfiction" }, Settings:getPreferredBookTypes())
        end)

        -- and only file types KOReader can open
        it("offer every choice Library Genesis supports", function()
            assert.are.same({ text = "English", code = "en" }, Settings:getAvailableLanguages()[1])
            assert.are.equal(100, #Settings:getAvailableLanguages())
            assert.are.same({ "cbr", "cbz" }, Settings:getComicFileTypes())
            assert.are.same({ "epub", "mobi", "azw", "fb2", "prc" }, Settings:getEbookFileTypes())
            assert.are.same({ "pdf", "txt", "rtf", "doc", "docx", "odt", "djvu" }, Settings:getDocumentFileTypes())
            assert.are.same({ "jpg", "tif", "pdb" }, Settings:getImageFileTypes())
            assert.are.same({ "chm", "htm", "html", "htmlz" }, Settings:getWebFileTypes())
            assert.are.same(
                { "fiction", "nonfiction", "comics", "magazines", "articles", "standards" },
                (function()
                    local codes = {}
                    for _, book_type in ipairs(Settings:getAvailableBookTypes()) do
                        table.insert(codes, book_type.code)
                    end
                    return codes
                end)()
            )
        end)
    end)

    describe("cache expiry", function()
        it("keeps searches for two weeks and mirrors for a week by default", function()
            assert.are.equal(14, Settings:getSearchCacheExpiryDays())
            assert.are.equal(7, Settings:getMirrorCacheExpiryDays())
        end)

        it("can be changed", function()
            assert.are.same({ 1, 3, 7, 14, 30 }, Settings:getAvailableCacheExpiryDays())
            Settings:setSearchCacheExpiryDays(30)
            Settings:setMirrorCacheExpiryDays(1)

            assert.are.equal(30, Settings:getSearchCacheExpiryDays())
            assert.are.equal(1, Settings:getMirrorCacheExpiryDays())
        end)
    end)

    describe("recent searches", function()
        it("are none to begin with", function()
            assert.are.same({}, Settings:getRecentSearches())
        end)

        it("are remembered most recent first, once each whatever their capitals, up to 10", function()
            Settings:addRecentSearch("dune")
            Settings:addRecentSearch("emma")
            Settings:addRecentSearch("Dune")
            assert.are.same({ "Dune", "emma" }, Settings:getRecentSearches())
            assert.are.same({ "Dune", "emma" }, pluginSettings().recent_searches)

            for i = 1, 12 do
                Settings:addRecentSearch("search " .. i)
            end
            local searches = Settings:getRecentSearches()
            assert.are.equal(10, #searches)
            assert.are.equal("search 12", searches[1])
            assert.are.equal("search 3", searches[10])
        end)

        it("can be forgotten", function()
            Settings:addRecentSearch("dune")
            Settings:clearRecentSearches()
            assert.are.same({}, Settings:getRecentSearches())
        end)
    end)

    -- the OPDS catalogues the user has added (see Libraries)
    describe("libraries", function()
        local library = {
            id = "a1",
            name = "Books",
            url = "http://nas:8080/opds?library_id=Books",
            kind = "calibre",
            search_url = "http://nas:8080/opds/search/{searchTerms}?library_id=Books",
            username = "will",
            password = "secretpassword",
        }

        it("are none to begin with", function()
            assert.are.same({}, Settings:getLibraries())
        end)

        it("are kept with their logins, without logging them", function()
            assert.is_true(Settings:setLibraries({ library }))
            assert.are.same({ library }, Settings:getLibraries())
            assert.are.same({ library }, pluginSettings().libraries)
            for _, log in ipairs(helper.state.logs) do
                for i = 2, #log do
                    assert.is_nil(tostring(log[i]):find("secretpassword", 1, true))
                end
            end
        end)

        -- e.g. by hand, which what reads them would fail on
        it("leave out what isn't saved as a library should be", function()
            Settings:setLibraries({
                library,
                { id = "b2" },
                "not a library",
                { id = "c3", name = "C", url = "javascript:alert(1)", kind = "opds", search_url = "x" },
                { id = "d4", name = "D", url = "http://nas:8083/opds", kind = "calibre-web", search_url = "x" },
            })
            local libraries = Settings:getLibraries()
            assert.are.equal(2, #libraries)
            assert.are.equal("Books", libraries[1].name)
            -- with no login, where it needs none
            assert.are.equal("", libraries[2].username)
            assert.are.equal("", libraries[2].password)
        end)

        -- where KOReader keeps the settings as they were, with the login of the one removed
        it("are forgotten from the settings as they were before once removed, too", function()
            local backup = data_dir .. "/settings/kindlefetch_settings.lua.old"
            Settings:setLibraries({ library })
            helper.writeFile(backup, "return { libraries = 'secretpassword' }")
            Settings:setLibraries({ library })
            assert.is_true(helper.exists(backup))
            Settings:setLibraries({})
            assert.is_false(helper.exists(backup))
        end)

        it("say when they couldn't be saved", function()
            helper.state.settings_unwritable = true
            local ok, err = Settings:setLibraries({ library })
            assert.is_nil(ok)
            assert.are.equal("Kindle Fetch's settings couldn't be saved", err)
        end)

        -- having the same id, which was all that was checked, so a new password that wasn't saved was said to have been
        it("say when a change to one couldn't be saved", function()
            assert.is_true(Settings:setLibraries({ library }))
            helper.state.settings_unwritable = true
            local changed = helper.deepCopy(library)
            changed.password = "newpassword"
            local ok, err = Settings:setLibraries({ changed })
            assert.is_nil(ok)
            assert.are.equal("Kindle Fetch's settings couldn't be saved", err)
        end)

        -- e.g. by hand, which what reads them would fail on
        it("leave out what's saved in the settings file that isn't one", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                libraries = { "not a library", library, { id = "b2", name = "B" } },
            }
            assert.are.same({ library }, Settings:getLibraries())
        end)

        it("are none while they're saved as something other than a list", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = { libraries = "Books" }
            assert.are.same({}, Settings:getLibraries())
        end)
    end)

    describe("Z-Library account", function()
        it("is none to begin with", function()
            assert.is_nil(Settings:getZlibAccount())
        end)

        it("is remembered by its email, user id and key, without logging the key", function()
            Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "secretkey", extra = 1 })

            local account = { email = "reader@example.com", user_id = 42, user_key = "secretkey" }
            assert.are.same(account, Settings:getZlibAccount())
            assert.are.same(account, pluginSettings().zlib_account)
            for _, log in ipairs(helper.state.logs) do
                for i = 2, #log do
                    assert.is_nil(tostring(log[i]):find("secretkey", 1, true))
                end
            end
        end)

        -- where KOReader keeps the settings as they were, in case they can't be read, which would log in again
        it("is forgotten from the settings as they were before, too", function()
            Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "abc" })
            helper.writeFile(data_dir .. "/settings/kindlefetch_settings.lua.old", "return { zlib_account = 'abc' }")
            Settings:setZlibAccount(nil)
            assert.is_false(helper.exists(data_dir .. "/settings/kindlefetch_settings.lua.old"))
        end)

        it("isn't said to have been forgotten when the settings couldn't be saved", function()
            Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "abc" })
            helper.state.settings_unwritable = true
            local ok, err = Settings:setZlibAccount(nil)
            assert.is_nil(ok)
            assert.are.equal("Kindle Fetch's settings couldn't be saved", err)
        end)

        it("isn't said to have been remembered when the settings couldn't be saved", function()
            helper.state.settings_unwritable = true
            local ok, err = Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "abc" })
            assert.is_nil(ok)
            assert.are.equal("Kindle Fetch's settings couldn't be saved", err)
        end)

        it("can be forgotten", function()
            Settings:setZlibAccount({ email = "reader@example.com", user_id = 42, user_key = "secretkey" })
            Settings:setZlibAccount(nil)

            assert.is_nil(Settings:getZlibAccount())
            assert.is_nil(pluginSettings().zlib_account)
        end)

        it("isn't one without a user id and key", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                zlib_account = { email = "reader@example.com" },
            }
            assert.is_nil(require("settings.settings"):getZlibAccount())
        end)
    end)

    it("remembers the plugin version it last ran", function()
        assert.is_nil(Settings:getLastVersion())
        Settings:setLastVersion("0.4")
        assert.are.equal("0.4", Settings:getLastVersion())
    end)

    it("remembers when updates were last checked for, and the updates that were turned down", function()
        assert.is_nil(Settings:getLastUpdateCheck())
        assert.is_nil(Settings:getSkippedVersion())
        assert.is_nil(Settings:getCurlUpdateDeclined())

        Settings:setLastUpdateCheck(1234567)
        Settings:setSkippedVersion("0.5")
        Settings:setCurlUpdateDeclined("8.21.0")

        assert.are.equal(1234567, Settings:getLastUpdateCheck())
        assert.are.equal("0.5", Settings:getSkippedVersion())
        assert.are.equal("8.21.0", Settings:getCurlUpdateDeclined())

        -- once curl has been updated
        Settings:setCurlUpdateDeclined(nil)
        assert.is_nil(Settings:getCurlUpdateDeclined())
        -- as older versions saved it
        helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"].curl_update_declined = true
        package.loaded["settings.settings"] = nil
        assert.is_true(require("settings.settings"):getCurlUpdateDeclined())
    end)

    describe("preferred book types", function()
        it("are converted from the ones used for Anna's Archive", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                preferred_book_types = {
                    "book_fiction",
                    "book_nonfiction",
                    "book_unknown",
                    "book_comic",
                    "standards_document",
                },
            }
            assert.are.same({ "fiction", "nonfiction", "comics", "standards" }, Settings:getPreferredBookTypes())

            Settings:load()
            assert.are.same({ "fiction", "nonfiction", "comics", "standards" }, pluginSettings().preferred_book_types)
        end)

        it("leave out Russian fiction, which can no longer be chosen", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                preferred_book_types = { "fiction", "fiction_rus", "magazines" },
            }
            assert.are.same({ "fiction", "magazines" }, Settings:getPreferredBookTypes())
        end)

        it("fall back to the defaults when none of those chosen are left", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                preferred_book_types = { "book_unknown" },
            }
            assert.are.same(
                { "fiction", "nonfiction", "comics", "magazines", "articles", "standards" },
                Settings:getPreferredBookTypes()
            )
        end)

        it("can all be turned off", function()
            Settings:setPreferredBookTypes({})
            assert.are.same({}, Settings:getPreferredBookTypes())
        end)
    end)

    describe("preferred file types", function()
        it("leave out ones KOReader can't open, which can no longer be chosen", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                preferred_file_types = { "epub", "azw3", "kfx", "pdf" },
            }
            assert.are.same({ "epub", "pdf" }, Settings:getPreferredFileTypes())
        end)

        it("fall back to the defaults when none of those chosen are left", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                preferred_file_types = { "azw3", "lit" },
            }
            assert.are.same({
                "epub",
                "mobi",
                "azw",
                "fb2",
                "prc",
                "cbr",
                "cbz",
                "pdf",
                "txt",
                "rtf",
                "doc",
                "docx",
                "odt",
                "djvu",
                "jpg",
                "tif",
                "pdb",
                "chm",
                "htm",
                "html",
                "htmlz",
            }, Settings:getPreferredFileTypes())
        end)

        it("can all be turned off", function()
            Settings:setPreferredFileTypes({})
            assert.are.same({}, Settings:getPreferredFileTypes())
        end)
    end)

    describe("load", function()
        -- which was saved as if it had been chosen, so books kept going there once a home folder was set
        it("leaves the download folder to follow KOReader's home folder until one is chosen", function()
            Settings:load()
            assert.is_nil(pluginSettings().download_dir)

            local books = helper.abs(helper.tmpdir("books"))
            helper.state.reader_settings.home_dir = books
            Settings:load()
            assert.are.equal(books, Settings:getDownloadDir())
        end)

        describe("preferred languages", function()
            local function loadIn(koreader_language)
                helper.state.reader_settings.language = koreader_language
                Settings:load()
                return pluginSettings().preferred_languages
            end

            for koreader_language, languages in pairs({
                fr = { "en", "fr" },
                pt_BR = { "en", "pt" },
                it_IT = { "en", "it" },
                nb_NO = { "en", "no" },
                zh_CN = { "en", "zh" },
                ["zh_TW.Big5"] = { "en", "zh-Hant" },
                en_GB = { "en" },
                C = { "en" },
                -- which can't be chosen
                xx = { "en" },
            }) do
                it("start as English and KOReader's own, with KOReader in " .. koreader_language, function()
                    assert.are.same(languages, loadIn(koreader_language))
                    -- and stay so once KOReader's is another
                    assert.are.same(languages, loadIn("de"))
                end)
            end

            -- which left out books in it, with only English ticked
            it("start as the phone or computer's too, where no language was chosen in KOReader", function()
                require("gettext").current_lang = "it_IT"
                assert.are.same({ "en", "it" }, loadIn(nil))
            end)

            -- as every version since they could be chosen has saved them the first time it started
            it("stay as they are for those who had Kindle Fetch before, whether or not they chose them", function()
                local path = data_dir .. "/settings/kindlefetch_settings.lua"
                helper.state.settings_files[path] = { preferred_languages = { "en" }, last_version = "0.9" }
                assert.are.same({ "en" }, loadIn("fr"))
            end)

            it("stay English for those with other settings saved, but not languages", function()
                local path = data_dir .. "/settings/kindlefetch_settings.lua"
                helper.state.settings_files[path] = { download_dir = helper.abs(data_dir) }
                assert.are.same({ "en" }, loadIn("fr"))
            end)
        end)

        -- every kind of book in every file type KOReader can open, in English
        it("fills in default preferences", function()
            Settings:load()
            assert.are.same({ "en" }, pluginSettings().preferred_languages)
            assert.are.same({
                "epub",
                "mobi",
                "azw",
                "fb2",
                "prc",
                "cbr",
                "cbz",
                "pdf",
                "txt",
                "rtf",
                "doc",
                "docx",
                "odt",
                "djvu",
                "jpg",
                "tif",
                "pdb",
                "chm",
                "htm",
                "html",
                "htmlz",
            }, pluginSettings().preferred_file_types)
            assert.are.same(
                { "fiction", "nonfiction", "comics", "magazines", "articles", "standards" },
                pluginSettings().preferred_book_types
            )
            assert.is_true(pluginSettings().show_book_covers)
            assert.is_true(pluginSettings().check_for_updates)
        end)

        it("leaves the other settings unsaved until they're changed", function()
            Settings:load()
            for _, key in ipairs({
                "encrypted_dns",
                "last_version",
                "last_update_check",
                "skipped_version",
                "curl_update_declined",
                "search_sources",
                "recent_searches",
                "libraries",
                "zlib_account",
            }) do
                assert.is_nil(pluginSettings()[key], key)
            end
        end)

        -- it runs every time the file manager or a book is opened
        it("only writes the settings file when something changed", function()
            local count = countFileAccess()

            Settings:load()
            assert.are.equal(1, count.flushes)

            Settings:load()
            Settings:load()
            assert.are.equal(1, count.flushes)
        end)

        it("writes the settings file again once a saved setting is out of date", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                preferred_file_types = { "epub", "azw3" },
            }
            local count = countFileAccess()

            Settings:load()
            assert.are.equal(1, count.flushes)
            assert.are.same({ "epub" }, pluginSettings().preferred_file_types)
        end)

        it("leaves a download folder that has gone missing as it was saved", function()
            helper.state.settings_files[data_dir .. "/settings/kindlefetch_settings.lua"] = {
                download_dir = data_dir .. "/missing",
            }
            Settings:load()
            assert.are.equal(data_dir .. "/missing", pluginSettings().download_dir)
        end)
    end)

    -- and again only to check that each change was saved
    it("reads the settings file from storage once", function()
        local count = countFileAccess()

        Settings:getShowBookCovers()
        Settings:getPreferredLanguages()
        Settings:getDownloadDir()
        Settings:setShowBookCovers(false)
        Settings:getShowBookCovers()

        assert.are.equal(2, count.opens)
        assert.are.equal(1, count.flushes)
    end)
end)
