local KindleFetchSettings = require("settings.settings")
local UIManager = require("ui/uimanager")
local ConfirmBox = require("ui/widget/confirmbox")
local DownloadMgr = require("ui/downloadmgr")
local Menu = require("ui/widget/menu")
local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local Screen = require("device").screen
local NotifyUtil = require("util.notifyutil")
local SearchCache = require("cache.searchcache")
local UrlCache = require("cache.urlcache")
local CoverCache = require("cache.covercache")
local ZlibAccount = require("api.zlibaccount")
local ZlibLogin = require("ui.zliblogin")
local LibrarySettings = require("ui.librarysettings")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local LogUtil = require("util.logutil")
local ProxyUtil = require("util.proxyutil")
local CurlVersion = require("util.curlversion")
local StringUtil = require("util.stringutil")
local PathUtil = require("util.pathutil")
local Diagnostics = require("ui.diagnostics")
local Rollback = require("updater.rollback")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local SettingsPage = {}

-- say when a setting couldn't be saved (see KindleFetchSettings:setSetting), which would go back to what it was
local function saved(ok, err)
    if not ok then
        NotifyUtil.error(err)
    end
end

local function formatDays(days)
    return T(N_("1 day", "%1 days", days), days)
end

-- what's shown on the right in a menu, cut short as KOReader's would leave no room for the label beside it
local function fitValue(text)
    local per_page = G_reader_settings:readSetting("items_per_page") or 14
    local font_size = G_reader_settings:readSetting("items_font_size") or Menu.getItemFontSize(per_page)
    -- (in the font the menu shows it in)
    local face = Font:getFace("infont", font_size - 4)
    local fits = RenderText:getSubTextByWidth(text, face, math.floor(Screen:getWidth() / 2))
    return fits == text and text or fits .. "…"
end

-- the most of a folder's path that's shown, which is about as much as fits beside its label
local MAX_FOLDER_LENGTH = 32

-- the end of a long folder's path, which says the most about it, e.g. "…/documents/books"
function SettingsPage.shortenFolder(path)
    if #path <= MAX_FOLDER_LENGTH then
        return path
    end
    local shortened = path
    while #shortened > MAX_FOLDER_LENGTH - 1 do
        local rest = shortened:match("^/?[^/]+(/.+)$")
        if not rest then
            break
        end
        shortened = rest
    end
    return "…" .. shortened
end

-- the names of the chosen choices (each with its text and the code it's saved as), All, or All but the rest if shorter
local function describeChosen(choices, chosen)
    local is_chosen = {}
    for __, code in ipairs(chosen) do
        is_chosen[code] = true
    end
    local names, others = {}, {}
    for __, choice in ipairs(choices) do
        if choice.code then
            table.insert(is_chosen[choice.code] and names or others, choice.text)
        end
    end
    if #others == 0 then
        return _("All")
    end
    local named, all_but = table.concat(names, ", "), T(_("All but %1"), table.concat(others, ", "))
    return #all_but < #named and all_but or named
end

-- the file types that can be chosen, under a heading for each kind
local function fileTypeChoices()
    local categories = {
        {
            name = _("Ebooks"),
            types = KindleFetchSettings:getEbookFileTypes(),
        },
        {
            name = _("Comics"),
            types = KindleFetchSettings:getComicFileTypes(),
        },
        {
            name = _("Documents"),
            types = KindleFetchSettings:getDocumentFileTypes(),
        },
        {
            name = _("Images"),
            types = KindleFetchSettings:getImageFileTypes(),
        },
        {
            name = _("Web"),
            types = KindleFetchSettings:getWebFileTypes(),
        },
    }

    local choices = {}
    for __, category in ipairs(categories) do
        table.insert(choices, {
            heading = category.name,
        })
        for __, ext in ipairs(category.types) do
            table.insert(choices, {
                text = ext,
                code = ext,
            })
        end
    end
    return choices
end

-- a menu that fills the screen (from the settings, or the results, see changeLanguages)
function SettingsPage:newMenu(title, item_table, onClose)
    local size = Screen:getSize()
    return Menu:new {
        title = title,
        item_table = item_table,
        covers_fullscreen = true,
        is_borderless = true,
        -- with square corners: rounded ones aren't painted, and show what was on screen before
        is_popout = false,
        width = size.w,
        height = size.h,
        onClose = onClose,
    }
end

function SettingsPage:settingsItems()
    local this = self
    local show_book_covers = KindleFetchSettings:getShowBookCovers()
    local download_dir = KindleFetchSettings:getDownloadDir()
    local languages = KindleFetchSettings:getPreferredLanguages()
    local file_types = KindleFetchSettings:getPreferredFileTypes()
    local book_types = KindleFetchSettings:getPreferredBookTypes()
    local check_for_updates = KindleFetchSettings:getCheckForUpdates()
    local search_cache_days = KindleFetchSettings:getSearchCacheExpiryDays()
    local mirror_cache_days = KindleFetchSettings:getMirrorCacheExpiryDays()
    local proxy = ProxyUtil.get()
    local encrypted_dns = KindleFetchSettings:getEncryptedDns()

    local items = {
        {
            text = T(_("Show Book Covers: %1"), show_book_covers and "☑" or "☐"),
            callback = function()
                this:changeBookCoverVisibility()
            end,
        },
        {
            text = T(_("Download Folder: %1"), SettingsPage.shortenFolder(download_dir)),
            callback = function()
                this:changeDownloadFolder()
            end,
        },
        {
            text = T(_("Z-Library Account: %1"), ZlibAccount:getEmail() or _("Not logged in")),
            callback = function()
                this:changeZlibAccount()
            end,
        },
        {
            -- such as Calibre's content server (see LibrarySettings)
            text = T(_("Your Libraries: %1"), LibrarySettings.describe()),
            callback = function()
                this:changeLibraries()
            end,
        },
        {
            text = T(
                _("Preferred Languages: %1"),
                describeChosen(KindleFetchSettings:getAvailableLanguages(), languages)
            ),
            callback = function()
                this:changeLanguages()
            end,
        },
        {
            text = T(_("Preferred File Types: %1"), describeChosen(fileTypeChoices(), file_types)),
            callback = function()
                this:changeFileTypes()
            end,
        },
        {
            text = T(
                _("Preferred Book Types: %1"),
                describeChosen(KindleFetchSettings:getAvailableBookTypes(), book_types)
            ),
            callback = function()
                this:changeBookTypes()
            end,
        },
        {
            text = T(_("Check for Updates Automatically: %1"), check_for_updates and "☑" or "☐"),
            callback = function()
                this:changeCheckForUpdates()
            end,
        },
        {
            text = T(_("Keep Searches For: %1"), formatDays(search_cache_days)),
            callback = function()
                this:changeCacheExpiry(_("Keep Searches For"), search_cache_days, function(days)
                    saved(KindleFetchSettings:setSearchCacheExpiryDays(days))
                end)
            end,
        },
        {
            text = T(_("Keep Mirrors For: %1"), formatDays(mirror_cache_days)),
            callback = function()
                this:changeCacheExpiry(_("Keep Mirrors For"), mirror_cache_days, function(days)
                    saved(KindleFetchSettings:setMirrorCacheExpiryDays(days))
                end)
            end,
        },
        {
            -- KOReader's, which Kindle Fetch goes through for everything (see ProxyUtil)
            text = T(_("HTTP Proxy: %1"), proxy and ProxyUtil.describe(proxy) or _("Off")),
            callback = function()
                this:changeProxy()
            end,
        },
        {
            -- (see CurlUtil.applyEncryptedDns), which can be turned off whether or not curl can look names up with it
            text = T(_("Encrypted DNS: %1"), encrypted_dns and "☑" or "☐"),
            enabled = encrypted_dns or CurlVersion.canUseEncryptedDns(),
            callback = function()
                this:changeEncryptedDns()
            end,
        },
        {
            text = _("Clear Cache"),
            callback = function()
                this:clearCache()
            end,
        },
    }

    -- the version installed before the last update, while it's kept, in case this one doesn't work on this device
    local plugin_path = PathUtil.getPluginPath()
    local previous_version = Rollback.goneBackTo(plugin_path) or Rollback.previousVersion(plugin_path)
    if previous_version then
        table.insert(items, {
            text = T(_("Go back to v%1"), previous_version),
            callback = function()
                this:goBack()
            end,
        })
    end
    return items
end

-- go back to the version installed before the last update (see Rollback), once KOReader has restarted
function SettingsPage:goBack()
    local plugin_path = PathUtil.getPluginPath()
    local function askForRestart(version)
        UIManager:askForRestart(
            T(_("Kindle Fetch has gone back to v%1, which KOReader will use once it restarts."), version)
        )
    end
    -- rather than swapping them again, which would put back the version just left
    local gone_back_to = Rollback.goneBackTo(plugin_path)
    if gone_back_to then
        askForRestart(gone_back_to)
        return
    end

    local previous_version = Rollback.previousVersion(plugin_path) or "?"
    local current_version = Diagnostics.version() or "?"
    UIManager:show(ConfirmBox:new {
        text = T(
            _("Go back to Kindle Fetch v%1? v%2, the version installed now, is kept to go forward to again."),
            previous_version,
            current_version
        ),
        ok_text = _("Go back"),
        ok_callback = function()
            local ok, err = Rollback.goBack(plugin_path)
            if not ok then
                NotifyUtil.error(T(_("Going back failed: %1"), err))
                return
            end
            -- so it isn't offered again every day, only when asked to check for updates
            KindleFetchSettings:setSkippedVersion(current_version)
            askForRestart(previous_version)
        end,
    })
end

function SettingsPage:showSettings()
    self.menu = self:newMenu(_("Kindle Fetch Settings"), self:settingsItems())
    UIManager:show(self.menu)
end

-- update the open menu in place, on its page, as reopening it flashes the screen twice (nothing once it has closed)
function SettingsPage:refresh()
    if self.menu and UIManager:isWidgetShown(self.menu) then
        self.menu:switchItemTable(nil, self:settingsItems(), -1)
    end
end

function SettingsPage:changeBookCoverVisibility()
    saved(KindleFetchSettings:setShowBookCovers(not KindleFetchSettings:getShowBookCovers()))
    self:refresh()
end

function SettingsPage:changeCacheExpiry(title, current_days, save)
    local this = self
    local menu
    local items = {}

    for __, days in ipairs(KindleFetchSettings:getAvailableCacheExpiryDays()) do
        table.insert(items, {
            text = string.format("%s %s", days == current_days and "◉" or "○", formatDays(days)),
            callback = function()
                save(days)
                UIManager:close(menu)
                this:refresh()
            end,
        })
    end

    menu = self:newMenu(title, items)
    UIManager:show(menu)
end

-- set or turn off KOReader's HTTP proxy, as its network settings do, which Kindle Fetch goes through (see ProxyUtil)
function SettingsPage:changeProxy()
    local this = self
    local dialog
    dialog = InputDialog:new {
        title = _("HTTP Proxy"),
        description = _("Kindle Fetch and KOReader go through it, as set in KOReader's network settings too."),
        input = G_reader_settings:readSetting("http_proxy") or "http://",
        input_hint = "http://proxy.example:8080",
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Turn off"),
                    enabled = ProxyUtil.get() ~= nil,
                    callback = function()
                        UIManager:close(dialog)
                        NetworkMgr:setHTTPProxy(nil)
                        LogUtil.info("turned KOReader's HTTP proxy off")
                        this:refresh()
                    end,
                },
                {
                    text = _("Turn on"),
                    is_enter_default = true,
                    callback = function()
                        local proxy = StringUtil.trim(dialog:getInputText())
                        if not proxy:find("^%a[%w+.-]*://[^%s/]+") then
                            NotifyUtil.info(_("Enter the proxy's address, e.g. http://proxy.example:8080"))
                            return
                        end
                        UIManager:close(dialog)
                        NetworkMgr:setHTTPProxy(proxy)
                        -- (without who it's logged into as, which can have a password in it)
                        LogUtil.info("turned KOReader's HTTP proxy on:", ProxyUtil.describe(proxy))
                        this:refresh()
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function SettingsPage:changeEncryptedDns()
    saved(KindleFetchSettings:setEncryptedDns(not KindleFetchSettings:getEncryptedDns()))
    self:refresh()
end

function SettingsPage:changeCheckForUpdates()
    saved(KindleFetchSettings:setCheckForUpdates(not KindleFetchSettings:getCheckForUpdates()))
    self:refresh()
end

-- log in to Z-Library, or out of the account logged into
function SettingsPage:changeZlibAccount()
    local this = self
    if not ZlibAccount:isLoggedIn() then
        ZlibLogin.show(function()
            this:refresh()
        end)
        return
    end

    UIManager:show(ConfirmBox:new {
        text = T(_("Log out of Z-Library (%1)?"), ZlibAccount:getEmail()),
        ok_text = _("Log out"),
        ok_callback = function()
            ZlibAccount:logout()
            this:refresh()
        end,
    })
end

-- add the libraries to search, such as Calibre's content server, or edit or remove those added (see LibrarySettings)
function SettingsPage:changeLibraries()
    local this = self
    LibrarySettings.show(function(title, items)
        return this:newMenu(title, items)
    end, function()
        this:refresh()
    end)
end

function SettingsPage:changeDownloadFolder()
    local this = self

    DownloadMgr:new {
        title = _("Choose download directory"),
        onConfirm = function(dir)
            local ok, err = KindleFetchSettings:setDownloadDir(dir)
            if ok then
                this:refresh()
            else
                NotifyUtil.error(T(_("Books can't be downloaded to %1: %2"), dir, err))
            end
        end,
    }:chooseDir()
end

-- a menu of choices to tick, saved on closing, kept open while none are or save returns false, then on_closed(changed)
function SettingsPage:tickSeveral(title, choices, ticked, save, none_text, on_closed, ticked_first)
    local this = self
    local selected = {}
    for __, code in ipairs(ticked) do
        selected[code] = true
    end

    -- the codes of every choice, and of those under each heading
    local codes, under, heading = {}, {}, nil
    for __, choice in ipairs(choices) do
        if choice.heading then
            heading = choice
            under[heading] = {}
        else
            table.insert(codes, choice.code)
            if heading then
                table.insert(under[heading], choice.code)
            end
        end
    end
    -- in the order they're listed in, which stays the same as they're ticked
    local listed = choices
    if ticked_first then
        local rest = {}
        listed = {}
        for __, choice in ipairs(choices) do
            table.insert(selected[choice.code] and listed or rest, choice)
        end
        for __, choice in ipairs(rest) do
            table.insert(listed, choice)
        end
    end

    local function countTicked(of)
        local count = 0
        for __, code in ipairs(of) do
            count = count + (selected[code] and 1 or 0)
        end
        return count
    end

    local menu
    local function items()
        local item_table = {}
        local function add(item, changes, tick)
            item.callback = function()
                for __, code in ipairs(changes) do
                    selected[code] = tick
                end
                -- tick them in the menu that's open, which stays on the page it's on
                menu:switchItemTable(nil, items(), -1)
            end
            table.insert(item_table, item)
        end

        if #codes > 2 then
            local none = countTicked(codes) == 0
            add({
                text = none and _("Tick all") or _("Untick all"),
                bold = true,
                -- as it can't be left like that
                mandatory = none and fitValue(none_text) or nil,
            }, codes, none)
        end
        for __, choice in ipairs(listed) do
            if choice.heading then
                local count, total = countTicked(under[choice]), #under[choice]
                add({
                    text = string.format("%s %s", count == total and "☑" or "☐", choice.heading),
                    bold = true,
                    mandatory = count > 0 and count < total and T(_("%1 of %2"), count, total) or nil,
                }, under[choice], count < total)
            else
                add({
                    text = string.format("%s %s", selected[choice.code] and "☑" or "☐", choice.text),
                    indent = heading and Screen:scaleBySize(20) or nil,
                }, { choice.code }, not selected[choice.code])
            end
        end
        return item_table
    end

    -- whether KOReader's Home key is closing it, which repeats until what's on top changes, so this can't stay open
    local going_home = false
    menu = self:newMenu(title, items(), function()
        local result = {}
        for __, choice in ipairs(choices) do
            if choice.code and selected[choice.code] then
                table.insert(result, choice.code)
            end
        end

        local refused = false
        if #result == 0 then
            NotifyUtil.info(none_text)
            if not going_home then
                return
            end
        else
            refused = save(result) == false
            if refused and not going_home then
                -- what's ticked can't be saved, as save has said
                return
            end
        end
        UIManager:close(menu)
        this:refresh()
        if on_closed then
            local changed = #result ~= #ticked
            for __, code in ipairs(ticked) do
                changed = changed or not selected[code]
            end
            on_closed(changed and #result > 0 and not refused)
        end
    end)
    if Menu.onHome then
        function menu:onHome()
            going_home = true
            return Menu.onHome(self)
        end
    end
    UIManager:show(menu)
end

-- change the languages of the books shown, from the settings or the results, calling on_closed as tickSeveral does
function SettingsPage:changeLanguages(on_closed)
    self:tickSeveral(
        _("Preferred Languages"),
        KindleFetchSettings:getAvailableLanguages(),
        KindleFetchSettings:getPreferredLanguages(),
        function(languages)
            saved(KindleFetchSettings:setPreferredLanguages(languages))
        end,
        _("Select at least one language"),
        on_closed,
        -- rather than on any of eight pages of them
        true
    )
end

-- as changeLanguages, for their file types
function SettingsPage:changeFileTypes(on_closed)
    local choices = fileTypeChoices()

    self:tickSeveral(
        _("Preferred File Types"),
        choices,
        KindleFetchSettings:getPreferredFileTypes(),
        function(file_types)
            saved(KindleFetchSettings:setPreferredFileTypes(file_types))
        end,
        _("Select at least one file type"),
        on_closed
    )
end

-- as changeLanguages, for their book types (on Library Genesis)
function SettingsPage:changeBookTypes(on_closed)
    self:tickSeveral(
        _("Preferred Book Types"),
        KindleFetchSettings:getAvailableBookTypes(),
        KindleFetchSettings:getPreferredBookTypes(),
        function(book_types)
            saved(KindleFetchSettings:setPreferredBookTypes(book_types))
        end,
        _("Select at least one book type"),
        on_closed
    )
end

-- forget the saved searches, mirrors and covers, rather than their files having to be found and deleted by hand
function SettingsPage:clearCache()
    UIManager:show(ConfirmBox:new {
        text = _("Clear the searches, mirrors and book covers that Kindle Fetch has saved?"),
        ok_text = _("Clear"),
        ok_callback = function()
            SearchCache:clear()
            UrlCache:clear()
            CoverCache:clear()
            KindleFetchSettings:clearRecentSearches()
            NotifyUtil.info(_("Cache cleared"))
        end,
    })
end

return SettingsPage
