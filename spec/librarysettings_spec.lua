local helper = require("helper")
local fixtures = require("fixtures")

describe("LibrarySettings", function()
    local web, LibrarySettings, Settings, MultiSearch, added

    local CALIBRE_WEB_FEED = '<feed xmlns="http://www.w3.org/2005/Atom"><title>Will\'s Books</title>'
        .. "<author><name>Will's Books</name><uri>https://github.com/janeczku/calibre-web</uri></author>"
        .. '<link type="application/atom+xml" rel="search" title="Search" href="/opds/search/{searchTerms}"/></feed>'

    -- Calibre's content server's, with each of its libraries
    local function calibreFeed(...)
        local entries = {}
        for _, name in ipairs({ ... }) do
            table.insert(
                entries,
                string.format(
                    '<entry><title>Library: %s</title><id>calibre-library:%s</id><link href="/opds?library_id=%s" '
                        .. 'type="application/atom+xml;type=feed;profile=opds-catalog;kind=navigation"/></entry>',
                    name,
                    name,
                    name
                )
            )
        end
        return '<feed xmlns="http://www.w3.org/2005/Atom"><title>calibre Library</title>'
            .. "<author><name>calibre</name><uri>https://calibre-ebook.com</uri></author>"
            .. '<link rel="search" title="Search" href="/opds/search/{searchTerms}?library_id=Books" '
            .. 'type="application/atom+xml"/>'
            .. table.concat(entries)
            .. "</feed>"
    end

    -- the dialog last shown with boxes to type in
    local function inputDialog()
        for i = #helper.state.shown, 1, -1 do
            if helper.state.shown[i].fields then
                return helper.state.shown[i]
            end
        end
    end

    local function button(dialog, text)
        for _, row in ipairs(dialog.buttons) do
            for _, b in ipairs(row) do
                if b.text == text then
                    return b
                end
            end
        end
        error("no button " .. text)
    end

    -- type into the boxes of the dialog showing, and tap one of its buttons
    local function typeAndTap(texts, text)
        local dialog = inputDialog()
        for i, typed in pairs(texts) do
            dialog.fields[i].text = typed
        end
        button(dialog, text).callback()
    end

    before_each(function()
        helper.reset()
        helper.state.data_dir = helper.tmpdir("data")
        helper.state.fs["/mnt/us/documents"] = false
        web = fixtures.fakeWeb(helper)
        added = 0
        Settings = require("settings.settings")
        LibrarySettings = require("ui.librarysettings")
        MultiSearch = require("api.multisearch")
    end)

    after_each(helper.cleanup)

    local function onAdded()
        added = added + 1
    end

    describe("an address typed in", function()
        it("is a web address, http:// where it doesn't say", function()
            assert.are.equal("http://192.168.1.10:8080", LibrarySettings.normalise(" 192.168.1.10:8080 "))
            assert.are.equal(
                "https://books.example/calibre",
                LibrarySettings.normalise("https://books.example/calibre//")
            )
        end)

        -- so it's never logged, nor on curl's command line
        it("gives who it logs in as as the username and password instead", function()
            assert.are.same(
                { "http://nas:8080/opds", "will", "p@ss" },
                { LibrarySettings.normalise("http://will:p%40ss@nas:8080/opds") }
            )
        end)

        it("isn't one where it can't be", function()
            assert.is_nil(LibrarySettings.normalise(""))
            assert.is_nil(LibrarySettings.normalise("not an address"))
        end)
    end)

    describe("adding a library", function()
        it("asks for its address and login, hiding the password", function()
            LibrarySettings.add(onAdded)
            local dialog = inputDialog()
            assert.are.equal("Add a library", dialog.title)
            assert.are.equal("Address, e.g. 192.168.1.10:8080", dialog.fields[1].hint)
            assert.are.equal("password", dialog.fields[3].text_type)
            assert.is_true(dialog.keyboard_shown)
        end)

        it("finds its catalogue at the address, and adds it, to search from then on", function()
            web.pages["http://nas:8083"] = "<html>Calibre-Web</html>"
            web.pages["http://nas:8083/opds"] = CALIBRE_WEB_FEED
            LibrarySettings.add(onAdded)
            typeAndTap({ "nas:8083", "will", "secret" }, "Add")

            assert.are.equal(1, added)
            local library = Settings:getLibraries()[1]
            assert.are.equal("Will's Books", library.name)
            assert.are.equal("calibre-web", library.kind)
            assert.are.equal("http://nas:8083/opds", library.url)
            assert.are.equal("will", library.username)
            assert.are.equal("secret", library.password)
            assert.are.equal("library_" .. library.id, MultiSearch.sources()[1])
            assert.matches("^Added Will's Books", helper.lastNotification())
        end)

        it("doesn't log in without a username", function()
            web.pages["http://nas:8083/opds"] = CALIBRE_WEB_FEED
            LibrarySettings.add(onAdded)
            typeAndTap({ "nas:8083/opds", "", "secret" }, "Add")
            assert.are.equal("", Settings:getLibraries()[1].username)
        end)

        it("asks again, with what was typed, when its catalogue can't be found there", function()
            web.pages["http://nas:8083"] = "<html>Welcome</html>"
            web.pages["http://nas:8083/opds"] = "<html>Not here</html>"
            LibrarySettings.add(onAdded)
            typeAndTap({ "nas:8083", "will", "secret" }, "Add")

            assert.are.equal(0, added)
            assert.are.same({}, Settings:getLibraries())
            assert.are.equal(
                "The library couldn't be added: there's no OPDS catalogue at that address",
                helper.lastError()
            )
            assert.are.same({ "http://nas:8083", "will", "secret" }, inputDialog():getFields())
        end)

        it("asks for the address first", function()
            LibrarySettings.add(onAdded)
            local dialog = inputDialog()
            typeAndTap({ "  " }, "Add")
            assert.are.equal("Enter the library's address, e.g. 192.168.1.10:8080", helper.lastNotification())
            assert.is_false(helper.wasClosed(dialog))
        end)

        -- each of which is a library of its own, with its own search
        it("asks which of Calibre's libraries to add, where it has several", function()
            web.pages["http://nas:8080/opds"] = calibreFeed("Books", "Comics")
            LibrarySettings.add(onAdded)
            typeAndTap({ "nas:8080/opds" }, "Add")

            local chooser = helper.lastShown()
            assert.matches("several libraries", chooser.title)
            assert.are.equal("Books", chooser.buttons[1][1].text)
            assert.are.equal("Comics", chooser.buttons[2][1].text)
            assert.are.equal("All 2", chooser.buttons[3][1].text)

            chooser.buttons[2][1].callback()
            local library = Settings:getLibraries()[1]
            assert.are.equal("Comics", library.name)
            assert.are.equal("http://nas:8080/opds?library_id=Comics", library.url)
            assert.are.equal("http://nas:8080/opds/search/{searchTerms}?library_id=Comics", library.search_url)
            assert.are.equal(1, added)
        end)

        it("adds all of Calibre's libraries at once, when asked to", function()
            web.pages["http://nas:8080/opds"] = calibreFeed("Books", "Comics")
            LibrarySettings.add(onAdded)
            typeAndTap({ "nas:8080/opds" }, "Add")
            helper.lastShown().buttons[3][1].callback()

            local libraries = Settings:getLibraries()
            assert.are.same({ "Books", "Comics" }, { libraries[1].name, libraries[2].name })
            assert.matches("^Added Books, Comics", helper.lastNotification())
        end)

        it("adds Calibre's one library by its name", function()
            web.pages["http://nas:8080/opds"] = calibreFeed("Books")
            LibrarySettings.add(onAdded)
            typeAndTap({ "nas:8080/opds" }, "Add")
            assert.are.equal("Books", Settings:getLibraries()[1].name)
        end)
    end)

    describe("a library added", function()
        local library

        before_each(function()
            library = require("api.libraries").add({
                url = "http://nas:8083/opds",
                name = "Will's Books",
                kind = "calibre-web",
                search_url = "http://nas:8083/opds/search/{searchTerms}",
            }, { username = "will", password = "secret" })
        end)

        it("is listed to edit or remove, after adding another", function()
            local menus = {}
            LibrarySettings.show(function(title, items)
                local menu = { title = title, item_table = items }
                function menu:switchItemTable(_, new_items)
                    self.item_table = new_items
                end
                table.insert(menus, menu)
                return menu
            end)
            local menu = menus[1]
            assert.are.equal("Your Libraries", menu.title)
            assert.are.equal("Add a library…", menu.item_table[1].text)
            assert.are.equal("Will's Books · Calibre-Web", menu.item_table[2].text)

            menu.item_table[2].callback()
            local dialog = helper.lastShown()
            assert.are.equal("Will's Books · nas:8083", dialog.title)
            assert.are.equal("Edit…", dialog.buttons[1][1].text)
            assert.are.equal("Remove", dialog.buttons[1][2].text)
        end)

        it("is renamed without asking its site again", function()
            local changed = 0
            LibrarySettings.edit(library, function()
                changed = changed + 1
            end)
            typeAndTap({ "Home" }, "Save")

            assert.are.equal(1, changed)
            assert.are.equal("Home", Settings:getLibraries()[1].name)
            assert.are.same({}, web.fetched)
        end)

        it("is found again at a new address", function()
            web.pages["http://nas:9000/opds"] = CALIBRE_WEB_FEED
            LibrarySettings.edit(library, function() end)
            typeAndTap({ [2] = "nas:9000/opds" }, "Save")

            local saved = Settings:getLibraries()[1]
            assert.are.equal("http://nas:9000/opds", saved.url)
            assert.are.equal("Will's Books", saved.name)
            assert.are.equal("will", saved.username)
            assert.are.equal(library.id, saved.id)
        end)

        it("is removed once that's confirmed", function()
            local changed = 0
            LibrarySettings.remove(library, function()
                changed = changed + 1
            end)
            local confirm = helper.lastShown()
            assert.matches("^Remove Will's Books from Kindle Fetch%?", confirm.text)
            confirm.ok_callback()

            assert.are.equal(1, changed)
            assert.are.same({}, Settings:getLibraries())
            assert.are.same({ "zlib", "libgen", "archive", "gutenberg" }, MultiSearch.sources())
        end)

        it("is named in the settings", function()
            assert.are.equal("Will's Books", LibrarySettings.describe())
        end)
    end)

    describe("adding a torrent", function()
        local torrent_path

        before_each(function()
            helper.run("mkdir -p " .. helper.quote(helper.state.data_dir .. "/settings"))
            torrent_path = helper.state.data_dir .. "/Books.torrent"
            helper.writeFile(torrent_path, fixtures.torrent("calibre"))
        end)

        it("is offered beside a Calibre or OPDS server", function()
            LibrarySettings.chooseKind(onAdded)
            local chooser = helper.lastShown()
            assert.are.equal("What would you like to add?", chooser.title)
            assert.are.equal("A Calibre or OPDS server", chooser.buttons[1][1].text)
            assert.are.equal("A torrent from your computer", chooser.buttons[2][1].text)

            chooser.buttons[2][1].callback()
            local dialog = inputDialog()
            assert.are.equal("Add a torrent", dialog.title)
            assert.are.equal("Your computer's address and port, e.g. 192.168.1.10:6881", dialog.fields[2].hint)
            assert.is_true(dialog.keyboard_shown)
        end)

        it("chooses the .torrent file on the device, keeping what was typed", function()
            require("ui.torrentsettings").add(onAdded)
            typeAndTap({ [2] = "192.168.1.10:6881", [3] = "Home" }, "Choose .torrent file…")
            local chooser = helper.lastShown()
            assert.is_true(chooser.select_file)
            assert.is_false(chooser.select_directory)
            assert.is_true(chooser.file_filter("Books.TORRENT"))
            assert.is_false(chooser.file_filter("Books.epub"))

            local dialog = inputDialog()
            chooser.onConfirm(torrent_path)
            assert.is_true(helper.wasClosed(dialog))
            assert.are.same({ torrent_path, "192.168.1.10:6881", "Home" }, inputDialog():getFields())
        end)

        it("adds the torrent, to search from then on", function()
            require("ui.torrentsettings").add(onAdded)
            typeAndTap({ torrent_path, "192.168.1.10:6881, nas.local:51413", "" }, "Add")

            assert.are.equal(1, added)
            local library = Settings:getLibraries()[1]
            assert.are.equal("Books", library.name)
            assert.are.equal("torrent", library.kind)
            assert.are.same({ "192.168.1.10:6881", "nas.local:51413" }, library.peers)
            assert.are.equal("library_" .. library.id, MultiSearch.sources()[1])
            assert.matches("^Added Books", helper.lastNotification())
        end)

        it("asks for the file and the computer's address first", function()
            require("ui.torrentsettings").add(onAdded)
            local dialog = inputDialog()
            typeAndTap({ "", "192.168.1.10:6881" }, "Add")
            assert.are.equal("Enter the torrent's magnet link, or choose its .torrent file", helper.lastNotification())
            typeAndTap({ torrent_path, "192.168.1.10" }, "Add")
            assert.matches("^Enter your computer's address", helper.lastNotification())
            assert.is_false(helper.wasClosed(dialog))
            assert.are.equal(0, added)
        end)

        it("asks again, with what was typed, when it isn't a torrent", function()
            helper.writeFile(torrent_path, "<html>not a torrent</html>")
            require("ui.torrentsettings").add(onAdded)
            typeAndTap({ torrent_path, "192.168.1.10:6881", "Home" }, "Add")
            assert.are.equal("The library couldn't be added: it isn't a torrent", helper.lastError())
            assert.are.same({ torrent_path, "192.168.1.10:6881", "Home" }, inputDialog():getFields())

            typeAndTap({ helper.state.data_dir .. "/missing.torrent" }, "Add")
            assert.are.equal("The library couldn't be added: the .torrent file couldn't be read", helper.lastError())
            assert.are.equal(0, added)
        end)

        -- fetching its details from the computer, as a magnet link has only its info hash (see TorrentMetadata)
        it("adds the torrent of a magnet link, its details fetched from the computer", function()
            local FakePeer = require("fakepeer")
            local TorrentMeta = require("util.torrentmeta")
            local data = fixtures.torrent("calibre")
            local spans = {}
            local metainfo = require("util.bencode").decode(data, { spans = spans })
            local peer = FakePeer.new(TorrentMeta.parse(data), "", {
                metadata = data:sub(spans[metainfo.info][1], spans[metainfo.info][2]),
            })
            package.loaded["socket"] = { tcp = FakePeer.network({ ["192.168.1.10:6881"] = peer }) }
            local link = "magnet:?xt=urn:btih:" .. fixtures.TORRENTS.calibre .. "&dn=Home+Books"

            require("ui.torrentsettings").add(onAdded)
            typeAndTap({ link, "192.168.1.10:6881", "" }, "Add")
            package.loaded["socket"] = nil
            assert.are.equal(1, added)
            local library = Settings:getLibraries()[1]
            -- named as the link names it
            assert.are.equal("Home Books", library.name)
            assert.are.equal(fixtures.TORRENTS.calibre, library.info_hash)
            assert.matches("^Added Home Books", helper.lastNotification())
            -- having said what it was waiting for, while it waited
            local message = helper.state.trapped[1].trap_widget
            assert.are.equal("Fetching the torrent's details from your computer...", message.title or message.text)
            assert.is_true(helper.wasClosed(message))
        end)

        it("asks again, with what was typed, when the details can't be fetched or it's called off", function()
            local FakePeer = require("fakepeer")
            package.loaded["socket"] = { tcp = FakePeer.network({}) }
            local link = "magnet:?xt=urn:btih:" .. fixtures.TORRENTS.calibre
            require("ui.torrentsettings").add(onAdded)
            typeAndTap({ link, "192.168.1.10:6881", "Home" }, "Add")
            assert.matches("^The library couldn't be added: your computer didn't answer", helper.lastError())
            assert.are.same({ link, "192.168.1.10:6881", "Home" }, inputDialog():getFields())

            helper.state.dismiss = true
            typeAndTap({ link, "192.168.1.10:6881", "Home" }, "Add")
            assert.are.same({ link, "192.168.1.10:6881", "Home" }, inputDialog():getFields())

            typeAndTap({ "magnet:?dn=nothing", "192.168.1.10:6881", "Home" }, "Add")
            assert.matches("^The library couldn't be added", helper.lastError())
            package.loaded["socket"] = nil
            assert.are.equal(0, added)
        end)

        it(
            "uses the torrent's trackers where turned on, saying others will see the e-reader, needing no address",
            function()
                require("ui.torrentsettings").add(onAdded)
                typeAndTap({ torrent_path, "", "Public" }, "Use the torrent's trackers: off")
                -- (in a message that stays until it's dismissed, over the dialog)
                assert.matches("will see this e%-reader's internet address", helper.lastShown().text)
                local dialog = inputDialog()
                assert.are.same({ torrent_path, "", "Public" }, dialog:getFields())
                assert.is_truthy(button(dialog, "Use the torrent's trackers: on"))

                typeAndTap({}, "Add")
                assert.are.equal(1, added)
                local library = Settings:getLibraries()[1]
                assert.is_true(library.trackers)
                assert.are.same({}, library.peers)

                -- and edited to be off, which needs an address again
                require("ui.torrentsettings").edit(library, function() end)
                typeAndTap({}, "Use the torrent's trackers: on")
                typeAndTap({}, "Save")
                assert.matches("^Enter your computer's address", helper.lastNotification())
                typeAndTap({ [2] = "192.168.1.10:6881" }, "Save")
                assert.is_nil(Settings:getLibraries()[1].trackers)
            end
        )

        it("reads the computers' addresses typed in", function()
            local TorrentSettings = require("ui.torrentsettings")
            assert.are.same({ "a:1", "b:2", "[::1]:3" }, TorrentSettings.parsePeers(" a:1, b:2  [::1]:3 "))
            assert.is_nil(TorrentSettings.parsePeers("a:1, b"))
            assert.is_nil(TorrentSettings.parsePeers("  "))
        end)
    end)

    describe("a torrent added", function()
        local library

        before_each(function()
            helper.run("mkdir -p " .. helper.quote(helper.state.data_dir .. "/settings"))
            library = require("api.libraries").addTorrent(fixtures.torrent("calibre"), { "192.168.1.10:6881" })
        end)

        it("is listed by its computer's address, to edit or remove", function()
            local menus = {}
            LibrarySettings.show(function(title, items)
                local menu = { title = title, item_table = items }
                function menu:switchItemTable(_, new_items)
                    self.item_table = new_items
                end
                table.insert(menus, menu)
                return menu
            end)
            assert.are.equal("Books · Torrent", menus[1].item_table[2].text)
            menus[1].item_table[2].callback()
            local dialog = helper.lastShown()
            assert.are.equal("Books · 192.168.1.10:6881", dialog.title)

            dialog.buttons[1][1].callback()
            assert.are.equal("Edit Books", inputDialog().title)
            assert.are.equal("192.168.1.10:6881", inputDialog().fields[2].text)
        end)

        it("is renamed, and given other addresses", function()
            local changed = 0
            require("ui.torrentsettings").edit(library, function()
                changed = changed + 1
            end)
            typeAndTap({ "Home", "192.168.1.11:6881 192.168.1.12:6881" }, "Save")
            assert.are.equal(1, changed)
            local saved = Settings:getLibraries()[1]
            assert.are.equal("Home", saved.name)
            assert.are.same({ "192.168.1.11:6881", "192.168.1.12:6881" }, saved.peers)
            assert.are.equal(library.info_hash, saved.info_hash)
        end)

        it("has its torrent replaced with a .torrent file chosen, as once books are added to the folder", function()
            local changed = 0
            require("ui.torrentsettings").edit(library, function()
                changed = changed + 1
            end)
            local dialog = inputDialog()
            local path = helper.state.data_dir .. "/Books 2.torrent"
            helper.writeFile(path, fixtures.torrent("single"))
            button(dialog, "Replace the torrent…").callback()
            helper.lastShown().onConfirm(path)
            assert.is_true(helper.wasClosed(dialog))
            assert.are.equal(1, changed)
            assert.are.equal(fixtures.TORRENTS.single, Settings:getLibraries()[1].info_hash)
            assert.are.equal("Replaced the torrent of Books", helper.lastNotification())
            -- the old one forgotten
            assert.is_nil(require("util.torrentfiles").read(fixtures.TORRENTS.calibre))

            require("ui.torrentsettings").edit(library, function() end)
            helper.writeFile(path, "not a torrent")
            button(inputDialog(), "Replace the torrent…").callback()
            helper.lastShown().onConfirm(path)
            assert.are.equal("The torrent couldn't be replaced: it isn't a torrent", helper.lastError())
            assert.are.equal(fixtures.TORRENTS.single, Settings:getLibraries()[1].info_hash)
        end)

        -- as Anna's Archive's torrents name their files by AACID or md5, which its metadata files give titles to
        it("imports its books' titles from a metadata file chosen, saying how many of its files have them", function()
            local changed = 0
            require("ui.torrentsettings").edit(library, function()
                changed = changed + 1
            end)
            local dialog = inputDialog()
            local path = helper.state.data_dir .. "/records.jsonl"
            helper.writeFile(path, '{"title":"Nothing in this torrent"}\n')
            button(dialog, "Import titles…").callback()
            local chooser = helper.lastShown()
            assert.is_truthy(chooser.file_filter("annas_archive_meta__aacid__zlib3_records.jsonl.seekable.zst"))
            assert.is_falsy(chooser.file_filter("Dune.epub"))
            chooser.onConfirm(path)
            assert.is_true(helper.wasClosed(dialog))
            assert.are.equal("0 of the 7 files of Books have titles now", helper.lastNotification())
            assert.are.equal(1, changed)
            local message = helper.state.trapped[1].trap_widget
            assert.are.equal("Reading the titles of the library's books...", message.title or message.text)

            require("ui.torrentsettings").edit(library, function() end)
            button(inputDialog(), "Import titles…").callback()
            helper.lastShown().onConfirm(helper.state.data_dir .. "/missing.jsonl")
            assert.are.equal("The titles couldn't be imported: the file couldn't be read", helper.lastError())

            helper.state.dismiss = true
            require("ui.torrentsettings").edit(library, function() end)
            button(inputDialog(), "Import titles…").callback()
            helper.lastShown().onConfirm(path)
            assert.are.equal(1, changed)
        end)

        it("isn't saved without an address", function()
            require("ui.torrentsettings").edit(library, function() end)
            typeAndTap({ "Home", "" }, "Save")
            assert.matches("^Enter your computer's address", helper.lastNotification())
            assert.are.equal("Books", Settings:getLibraries()[1].name)
        end)
    end)

    it("names none in the settings, where none have been added", function()
        assert.are.equal("None", LibrarySettings.describe())
    end)
end)
