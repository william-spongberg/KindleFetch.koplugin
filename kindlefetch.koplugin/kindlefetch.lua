local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local BD = require("ui/bidi")
local KindleFetchSettings = require("settings.settings")
local SettingsPage = require("settings.settingspage")
local Diagnostics = require("ui.diagnostics")
local Feedback = require("ui.feedback")
local InstalledVersion = require("updater.installedversion")
local NetworkMgr = require("ui/network/manager")
local Connection = require("ui.connection")
local StringUtil = require("util.stringutil")
local Sites = require("api.sites")
local Book = require("api.book")
local MultiSearch = require("api.multisearch")
local Downloader = require("api.downloader")
local HttpUtil = require("util.httputil")
local FileUtil = require("util.fileutil")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local BookMenu = require("ui.bookmenu")
local BookChooser = require("ui.bookchooser")
local DownloadList = require("ui.downloadlist")
local WaitingMessage = require("ui.waitingmessage")
local ZlibLogin = require("ui.zliblogin")
local ErrorFixes = require("ui.errorfixes")
local SecondTap = require("ui.secondtap")
local partlyBold = require("ui.partlybold")
local SearchBox = require("ui.searchbox")
local ResultsView = require("ui.resultsview")
local SearchSession = require("api.searchsession")
local ZlibAccount = require("api.zlibaccount")
local Libraries = require("api.libraries")
local SearchCache = require("cache.searchcache")
local UrlCache = require("cache.urlcache")
local CurlUpdater = require("updater.curlupdater")
local CurlUtil = require("util.curlutil")
local PluginUpdater = require("updater.pluginupdater")
local Errors = require("util.errors")
local Guard = require("util.guard")
local T = require("ffi/util").template
local _ = require("gettext")

-- a new instance is made per file manager or book opened, so check for updates and clear old caches once a session
local update_check_scheduled = false
local version_checked = false
-- and only check for updates automatically once a day, in seconds
local UPDATE_CHECK_INTERVAL = 24 * 60 * 60
-- the most of what's highlighted in a book, or pasted, that's searched for (see tidyQuery), as a paragraph can't be
local MAX_QUERY_LENGTH = 100
-- the plugin for the file manager or book opened last, for the buttons added to KOReader's dialogs once a session
local latest
local file_dialog_buttons_added = false
-- the libraries said this session not to be reachable, which aren't said to be again (see sayFailed)
local unreachable_said = {}

local function updateCheckDue()
    local last_check = KindleFetchSettings:getLastUpdateCheck()
    -- (or the clock has been put back since, as an e-reader's can be)
    return not last_check or math.abs(os.time() - last_check) >= UPDATE_CHECK_INTERVAL
end

-- what's needed to make sense of a crash.log from someone else's device
local function logEnvironment()
    LogUtil.info(Diagnostics.summary())
    LogUtil.info(
        "downloading to",
        KindleFetchSettings:getDownloadDir(),
        "with covers",
        KindleFetchSettings:getShowBookCovers() and "on" or "off",
        "and update checks",
        KindleFetchSettings:getCheckForUpdates() and "on" or "off"
    )
    if not BookMenu.isSupported() then
        LogUtil.warn("showing results as a list without covers, as this KOReader's menu can't lay them out")
    end
end

-- clear caches left by other versions of the plugin, as their contents may not work with this one
local function clearCachesAfterUpdate()
    local version = InstalledVersion.running
    if not version or version == KindleFetchSettings:getLastVersion() then
        return
    end

    LogUtil.info(
        "Kindle Fetch was",
        KindleFetchSettings:getLastVersion() or "not installed",
        "before, so clearing its caches"
    )
    SearchCache:clear()
    UrlCache:clear()
    KindleFetchSettings:setLastVersion(version)
end

local KindleFetch = WidgetContainer:new {
    name = "kindlefetch",
    is_doc_only = false,
}

function KindleFetch:onDispatcherRegisterActions()
    Dispatcher:registerAction("kindlefetch_action", {
        category = "none",
        event = "KindleFetch",
        title = _("Kindle Fetch"),
        general = true,
    })
    Dispatcher:registerAction("kindlefetch_archive_action", {
        category = "none",
        event = "KindleFetchArchive",
        title = T(_("Kindle Fetch: search %1"), Sites.archive.NAME),
        general = true,
    })
    Dispatcher:registerAction("kindlefetch_zlib_action", {
        category = "none",
        event = "KindleFetchZlib",
        title = T(_("Kindle Fetch: search %1"), Sites.zlib.NAME),
        general = true,
    })
end

-- cancel downloads on exit or Close (as on power off or USB), so curl isn't left running, letting the event carry on
function KindleFetch:onExit()
    if #Downloader:getActiveDownloads() > 0 then
        LogUtil.info("cancelling downloads, as KOReader is closing")
    end
    Downloader:cancelAllDownloads()
end
KindleFetch.onRestart = KindleFetch.onExit
KindleFetch.onClose = KindleFetch.onExit

-- or as the file browser goes, as its list of files keeps Close to itself, but not to open a book (which it says it is)
function KindleFetch:onCloseWidget()
    if self.in_file_browser and not self.ui.tearing_down then
        self:onExit()
    end
end

-- save the searches waiting to be when KOReader saves its settings, as on exit, sleep and opening a book
function KindleFetch:onFlushSettings()
    SearchCache:saveNow()
end

-- downloads wait while the device sleeps or Wi-Fi is off, carrying on once it's back (again without returning true)
function KindleFetch:onSuspend()
    Downloader:onSuspend()
end
function KindleFetch:onResume()
    Downloader:onResume()
end
function KindleFetch:onNetworkDisconnected()
    Downloader:onNetworkDisconnected()
end
function KindleFetch:onNetworkConnected()
    Downloader:onNetworkConnected()
end

-- sent by the dispatcher actions (e.g. gestures): the search box, or one site's, from when each site had a gesture
function KindleFetch:onKindleFetch()
    self:setupUI()
    return true
end
function KindleFetch:onKindleFetchArchive()
    self:setupUI(nil, { "archive" })
    return true
end
function KindleFetch:onKindleFetchZlib()
    self:setupUI(nil, { "zlib" })
    return true
end

-- the first of a book's authors (which KOReader has on lines of their own, unless the book has them in one, as in
-- "Austen, Jane; Someone Else"), or nil where it has none
local function firstAuthor(props)
    local authors = type(props) == "table" and props.authors
    local author = type(authors) == "string" and StringUtil.trim(authors:gsub(" & ", ";"):match("^[%s;]*([^\n;]*)"))
        or ""
    return author ~= "" and author or nil
end

-- add More by this author to the dialog on holding a book, where this KOReader can, once a session as it's KOReader's
local function addFileDialogButtons()
    local FileManager = require("apps/filemanager/filemanager")
    if file_dialog_buttons_added or not FileManager.addFileDialogButtons then
        return
    end
    file_dialog_buttons_added = true
    local widgets = { FileManager }
    for __, name in ipairs({ "filemanagerhistory", "filemanagercollection", "filemanagerfilesearcher" }) do
        local found, widget = pcall(require, "apps/filemanager/" .. name)
        if found then
            table.insert(widgets, widget)
        end
    end
    for __, widget in ipairs(widgets) do
        FileManager.addFileDialogButtons(widget, "kindlefetch", function(__, is_file, book_props)
            -- (nothing, rather than KOReader's dialog, where something goes wrong, see Guard)
            local author = is_file and Guard.call("finding a book's author", firstAuthor, Guard.quiet, book_props)
            if not author then
                return nil
            end
            return {
                {
                    text = _("More by this author"),
                    callback = Guard.wrap("searching for more by an author", function()
                        local menu = widget.getMenuInstance and widget.getMenuInstance()
                        if menu and menu.file_dialog then
                            UIManager:close(menu.file_dialog)
                        end
                        latest:searchFor(author)
                    end),
                },
            }
        end)
    end
end

function KindleFetch:init()
    -- load settings
    KindleFetchSettings:load()
    latest = self
    -- rather than a book, which is gone from self.ui by the time it closes (see onCloseWidget)
    self.in_file_browser = self.ui.document == nil
    -- and offer the libraries added to search with the other sites
    Libraries.register()

    if not version_checked then
        version_checked = true
        logEnvironment()
        clearCachesAfterUpdate()
        -- tidy up after the last session, which may have closed with downloads still running
        CurlUtil.removeLeftovers()
        Downloader:allowSleepAfterCrash()
        PluginUpdater.removeKeptVersion()
    end

    -- register to main menu
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    -- and to KOReader's own dialogs, to search from books (see searchFor)
    addFileDialogButtons()
    if self.ui.highlight and self.ui.highlight.addToHighlightDialog then
        self:addToHighlightDialog()
    end

    -- if network is connected, schedule update checks after UI is ready
    if
        not update_check_scheduled
        and KindleFetchSettings:getCheckForUpdates()
        and NetworkMgr:isConnected()
        and updateCheckDue()
    then
        update_check_scheduled = true
        -- (saying nothing if it goes wrong, as it wasn't asked for)
        Guard.scheduleIn(0.1, "checking for updates", function()
            -- (again once it's due, as KOReader can go weeks without restarting)
            update_check_scheduled = false
            -- the next check waits a day even if this fails, as too old a curl was offered updating every start (#57)
            KindleFetchSettings:setLastUpdateCheck(os.time())
            -- check curl is at min version
            CurlUpdater.checkVersion()
            -- check for updates
            PluginUpdater.checkForUpdates(false)
        end, Guard.quiet)
    end
end

function KindleFetch:checkForUpdates()
    Connection.run(function()
        NotifyUtil.info(_("Checking for updates..."))
        CurlUpdater.checkVersion(true)
        PluginUpdater.checkForUpdates(true)
    end)
end

-- put Kindle Fetch first in KOReader's Search menu, which lists plugins last, on its second page, unless the user has a
-- menu order of their own (see KOReader's MenuSorter). menu is the file browser's or the book's: filemanager or reader
local function putFirstInSearchMenu(menu)
    local found, order = pcall(require, "ui/elements/" .. menu .. "_menu_order")
    local search = found and type(order) == "table" and order.search
    if type(search) ~= "table" or search[1] == "kindlefetch" then
        return
    end
    if FileUtil.isValidFile(DataStorage:getSettingsDir() .. "/" .. menu .. "_menu_order.lua") then
        return
    end
    table.insert(search, 1, "kindlefetch")
    -- (a line under it)
    table.insert(search, 2, "----------------------------")
end

function KindleFetch:addToMainMenu(menu_items)
    putFirstInSearchMenu(self.ui.document and "reader" or "filemanager")
    menu_items.kindlefetch = {
        text = _("Kindle Fetch"),
        -- where it's listed when it isn't put first
        sorting_hint = "search",
        sub_item_table = {
            {
                -- the sites ticked in it (see SearchBox.chooseSites)
                text = _("Search"),
                callback = function()
                    self:setupUI()
                end,
            },
            {
                -- where a download that was hidden can be shown again, or read, without finding its book again
                text_func = function()
                    local count = #Downloader:getActiveDownloads()
                    return count > 0 and T(_("Downloads (%1)"), count) or _("Downloads")
                end,
                callback = function()
                    self:showDownloads()
                end,
            },
            {
                text = _("Settings"),
                callback = function()
                    SettingsPage:showSettings()
                end,
            },
            {
                text = _("Check for updates"),
                callback = function()
                    self:checkForUpdates()
                end,
            },
            {
                -- what to copy or save for whoever's helping with a problem, and a test of connecting to the sites
                text = _("Diagnostics"),
                callback = function()
                    Diagnostics.show()
                end,
            },
            {
                -- reporting a problem or suggesting a feature on GitHub
                text = _("Send feedback"),
                callback = function()
                    Feedback.choose()
                end,
            },
        },
    }

    -- in a book, more by its author, where it's known (see searchFor), after Search
    if self.ui.document then
        table.insert(menu_items.kindlefetch.sub_item_table, 2, {
            text_func = function()
                local author = firstAuthor(self.ui.doc_props)
                return author and T(_("More by %1"), author) or _("More by this author")
            end,
            enabled_func = function()
                return firstAuthor(self.ui.doc_props) ~= nil
            end,
            callback = function()
                self:searchFor(firstAuthor(self.ui.doc_props))
            end,
        })
    end
end

-- show the progress of the only download, or list those in progress and over to choose from
function KindleFetch:showDownloads()
    local downloads, finished = Downloader:getActiveDownloads(), Downloader:getFinishedDownloads()
    if #downloads + #finished == 0 then
        NotifyUtil.info(_("Nothing downloaded since KOReader opened"))
        return
    end
    if #downloads == 1 and #finished == 0 then
        Downloader:showDownload(downloads[1].id)
        return
    end

    DownloadList.show(function(title, filepath)
        self:offerToRead(title, filepath)
    end, function(book, err, folder)
        self:sayFailedDownload(book, err, folder)
    end)
end

-- the searches made recently, to choose one to search for again
function KindleFetch:showRecentSearches()
    local recent = KindleFetchSettings:getRecentSearches()
    -- cleared since the search box opened (KOReader can't show a dialog without buttons)
    if #recent == 0 then
        self.box:updateRecent()
        NotifyUtil.info(_("No recent searches"))
        return
    end

    local dialog
    local buttons = {}
    for __, query in ipairs(recent) do
        table.insert(buttons, {
            {
                text = query,
                callback = function()
                    UIManager:close(dialog)
                    -- with the cursor at its end, to change it from there
                    self.search_box:setInputText(query, nil, false)
                    self:performSearch()
                end,
            },
        })
    end
    dialog = ButtonDialog:new {
        title = _("Recent searches"),
        title_align = "center",
        buttons = buttons,
    }
    self.box:showList(dialog)
end

-- whether the site can only be searched once logged into, and isn't. then logs in, calling on_logged_in once it has
function KindleFetch:needsLogin(source, on_logged_in)
    if not (Sites[source] and Sites[source].NEEDS_LOGIN) or ZlibAccount:isLoggedIn() then
        return false
    end
    LogUtil.info("logging in to", Sites[source].NAME, "before searching it")
    ZlibLogin.show(on_logged_in)
    return true
end

-- what went wrong searching a site, after its name, unless that says it, then on its own
local function siteFailure(failure)
    local name = Sites[failure.source].NAME
    if failure.err:find(name, 1, true) then
        return (failure.err:gsub("^%l", string.upper))
    end
    return T(_("%1: %2"), name, failure.err)
end

-- why all of the sites searched failed, where that's one thing: the same for each, or no connection, as none answered
local function sharedCause(failures, sites_searched)
    if #failures < sites_searched then
        return nil
    end
    local is_same, is_offline, is_unanswered = true, not NetworkMgr:isConnected(), true
    local cause = Errors.causeOf(failures[1].err)
    for __, failure in ipairs(failures) do
        cause = cause == Errors.causeOf(failure.err) and cause or nil
        is_same = is_same and failure.err == failures[1].err
        is_offline = is_offline or failure.err == Errors.NO_CONNECTION
        is_unanswered = is_unanswered and Errors.isNoAnswer(failure.err)
    end
    if is_offline and is_unanswered then
        return Errors.NO_CONNECTION
    elseif cause and cause == HttpUtil.UNRESOLVED then
        return Errors.SITES_UNFOUND
    end
    return is_same and failures[1].err or cause and Errors.noneAnswered(cause) or nil
end

-- say what failed in one (the error alone) where it's one thing, else in several, a line for each site
local function describeFailures(one, several, failures, sites_searched)
    local cause = sharedCause(failures, sites_searched)
    if cause then
        return T(one, cause)
    end
    local lines = {}
    for __, failure in ipairs(failures) do
        table.insert(lines, siteFailure(failure))
    end
    return T(several, table.concat(lines, "\n"))
end

-- the sites ticked in the search box that can be searched now (see SearchBox.sitesToSearch)
function KindleFetch:sitesToSearch()
    return self.box:sitesToSearch()
end

-- open the search box (see SearchBox) for sources, or those ticked last, with query in it, searching if search_now
function KindleFetch:setupUI(query, sources, search_now)
    self.box = SearchBox.new(self, query, sources)
    -- its dialog, as KOReader shows it
    self.search_box = self.box.dialog
    self.box:show()
    if not query then
        -- ready to type in, unless what's searched for is there already
        self.search_box:onShowKeyboard()
    elseif search_now then
        self:performSearch()
    end
end

-- add Search Kindle Fetch to the highlight dialog second to last, as KOReader's plugins do, so its Search stays last
function KindleFetch:addToHighlightDialog()
    self.ui.highlight:addToHighlightDialog("12_kindlefetch_search", function(this)
        return {
            text = _("Search Kindle Fetch"),
            callback = Guard.wrap("searching for what's highlighted", function()
                local text = this.selected_text and this.selected_text.text
                this:onClose()
                self:searchFor(text)
            end),
        }
    end)
end

-- text as it's searched for: on one line, cut short where long (see MAX_QUERY_LENGTH)
local function tidyQuery(text)
    local query = StringUtil.trim(text or ""):gsub("%s+", " ")
    if #query > MAX_QUERY_LENGTH then
        -- at a space, or else between characters rather than partway through one (whose next byte carries on from it)
        local start = query:sub(1, MAX_QUERY_LENGTH)
        if query:sub(MAX_QUERY_LENGTH + 1, MAX_QUERY_LENGTH + 1):find("^[\128-\191]") then
            start = start:gsub("[\192-\255][\128-\191]*$", "")
        end
        query = start:match("^(.*%S)%s") or start
    end
    return query
end

-- open the search box with query in it (see tidyQuery)
function KindleFetch:searchFor(query)
    query = tidyQuery(query)
    if query == "" then
        return
    end
    LogUtil.info(string.format("searching for %q, from a book", query))
    self:setupUI(query)
end

-- the button to choose the sites to search, then search them for the same again, in every message about a search
function KindleFetch:chooseSitesButton()
    return {
        text = _("Choose sites…"),
        callback = function()
            self:changeSites()
        end,
    }
end

-- change the sites searched (see SearchBox.chooseSites), searching again in place of any results
function KindleFetch:changeSites()
    self:changeChoices(function(__, on_closed)
        self.box:chooseSites(function()
            on_closed(true)
        end)
    end)
end

function KindleFetch:performSearch()
    -- (closed first, as a Chinese keyboard keeps its suggestions in the box until then)
    local had_keyboard = self.search_box:isKeyboardVisible()
    self.search_box:onCloseKeyboard()
    local query = tidyQuery(self.search_box:getInputText())
    if query == "" then
        -- (back, to type one)
        if had_keyboard then
            self.search_box:onShowKeyboard()
        end
        NotifyUtil.info(_("Enter a search term first"))
        return
    end
    -- (as whether it's still wanted goes by what's in the box, see whileWanted)
    if query ~= self.search_box:getInputText() then
        self.search_box:setInputText(query, nil, false)
    end

    local sources = self:sitesToSearch()
    -- as when the only library ticked has been removed since
    if #self.box.sources == 0 then
        NotifyUtil.info(_("Choose at least one site to search"))
        return
    end

    -- nothing is found with every language, file type or book type off; each said in full, to be translated whole
    local has_book_types = false
    for __, source in ipairs(sources) do
        has_book_types = has_book_types or Sites[source].HAS_BOOK_TYPES == true
    end
    local turned_off = #KindleFetchSettings:getPreferredLanguages() == 0 and "language"
        or #KindleFetchSettings:getPreferredFileTypes() == 0 and "file type"
        or has_book_types and #KindleFetchSettings:getPreferredBookTypes() == 0 and "book type"
    if turned_off then
        LogUtil.warn("every", turned_off, "is turned off, so there's nothing to search for")
        NotifyUtil.info(({
            ["language"] = _("Choose at least one language in Kindle Fetch's settings first"),
            ["file type"] = _("Choose at least one file type in Kindle Fetch's settings first"),
            ["book type"] = _("Choose at least one book type in Kindle Fetch's settings first"),
        })[turned_off])
        return
    end

    -- where all the sites ticked need logging into, as once Z-Library logs Kindle Fetch out (see ZlibAccount:request)
    local function searchOnceLoggedIn()
        self:performSearch()
    end
    if #sources == 0 then
        for __, source in ipairs(self.box.sources) do
            if self:needsLogin(source, searchOnceLoggedIn) then
                return
            end
        end
    end

    LogUtil.debug("starting search for", query)
    self:searchOnline(query, MultiSearch.firstPages(sources))
end

-- search from pages (see MultiSearch.start), showing books as sites find them, or why none were found once all finish;
-- offline_pages, where given, are listed after the books as those that couldn't be searched without a connection
function KindleFetch:searchFrom(query, pages, offline_pages)
    local sources = MultiSearch.sourcesOf(pages)
    local all_sources = MultiSearch.sourcesOf(pages)
    local offline_sources = MultiSearch.sourcesOf(offline_pages or {})
    for __, source in ipairs(offline_sources) do
        table.insert(all_sources, source)
    end
    -- (self.session once it has books, as the results before stay open until then, see addBooks)
    local session = SearchSession.new(query, all_sources)
    self.query = query
    -- failures before books showed, results read finding none, sites lacking the file types chosen, and if called off
    local failures, results_read, no_file_types = {}, 0, {}
    for __, source in ipairs(offline_sources) do
        session:setFailed(source, Errors.NO_CONNECTION, offline_pages[source])
        table.insert(failures, { source = source, err = Errors.NO_CONNECTION })
    end
    local read_any, called_off = false, false
    -- the query on its own line, so the message covers the search box's buttons behind it, however short the search
    local waiting_text = T(_("Searching %1 for\n“%2”..."), MultiSearch.sitesName(sources), BD.auto(query))
    self:startSearch(query, pages, waiting_text, {
        on_result = function(source, books, err, next_page, read)
            local name = Sites[source].NAME
            if err == HttpUtil.CANCELLED then
                called_off = true
                LogUtil.info(string.format("search of %s for %q was called off", name, query))
                return
            end
            -- which can't be searched for on this site, as when no results are in them, so the settings are offered
            if err == Errors.NO_FILE_TYPES then
                LogUtil.warn(name, "has none of the file types chosen")
                table.insert(no_file_types, source)
                return
            end
            if err or not books then
                err = err or "search failed"
                LogUtil.warn(string.format("search of %s for %q failed: %s", name, query, err))
                table.insert(failures, { source = source, err = err })
                -- listed after the others' books
                session:setFailed(source, err, pages[source])
                if session.books and self.results_view then
                    self.results_view:refresh()
                    self:sayFailed(failures)
                end
                return
            end
            read_any = true
            results_read = results_read + (read or 0)
            session.next_pages[source] = next_page
            -- (where it had failed, and was tried again meanwhile)
            session.failed[source] = nil
            if #books == 0 then
                LogUtil.info(
                    string.format(
                        "%s found no books for %q with the preferred languages, file types and book types",
                        name,
                        query
                    )
                )
                return
            end
            self:addBooks(session, books)
            self:sayFailed(failures)
        end,
        on_done = function()
            if session.books then
                if self.results_view then
                    self.results_view:finish()
                end
                return
            end
            if called_off then
                return
            end
            if #failures > 0 then
                self:explainFailure(query, pages, failures)
                return
            end
            if not read_any and #no_file_types > 0 then
                self:explainNoBooks(query, no_file_types, nil, {})
                return
            end
            self:explainNoBooks(query, sources, results_read, session.next_pages)
        end,
    })
end

-- say which sites failed, emptying failures; an unreachable library once a session, as it may be only at home
function KindleFetch:sayFailed(failures)
    local sources = {}
    for __, failure in ipairs(failures) do
        if failure.err ~= Errors.LIBRARY_UNREACHABLE then
            table.insert(sources, failure.source)
        elseif not unreachable_said[failure.source] then
            unreachable_said[failure.source] = true
            table.insert(sources, failure.source)
        end
    end
    for i = #failures, 1, -1 do
        failures[i] = nil
    end
    if #sources > 0 then
        NotifyUtil.info(T(_("%1 couldn't be searched"), MultiSearch.sitesName(sources)))
    end
end

-- say why the site listed after the books as having failed did, with what fixes it, then searching it again
function KindleFetch:explainFailed(source)
    local failed = self.session.failed[source]
    ErrorFixes.show(
        siteFailure({ source = source, err = failed.err }),
        failed.err,
        self:whileShown(self.session, function()
            self:loadMoreBooks({ [source] = failed.page })
        end)
    )
end

-- add the books a site has found to the session's, showing them once they're the first, in place of any results before
function KindleFetch:addBooks(session, books)
    if session:addBooks(books) then
        self:closeWaitingMessage()
        self:closeResults()
        self.session = session
        self:rememberSearch(session.query)
        self:showBooks(session)
    elseif self.results_view then
        self.results_view:refresh()
    end
end

-- remember a search that found books for Recent, not typos or failures, and enable Recent, which may have had none
function KindleFetch:rememberSearch(query)
    KindleFetchSettings:addRecentSearch(query)
    if self.box then
        self.box:updateRecent()
    end
end

-- a button to go back to the search box, to change what's searched for
function KindleFetch:changeSearchButton()
    return {
        text = _("Change the search"),
        callback = function()
            self:closeResults()
            self.search_box:onShowKeyboard()
        end,
    }
end

-- say why the sites failed, with the first fix any has (the same for each), and choosing which to search
function KindleFetch:explainFailure(query, pages, failures)
    local sites_searched = #MultiSearch.sourcesOf(pages)
    local cause, err = sharedCause(failures, sites_searched), failures[1].err
    for __, failure in ipairs(failures) do
        if ErrorFixes.fix(failure.err, function() end) then
            err = failure.err
            break
        end
    end
    local text = describeFailures(_("Search failed: %1"), _("Search failed:\n%1"), failures, sites_searched)
    local other_rows = { { self:chooseSitesButton() } }
    if (cause or err) == Errors.QUERY_TOO_SHORT then
        table.insert(other_rows, 1, { self:changeSearchButton() })
    end
    ErrorFixes.show(
        text,
        cause or err,
        self:whileWanted(query, function()
            self:searchOnline(query, pages)
        end),
        other_rows
    )
end

-- that name, of sites, found no books for query, and what to try
local function foundNothing(name, query, can_change_choices)
    -- (each in full, as KOReader keeps the order of what isn't translated within itself, e.g. in Arabic)
    local text = can_change_choices
            and _("%1 found no books for “%2”. Check the spelling, or choose other languages or file types.")
        or _("%1 found no books for “%2”. Check the spelling, or try fewer words.")
    return T(text, name, BD.auto(query))
end

-- say sources found none, and why (results_read: all in other languages or file types; nil: none of those file types)
function KindleFetch:explainNoBooks(query, sources, results_read, next_pages)
    local name = MultiSearch.sitesName(sources)
    local found_nothing = results_read == 0
    -- whether changing the languages or file types may find some, as where a site was only asked for those chosen
    local can_change_choices = not found_nothing
    for __, source in ipairs(sources) do
        can_change_choices = can_change_choices or Sites[source].ASKED_FOR_CHOICES == true
    end
    local text
    if found_nothing then
        text = foundNothing(name, query, can_change_choices)
    elseif results_read then
        text = T(
            StringUtil.plural(
                "%1 listed 1 result, but it isn't in the languages and file types you've chosen.",
                "%1 listed %2 results, but none in the languages and file types you've chosen.",
                results_read
            ),
            name,
            results_read
        )
    else
        -- (none at all for a site that has none of the file types chosen)
        text = T(
            StringUtil.plural(
                "%1 doesn't have books in any of the file types you've chosen.",
                "%1 don't have books in any of the file types you've chosen.",
                #sources
            ),
            name
        )
    end
    local other_buttons = { { self:chooseSitesButton() } }
    -- changing those, then searching again
    local function changeButton(button_text, change)
        return {
            text = button_text,
            callback = function()
                self:changeChoices(change)
            end,
        }
    end
    local choices = { changeButton(_("File types…"), SettingsPage.changeFileTypes) }
    if results_read then
        table.insert(choices, 1, changeButton(_("Languages…"), SettingsPage.changeLanguages))
    end
    -- there are more results to look through
    if next(next_pages) then
        local pages = {}
        for source, page in pairs(next_pages) do
            pages[source] = page
        end
        table.insert(other_buttons, 1, {
            {
                text = _("Keep searching"),
                callback = function()
                    self:searchOnline(query, pages)
                end,
            },
        })
    end
    if can_change_choices then
        table.insert(other_buttons, 1, choices)
    end
    if found_nothing then
        table.insert(other_buttons, 1, { self:changeSearchButton() })
    end
    local explanation = ConfirmBox:new {
        text = text,
        -- (rather than a question)
        icon = found_nothing and "notice-info" or nil,
        no_ok_button = true,
        cancel_text = _("Close"),
        other_buttons = other_buttons,
        other_buttons_first = true,
    }
    SecondTap.show(explanation)
end

-- whether pages can be searched now: connected, or all saved before; else Wi-Fi is turned on, retrying once connected
function KindleFetch:canSearchNow(query, pages, retry)
    if NetworkMgr:isConnected() or MultiSearch.isCached(query, pages) then
        return true
    end
    Connection.run(self:whileWanted(query, retry))
    return false
end

-- fn, for once Wi-Fi is on, doing nothing where query was given up on meanwhile: its box closed, or changed since
function KindleFetch:whileWanted(query, fn)
    local search_box = self.search_box
    return function()
        if
            self.search_box == search_box
            and UIManager:isWidgetShown(search_box)
            and StringUtil.trim(search_box:getInputText()) == query
        then
            fn()
        else
            LogUtil.info(string.format("not searching for %q, as it was given up on before Wi-Fi was on", query))
        end
    end
end

-- search from the sites' pages of results (see searchFrom), turning on Wi-Fi first if need be (see canSearchNow), but
-- not where some are saved from an earlier search, which are shown without the rest
function KindleFetch:searchOnline(query, pages)
    if not NetworkMgr:isConnected() then
        local saved, unsaved = MultiSearch.savedPages(query, pages)
        if next(saved) then
            self:searchFrom(query, saved, unsaved)
            return
        end
    end
    local function search()
        self:searchFrom(query, pages)
    end
    if self:canSearchNow(query, pages, search) then
        search()
    end
end

-- search without holding KOReader up (see HttpUtil), calling off any before, as one search's books show at a time
function KindleFetch:startSearch(query, pages, waiting_text, handlers)
    self:callOffSearch()
    self:closeWaitingMessage()

    local message
    if not MultiSearch.isCached(query, pages) then
        message = WaitingMessage.new(waiting_text)
        UIManager:show(message)
        -- so that a second tap on what started the search doesn't land on the message
        Device.input:inhibitInputUntil(true)
        UIManager:forceRePaint()
        self.waiting_message = message
    end

    -- where searching holds KOReader up, the books found so far look ready to choose from, so it's said over them
    local holding_up
    local search
    search = MultiSearch.start(query, pages, {
        on_start = function(source)
            if message and not message.closed or MultiSearch.isCached(query, { [source] = pages[source] }) then
                return
            end
            holding_up = WaitingMessage.new(T(_("Searching %1..."), Sites[source].NAME))
            UIManager:show(holding_up)
            UIManager:forceRePaint()
        end,
        -- e.g. which of Library Genesis' mirrors it's trying, beneath what's being searched for
        on_status = function(status)
            if message and not message.closed and not message.cancelled then
                message:setStatus(status)
            end
        end,
        on_result = function(...)
            WaitingMessage.close(holding_up)
            if self.search == search then
                -- what goes wrong showing what was found says the search failed, as it would have before
                Guard.call(string.format("showing what was found for %q", query), handlers.on_result, function(err)
                    self:closeWaitingMessage()
                    NotifyUtil.error(T(_("Search failed: %1"), err))
                end, ...)
            end
            -- taps meanwhile were meant for what was shown then, not for a book found since
            if not HttpUtil.canCancel() then
                SecondTap.ignore()
            end
        end,
        on_done = function()
            WaitingMessage.close(message)
            if self.search == search then
                handlers.on_done()
            end
        end,
    })
    self.search = search
    -- its Cancel calls off every site's search, as each waits with a stand-in of its own (see MultiSearch)
    if message then
        message.dismiss_callback = function()
            search:cancel()
        end
    end
end

-- call off the sites still being searched, leaving them to Load more in the results open, which may stay open
function KindleFetch:callOffSearch()
    local search = self.search
    if not search or not search:isGoing() then
        return
    end
    self.search = nil
    if self.results_view then
        for __, source in ipairs(search:pendingSources()) do
            if not self.session.failed[source] then
                self.session.next_pages[source] = search.pages[source]
            end
        end
        self.results_view:finish()
    end
    search:cancel()
end

-- close the message saying the search is going on, once books have been found, or the search has finished
function KindleFetch:closeWaitingMessage()
    WaitingMessage.close(self.waiting_message)
    self.waiting_message = nil
end

-- change sites, languages, file types or book types with change, searching again once changed, in place of the results
-- there are once that finds any books
function KindleFetch:changeChoices(change)
    local query = self.query
    change(SettingsPage, function(changed)
        if not changed then
            return
        end
        LogUtil.info(string.format("searching for %q again with the new choices", query))
        self:searchOnline(query, MultiSearch.firstPages(self:sitesToSearch()))
    end)
end

-- show the session's books (see ResultsView), calling off the sites still searching once they're closed
function KindleFetch:showBooks(session)
    local view = ResultsView.new(self, session, function(closed)
        if self.results_view == closed then
            self.results_view = nil
            self.books_menu = nil
        end
        if self.search then
            self.search:cancel()
        end
    end)
    -- its menu, as KOReader shows it, and the view, once that's shown (not as view, which is KOReader's page in a book)
    self.books_menu = view:show()
    self.results_view = view
end

-- close the results, if open (only their X says so, see showBooks), as the next search has none until some are found
function KindleFetch:closeResults()
    local menu = self.books_menu
    self.results_view, self.books_menu = nil, nil
    if menu then
        UIManager:close(menu)
    end
end

-- fn, for once Wi-Fi is on, doing nothing where the session's results were closed meanwhile
function KindleFetch:whileShown(session, fn)
    return function()
        if self.results_view and self.results_view.session == session then
            fn()
        end
    end
end

-- load pages, or the next ones (see SearchSession.pagesToLoad), adding books as they're found, turning to the first;
-- those of a site that failed (see explainFailed) are searched again, rather than more books loaded
function KindleFetch:loadMoreBooks(pages)
    local session = self.session
    pages = pages or session:pagesToLoad()
    if next(pages) == nil then
        NotifyUtil.message(_("No more books found"))
        return
    end

    local query = session.query
    local loadAgain = self:whileShown(session, function()
        self:loadMoreBooks(pages)
    end)
    if not self:canSearchNow(query, pages, loadAgain) then
        return
    end

    local failed_source = next(pages)
    if next(pages, failed_source) or not session.failed[failed_source] then
        failed_source = nil
    end
    -- alongside the sites still being searched, as starting another search calls those off
    if failed_source and self.search and self.search:isGoing() then
        self.search:add(failed_source, pages[failed_source])
        self.results_view:refresh()
        return
    end

    -- the sites that failed (keeping their page to load again), results read, books found and how many are shown
    local failures, results_read, found, shown = {}, 0, 0, 0
    local called_off = false
    local first_new_book = #session.books + 1
    local waiting_text = failed_source and T(_("Searching %1..."), Sites[failed_source].NAME)
        or _("Loading more books...")
    self:startSearch(query, pages, waiting_text, {
        on_result = function(source, books, err, next_page, read)
            if err == HttpUtil.CANCELLED then
                called_off = true
                return
            end
            -- (without books, as a search that didn't say why, rather than there being no more)
            if err or not books then
                err = err or "search failed"
                LogUtil.warn(
                    string.format("loading more books from %s for %q failed: %s", Sites[source].NAME, query, err)
                )
                table.insert(failures, { source = source, err = err })
                -- (where it's tried again from the results)
                if session.failed[source] then
                    session:setFailed(source, err, pages[source])
                end
                return
            end
            session.next_pages[source] = next_page
            session.failed[source] = nil
            results_read = results_read + (read or 0)
            if #books == 0 then
                return
            end
            session:addBooks(books)
            self:closeWaitingMessage()
            -- turning to the page the first new books shown are on, not the first, and staying there as more arrive
            local was_shown = shown
            shown = session:countShown(first_new_book)
            if self.results_view then
                self.results_view:refresh(was_shown == 0 and shown > 0 and session:countShown() - shown + 1 or nil)
            end
            found = found + #books
        end,
        on_done = function()
            -- listed after the books the others found, as when searching
            if found > 0 then
                for __, failure in ipairs(failures) do
                    session:setFailed(failure.source, failure.err, pages[failure.source])
                end
            end
            if self.results_view then
                self.results_view:finish()
            end
            if called_off then
                return
            end
            if #failures > 0 then
                if found == 0 then
                    local sites_searched = #MultiSearch.sourcesOf(pages)
                    local text = failed_source and siteFailure(failures[1])
                        or describeFailures(
                            _("Loading more books failed: %1"),
                            _("Loading more books failed:\n%1"),
                            failures,
                            sites_searched
                        )
                    ErrorFixes.show(text, sharedCause(failures, sites_searched) or failures[1].err, loadAgain)
                else
                    self:sayFailed(failures)
                end
                return
            end
            if shown > 0 then
                return
            end
            if found > 0 then
                NotifyUtil.message(
                    T(
                        StringUtil.plural(
                            "1 more book was found, but it isn't among those shown.",
                            "%1 more books were found, but none of them are among those shown.",
                            found
                        ),
                        found
                    )
                )
                return
            end
            if session:hasMore() and results_read > 0 then
                -- there are more results to look through
                NotifyUtil.message(
                    T(
                        StringUtil.plural(
                            "The next result isn't in the languages and file types chosen. Load more to keep looking.",
                            "None of the next %1 results are in the languages and file types chosen. Load more to "
                                .. "keep looking.",
                            results_read
                        ),
                        results_read
                    )
                )
            else
                NotifyUtil.message(_("No more books found"))
            end
        end,
    })
end

-- go back to the search box behind the results, to change what's searched for
function KindleFetch:changeQuery()
    self.books_menu:onCloseAllMenus()
    self.search_box:setInputText(self.session.query, nil, false)
    self.search_box:onShowKeyboard()
end

-- close the results and the search box behind them, which would otherwise show again over what's gone to from them
function KindleFetch:closeSearch()
    -- and calls off the sites still being searched, whose books would have nowhere to go
    if self.search then
        self.search:cancel()
    end
    self:closeWaitingMessage()
    self:closeResults()
    if self.search_box then
        UIManager:close(self.search_box)
    end
end

-- ask whether to read a book that has downloaded, unasked where it's as it finished, rather than chosen in Downloads
function KindleFetch:offerToRead(title, filepath, unasked)
    local dialog
    local function close()
        UIManager:close(dialog)
    end
    local buttons = {
        {
            -- as the book has downloaded, and nothing is called off
            { text = _("Not now"), id = "close", callback = close },
            {
                text = _("Read now"),
                id = "read",
                callback = function()
                    close()
                    self:openBook(filepath)
                end,
            },
        },
    }
    -- and beneath them, what KOReader's file browser has for it (none, where it's too old to have them)
    local book_buttons = self:bookButtons(filepath, close)
    if #book_buttons > 0 then
        table.insert(buttons, book_buttons)
    end
    -- centred, with the title in bold on a line of its own, so it stands out from the question
    dialog = ButtonDialog:new {
        title = partlyBold(_("Downloaded") .. "\n", BD.auto(title), "\n\n" .. _("Would you like to read it now?")),
        title_align = "center",
        buttons = buttons,
    }
    SecondTap.show(dialog)
    -- nor should a tap meant for Hide, beneath the progress it takes the place of, open the book, nor another right
    -- after, as the first seemed to do nothing
    Device.input:inhibitInputUntil(unasked and 1.2 or true)
end

-- close all that's open over ui (KOReader's file browser or a book), hiding the progress of what's still downloading
local function closeAllOver(ui)
    for __, download in ipairs(Downloader:getActiveDownloads()) do
        if download.widget.is_visible then
            download.widget:toggleVisibility()
        end
    end
    local over = {}
    for i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[i].widget
        if widget == ui then
            -- from the bottom up, as a dialog closes its keyboard itself
            for j = #over, 1, -1 do
                if UIManager:isWidgetShown(over[j]) then
                    UIManager:close(over[j])
                end
            end
            return
        end
        if not widget.toast then
            table.insert(over, widget)
        end
    end
end

function KindleFetch:openBook(filepath)
    -- (which would otherwise show again once the book is closed, as would e.g. the settings, keeping KOReader open)
    self:closeSearch()

    -- from the book or file manager open now, not self.ui, as the one the download began from may have closed since
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then
        closeAllOver(ReaderUI.instance)
        ReaderUI.instance:switchDocument(filepath)
        return
    end
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        closeAllOver(FileManager.instance)
    end
    -- (which the file browser of KOReader before v2024.01 leaves to the reader)
    if FileManager.instance and FileManager.instance.openFile then
        FileManager.instance:openFile(filepath)
    else
        ReaderUI:showReader(filepath)
    end
end

-- the file browser's buttons for the book just downloaded, where this KOReader has them, each calling close first
function KindleFetch:bookButtons(filepath, close)
    local filemanagerutil = require("apps/filemanager/filemanagerutil")
    local ui = require("apps/reader/readerui").instance or require("apps/filemanager/filemanager").instance
    local row = {}
    if not ui then
        return row
    end
    if filemanagerutil.genShowFolderButton then
        table.insert(
            row,
            filemanagerutil.genShowFolderButton(filepath, function()
                close()
                -- which would otherwise hide the folder, as would e.g. History, searched for more by an author from
                self:closeSearch()
                closeAllOver(ui)
            end)
        )
    end
    if ui.collections and ui.collections.genAddToCollectionButton then
        table.insert(row, ui.collections:genAddToCollectionButton(filepath, close))
    end
    local genBookInformationButton = filemanagerutil.genBookInformationButton
    if genBookInformationButton and ui.bookinfo then
        -- before KOReader v2024.04, it was given close where it's now given the book's details
        if debug.getinfo(genBookInformationButton, "u").nparams < 4 then
            table.insert(row, genBookInformationButton(filepath, close))
        else
            table.insert(row, genBookInformationButton(filepath, nil, close))
        end
    end
    return row
end

-- have the results open mark what's been downloaded since
function KindleFetch:markDownloaded()
    if self.session then
        self.session:forgetDownloaded()
    end
    if self.books_menu and not self.books_menu.closed then
        if self.session.hidden.downloaded then
            self.results_view:refresh()
        else
            self.books_menu:updateItems()
        end
    end
end

-- say why a book didn't download to folder, offering what fixes it, then downloading it there again (see ErrorFixes),
-- or ask which of the several books in it to download there
function KindleFetch:sayFailedDownload(book, err, folder)
    if err == Errors.SEVERAL_BOOKS then
        BookChooser.show(book, function(chosen)
            Downloader:forgetFailed(book.id)
            self:downloadBook(chosen, folder)
        end)
        return
    end
    ErrorFixes.show(err and T(_("Download failed: %1"), err) or _("Download failed"), err, function()
        self:downloadBook(book, folder)
    end)
end

-- ask where to download the book to, starting from folder, where given, or where it is already, or the settings' folder
function KindleFetch:downloadBook(book, folder)
    -- logging in first, where the site needs it, as a book found before logging out can't be downloaded until then
    local function downloadOnceLoggedIn()
        self:downloadBook(book, folder)
    end
    if self:needsLogin(book.source, downloadOnceLoggedIn) then
        return
    end

    -- to the settings' folder instead of one that's gone, as where it was renamed while the book was downloading to it
    local missing_folder = folder and not FileUtil.isValidDirectory(folder) and folder or nil
    folder = not missing_folder and folder or nil
    local filepath = not folder and Downloader:downloadedTo(book.id)
        or Book.path(book, folder or KindleFetchSettings:getDownloadDir())
    local title = book.display_title or book.title
    -- (Downloads says so itself while it's open, where one for each of many books would cover it)
    local function say(message)
        if not DownloadList.isOpen() then
            NotifyUtil.info(message, title)
        end
    end
    Downloader:downloadBook(book, filepath, function(ok, err, saved_filepath, hidden, renamed)
        if ok then
            LogUtil.debug("downloaded book to", saved_filepath)
            Downloader:addFinished(book, saved_filepath)
            -- so it's marked as downloaded in the results, which another copy may have where a book has opened since
            latest:markDownloaded()
            -- and listed in the file browser, which didn't show it until it was left and gone back to
            local FileManager = require("apps/filemanager/filemanager")
            if FileManager.instance then
                -- (with its own cover and title, rather than those of a book it was downloaded over)
                UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", saved_filepath))
                FileManager.instance:onRefresh()
            end
            -- just saying so where its progress was hidden, as something else is being done, e.g. reading another book
            if renamed then
                title = saved_filepath:match("[^/]*$")
            end
            if hidden then
                say(_("Downloaded “%1”"))
                return
            end
            -- ask on the next tick, once the download progress has closed
            Guard.nextTick("offering to read the downloaded book", function()
                self:offerToRead(title, saved_filepath, true)
            end)
        elseif err == Errors.CANCELLED then
            LogUtil.debug("download cancelled", book.title)
            say(_("Cancelled “%1”"))
        else
            -- to try again in the folder that was chosen
            local chosen_folder = saved_filepath and saved_filepath:match("^(.*)/") or folder
            local has_several = err == Errors.SEVERAL_BOOKS
            if has_several and not hidden then
                self:sayFailedDownload(book, err, chosen_folder)
                return
            end
            LogUtil.warn(string.format("download of %q failed: %s", book.title, tostring(err)))
            Downloader:addFailed(book, err, chosen_folder)
            -- and why it failed is said once it's chosen in Downloads, as a message would take the next tap, and there
            -- can be one for each of many books
            if hidden then
                say(
                    has_several and _("Choose which book in “%1” to download, in Downloads")
                        or _("Couldn't download “%1”")
                )
                return
            end
            self:sayFailedDownload(book, err, chosen_folder)
        end
    end, function(existing_filepath)
        -- the book is already there, and was chosen to be read rather than downloaded again
        self:openBook(existing_filepath)
    end, missing_folder)
end

return KindleFetch
