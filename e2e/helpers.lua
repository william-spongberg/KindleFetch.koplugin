-- helpers for driving KOReader's UI in the end-to-end tests: waiting, finding widgets on screen, tapping, screenshots

local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local MD5 = require("ffi/MD5")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local time = require("ui/time")

local H = {}

H.work_dir = os.getenv("E2E_WORK")
H.books_dir = H.work_dir .. "/books"
H.profile_name = os.getenv("E2E_PROFILE")
H.profile = require("profiles")[H.profile_name]

-- run whatever KOReader has scheduled that is due, and redraw the screen
function H.pump()
    UIManager:setInputTimeout(0)
    UIManager:handleInput()
end

function H.sleep(seconds)
    ffiUtil.usleep(math.floor(seconds * 1000000))
end

-- keep KOReader running until check() returns something, which is then returned
function H.waitFor(what, timeout, check)
    local deadline = os.time() + timeout
    while true do
        H.pump()
        local result = check()
        if result then
            return result
        end
        if os.time() > deadline then
            error(string.format("timed out after %ds waiting for %s", timeout, what), 2)
        end
        H.sleep(0.2)
    end
end

-- like waitFor, but returns nil rather than failing when the time is up
function H.poll(timeout, check)
    local ok, result = pcall(H.waitFor, "", timeout, check)
    return ok and result or nil
end

-- wait for what check() returns, failing at once where a message says something went wrong instead
function H.waitUnlessError(what, check)
    return H.waitFor(what, 30, function()
        local failure = H.errorShown()
        if failure then
            error(failure, 0)
        end
        return check()
    end)
end

function H.eq(expected, actual, what)
    if expected ~= actual then
        error(string.format("%s: expected %s, got %s", what or "value", tostring(expected), tostring(actual)), 2)
    end
end

-- check that text has part in it, or that it hasn't
function H.includes(text, part)
    if not text:find(part, 1, true) then
        error(string.format("%q isn't in: %s", part, text), 2)
    end
end
function H.leavesOut(text, part)
    if text:find(part, 1, true) then
        error(string.format("%q is in: %s", part, text), 2)
    end
end

function H.readFile(path)
    local file = assert(io.open(path, "rb"))
    local content = file:read("*a")
    file:close()
    return content
end

function H.writeFile(path, content)
    local file = assert(io.open(path, "wb"))
    file:write(content)
    file:close()
end

-- text without the marks that keep a title the right way round in a sentence in Hebrew or Arabic, which don't show
function H.plain(text)
    return (text:gsub("\u{2068}", ""):gsub("\u{2069}", ""))
end

-- widgets on screen, from the top one down
function H.windows()
    local windows = {}
    for i = #UIManager._window_stack, 1, -1 do
        table.insert(windows, UIManager._window_stack[i].widget)
    end
    return windows
end

function H.isShown(widget)
    for _, window in ipairs(H.windows()) do
        if window == widget then
            return true
        end
    end
    return false
end

-- the window in front, under any notification
function H.frontWindow()
    for _, window in ipairs(H.windows()) do
        if not window.toast then
            return window
        end
    end
end

-- wait for the menu or dialog called title to be the window in front, returning it
function H.waitForWindow(title)
    return H.waitUnlessError(title, function()
        local window = H.frontWindow()
        return window.title == title and window
    end)
end

-- skip references back to the rest of KOReader, so searches stay within the widget
local SKIP_FIELDS = {
    ui = true,
    document = true,
    view = true,
    show_parent = true,
}

-- the first widget on screen (or inside root) that predicate accepts, searching the top window first
function H.find(predicate, root)
    local visited = {}
    local function search(widget, depth)
        if type(widget) ~= "table" or visited[widget] or depth > 60 then
            return nil
        end
        visited[widget] = true
        local ok, found = pcall(predicate, widget)
        if ok and found then
            return widget
        end
        for key, child in pairs(widget) do
            if type(child) == "table" and not SKIP_FIELDS[key] then
                local result = search(child, depth + 1)
                if result then
                    return result
                end
            end
        end
    end

    if root then
        return search(root, 0)
    end
    for _, window in ipairs(H.windows()) do
        local result = search(window, 0)
        if result then
            return result
        end
    end
end

function H.findButton(text, root)
    return H.find(function(widget)
        return widget.onTapSelectButton and widget.text == text
    end, root)
end

function H.waitForButton(text)
    return H.waitUnlessError("a button saying " .. text, function()
        return H.findButton(text)
    end)
end

-- tap the screen at x, y, as a finger would
function H.tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap",
        pos = Geom:new {
            x = x,
            y = y,
            w = 0,
            h = 0,
        },
        time = time.now(),
    }))
    H.pump()
end

-- tap the middle of a widget
function H.tap(widget)
    assert(widget, "nothing to tap")
    local dimen = widget.dimen
    assert(dimen and dimen.x, "can't tap a widget that hasn't been drawn")
    H.tapAt(dimen.x + math.floor(dimen.w / 2), dimen.y + math.floor(dimen.h / 2))
end

function H.tapButton(text, root)
    H.pump()
    H.tap(assert(H.findButton(text, root), "no button labelled " .. text))
end

-- tap the icon called name at the top of a menu, e.g. "close"
function H.tapIcon(menu, name)
    H.tap(H.find(function(widget)
        return widget.icon == name and widget.onTapIconButton
    end, menu))
end

-- hold a finger on the middle of a widget
function H.hold(widget)
    local dimen = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "hold",
        pos = Geom:new {
            x = dimen.x + math.floor(dimen.w / 2),
            y = dimen.y + math.floor(dimen.h / 2),
            w = 0,
            h = 0,
        },
        time = time.now(),
    }))
    H.pump()
end

-- type text into the dialog in front, or a table of texts into its fields by their numbers, and tap a button of its
function H.typeAndTap(text, button)
    local dialog = H.waitUnlessError("a dialog to type in", function()
        local window = H.frontWindow()
        return window.getInputText and window
    end)
    if type(text) == "table" then
        for i, field_text in pairs(text) do
            dialog.input_fields[i]:setText(field_text)
        end
    else
        dialog:setInputText(text)
    end
    H.tapButton(button, dialog)
end

-- hold the folder at path in the list of them to choose from, and choose it
function H.chooseFolder(path)
    H.hold(H.waitUnlessError("the folder " .. path, function()
        return H.find(function(widget)
            return widget.onHoldSelect and widget.entry and widget.entry.path == path
        end)
    end))
    H.tapButton("Choose")
end

-- wait for the prompt to download a book, whose button says so again where an earlier test left the book there
local function downloadButton()
    return H.findButton("Download") or H.findButton("Download again")
end
function H.waitForDownloadPrompt()
    H.waitFor("the download prompt", 60, downloadButton)
end

-- tap Download in the prompt, and Overwrite where the book is there already. returns whether it was asked to
function H.confirmDownload()
    H.pump()
    H.tap(assert(downloadButton(), "nothing to download with"))
    if H.poll(2, function()
        return H.findButton("Overwrite")
    end) then
        H.tapButton("Overwrite")
        return true
    end
    return false
end

-- follow a path through KOReader's main menu, e.g. {"Kindle Fetch", "Settings"}
function H.openMainMenu(path)
    local ui = H.fileManager()
    ui.menu:onShowMenu()
    H.pump()

    local touch_menu = H.find(function(widget)
        return widget.tab_item_table and widget.switchMenuTab
    end)
    assert(touch_menu, "main menu didn't open")

    local function itemText(item)
        return item.text or (item.text_func and item.text_func())
    end

    -- the tab with the first entry
    for tab_num, tab in ipairs(touch_menu.tab_item_table) do
        for _, item in ipairs(tab) do
            if itemText(item) == path[1] then
                touch_menu:switchMenuTab(tab_num)
                break
            end
        end
    end
    H.pump()

    -- a message of KOReader's over it, as on its first start, would take the tap
    H.waitFor("the main menu to be on top", 10, function()
        return H.find(function(widget)
            return widget == touch_menu
        end, H.windows()[1])
    end)

    for _, text in ipairs(path) do
        local function findItem()
            return H.find(function(widget)
                return widget.item and widget.onTapSelect and itemText(widget.item) == text
            end, touch_menu)
        end

        -- turn the menu's pages until the entry is showing, as a user would
        local menu_item = H.poll(3, findItem)
        for _ = 1, 10 do
            if menu_item then
                break
            end
            touch_menu:onNextPage()
            menu_item = H.poll(3, findItem)
        end
        assert(menu_item, "no menu entry " .. text)
        H.tap(menu_item)
    end
end

-- open Kindle Fetch's settings, returning their menu
function H.openSettings()
    H.openMainMenu({ "Kindle Fetch", "Settings" })
    return H.waitForWindow("Kindle Fetch Settings")
end

-- what to search for: a popular book, mostly in other languages on the first pages of Library Genesis' results
H.SEARCH_QUERY = "harry potter and the chamber of secrets"
-- a public domain book to search for and download, so the tests don't download books under copyright
H.BOOK_QUERY = "pride and prejudice austen"

-- whether a book is Jane Austen's own Pride and Prejudice, rather than one of the newer books based on it
function H.isPublicDomain(book)
    local title = book.title:lower():gsub("&", "and"):gsub("%s+", " ")
    local authors = (book.authors or ""):lower()
    return title == "pride and prejudice" and (authors == "austen, jane" or authors == "jane austen")
end

-- the sites, by the names they're said with, as Kindle Fetch knows them (see Sites)
H.SITES = {
    ["Library Genesis"] = "libgen",
    ["Internet Archive"] = "archive",
    ["Project Gutenberg"] = "gutenberg",
    ["Z-Library"] = "zlib",
}

-- the name a site is searched as (see Sites), by the name it's said with: one in SITES, or a library from the settings
local function sourceOf(site)
    if H.SITES[site] then
        return H.SITES[site]
    end
    for _, library in ipairs(require("settings.settings"):getLibraries()) do
        if library.name == site then
            return require("api.libraries").source(library)
        end
    end
    error("no site " .. tostring(site))
end

-- tick the sites to search (a name or a list, Library Genesis unless given), as the search box's Sites menu does
function H.tickSites(sites)
    sites = type(sites) == "table" and sites or { sites or "Library Genesis" }
    local sources = {}
    for _, site in ipairs(sites) do
        table.insert(sources, sourceOf(site))
    end
    assert(require("settings.settings"):setSearchSources(sources))
end

-- open the search dialog for the sites (see tickSites), type query and tap Search, returning KindleFetch and the dialog
function H.startSearch(query, sites)
    H.tickSites(sites)
    H.openMainMenu({ "Kindle Fetch", "Search" })
    local plugin = H.plugin()
    local dialog = H.waitFor("the search dialog", 10, function()
        return plugin.search_box and H.isShown(plugin.search_box) and plugin.search_box
    end)
    dialog:setInputText(query)

    H.tapButton("Search", dialog)
    return plugin, dialog
end

-- search the sites (see tickSites) for query, returning the menu of books once they're found
function H.search(query, sites)
    local plugin = H.startSearch(query, sites)
    return H.waitFor("search results", 120, function()
        local failure = H.errorShown() or H.messageSaying("found no books for") or H.messageSaying("but none in the")
        if failure then
            error("search failed: " .. failure, 0)
        end
        return plugin.books_menu and H.isShown(plugin.books_menu) and plugin.books_menu
    end)
end

-- search, tapping "Load more" until a book matching predicate is found, returning the results menu
function H.searchUntil(query, predicate, max_pages)
    local menu = H.search(query)
    for _ = 2, max_pages or 3 do
        for _, book in ipairs(H.books(menu)) do
            if predicate(book) then
                return menu
            end
        end
        local count = #H.books(menu)
        H.tapMenuEntry(menu, function(item)
            return item.text == "Load more"
        end)
        H.waitFor("more books", 120, function()
            local failure = H.errorShown()
            if failure then
                error(failure, 0)
            end
            return #H.books(menu) > count
        end)
    end
    return menu
end

function H.books(menu)
    local books = {}
    for _, item in ipairs(menu.item_table) do
        if item.book then
            table.insert(books, item.book)
        end
    end
    return books
end

-- wait for the results to list the books with these titles, in this order, and no others, returning their menu
function H.waitForBooks(...)
    local titles = table.concat({ ... }, ", ")
    return H.waitUnlessError("the results to list " .. titles, function()
        local menu = H.plugin().books_menu
        if not (menu and H.isShown(menu)) then
            return nil
        end
        local listed = {}
        for _, book in ipairs(H.books(menu)) do
            table.insert(listed, book.display_title)
        end
        return table.concat(listed, ", ") == titles and menu
    end)
end

-- turn to the page with the book (or other entry) and tap it
function H.tapMenuEntry(menu, predicate)
    local index
    for i, item in ipairs(menu.item_table) do
        if predicate(item) then
            index = i
            break
        end
    end
    assert(index, "no such entry in the menu")

    -- (the results' own menu says which entries are on each page, see BookMenu, and KOReader's how many are)
    if menu.page_items then
        for page, indexes in ipairs(menu.page_items) do
            for _, i in ipairs(indexes) do
                if i == index then
                    menu:onGotoPage(page)
                end
            end
        end
    else
        menu:onGotoPage(math.ceil(index / menu.perpage))
    end
    H.pump()

    H.tap(assert(
        H.find(function(widget)
            return widget.entry == menu.item_table[index] and widget.onTapSelect
        end, menu),
        "the entry isn't showing"
    ))
end

-- the same for the entry that says text
function H.tapEntry(menu, text)
    H.tapMenuEntry(menu, function(item)
        return item.text == text
    end)
end

-- what a menu says on the right of the entry that says text, e.g. how a setting is set
function H.valueOf(menu, text)
    for _, item in ipairs(menu.item_table) do
        if item.text == text then
            return item.mandatory
        end
    end
    error("no entry " .. text, 2)
end

function H.tapBook(menu, book)
    H.tapMenuEntry(menu, function(item)
        return item.book == book
    end)
end

-- choose the book called title in the results, showing the prompt to download it
function H.chooseBook(menu, title)
    H.tapMenuEntry(menu, function(item)
        return item.book and item.book.display_title == title
    end)
    H.waitForDownloadPrompt()
end

-- and download it
function H.download(menu, title)
    H.chooseBook(menu, title)
    H.tapButton("Download")
end

-- where an epub called title is downloaded to
function H.pathOf(title)
    return H.books_dir .. "/" .. title .. ".epub"
end

-- wait to be asked whether to read the book just downloaded to path, checking that it's all there
function H.waitForDownload(path, md5)
    -- (which the prompt to download a book again hasn't, though it has Read now)
    H.waitForButton("Not now")
    H.eq(md5, MD5.sumFile(path), "md5 of the book")
end

-- tap Read now, and wait for the book at path to open
function H.readNow(path)
    local ReaderUI = require("apps/reader/readerui")
    H.tapButton("Read now")
    local document = H.waitUnlessError("the book to open", function()
        return ReaderUI.instance and ReaderUI.instance.document
    end)
    H.eq(path, document.file, "book opened")
end

-- remove a downloaded book, and what KOReader noted down about it while it was read
function H.removeBook(path)
    os.remove(path)
    local sidecar = path:gsub("%.[^./]+$", ".sdr")
    os.execute("rm -rf '" .. sidecar:gsub("'", "'\\''") .. "'")
end

-- close everything but the file manager
function H.closeAll()
    local FileManager = require("apps/filemanager/filemanager")
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then
        -- close the book and go back to the file manager, as the home button does
        ReaderUI.instance:onHome()
        H.fileManager()
    end
    for _, window in ipairs(H.windows()) do
        if window ~= FileManager.instance then
            UIManager:close(window)
        end
    end
    H.pump()
end

-- empty KindleFetch's caches, so each test finds everything afresh rather than relying on what earlier tests found
function H.clearCaches()
    require("cache.searchcache"):clear()
    require("cache.urlcache"):clear()
    require("cache.covercache"):clear()
end

-- put mirrors that don't work before the real ones: one that doesn't exist, one answering without books. returns them
function H.breakMirrors()
    local mirrors = assert(require("api.urlapi"):getLibgenUrls(), "couldn't look up the mirrors on Wikipedia")
    local broken = { "https://libgen.invalid", "https://example.com" }
    require("cache.urlcache"):set({ broken[1], broken[2], unpack(mirrors) }, "libgen")
    return broken
end

function H.fileManager()
    return H.waitFor("the file manager", 10, function()
        return require("apps/filemanager/filemanager").instance
    end)
end

-- KindleFetch's instance for the file manager or book being shown
function H.plugin()
    local ReaderUI = require("apps/reader/readerui")
    local FileManager = require("apps/filemanager/filemanager")
    local ui = ReaderUI.instance or FileManager.instance
    return ui and ui.kindlefetch
end

-- every notification shown, oldest first
H.notifications = {}
local Notification = require("ui/widget/notification")
local notify = Notification.notify
function Notification:notify(text, ...)
    table.insert(H.notifications, tostring(text))
    return notify(self, text, ...)
end

-- what a message on screen says, if there's one that includes text
function H.messageSaying(text)
    for _, window in ipairs(H.windows()) do
        if type(window.text) == "string" and window.text:find(text, 1, true) then
            return window.text
        end
    end
end

-- what a message on screen about something going wrong says, if there is one
function H.errorShown()
    for _, window in ipairs(H.windows()) do
        if window.icon == "notice-warning" and type(window.text) == "string" then
            return window.text
        end
    end
end

-- tap away the message saying what went wrong, as it stays over what's behind it until it's tapped (see NotifyUtil)
function H.dismissError()
    for _, window in ipairs(H.windows()) do
        if window.icon == "notice-warning" and type(window.text) == "string" then
            H.tap(window)
            H.pump()
            return
        end
    end
end

-- wait to be told that something went wrong, which has to be what text says
function H.waitForError(text)
    H.includes(H.waitFor("what went wrong to be said", 30, H.errorShown), text)
end

-- wait for a message saying text, returning all it says
function H.waitForMessage(text)
    return H.waitUnlessError("a message saying " .. text, function()
        return H.messageSaying(text)
    end)
end

-- wait for a notification containing text, shown after the first `since` notifications
function H.waitForNotification(text, timeout, since)
    return H.waitFor("a notification saying " .. text, timeout, function()
        for i = (since or 0) + 1, #H.notifications do
            if H.notifications[i]:find(text, 1, true) then
                return H.notifications[i]
            end
        end
    end)
end

function H.shot(name)
    H.pump()
    Device.screen:shot(string.format("%s/screenshots/%s.png", H.work_dir, name))
end

-- run fn as if on the profile's kind of device, for the checks KindleFetch makes itself
function H.asDevice(fn)
    local originals = {
        isKindle = Device.isKindle,
        isKobo = Device.isKobo,
        isAndroid = Device.isAndroid,
        isSDL = Device.isSDL,
    }
    local profile = H.profile
    Device.isKindle = function()
        return profile.kindle == true
    end
    Device.isKobo = function()
        return profile.kobo == true
    end
    Device.isAndroid = function()
        return profile.android == true
    end
    Device.isSDL = function()
        return false
    end

    local ok, err = pcall(fn)
    for name, original in pairs(originals) do
        Device[name] = original
    end
    if not ok then
        error(err, 0)
    end
end

-- file size in bytes from Library Genesis' "523 kB" / "1 MB" style sizes
function H.sizeInBytes(size)
    local number, unit = tostring(size):match("([%d%.]+)%s*(%a*)")
    local units = {
        b = 1,
        kb = 1024,
        mb = 1024 * 1024,
        gb = 1024 * 1024 * 1024,
    }
    return (tonumber(number) or math.huge) * (units[(unit or ""):lower()] or 1)
end

return H
