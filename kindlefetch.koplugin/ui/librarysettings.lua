local MultiInputDialog = require("ui/widget/multiinputdialog")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local UIManager = require("ui/uimanager")
local Dialogs = require("ui.dialogs")
local Connection = require("ui.connection")
local KindleFetchSettings = require("settings.settings")
local Libraries = require("api.libraries")
local OpdsSearch = require("api.opdssearch")
local LibrarySites = require("util.librarysites")
local HttpUtil = require("util.httputil")
local LogUtil = require("util.logutil")
local NotifyUtil = require("util.notifyutil")
local StringUtil = require("util.stringutil")
local BackgroundTask = require("ui.backgroundtask")
local SecondTap = require("ui.secondtap")
local Errors = require("util.errors")
local Guard = require("util.guard")
local T = require("ffi/util").template
local _ = require("gettext")

-- the libraries added in the settings (see Libraries): adding one at its address, and editing and removing them
local LibrarySettings = {}

-- text as it's written in a web address, e.g. "%40" as "@"
local function unescape(text)
    return (text:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

-- the address asked at: http:// if it has none, no end slashes or #... (as the address of Calibre's own page ends in),
-- and no login (kept out of logs and curl's command line)
function LibrarySettings.normalise(address)
    address = StringUtil.trim(address)
    if address == "" then
        return nil
    end
    if not address:find("^%a[%w+.-]*://") then
        address = "http://" .. address
    end
    local username, password
    local scheme, userinfo, rest = address:match("^(%a[%w+.-]*://)([^/?#]*)@(.*)$")
    if scheme then
        username, password = userinfo:match("^([^:]*):?(.*)$")
        username, password = unescape(username), unescape(password)
        address = scheme .. rest
    end
    -- (its site in small letters, as keyboards start with a capital)
    address = address:gsub("#.*$", ""):gsub("/+$", ""):gsub("^[^/]*//[^/?]*", string.lower)
    if not (StringUtil.isSafeUrl(address) and StringUtil.siteOf(address)) then
        return nil
    end
    return address, username, password
end

-- what kind of library it is, for showing (see OpdsSearch.CALIBRE)
local function kindName(kind)
    return ({
        [OpdsSearch.CALIBRE] = _("Calibre"),
        [OpdsSearch.CALIBRE_WEB] = _("Calibre-Web"),
    })[kind] or _("OPDS")
end

-- which of Calibre's libraries an address is of, or nil where it doesn't say
local function libraryIdIn(url)
    return url:match("[?&]library_id=([^&#]*)")
end

-- one of Calibre's libraries, searched at its own feed and library_id, as the server's search has the first one's
local function calibreLibrary(found, library)
    local id = libraryIdIn(library.url)
    local search_url = found.search_url
    if id and libraryIdIn(search_url) then
        search_url = search_url:gsub("([?&]library_id=)[^&#]*", "%1" .. id:gsub("%%", "%%%%"))
    elseif id then
        search_url = search_url .. (search_url:find("?", 1, true) and "&" or "?") .. "library_id=" .. id
    end
    return { url = library.url, name = library.name, kind = found.kind, search_url = search_url }
end

-- look for a catalogue at address with login (see LibrarySites) in place of the form they were typed in, saying so with
-- a Cancel, then on_found(found); else the form is shown again, by ask_again, saying why in failure, unless called off
local function find(form, address, login, failure, ask_again, on_found)
    -- (staying open where Wi-Fi is off, and isn't turned on when asked)
    Connection.run(function()
        UIManager:close(form)
        -- logging in to its site while it's looked for, then putting the sites back as the settings have them
        BackgroundTask.withMessage(
            "finding a library's catalogue",
            T(_("Looking for a library at %1..."), LogUtil.site(address)),
            function()
                LibrarySites.add(address, login)
                -- (nothing after a mistake, see Guard.call)
                return Guard.call("finding a library's catalogue", OpdsSearch.discover, Guard.quiet, address)
            end,
            function(found, err)
                if err == HttpUtil.CANCELLED then
                    LogUtil.info("looking for a library was called off")
                    ask_again()
                elseif not found then
                    NotifyUtil.error(T(failure, err or Errors.UNEXPECTED), ask_again)
                else
                    on_found(found)
                end
            end,
            Libraries.register
        )
    end)
end

-- the library added before that's the one found, or nil: at its address, or where that has the id of one of Calibre's
-- several, at its server's, from when it only had the one, as its searches were given its id
local function addedAs(found)
    local function idOf(library)
        return libraryIdIn(library.url) or libraryIdIn(library.search_url)
    end
    local id = idOf(found)
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        local same_server = library.url:gsub("?.*", "") == found.url:gsub("?.*", "")
        if library.url == found.url or same_server and id and idOf(library) == id then
            return library
        end
    end
end

-- what's said when library is at an address that's being added again
local function alreadyAdded(library)
    return T(_("%1 has been added already. To change it, choose it in Your Libraries."), library.name)
end

-- add each of the libraries found (each as OpdsSearch.discover finds one) that isn't yet, saying so, then on_added()
local function addAll(libraries, login, on_added)
    local names = {}
    for __, found in ipairs(libraries) do
        if not addedAs(found) then
            local library, err = Libraries.add(found, login)
            if not library then
                NotifyUtil.error(err)
                return
            end
            table.insert(names, library.name)
        end
    end
    if #names == 0 then
        NotifyUtil.message(alreadyAdded(addedAs(libraries[1])))
        return
    end
    NotifyUtil.info(T(_("Added %1 to the sites ticked in the search box"), table.concat(names, ", ")))
    on_added()
end

-- add the library found, or where it's Calibre's content server with several libraries, those of them chosen
local function addFound(found, login, on_added)
    if #found.libraries <= 1 then
        addAll({ found }, login, on_added)
        return
    end
    local buttons = {}
    local function offer(text, libraries)
        table.insert(buttons, {
            {
                text = text,
                callback = function()
                    addAll(libraries, login, on_added)
                end,
            },
        })
    end
    local all = {}
    for __, listed in ipairs(found.libraries) do
        local library = calibreLibrary(found, listed)
        table.insert(all, library)
        offer(library.name, { library })
    end
    offer(T(_("All %1"), #all), all)
    SecondTap.show(Dialogs.closedByButtons(ButtonDialog, {
        title = _("This Calibre has several libraries. Which would you like to add?"),
        title_align = "center",
        buttons = buttons,
    }))
end

-- the address typed in, or nil where it isn't one, and the login in it or typed beside it, empty without a username
local function siteTyped(typed_address, typed_username, typed_password)
    local address, username, password = LibrarySettings.normalise(typed_address)
    username = StringUtil.trim(username or typed_username)
    return address, { username = username, password = username ~= "" and (password or typed_password) or "" }
end

-- ask for a library's address and any login, then add its catalogue (see addFound); fields are what was typed before
function LibrarySettings.add(on_added, fields)
    fields = fields or { "", "", "" }
    local boxes = {
        { text = fields[1], hint = _("Address, e.g. 192.168.1.10:8080") },
        { text = fields[2], hint = _("Username, if it needs one") },
        { text = fields[3], hint = _("Password"), text_type = "password" },
    }
    Dialogs.showForm(MultiInputDialog, { title = _("Add a library"), fields = boxes }, _("Add"), function(form)
        local address, login = siteTyped(unpack(form:getFields()))
        if not address then
            NotifyUtil.info(_("Enter the library's address, e.g. 192.168.1.10:8080"))
            return
        end
        local function askAgain()
            LibrarySettings.add(on_added, { address, login.username, login.password })
        end
        find(form, address, login, _("The library couldn't be added: %1"), askAgain, function(found)
            addFound(found, login, on_added)
        end)
    end)
end

-- change the library's name, address or login, finding its catalogue again if the address or login changed
-- fields are what was typed before, where given
function LibrarySettings.edit(library, on_changed, fields)
    fields = fields or { library.name, library.url, library.username, library.password }
    local boxes = {
        { text = fields[1], hint = _("Name") },
        { text = fields[2], hint = _("Address") },
        { text = fields[3], hint = _("Username, if it needs one") },
        { text = fields[4], hint = _("Password"), text_type = "password" },
    }
    local options = { title = T(_("Edit %1"), library.name), fields = boxes }
    Dialogs.showForm(MultiInputDialog, options, _("Save"), function(form)
        -- (closed first, as a Chinese keyboard keeps its suggestions in the name until then)
        form:onCloseKeyboard()
        local typed = form:getFields()
        local address, login = siteTyped(typed[2], typed[3], typed[4])
        if not address then
            form:onShowKeyboard()
            NotifyUtil.info(_("Enter the library's address, e.g. 192.168.1.10:8080"))
            return
        end
        -- (searched as found says, or as it was before)
        local function save(found)
            local name = StringUtil.trim(typed[1])
            local ok, err = Libraries.update({
                id = library.id,
                name = name ~= "" and name or library.name,
                url = found.url,
                kind = found.kind,
                search_url = found.search_url,
                username = login.username,
                password = login.password,
            })
            if not ok then
                NotifyUtil.error(err)
                return
            end
            on_changed()
        end
        if address == library.url and login.username == library.username and login.password == library.password then
            UIManager:close(form)
            save(library)
            return
        end
        local function askAgain()
            LibrarySettings.edit(library, on_changed, typed)
        end
        find(form, address, login, _("The library couldn't be changed: %1"), askAgain, function(found)
            local other = found.url ~= library.url and addedAs(found)
            if other and other.id ~= library.id then
                NotifyUtil.error(alreadyAdded(other), askAgain)
                return
            end
            save(found)
        end)
    end)
end

-- ask before removing the library, then call on_changed once it has been
function LibrarySettings.remove(library, on_changed)
    SecondTap.show(ConfirmBox:new {
        text = T(_("Remove %1 from Kindle Fetch? Its books won't be searched any more."), library.name),
        ok_text = _("Remove"),
        ok_callback = function()
            local ok, err = Libraries.remove(library.id)
            if not ok then
                NotifyUtil.error(err)
                return
            end
            on_changed()
        end,
    })
end

-- the libraries' names, for the settings, e.g. "Books, Comics", or None
function LibrarySettings.describe()
    local names = {}
    for __, library in ipairs(KindleFetchSettings:getLibraries()) do
        table.insert(names, library.name)
    end
    return #names > 0 and table.concat(names, ", ") or _("None")
end

-- ask whether to edit the library or remove it, then call on_changed once it has been
local function chooseChange(library, on_changed)
    SecondTap.show(Dialogs.closedByButtons(ButtonDialog, {
        title = StringUtil.joinDetails(library.name, LogUtil.site(library.url)),
        title_align = "center",
        buttons = {
            {
                {
                    text = _("Edit…"),
                    callback = function()
                        LibrarySettings.edit(library, on_changed)
                    end,
                },
                {
                    text = _("Remove"),
                    callback = function()
                        LibrarySettings.remove(library, on_changed)
                    end,
                },
            },
        },
    }))
end

-- the libraries added, to edit or remove, and adding another, in a menu from new_menu (see SettingsPage:newMenu)
function LibrarySettings.show(new_menu, on_changed)
    local menu, items
    local function changed()
        menu:switchItemTable(nil, items(), -1)
        on_changed()
    end
    function items()
        local list = {
            {
                text = _("Add a library…"),
                callback = function()
                    LibrarySettings.add(changed)
                end,
            },
        }
        for __, library in ipairs(KindleFetchSettings:getLibraries()) do
            table.insert(list, {
                text = StringUtil.joinDetails(library.name, kindName(library.kind)),
                callback = function()
                    chooseChange(library, changed)
                end,
            })
        end
        return list
    end
    menu = new_menu(_("Your Libraries"), items())
    UIManager:show(menu)
end

return LibrarySettings
